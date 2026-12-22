"""
Column privileges on public.users
(supabase/migrations/20261222110000_protect_user_columns.sql).

!!! DESTRUCTIVE - DISPOSABLE PROJECT ONLY !!!
Uses the service-role key, signs up throwaway Auth accounts and may add
institution/campus rows. Run ONLY against a local stack or a disposable
project with email confirmation off. Skipped unless you opt in explicitly:

    SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1

Everything the tests create is deleted afterwards. Not run in CI - run manually:

    cd backend
    SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1 pytest tests/test_users_column_grants.py
"""

import os
import uuid

import pytest
from dotenv import load_dotenv
from postgrest.exceptions import APIError
from supabase import Client, create_client

load_dotenv()

SUPABASE_URL = os.getenv("SUPABASE_URL")
SUPABASE_KEY = os.getenv("SUPABASE_KEY")
SUPABASE_ANON_KEY = os.getenv("SUPABASE_ANON_KEY")
PASSWORD = f"Pw-{uuid.uuid4().hex}!"  # throwaway accounts only

if os.getenv("SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS") != "1":
    pytest.skip(
        "Destructive DB tests need SKOLAR_ALLOW_DESTRUCTIVE_DB_TESTS=1 and a disposable project.",
        allow_module_level=True,
    )

if not SUPABASE_URL or not SUPABASE_KEY or not SUPABASE_ANON_KEY:
    pytest.skip("Supabase environment variables not set.", allow_module_level=True)


@pytest.fixture(scope="module")
def service() -> Client:
    return create_client(SUPABASE_URL, SUPABASE_KEY)


@pytest.fixture(scope="module")
def campuses(service):
    """{'hyderabad' | 'goa': campus row}, creating whatever is missing."""
    found, created, institution = {}, [], None
    for key in ("hyderabad", "goa"):
        rows = service.table("campuses").select("*").ilike("name", f"%{key}%").limit(1).execute().data
        if not rows:
            if institution is None:
                tag = uuid.uuid4().hex[:8]
                institution = service.table("institutions").insert(
                    {"name": f"Test Institute {tag}", "short_name": f"test-{tag}"}
                ).execute().data[0]
            rows = service.table("campuses").insert(
                {
                    "institution_id": institution["id"],
                    "name": f"Test {key} campus",
                    "short_name": f"test-{key}-{uuid.uuid4().hex[:8]}",
                }
            ).execute().data
            created.append(rows[0]["id"])
        found[key] = rows[0]

    yield found

    for campus_id in created:
        service.table("campuses").delete().eq("id", campus_id).execute()
    if institution:
        service.table("institutions").delete().eq("id", institution["id"]).execute()


@pytest.fixture
def sign_up(service, campuses):
    """Signs up through the public Auth API, as the app does."""
    ids = []

    def _sign_up(domain: str) -> tuple[Client, str, str]:
        client = create_client(SUPABASE_URL, SUPABASE_ANON_KEY)
        email = f"grants-{uuid.uuid4().hex}@{domain}"
        user_id = client.auth.sign_up({"email": email, "password": PASSWORD}).user.id
        ids.append(user_id)
        return client, user_id, email

    yield _sign_up

    for user_id in ids:
        service.auth.admin.delete_user(user_id)


def _onboard(client: Client, college: str | None, **extra) -> None:
    params = {
        "p_endgame": "endgame",
        "p_derailer": None,
        "p_buffer_pref": None,
        "p_prep_style": None,
        "p_career_interests": [],
        "p_daily_capacity": None,
        "p_full_name": "Grant Tester",
        "p_college": college,
        "p_academic_year": 2,
        "p_current_semester": 1,
        **extra,
    }
    client.rpc("save_onboarding_seed_context", params).execute()


def _row(service: Client, user_id: str) -> dict:
    return service.table("users").select("*").eq("id", user_id).single().execute().data


def _denied(query) -> None:
    with pytest.raises(APIError) as err:
        query.execute()
    assert err.value.code == "42501"


def test_student_cannot_insert_own_row(service, campuses, sign_up):
    client, user_id, email = sign_up("example.com")
    base = {"id": user_id, "email": email}
    for extra in (
        {},
        {"role": "super_admin"},
        {"plan": "pro"},
        {"campus_id": campuses["goa"]["id"]},
        {"institution_id": campuses["goa"]["institution_id"]},
    ):
        _denied(client.table("users").insert({**base, **extra}))
        _denied(client.table("users").upsert({**base, **extra}))
    assert service.table("users").select("id").eq("id", user_id).execute().data == []


def test_student_cannot_change_protected_columns(service, campuses, sign_up):
    client, user_id, _ = sign_up("hyderabad.bits-pilani.ac.in")
    _onboard(client, "BITS Pilani Hyderabad Campus")
    before = _row(service, user_id)

    for change in (
        {"id": str(uuid.uuid4())},
        {"email": "other@example.com"},
        {"role": "admin"},
        {"plan": "pro"},
        {"campus_id": campuses["goa"]["id"]},
        {"institution_id": None},
        {"created_at": "2000-01-01T00:00:00Z"},
        # An allowed column must not carry a protected one with it.
        {"semester_credits": 20, "role": "admin"},
    ):
        _denied(client.table("users").update(change).eq("id", user_id))
    _denied(client.table("users").delete().eq("id", user_id))

    assert _row(service, user_id) == before


def test_anon_cannot_write(service, campuses, sign_up):
    client, user_id, _ = sign_up("example.com")
    _onboard(client, "Somewhere")
    anon = create_client(SUPABASE_URL, SUPABASE_ANON_KEY)

    _denied(anon.table("users").insert({"id": str(uuid.uuid4()), "email": "a@example.com"}))
    _denied(anon.table("users").update({"semester_credits": 1}).eq("id", user_id))
    _denied(anon.table("users").delete().eq("id", user_id))


def test_sign_up_onboarding_and_semester_credits(service, campuses, sign_up):
    client, user_id, email = sign_up("hyderabad.bits-pilani.ac.in")
    _onboard(client, "BITS Pilani Hyderabad Campus", p_branch="CSE")

    row = _row(service, user_id)
    assert (row["email"], row["role"], row["plan"]) == (email, "student", "free")
    assert row["branch"] == "CSE"
    assert row["campus_id"] == campuses["hyderabad"]["id"]
    assert row["institution_id"] == campuses["hyderabad"]["institution_id"]

    client.table("users").update({"semester_credits": 21}).eq("id", user_id).execute()
    read = client.table("users").select("semester_credits").eq("id", user_id).single().execute()
    assert read.data["semester_credits"] == 21

    # Onboarding again still edits the profile.
    _onboard(client, "BITS Pilani Hyderabad Campus", p_branch="ECE")
    assert _row(service, user_id)["branch"] == "ECE"

    # The custom-subject path, using the institution onboarding stored.
    code = f"T{uuid.uuid4().hex[:8]}"
    subject_id = client.rpc(
        "get_or_create_custom_subject",
        {"p_institution_id": row["institution_id"], "p_course_code": code, "p_name": "Grant test"},
    ).execute().data
    try:
        client.table("user_subjects").insert(
            {"user_id": user_id, "custom_subject_id": subject_id, "semester": "test"}
        ).execute()
    finally:
        service.table("user_subjects").delete().eq("user_id", user_id).execute()
        service.table("custom_subjects").delete().eq("id", subject_id).execute()


def test_college_cannot_override_campus_email(service, campuses, sign_up):
    client, user_id, _ = sign_up("goa.bits-pilani.ac.in")
    for college in ("BITS Pilani Hyderabad Campus", None):
        _onboard(client, college)
        assert _row(service, user_id)["campus_id"] == campuses["goa"]["id"]


def test_other_email_cannot_change_campus_once_set(service, campuses, sign_up):
    client, user_id, _ = sign_up("example.com")
    _onboard(client, "BITS Pilani Goa Campus")
    first = _row(service, user_id)
    assert first["campus_id"] == campuses["goa"]["id"]

    _onboard(client, "BITS Pilani Hyderabad Campus")
    after = _row(service, user_id)
    assert after["campus_id"] == first["campus_id"]
    assert after["institution_id"] == first["institution_id"]
