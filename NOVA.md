# Skolar — Nova

Nova is an AI mentor that tells the student where to put their hours today.
It reasons over a fresh facts snapshot every day, weighing exam urgency,
weakness type, capacity, career relevance, and history — with no hardcoded
priority rules. Full design intent lives in [`spec.md`](spec.md); this file
documents what's actually built, where it lives, and where it still diverges
from that spec.

Back to [README](README.md). Database schema for Nova's own tables lives here;
core academic tables are in [DATABASE.md](DATABASE.md).

---

## Table of Contents

- [Core Principle](#core-principle)
- [Nova API Service (`backend/nova`)](#nova-api-service-backendnova)
- [Proposals Flow (Confirmation Gate)](#proposals-flow-confirmation-gate)
- [Nova Chat UI (`lib/features/nova_chat`)](#nova-chat-ui-libfeaturesnova_chat)
- [Nova CLI (Dev Prototype)](#nova-cli-dev-prototype)
- [Nova Trigger Layer (`backend/app`)](#nova-trigger-layer-backendapp)
- [Nova Schema Tables](#nova-schema-tables)
- [Onboarding Seed Context](#onboarding-seed-context)
- [Nova Facts Snapshot](#nova-facts-snapshot)
- [Evaluating Nova](#evaluating-nova)
  - [Advisor prompt](#advisor-prompt)
- [AI Subject Matching (in review, not merged)](#ai-subject-matching-in-review-not-merged)
- [Prior Audits](#prior-audits)
- [Tech Debt](#tech-debt)
- [Nova — Still To Build](#nova--still-to-build)
- [Planned: Placement Mentor](#planned-placement-mentor)

---

## Core Principle

Nothing about what to prioritize is hardcoded. Only the plumbing — what
triggers re-evaluation, what gets confirmed, what gets logged — is
rule-based. The actual judgment is reasoned fresh every time by an LLM
acting like an experienced senior.

## Nova API Service (`backend/nova`)

This is the real, live FastAPI service behind the chat UI, the study-plan
reasoning pass, and the proposal confirmation flow. It is a **separate
service from `backend/app`** (the trigger-check service — see
[Nova Trigger Layer](#nova-trigger-layer-backendapp)) and from
`backend/pyq/rag` (the question-generation pipeline — see
[BACKEND.md](BACKEND.md)).

### Run it locally

```bash
cd backend
pip install -r nova/requirements.txt
uvicorn nova.api.main:app --reload --port 8080
```

Port **8080** matches `Environment.development.apiBaseUrl` in
`lib/core/config/environment.dart` (`http://localhost:8080`). For testing
from a physical device on the same LAN (not an emulator, which can reach
`localhost` directly), bind to all interfaces instead and point the app's
`apiBaseUrl` at your machine's LAN IP:

```bash
uvicorn nova.api.main:app --reload --host 0.0.0.0 --port 8080
```

**Environment variables** (`backend/nova/services/clients.py`, loaded via
`python-dotenv` from `backend/.env`, the only place for server keys; Flutter
must never package them, since anyone with an app build can read its contents): `SUPABASE_URL`, `SUPABASE_KEY`, `GROQ_API_KEY` are
required; `GROQ_API_KEY_2` (backup Groq key), `CEREBRAS_API_KEY`, and
`OPENROUTER_API_KEY` are optional and gate the shadow-eval tiers (see
[Prior Audits](#prior-audits)) — missing optional keys just mean that tier
stays unavailable, not an error.

**Single-process/single-worker only today.** `backend/nova/api/sessions.py`
keeps per-user session state (facts cache, chat history, last-good plan) in
an in-memory dict, and isn't shared across worker processes. Chat history
and plans are also saved (`nova_chat_messages`, `nova_why_log`), so a new
session (after a restart or a 2-hour idle eviction) loads the recent turns
within the history token budget and the newest valid reasoning plan; only
the facts cache and the starter-suggestion cache start empty. The history
guard that keeps a reply in flight from bringing cleared messages back, and
the suggestion cache, are per process too. Don't run this with
`--workers > 1` or behind a multi-instance deployment until that's swapped
for shared storage (e.g. Redis).

### Endpoints

All routers are mounted with **no `/nova` prefix** — every path is relative
to the service root (`backend/nova/api/main.py`: `app.include_router(chat.router)`
etc., none pass a `prefix=`). This is a real structural difference from an
earlier planned design that assumed a `/nova/*` prefix — don't assume one.

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/health` | Liveness check |
| `POST` | `/chat/{user_id}` | Send a message to Nova — returns `ChatResponse{type, message, data, suggestions, open}`; `open` is null or one of `/study-hours`, `/placement/level-check`, `/profile`, shown as one button |
| `GET` | `/chat/{user_id}/suggestions` | For an empty chat: quick-suggestion chips and `opening`, Nova's own first message or null, from one model call (cached per student for 6 hours; the fallback is never cached) |
| `GET` | `/chat/{user_id}/history` | Saved chat, newest 50 messages oldest first (`limit`, `before` for older pages), each proposal with its real status |
| `DELETE` | `/chat/{user_id}/history` | Delete the saved chat and the in-memory history; a reply still being generated is not saved |
| `GET` | `/facts/{user_id}` | Raw facts snapshot for this student |
| `GET` | `/level-check/{user_id}` | The student's coding language, level-check parts and next part, and each programming/DSA topic's standing (known, likely known with its confirming problem, not for their language), minutes, problems usable in their language and move-on check |
| `POST` | `/reasoning/{user_id}/run` | Run a reasoning pass (`trigger_type: 'full_pass' \| 'minor_trigger_rerank'`, optional `question`) → ranked study plan. A fresh plan with items is also saved in the chat history |
| `GET` | `/proposals/{user_id}/pending` | List unconfirmed proposals from this user's conversation |
| `POST` | `/proposals/{user_id}/{proposal_id}/confirm` | Confirm one proposal — writes the real row |
| `POST` | `/proposals/{user_id}/{proposal_id}/reject` | Reject one proposal — no write |
| `POST` | `/proposals/{user_id}/turn/{turn_id}/confirm` | Confirm every proposal from one chat turn at once |
| `POST` | `/proposals/{user_id}/turn/{turn_id}/reject` | Reject every proposal from one chat turn at once |

When Groq's request limit is reached, `POST /chat/{user_id}` answers `429`
with a plain message and the header `X-Nova-Limit: model`, and
`/reasoning/{user_id}/run` returns the last plan (or none) with
`rate_limited: true`; the app shows a friendly message for both.

Chat and starter-suggestion model calls make one attempt per key: on a 429 or
a timeout (30 s read, 5 s connect) the backup key is tried at once, with no
SDK sleep-and-retry. A suggestions request makes no model call while a chat
request of the same student is running, and a chat request that finds a
suggestions model call running starts on the backup key
(`nova/services/chat_traffic.py`). Each chat and suggestions request logs one
`nova.timing` line at INFO with step durations (auth, session, facts, each
model call, saves), the status, and events such as `primary_rate_limited`,
`primary_retry_after_30s` or `fallback_backup`. It never holds message text,
student data or ids.

Nova uses one service-role Supabase client for every request
(`get_supabase_client` in `nova/services/clients.py`), rebuilt only when
`SUPABASE_URL` or `SUPABASE_KEY` changes. Its httpx client has HTTP/2 off, a
30 s timeout (5 s to connect) and follows redirects. The full facts read runs
its independent reads on 6 threads at once, and that is only safe over
HTTP/1.1: httpx's HTTP/2 connection breaks when threads share it. Any other
Supabase client (such as a plain `create_client()`) is read one call at a time.
Nothing signs in on this client or sets a per-user header; tokens are checked
with `shared/auth.py`'s own client.

`full_pass` vs `minor_trigger_rerank` currently only changes one thing —
`_REASONING_EFFORT` in `reasoning_service.py` picks `"high"` vs `"medium"`
Groq reasoning effort. Both run the identical full-snapshot prompt through
the identical code path; there's no separate lighter/scoped re-rank yet.

### Auth and scope

All user-scoped routes require a verified bearer token through
`backend/nova/api/deps.py`. The path `user_id` is checked against the
verified authenticated user before Supabase/Groq clients or session state are
constructed, returning `401` for missing/invalid authentication and `403` for
cross-user access. Every user-scoped route carries the `require_same_user`
dependency (`shared/auth.py`), which returns `403` when the path `user_id`
differs from the token's user. Proposal confirm/reject is claim-first:
`_claim_pending_proposal` atomically flips the row from `pending` (filtered
on id, `user_id` and status) before any destination write, so concurrent
confirms yield exactly one winner (the other gets 404), and the claim is
released if the destination write fails. The service currently exposes student-owned operations
only; no administrator-only Nova operation is defined in this repository.

The separate `backend/app` trigger route authenticates through
`shared.auth.get_current_user_id`, which verifies the bearer token with
Supabase Auth's `get_user(token)`. `require_roles` loads the caller's role
from `public.users.role`; the trigger route allows `student`, `admin`, and
`super_admin`.

### Data policy shield

The sanitizer at `backend/shared/privacy.py` protects only payload paths that
call it, including Nova chat/reasoning and subject matching. On those paths,
direct identifiers (`email`, phone fields, full names, roll numbers, and
`user_id`) are redacted by field policy; common email, phone, and labelled
roll-number values in free text are also redacted. Academic attributes such as
branch, semester, subject, and topic remain available. The PYQ
`generate_question` path does not call this sanitizer, so its inputs are not
covered by this privacy guarantee. API error responses use generic messages
rather than returning exception text or tracebacks.

## Proposals Flow (Confirmation Gate)

Chat never writes `standing_flags`, `situation_flags`, `nova_history`, or
`career_units` directly. Instead, when the model proposes a fact during a
conversation, it's staged in `nova_unconfirmed_proposals` — inert until the
student explicitly confirms it. Only confirming writes the real destination
table; rejecting just marks the staged row rejected.

```
Student says something Nova-worthy in chat
        ↓
proposals_service.py stages a row in nova_unconfirmed_proposals
        ↓ (chat response includes the proposal for the UI to render as a confirm/reject chip)
Student confirms (per-proposal or per-turn)              Student rejects
        ↓                                                        ↓
Real row written to standing_flags / situation_flags /    Staged row marked
nova_history / career_units, supersession resolved         'rejected', nothing
at confirm time (§2a rule)                                  else touched
        ↓
Relevant FactsState table marked dirty — next /chat or
/reasoning/run call picks up the change
```

`knowledge_level` proposals (migration
`20261224120000_knowledge_level_proposals.sql`) save how much a student knows
of a track to `student_knowledge`. The tracks are listed once, in
`backend/nova/services/knowledge_tracks.py` (`dsa`, `os`, `dbms`, `cn`, `oop`,
`aptitude`, `system_design`, with aliases such as "operating systems" → `os`).
The model gives the track name, the level in plain words and the student's own
words; code maps the name and the words to stored values, and drops the
proposal when the name matches no track, the words are not a level, or the
student's words are not in that message (no guessing, and never inferred from
year, branch, subjects or scores). Confirming runs
`nova_confirm_knowledge_level` (service role only), which in one transaction
upserts `(user_id, track)` unless the saved level is newer than the
proposal; such a stale proposal is resolved as `rejected` with
`superseded: true`. "Newer" compares when the statements were made: a level
that came from confirming an earlier proposal for that track dates from that
proposal's `created_at` (it is recognised by `resolved_at` = the row's
`updated_at`), so confirming "never learnt" and then a later "still learning"
saves "still learning", in either order of confirming. A level changed any
other way after the proposal was made is kept. `student_knowledge` has no id, so a `knowledge_level`
proposal never has a `resulting_row_id`.

For `programming` and `dsa` the level check decides, not a stated level:
`knowledge_level` proposals for those tracks are dropped, the prompt tells
Nova to offer the level check when a student says "I know DSA", and once the
check was tried a saved `student_knowledge` level for them is no longer shown
to Nova or used by the planner.

`coding_language` proposals (migration `20270103090000_level_check.sql`) save
the language a student codes in to `student_coding_language`, the one setting
the app's screen, chat, the weekly plan, links and the forecast all read.
Code matches the language from the student's whole message
(`backend/nova/services/coding_language_words.py`: C++, Java, Python or
other), leaving out languages the student rejects ("I know Java, not C++"
is Java; "I don't know Java" is none). It drops the proposal when none or
more than one remain, or only plain C, when the quoted words name another
language, the model's language disagrees, the words are not in that message,
or the same language is already saved. On a turn where the student, speaking
about themselves, leaves two languages or only C, `ask_nova` adds a system
note just before their message telling Nova to propose nothing and ask which
of C++, Java, Python or another language they want to use. Confirming runs `nova_confirm_coding_language`
(service role only), which keeps a language saved after the proposal was made
(`rejected`, `superseded: true`). Payload `{"language"}`, no subject or career
unit, no `resulting_row_id`.

Every write to `student_knowledge` (this confirm, the app's own level choice,
the service role) takes the same per-user lock as `apply_study_plan`, by
triggers from migration `20261225110000_apply_study_plan_checked.sql`, so a
level cannot change while a week plan is being saved (see
[Placement Mentor](#planned-placement-mentor)).

`career_unit` proposals are the one exception to the supersession model:
they use pause/resume (un-pausing an existing row matched by name, trimmed and
ignoring case: the weekly goal first, then an unpaused unit, then the newest;
see the `career_units` table below) rather than superseding a previous row,
matching how `career_units` already works elsewhere in the schema.

Endpoints, request flow, and schemas are listed in
[Nova API Service](#nova-api-service-backendnova) above. Full schemas:

```python
ProposalKind = Literal["standing_flag", "situation_flag", "nova_history", "career_unit", "knowledge_level",
                       "coding_language"]
ProposalSummary{id, turn_id, kind, summary}         # what the client renders as a confirm/reject chip
PendingProposal(ProposalSummary){created_at}
ProposalResolution{id, kind, status: "confirmed"|"rejected", resulting_row_id?, superseded=false}
```

The staging table itself (`nova_unconfirmed_proposals`, migration
`20260909120000_nova_unconfirmed_proposals.sql`):

```
id                  uuid, primary key, default gen_random_uuid()
user_id             uuid, not null, references users.id ON DELETE CASCADE
turn_id             uuid, not null — groups everything proposed in one chat turn
proposal_type       text, not null, check (standing_flag|situation_flag|nova_history|career_unit|knowledge_level|coding_language)
user_subject_id     uuid, nullable, references user_subjects.id ON DELETE CASCADE
career_unit_id      uuid, nullable, references career_units.id ON DELETE CASCADE
payload             jsonb, not null
proposed_summary    text, not null
status              text, not null, default 'pending', check (pending|confirmed|rejected)
resulting_row_id    uuid, nullable
resolved_at         timestamptz, nullable
created_at          timestamptz, not null, default now()
```

`knowledge_level` rows: payload `{"track", "level"}`, and `coding_language`
rows: payload `{"language"}`; both have no subject or career unit and
`resulting_row_id` always NULL; every other kind keeps the original
status rules. A chat turn's proposals share its `turn_id` with the turn's
`nova_chat_messages` rows, so the history shows each proposal's real state.

RLS: read-only for the owning student (`SELECT` where `user_id = auth.uid()`)
— no direct INSERT/UPDATE for `authenticated` at all. The real write path
(`backend/nova`) always uses the service-role key, which bypasses RLS
regardless; this policy only matters if the table is ever queried directly
by a Supabase client.

> The migration's own comments flag a related, pre-existing gap worth
> knowing about: `standing_flags`, `situation_flags`, `nova_history`, and
> `career_units` all use a single `FOR ALL USING (user_id = auth.uid())`
> RLS policy, which — as an apparently unintended side effect — lets an
> authenticated student INSERT/UPDATE those tables directly with
> `confirmed_at` already set, bypassing the propose/confirm flow entirely.
> Not fixed by this migration; flagged, not silently repeated.

## Nova Chat UI (`lib/features/nova_chat`)

**This is real and shipped**, not planned. It's a complete Clean
Architecture feature, reachable from the dashboard (an `expandable_progress_card.dart`
tap routes to `AppRoutes.novaChat = '/nova-chat'`), not just a dev-menu entry.

| Layer | Files |
|---|---|
| Presentation | `nova_chat_page.dart` (full chat screen — glassmorphic background, message list, empty-state greeting, input dock, suggestion chips); widgets: `nova_chat_app_bar`, `nova_chat_bubble`, `nova_chat_input_dock`, `nova_quick_suggestions`, `nova_thinking_indicator`, `nova_study_plan_card`, `nova_quiz_card`, `nova_flashcard_deck`, `nova_practice_problem_card`, `nova_fullscreen_modal`, `nova_proposal_card` |
| State | `nova_chat_provider.dart` (Riverpod `StateNotifier`), `nova_chat_state.dart` |
| Data | `nova_chat_remote_datasource.dart`, `nova_chat_repository_impl.dart`, DTOs (`chat_message_dto`, `study_plan_dto`, `proposal_dto`) |
| Domain | `chat_message_entity`, `study_plan_entity`, `proposal_entity`, `i_nova_chat_repository.dart` |

Opening the chat loads the saved history (`GET /chat/{user_id}/history`) and
rebuilds every card type, with proposal cards in their real state; if it
fails the chat starts empty and still works. Starter suggestions and Nova's
first message are asked for only when there is no saved history. That first
message has no row of its own in `nova_chat_messages`: the student's answer
keeps its text in `model_text`, so Nova still knows what was answered. "Clear chat" asks for confirmation,
calls `DELETE /chat/{user_id}/history`, and clears the screen only when that
succeeds. Plan requests send the student's text as `question`.

The datasource covers every endpoint listed above, including the full
proposals set (`getPendingProposals`, `confirmProposal`, `rejectProposal`,
`confirmProposalTurn`, `rejectProposalTurn`) — there's a renderer for every
one of the backend's response types.

`userId` is sourced from `Supabase.instance.client.auth.currentUser?.id`;
there is no dev-ID fallback. The shared Dio client
attaches the current Supabase bearer token; the API independently verifies
that token and rejects requests whose path `userId` does not match it.

## Nova CLI (Dev Prototype)

A working, dev-only CLI still exists, now living at `backend/nova/__main__.py`
(moved from the old `lib/core/ai/nova/nova_agent.py`, which no longer exists
anywhere in the repo — its usage string still literally says
`python nova_agent.py <user_id>`, which is stale; the real invocation is
below).

```bash
cd backend
python -m nova <user_id>
```

It fetches a student's live facts snapshot from Supabase and lets you ask
Nova questions about it in a terminal chat loop, answered by Groq
(`openai/gpt-oss-120b` via `chat_service.ask_nova`).

**What's changed since the CLI first shipped** (this corrects the CLI's old
"no error handling, snapshot goes stale" characterization — both are fixed):

- **Error handling exists now.** The initial facts fetch and every chat turn
  are wrapped in try/except — a failure prints a message and either exits
  cleanly (startup) or lets you try again (mid-session), instead of dumping
  a raw stack trace and killing the session.
- **The snapshot no longer goes stale mid-session.** `start_facts_listener_threaded`
  opens a background Supabase Realtime subscription covering every table
  `FactsSnapshot` is built from; a live data change marks the relevant table
  dirty and gets patched into the next turn's snapshot, instead of being
  held frozen from process startup.
- **Groq key fallback and model switching** (from the prior CLI writeup)
  still apply: an optional `GROQ_API_KEY_2` is tried once if the primary
  call raises, and the model is a parameter rather than hardcoded.

**What's still true, unchanged:**

- **No auth.** `user_id` is a raw CLI argument with no check against the
  caller's identity — dev-only, local use, runs on a service-role key that
  bypasses RLS (so the CLI's own `.eq("id", user_id)` filter, not RLS, is
  what stops it from reading another student's profile row).

## Nova Trigger Layer (`backend/app`)

A separate, standalone FastAPI service — not part of `backend/nova` and not
mounted into it.

```bash
cd backend
python -m venv venv
venv\Scripts\activate
pip install -r requirements.txt
uvicorn app.main:app --reload --port 8001
```

| Method | Path | Purpose |
|---|---|---|
| `POST` | `/nova/trigger/check` | Runs `get_nova_triggers(p_user_id)` — decides whether a reasoning pass is warranted |

- The trigger logic itself is a Postgres function, `public.get_nova_triggers(p_user_id uuid)`
  (latest version in migration `20260716115056_...sql`), not Python. It's a
  single batched, set-based query covering 10 trigger branches: new test
  score, time-left threshold, error-type shift, academic staleness, career
  staleness, situation-flag confirmed, standing-flag confirmed, industry
  relevance refreshed, capacity changed, and new career unit — one query per
  student, not a per-unit loop.
- **Auth is real here** — `shared.auth.get_current_user_id` verifies the
  bearer token through Supabase Auth's `get_user(token)` and returns 401 on
  failure. `require_roles` reads the role from `public.users.role`; this route
  permits `student`, `admin`, and `super_admin`, returning 403 for other roles.
- **Not called from anywhere yet.** No scheduler/cron exists in `backend/`
  to call this on a timer, and nothing in Flutter calls it either — it's
  live and correct, but currently invoked by nothing. The Nova chat UI
  triggers reasoning manually (the student asks "what should I study
  today") rather than through this layer.
- `staleness_tracker`'s exclusivity constraint is three-way
  (`user_subject_id` / `career_unit_id` / `topic_id`), not the two-way XOR
  an earlier design assumed, since this function needs to reason at topic
  granularity too.

`backend/app` vs `backend/nova` remains architecturally unreconciled — see
[Tech Debt](#tech-debt).

## Nova Schema Tables

All Nova tables have RLS enabled, scoped to `user_id = auth.uid()` (except
`nova_unconfirmed_proposals` and `nova_chat_messages`, which are read-only for
the owner — see [Proposals Flow](#proposals-flow-confirmation-gate) above and
below).

#### `nova_chat_messages` table

Nova chat history (migration `20261224110000_nova_chat_messages.sql`). One
turn is two rows written in one INSERT: position 0 the question, position 1
the answer. Plans from `/reasoning/{user_id}/run` are saved the same way.

```
id              uuid, primary key, default gen_random_uuid()
user_id         uuid, not null, references users.id ON DELETE CASCADE
turn_id         uuid, not null — also the turn_id of that turn's proposals
position        smallint, not null, check (0|1); 0 = role 'user', 1 = role 'assistant'
role            text, not null, check (user|assistant)
content         text, not null — what the student sees
response_type   text, not null, default 'chat', check (chat|quiz|plan|flashcard|practice_problem)
data            jsonb, nullable — the card's payload
model_text      text, not null — short plain text the model sees in later turns
                  (e.g. "Priority 1: DBMS - revise normalization"), capped in code
created_at      timestamptz, not null, default now()
unique (user_id, turn_id, position)
```

Index `(user_id, created_at DESC, position DESC)`. RLS: a student may only
SELECT their own rows; anon gets nothing; only the backend (service role)
inserts or deletes.

#### `nova_capacity_log` table

Daily capacity tap per student. One row per student per day, upserted when
the student changes their tap.

```
id                uuid, primary key, default gen_random_uuid()
user_id           uuid, not null, references users.id
capacity          text, not null, check (light|normal|packed)
logged_for_date   date, not null
created_at        timestamptz, not null, default now()
updated_at        timestamptz, not null, default now()
unique            (user_id, logged_for_date)
```

Upsert: `ON CONFLICT (user_id, logged_for_date) DO UPDATE SET capacity = EXCLUDED.capacity, updated_at = now()`.

#### `staleness_tracker` table

Tracks when each unit (academic subject, career unit, or topic) was last
meaningfully worked on.

```
id                        uuid, primary key, default gen_random_uuid()
user_id                   uuid, not null, references users.id
user_subject_id           uuid, nullable, references user_subjects.id
career_unit_id            uuid, nullable, references career_units.id
topic_id                  uuid, nullable, references topics.id
last_meaningfully_touched timestamptz, not null, default now()
created_at                timestamptz, not null, default now()
updated_at                timestamptz, not null, default now()
```

**Constraint:** exactly one of `user_subject_id` / `career_unit_id` /
`topic_id` must be set (three-way XOR).

#### `standing_flags` table

Durable instructions from the student that persist until explicitly removed
or superseded. Example: "always buffer DBMS practicals."

```
id                uuid, primary key, default gen_random_uuid()
user_id           uuid, not null, references users.id
user_subject_id   uuid, nullable, references user_subjects.id
career_unit_id    uuid, nullable, references career_units.id
instruction_text  text, not null
confirmed_at      timestamptz, nullable — null = pending confirmation, inert until confirmed
superseded_at     timestamptz, nullable
supersedes_id     uuid, nullable, references standing_flags.id
source            text, not null, default 'conversation'
created_at        timestamptz, not null, default now()
```

Active flags: `WHERE superseded_at IS NULL AND confirmed_at IS NOT NULL`.
`confirmed_at` is set either by the onboarding seed RPC (`source = 'onboarding'`)
or by the proposals confirm flow — nothing else in `backend/nova` writes this
table today.

#### `situation_flags` table

Temporary context the student tells Nova. Example: "I'm sick this week."

```
id                uuid, primary key, default gen_random_uuid()
user_id           uuid, not null, references users.id
user_subject_id   uuid, nullable, references user_subjects.id
career_unit_id    uuid, nullable, references career_units.id
flag_text         text, not null
confirmed_at      timestamptz, nullable
superseded_at     timestamptz, nullable
supersedes_id     uuid, nullable, references situation_flags.id
starts_at         timestamptz, not null, default now()
expires_at        timestamptz, nullable — null = no fixed end date
created_at        timestamptz, not null, default now()
```

**Constraint:** `expires_at IS NULL OR expires_at > starts_at`.

#### `nova_history` table

What has worked for this student before, conversation-fed only.

```
id                uuid, primary key, default gen_random_uuid()
user_id           uuid, not null, references users.id
user_subject_id   uuid, nullable, references user_subjects.id
career_unit_id    uuid, nullable, references career_units.id
content           text, not null
confirmed_at      timestamptz, nullable
superseded_at     timestamptz, nullable
supersedes_id     uuid, nullable, references nova_history.id
source            text, not null, default 'conversation'
created_at        timestamptz, not null, default now()
```

#### `career_units` table

```
id                              uuid, primary key, default gen_random_uuid()
user_id                         uuid, not null, references users.id
name                            text, not null
description                     text, nullable
industry_relevance_text         text, nullable
industry_relevance_score        numeric, nullable, check (0–1)
industry_relevance_updated_at   timestamptz, nullable
confirmed_at                    timestamptz, nullable
paused_at                       timestamptz, nullable — null = active, set = paused
source                          text, not null, default 'conversation'
                                ('onboarding', 'conversation', 'student')
weekly_minutes                  integer, nullable, 15–3000 — weekly goal time
created_at                      timestamptz, not null, default now()
updated_at                      timestamptz, not null, default now()
```

Active units: `WHERE paused_at IS NULL AND confirmed_at IS NOT NULL`.

`career_units` is the one goal record (`20261231090000_one_goal.sql`): a unit
with `weekly_minutes` set is a weekly goal the planner reserves time for
(confirmed and unpaused only), and a deadline (`student_gates.career_unit_id`)
can belong to one. Goals the student adds in the app are confirmed units with
`source = 'student'`, so they reach Nova's facts and `get_nova_triggers`
(`career_unit_new`) like any other unit. Pausing a goal in the app pauses the
unit for Nova too.

Confirming a `career_unit` proposal matches the student's units by name
(trimmed, ignoring case) and picks the weekly goal first (`weekly_minutes`
set; at most one per name), then an unpaused unit, then the newest. That row
is updated, never duplicated, and its `weekly_minutes` is kept. If it is a
paused weekly goal, Nova first pauses the student's other active units of the
same name that have no weekly minutes (`pause_same_name_units`), then resumes
it, so `career_units_user_active_name_uidx` holds. Nothing is deleted or
merged; if the resume fails, the proposal stays pending and confirming again
works.
`industry_relevance_score`/`text` columns exist and are read by the
reasoning layer, but nothing currently writes them — no periodic
industry-relevance lookup job exists yet, so they stay `NULL` in practice.

#### `nova_why_log` table

Audit trail for every plan change.

```
id                  uuid, primary key, default gen_random_uuid()
user_id             uuid, not null, references users.id
entry_type          text, not null, check (full_pass|minor_trigger|one_off_override)
user_subject_id     uuid, nullable, references user_subjects.id
topic_id            uuid, nullable, references topics.id
career_unit_id      uuid, nullable, references career_units.id
facts_snapshot      jsonb, nullable
plan_output         jsonb, nullable
reasoning_summary   text, not null
superseded_at       timestamptz, nullable
supersedes_id       uuid, nullable, references nova_why_log.id
created_at          timestamptz, not null, default now()
```

`reasoning.py` writes a row for every pass (successful or deferred) with
the columns above; the facts snapshot is dumped with `mode="json"`, because
the Supabase client cannot encode its datetimes (before that fix every
insert failed and was swallowed by `logger.error`). A new session restores
its last plan from the newest valid `full_pass`/`minor_trigger` row here,
never from a weekly planner row. Insert failures are still only logged.

#### `nova_config` table

Generic key/value config store, not fixed columns.

```
id            uuid, primary key, default gen_random_uuid()
user_id       uuid, nullable, references users.id — null = global/default config
key           text, not null
value         jsonb, not null
updated_at    timestamptz, not null, default now()
unique        (user_id, key)
```

Seeded global (`user_id = NULL`) rows: `staleness_days_academic` (14),
`staleness_days_career` (21), `time_left_buckets` (`[7,3,1]`),
`academic_pressure_buckets` (`[10,3]` — seeded but never read; `academic_pressure`
isn't a computed field anywhere yet, see [Tech Debt](#tech-debt)). A
per-student `capacity_hour_mapping` row is written during onboarding — see
[Onboarding Seed Context](#onboarding-seed-context).

## Onboarding Seed Context

The onboarding flow (avatar picker + full profile capture) writes everything
in a single RPC call, `public.save_onboarding_seed_context(...)`, rather than
separate writes per table:

```
Student completes onboarding questionnaire + profile fields (Flutter)
        ↓
save_onboarding_seed_context(p_endgame, p_derailer, p_buffer_pref, p_prep_style,
                              p_career_interests, p_daily_capacity,
                              p_avatar_data, p_full_name, p_roll_number, p_college,
                              p_branch, p_dual_branch, p_academic_year,
                              p_current_semester, p_study_capacity)
        ↓
UPDATE users              — avatar_data, full_name, roll_number, college, branch,
                             dual_branch, academic_year, current_semester, study_capacity
INSERT standing_flags     — endgame / derailer / buffer preference (source = 'onboarding')
INSERT nova_history       — prep style (source = 'onboarding')
INSERT career_units       — one row per career interest, ON CONFLICT (user_id, name)
                             WHERE paused_at IS NULL DO NOTHING
UPSERT nova_config        — capacity_hour_mapping, scoped to this user_id
```

All profile-field parameters are optional (`DEFAULT NULL`) and applied via
`COALESCE`, so re-running onboarding (or a future profile-edit screen calling
the same RPC with a partial payload) only overwrites the fields it's given.
See [FLUTTER.md](FLUTTER.md#profile) for how the Profile page's "Update
Profile & Preferences" re-entry point uses this.

## Nova Facts Snapshot

Derived live at reasoning/chat time by `backend/nova/services/facts_service.py`
(`FactsSnapshot`), not stored as a materialized table. It joins
`user_subject_exams`, `nova_capacity_log`, `staleness_tracker`,
`standing_flags` + `situation_flags`, `nova_history`, `career_units`,
`question_results` + `user_topic_weights`, and `study_plans`; `coding_language`
and `level_check` (known, likely known with the problem that confirms it, not
for their language, part results, next part) come from
`student_coding_language` and `student_problem_results`, and read the
level-check content only for a student who has either.

`placement`, `tracks` and `missing` come from `placement_facts.py`, which uses
the same `forecast_body` as `GET /forecast/{user_id}`, so Nova and the Home
card give the same answer. `missing` only lists the facts that are absent (open
semester, year of study, study hours, coding language, level check result
after first year, CGPA once the student should have one); the prompt leaves what to ask to Nova. If the forecast fails or
takes longer than 2 seconds all three are left out and the chat still answers.
The daily plan does not get them.

Two spec
fields don't exist yet: `academic_pressure` (no field, no computation
anywhere — the `nova_config` seed row for it is unread) and `fixability`
(only appears as prompt prose, not a distinct computed value).

`FactsState` (`backend/nova/services/facts_state.py`) caches this per user
session and patches it incrementally via the Realtime listener described
under [Nova CLI](#nova-cli-dev-prototype) and mirrored in the API service's
`UserSession`. Fetch→reason is **not atomic**: the cache lock is released
before the reasoning LLM call runs, so a concurrent write could in principle
land in that gap. No scheduler exists yet to make this reachable in
practice, but the code isn't hardened against it either.

## Evaluating Nova

`backend/nova/evals/` is a repeatable harness for scoring Nova's chat replies,
so a prompt or model change can be compared before and after. It runs fixed
scenarios (fake snapshots, no database) through the real `ask_nova`.

```
cd backend
python -m nova.evals.run_evals                      # all scenarios + LLM judge
python -m nova.evals.run_evals --no-judge           # mechanical rules only
python -m nova.evals.run_evals --only extract-raw-json
python -m nova.evals.run_evals --out results.json   # save replies and rule outcomes
```

It builds its Groq clients with `get_clients()` in `nova/services/clients.py`,
so it needs the same environment variables as the app (it makes real LLM
calls). It prints one row per scenario plus a total score, and exits non-zero
if any mechanical rule fails or a scenario errors. Judge criteria are
reported but never affect the exit code. Use `--delay <seconds>` if you hit
rate limits.

**Rules** (in a scenario's `expect`; matching is case-insensitive):

| Rule | Meaning |
|---|---|
| `must_contain_any` | at least one string appears in the visible text (message, data payload, suggestions) |
| `must_not_contain` | none of the strings appear (substring) |
| `must_not_mention` | none of the terms appear as whole words (so `table` doesn't trip on "timetable") |
| `must_be_valid_json_with_keys` | the structured `data` payload is an object with all these keys (`data=None` means the model's JSON failed to parse) |
| `max_words` | the message is at most this many words |
| `must_propose_fact` | `true`: a proposed fact was emitted; `false`: none was |
| `must_propose_kind` | at least one proposed fact has this kind (e.g. `knowledge_level`) |
| `must_be_type` | the response type is exactly this (`chat`, `quiz`, `plan`, `flashcard`, `practice_problem`) |
| `exact_questions` | the message has exactly this many question marks |
| `open_one_of` | `open` is one of these routes (`none` for no button) |
| `judge` | plain-English criteria graded by an LLM (e.g. "gives one concrete next action") |

**Adding a scenario:** append `_s(id, description, message, expect, snapshot=..., history=...)`
to `SCENARIOS` in `backend/nova/evals/scenarios.py`. Build the snapshot with
`make_snapshot(...)` and the row helpers (`subj`, `exam`, `topic`, `weight`,
and so on); it must validate against `FactsSnapshot`. Ids are unique kebab-case.
Prefer mechanical rules; add `judge` criteria only for what strings can't
capture. `backend/tests/test_nova_evals.py` checks ids, snapshot shapes and
rule scoring offline (no network, no key), so run `pytest tests/test_nova_evals.py`
after editing.

### Advisor prompt

An optional advisor persona, **off by default**. `ADVISOR_PROMPT_ADDENDUM`
(`backend/nova/prompts/nova_advisor_prompt.py`) is appended after
`NOVA_SYSTEM_PROMPT` and the structured-format instructions in `ask_nova` only
when the `NOVA_ADVISOR_PROMPT` env var is `true` (also `1`, `yes`, `on`). The
flag is read in one place, `advisor_prompt_enabled()` in `chat_service.py`.
The addendum is part of the system message, so the token estimate and the
`GROQ_TPM_CAP` backup-key fallback account for it automatically. Nothing else
in `ask_nova` changes.

Its rules: warm, casual, short; first name at most once; one clear
recommendation with a one-line reason tied to the nearest exam; kind and
minimal when behind; honest when there is no data; no long teaching; no
invented facts; never mention snapshots, schemas or table names.

Advisor scenarios live in `backend/nova/evals/scenarios_advisor.py` and run
with `NOVA_ADVISOR_PROMPT=true python -m nova.evals.run_evals --suite advisor`.
Scenarios on getting to know a student before advising are in
`scenarios_placement.py` (`--suite placement`).
Without `--suite`, the default scenarios run as before. `--suite` only selects
scenarios; it does not set the flag.

## AI Subject Matching (in review, not merged)

A newer feature, committed on a separate branch (`feat/ai-subject-matching`,
commit `6f8f384`) that has **not been merged** into the branch this
documentation set was written against (`feat/nova-proposals`) or into
`master`. Documented here because it's real, reviewable code, not vaporware
— but treat it as upcoming, not shipped, until it lands.

New router, `backend/nova/api/routers/subjects.py`:

| Method | Path | Purpose |
|---|---|---|
| `POST` | `/subjects/{user_id}/add` | AI-assisted match of a free-text subject name against the catalog |
| `POST` | `/subjects/{user_id}/confirm` | Confirm (or correct) the suggested match, enroll the student |

Backed by `services/subject_matcher.py` and `services/subject_enrollment.py`,
with its own schema module (`schemas/subject_match.py`) and a new migration
(`supabase/migrations/20260909080620_add_subject_match_log.sql`). Test
coverage exists (`backend/tests/test_subject_matcher.py`,
`test_subjects_router.py`, `test_subject_match_log_rls.py`) on that branch.
Follows the same no-prefix, no-auth pattern as the rest of `backend/nova`
today — the auth fix in [Tech Debt](#tech-debt) should cover this router too
once the branches converge.

## Prior Audits

Two read-only, point-in-time audit passes live inside `backend/nova/` — they
are **snapshots, not living reference docs**; re-verify a specific claim
against source before relying on it if enough time has passed:

- [`backend/nova/MODEL_TIERS_AUDIT.md`](backend/nova/MODEL_TIERS_AUDIT.md) —
  whether `backend/nova/config/model_tiers.yaml` is actually loaded by any
  code. Verdict: no — it's a design doc the code has never once parsed;
  every place the code matches it (models, key fallback, reasoning-effort
  levels, TPM caps) does so because a human hand-copied the value into a
  Python constant in the same commit, not because anything reads the YAML.
  Includes a concrete minimum-fix plan if this is ever prioritized.
- [`backend/nova/UI_INTEGRATION_PREREQS.md`](backend/nova/UI_INTEGRATION_PREREQS.md) —
  what actually blocks wiring the Nova chat UI to the live backend for real
  users. Verdict: almost entirely the auth gap above, not missing UI or
  schema work — includes a concrete 6-step minimum path to one authenticated
  screen working end to end.

## Tech Debt

- **`nova_why_log` insert failures are only logged.** The inserts in
  `reasoning.py` now work (checked on a local stack), but a failure is still
  swallowed by `try/except: logger.error(...)`, so a broken audit trail would
  again go unnoticed.
- **`model_tiers.yaml` is dead config.** Nothing loads it; every matching
  behavior in code is a hand-synced coincidence, not config-driven. See
  [MODEL_TIERS_AUDIT.md](backend/nova/MODEL_TIERS_AUDIT.md) for the concrete
  fix.
- **`backend/app` vs `backend/nova` — not reconciled.** `POST /nova/trigger/check`
  shipped early as a standalone service (`backend/app`), architecturally
  separate from the newer `backend/nova` (chat/facts/reasoning/proposals).
  Whether the rest of the trigger layer gets folded into `backend/nova`,
  `backend/app` grows to match it, or they stay permanently separate is
  still undecided. Resolve before more Nova backend surface area is built on
  top of either assumption.
- **`academic_pressure` doesn't exist.** Seeded as `nova_config` rows
  (`academic_pressure_buckets`) and referenced in `spec.md`, but there's no
  field in `FactsSnapshot`, no trigger branch for it, and nothing in the
  reasoning prompt weighs it against career/industry relevance the way the
  spec's §2a balancing judgment calls for.
- **No industry-relevance lookup job.** `career_units.industry_relevance_score`/`text`
  are read by the reasoning layer but never written — no periodic web/industry
  lookup exists. Columns are permanently `NULL` in practice today.
- **Fetch→reason isn't atomic; no scheduler exists yet either.** See
  [Nova Facts Snapshot](#nova-facts-snapshot) — currently unreachable in
  practice (nothing runs Nova on a timer yet) but unhardened for when a
  scheduler is added.
- **AI Subject Matching auth gap.** Once `feat/ai-subject-matching` merges,
  its new `/subjects/*` router inherits the same no-auth gap as the rest of
  `backend/nova` — fold it into the same auth fix, don't patch it separately.
- **CLI (`python -m nova`) still has no auth.** Error handling and snapshot
  staleness are fixed (see [Nova CLI](#nova-cli-dev-prototype)); the raw
  `user_id` argv with no identity check is still real. Fine for local dev;
  fix before this pattern carries over into anything student-facing.

## Nova — Still To Build

| Table | Purpose |
|---|---|
| `nova_conversations` | Conversation turn history with Nova (the chat itself is now saved in `nova_chat_messages`) |
| `nova_conversations_archive` | Older conversations moved out for performance |
| `nova_plan_outputs` | Ranked plan the student sees — subjects, time budgets, one-line reasons per item |
| `nova_trigger_log` | What fired each reasoning pass and why |
| `nova_industry_relevance_log` | Web lookup history for career unit relevance signals |
| `nova_one_off_overrides` | Today-only overrides, never persisted to schema |

> `nova_why_log`, `nova_config`, and `nova_unconfirmed_proposals` were
> previously listed here but are already live — see
> [Nova Schema Tables](#nova-schema-tables) and
> [Proposals Flow](#proposals-flow-confirmation-gate) above.

---

## Planned: Placement Mentor

Everything below is **planned, not built**, except where a bullet says
*Built so far*. All changes are **additive**: nothing in current Nova (API
endpoints, proposals gate, trigger function, or schema) is removed or
modified.

- **Built so far: the Operating Systems track.**
  - *Content:* `docs/curriculum/os.md` is the one table of the 12 basics and 6
    interview topics, with prerequisites, minutes and how each was worked out
    (words at 150 a minute plus a stated practice time; weak ones say "needs
    review"), and a checked primary (GeeksforGeeks) and backup link.
    Migration `20261225100000_os_track_seed.sql` seeds it as `scope 'base'`,
    `track 'os'` with fixed ids, `ON CONFLICT DO NOTHING`, and touches no
    student row. Each topic has a soft `target_week` (1 to 5) counted from the
    student's `started_on`: missing one only marks the plan at risk
    (`track_dates_missed`), and no topic's week is earlier than a
    prerequisite's. `backend/tests/test_os_curriculum.py` keeps the table and
    the migration the same. Skolar only links to these pages and never copies
    their text.
  - *Starting a track:* the app's Placement prep page (from the Subjects
    page) lists tracks with active base topics. Start writes the student's
    `student_tracks` row (and their level in `student_knowledge` if it was not
    known; it asks first); Pause and Resume set `paused_at` and never delete
    progress. After starting, the app offers Plan my week; nothing is planned
    by itself. Tracks are never suggested from year, branch or subjects.
  - *Planning:* the week planner plans a track's topics only while its
    `student_tracks` row is active. A student who has not started a track
    gets the same plan, the same reads and the plain `apply_study_plan` as
    before. Interview topics wait for their basics unless the level is
    comfortable (`apply_knowledge`).
  - *Safe saving:* when the planner read levels, it saves through
    `apply_study_plan_checked`, which takes the per-user plan lock, compares
    the levels it used with the saved ones, and raises `SP003` if one changed;
    the route answers 409, nothing is saved, and the app shows its "tasks
    changed" message. Lock order and why it cannot deadlock with
    `nova_confirm_knowledge_level` are in the migration's header and are
    tested with two sessions (`backend/tests/test_os_track_local_stack.py`).
  - *Studying:* a track page lists topics in order (Basics, Interview prep)
    with minutes, progress and what a waiting topic still needs. A topic opens
    its links outside the app and is marked done with optional proof under the
    existing `study_progress` rules. A dashboard task linked to a topic offers
    its link.

- **First chat intake:** Nova talks with the student to learn where they
  stand per topic area (`not started` / `learning` / `comfortable`), their
  goal, and weekly hours. Fixed rules — not the model — convert this into
  a level (`Starting` under 25% of required topics done, `Progressing`
  25–75%, `Strong` over 75%, `Complete` 100%; thresholds to be reviewed).
  The student confirms through the existing proposals gate. No assumptions
  are made about any student's year or starting point.
  *Built so far:* saving a per-track level the student states in chat, through
  the proposals gate (`knowledge_level`, see
  [Proposals Flow](#proposals-flow-confirmation-gate)); the intake
  conversation and the overall level rules are not built.
- **Syllabus-gated progression:** a student's plan includes only topics from
  subjects of their current year (from enrolled courses) plus topics they
  explicitly opt into; nothing from higher years is suggested unprompted.
  When all required topics for current subjects are done or marked
  `"already known"` (with proof), Nova asks once, via the proposals gate,
  whether to move to higher-level subjects; if no, it does not ask again
  until the next semester or until the student asks.
- **Planner scope:** the planner changes order and pace only, never which
  topics are required. `"Already known"` with proof is the only way to skip
  a topic. Placement pacing is stored as data, not code.
- **Spontaneous but grounded:** Nova uses only the student's profile, the
  conversation, and the catalog — no live web search and no advice from
  general knowledge. Claims about what works for others require verified
  senior-experience records, which are not built yet; until then, Nova makes
  no such claims.
- **Additive triggers:** `get_nova_triggers` stays untouched. A new
  `get_placement_triggers` function will return the same row shape, and
  `POST /nova/trigger/check` will merge both. Planned new triggers:
  `week_rollover`, `behind_schedule`, `section_completed`,
  `goal_date_changed`, `semester_changed`, `source_flagged`, and
  `gate_at_risk` (fires when the student's latest self-reported CGPA is
  below the threshold of an upcoming gate). Existing `staleness_career`,
  `capacity_changed`, and `career_unit_new` will be reused as-is.
- **Road-ahead gate behaviour:** Nova mentions a gate only when it is within
  one stage of the student or the student is below its threshold, in a
  calm, factual tone; it says nothing for a student who is comfortably
  clear, and if the student has not entered a CGPA, gates are shown without
  a status. Previewing next semester's subjects is information only and
  does not conflict with the syllabus-gated rule.
- **CGPA privacy:** CGPA is sensitive and must pass through the existing
  privacy shield (`sanitize_for_external` in `backend/shared/privacy.py`)
  before any text reaches an outside model. Today `sanitize_for_external`
  redacts only direct identifier keys (`email`, `email_address`, `phone`,
  `phone_number`, `full_name`, `roll_number`, `roll_no`,
  `student_roll_number`, `user_id`) and email/phone/roll-number patterns in
  free text — it **does not** cover `cgpa` yet and **needs extending**
  before CGPA data is sent to an external LLM.
- **Senior subject-difficulty feedback:** a later addition built on
  verified-experience records; not built and not relied on. Until it
  exists, the subject preview shows no difficulty ratings.
