import asyncio
import logging
import os
import threading
import weakref
from collections.abc import Callable
from typing import cast

import httpx
from dotenv import load_dotenv
from groq import Groq
from realtime import PostgresChangesPayload, RealtimePostgresChangesListenEvent
from supabase import Client, ClientOptions, acreate_client, create_client

logger = logging.getLogger(__name__)

# Every Supabase call Nova makes goes through one httpx client. HTTP/2 is off: get_facts_snapshot
# reads from several threads at once, and httpx's HTTP/2 connection is not safe to share across
# threads (a stress test failed 18 of 1000 fact loads with it on, 0 of 1000 with it off).
SUPABASE_TIMEOUT = httpx.Timeout(30.0, connect=5.0)

_supabase_lock = threading.Lock()
_supabase: tuple[str, str, Client] | None = None  # (url, key, client)
_http1_clients: weakref.WeakSet[httpx.Client] = weakref.WeakSet()  # httpx clients built here


def _new_supabase_client(supabase_url: str, supabase_key: str) -> Client:
    http_client = httpx.Client(http2=False, timeout=SUPABASE_TIMEOUT, follow_redirects=True)
    _http1_clients.add(http_client)
    return create_client(supabase_url, supabase_key, options=ClientOptions(httpx_client=http_client))


def get_supabase_client(supabase_url: str, supabase_key: str) -> Client:
    """Nova's one service-role Supabase client, built on first use and rebuilt only when the URL or
    key changes. Shared by every request and thread: nothing ever signs in on it or sets a session
    or a per-user header (tokens are checked with shared.auth's own client), so it carries no
    per-user state. A replaced client is not closed, since a request may still be using it."""
    global _supabase
    with _supabase_lock:
        if _supabase is None or _supabase[:2] != (supabase_url, supabase_key):
            _supabase = (supabase_url, supabase_key, _new_supabase_client(supabase_url, supabase_key))
        return _supabase[2]


def is_thread_safe_supabase(client: Client) -> bool:
    """True for a client built by get_supabase_client (HTTP/1.1 only). A client from a plain
    create_client() uses HTTP/2 and must not be used from several threads at once."""
    return getattr(client.options, "httpx_client", None) in _http1_clients


def reset_supabase_client() -> None:
    """Test isolation helper."""
    global _supabase
    with _supabase_lock:
        _supabase = None


def get_clients() -> tuple[Client, Groq, Groq | None]:
    load_dotenv(override=True)
    supabase_url = os.environ["SUPABASE_URL"]
    supabase_key = os.environ["SUPABASE_KEY"]
    groq_key = os.environ["GROQ_API_KEY"]
    groq_key_2 = os.environ.get("GROQ_API_KEY_2")

    groq_backup = Groq(api_key=groq_key_2) if groq_key_2 else None
    return get_supabase_client(supabase_url, supabase_key), Groq(api_key=groq_key), groq_backup


def get_supabase_credentials() -> tuple[str, str]:
    """Raw url/key, separate from get_clients() so callers that only need
    to open the async Realtime client (start_facts_listener_threaded)
    don't have to also build a sync Client they won't use."""
    load_dotenv(override=True)
    return os.environ["SUPABASE_URL"], os.environ["SUPABASE_KEY"]


def get_shadow_clients() -> dict[str, object | None]:
    """Separate from get_clients() on purpose - these back shadow-eval /
    reasoning-layer tiers (Cerebras, OpenRouter/Nemotron), not the ask_nova
    contract CI checks. Missing keys just mean that tier stays unavailable,
    never an error - shadow tiers are opt-in by env presence."""
    load_dotenv(override=True)

    cerebras = None
    cerebras_key = os.environ.get("CEREBRAS_API_KEY")
    if cerebras_key:
        try:
            from cerebras.cloud.sdk import Cerebras
            cerebras = Cerebras(api_key=cerebras_key)
        except (ImportError, Exception) as e:
            logger.warning("Could not initialize Cerebras shadow client (%s).", type(e).__name__)
            cerebras = None

    openrouter = None
    openrouter_key = os.environ.get("OPENROUTER_API_KEY")
    if openrouter_key:
        try:
            from openai import OpenAI
            openrouter = OpenAI(
                api_key=openrouter_key, base_url="https://openrouter.ai/api/v1"
            )
        except (ImportError, Exception) as e:
            logger.warning("Could not initialize OpenRouter shadow client (%s).", type(e).__name__)
            openrouter = None

    return {"cerebras": cerebras, "openrouter": openrouter}


# tables Nova's FactsSnapshot is built from - kept here (not imported from
# facts_state) so this module doesn't need to know about the patch logic,
# just which tables to listen on.
FACTS_TABLES = [
    "users",
    "user_subjects",
    "subjects",
    "custom_subjects",
    "topics",
    "user_subject_exams",
    "nova_capacity_log",
    "staleness_tracker",
    "standing_flags",
    "situation_flags",
    "nova_history",
    "career_units",
    "question_results",
    "user_topic_weights",
    "study_plans",
    "test_attempts",  # completion can be set here independent of a question_results write
    "student_semesters",
]


def start_facts_listener_threaded(supabase_url: str, supabase_key: str, user_id: str, on_change):
    """Subscribes to every table that feeds FactsSnapshot and calls
    on_change(table_name) whenever a row tied to this user changes, on its
    own background thread with its own asyncio event loop, using the async
    Supabase client. This is what lets Realtime actually work from a plain
    sync CLI (nova_agent.py's main() has no event loop of its own).

    on_change (FactsState.mark_dirty) stays a plain sync callable - it just
    adds a table name to a set under a lock, so it's safe to call from this
    background thread without making it async itself.

    Returns the thread (daemon=True, dies with the main process).
    """

    def _runner():
        loop = asyncio.new_event_loop()
        asyncio.set_event_loop(loop)
        try:
            loop.run_until_complete(
                _subscribe_async(supabase_url, supabase_key, user_id, on_change)
            )
            loop.run_forever()  # keep the channel alive until the process exits
        except Exception:
            # background thread - a listener failure should never crash the
            # CLI session, it just means live updates stop coming through
            logger.exception("facts listener thread failed, live updates disabled")

    thread = threading.Thread(target=_runner, daemon=True)
    thread.start()
    return thread


async def _subscribe_async(supabase_url: str, supabase_key: str, user_id: str, on_change):
    all_events = cast(RealtimePostgresChangesListenEvent, "*")

    async_supabase = await acreate_client(supabase_url, supabase_key)
    channel = async_supabase.channel(f"facts-{user_id}")

    direct_filter_tables = [
        "user_subjects",
        "student_semesters",
        "nova_capacity_log",
        "staleness_tracker",
        "standing_flags",
        "situation_flags",
        "nova_history",
        "career_units",
        "user_topic_weights",
        "study_plans",
    ]

    def _make_table_callback(t: str) -> Callable[[PostgresChangesPayload], None]:
        def _callback(payload: PostgresChangesPayload) -> None:
            on_change(t)
        return _callback

    for table in direct_filter_tables:
        channel.on_postgres_changes(
            event=all_events,
            schema="public",
            table=table,
            filter=f"user_id=eq.{user_id}",
            callback=_make_table_callback(table),
        )

    def users_callback(payload: PostgresChangesPayload) -> None:
        on_change("users")

    channel.on_postgres_changes(
        event=all_events, schema="public", table="users",
        filter=f"id=eq.{user_id}",
        callback=users_callback,
    )


    channel.on_postgres_changes(
        event=all_events, schema="public", table="test_attempts",
        filter=f"user_id=eq.{user_id}",
        callback=_make_table_callback("test_attempts"),
    )

    # user_subject_exams and question_results have no user_id column of
    # their own - user_subject_exams only has user_subject_id (FK to
    # user_subjects, which has user_id) and question_results only has
    # attempt_id (FK to test_attempts, which has user_id). Realtime's
    # Postgres Changes `filter` only supports column=eq.value on the
    # changed row itself, not a join through a foreign key, so there is
    # no server-side way to scope these two to a single user today.
    # Every connected student's session will be marked dirty on any
    # write to these tables; fetch_partial still restricts what's
    # actually returned, so this is a wasted-refresh cost, not a data
    # exposure issue. Fixing this for real needs either a denormalized
    # user_id column on these tables or a different delivery mechanism
    # (e.g. a Postgres trigger writing to a per-user notify table).
    for table in ("user_subject_exams", "question_results", "subjects", "custom_subjects", "topics"):
        channel.on_postgres_changes(
            event=all_events, schema="public", table=table,
            callback=_make_table_callback(table),
        )

    await channel.subscribe()