# Skolar — Database & Supabase

Core Postgres/Supabase schema: academic tables (subjects, questions, tests, study
plans), storage buckets, RLS conventions, and cascade behavior. Nova's own
tables (`standing_flags`, `nova_history`, `career_units`, `nova_config`,
`nova_unconfirmed_proposals`, etc.) are documented in [NOVA.md](NOVA.md#nova-schema-tables)
instead — they're listed here only where a core table references them.

Back to [README](README.md).

---

## Table of Contents

- [Schema Overview](#schema-overview)
- [Core Tables](#core-tables)
- [Cascade Behavior Summary](#cascade-behavior-summary)
- [Model Answer Structure](#model-answer-structure)
- [Supabase Storage](#supabase-storage)
- [RLS Conventions](#rls-conventions)
- [Placement Tracks](#placement-tracks-20261225100000-20261225110000)
- [Programming and DSA Tracks](#programming-and-dsa-tracks-20270101090000)
- [Migrations](#migrations)
- [Planned Tables](#planned-tables)

---

## Schema Overview

The schema below reflects the live database. Tables with no corresponding
Flutter/Python description yet are marked **(schema only)**.

## Core Tables

#### `institutions` table

```
id                uuid, primary key, default gen_random_uuid()
name              text, not null
short_name        text, not null, unique
email_patterns    jsonb, not null, default '[]'::jsonb
website           text, nullable
created_at        timestamptz, not null, default now()
```

#### `campuses` table

```
id                uuid, primary key, default gen_random_uuid()
institution_id    uuid, not null, references institutions.id ON DELETE CASCADE
name              text, not null
short_name        text, not null, unique
subdomain         text, nullable
location          text, nullable
created_at        timestamptz, not null, default now()
```

#### `subjects` table

```
id                uuid, primary key, default gen_random_uuid()
institution_id    uuid, not null, references institutions.id ON DELETE CASCADE
name              text, not null
short_name        text, nullable
academic_year     smallint, not null, check (1–4)
semester          smallint, nullable
credits           smallint, nullable
campus_id         uuid, nullable, references campuses.id
created_at        timestamptz, not null, default now()
```

#### `users` table

```
id                uuid, primary key, references auth.users(id)
email             text, not null, unique
full_name         text, nullable
roll_number       text, nullable
college           text, nullable
institution_id    uuid, nullable, references institutions.id
campus_id         uuid, nullable, references campuses.id
academic_year     smallint, nullable, check (1–5) — widened from 1–4 to cover dual-degree students
avatar_url        text, nullable
avatar_data       text, nullable — inline avatar payload from the onboarding avatar picker
branch            text, nullable
dual_branch       text, nullable — second branch for dual-degree students
current_semester  smallint, nullable, check (1 or 2)
study_capacity    text, nullable — free-form capacity note captured at onboarding, feeds `nova_config.capacity_hour_mapping`
plan              text, not null, default 'free'
role              text, not null, default 'student', check (student|admin|super_admin)
semester_credits  smallint, nullable
created_at        timestamptz, not null, default now()
updated_at        timestamptz, not null, default now()
```

RLS policies: insert, update, select scoped to `auth.uid()`.

`avatar_data`, `dual_branch`, `current_semester`, and `study_capacity` were
added by the redesigned onboarding flow (see
[Onboarding Seed Context](NOVA.md#onboarding-seed-context) in NOVA.md) — they're
written by the same RPC call that seeds `standing_flags`, `nova_history`, and
`career_units`, not through a separate profile-edit path.

#### `custom_subjects` table **(schema only)**

User- or institution-defined subjects that don't exist in the shared `subjects`
catalog yet.

```
id                uuid, primary key, default gen_random_uuid()
institution_id    uuid, not null, references institutions.id ON DELETE CASCADE
course_code       text, not null
name              text, not null
credits           smallint, nullable
created_at        timestamptz, not null, default now()
```

#### `user_subjects` table

```
id                    uuid, primary key, default gen_random_uuid()
user_id               uuid, not null, references users.id ON DELETE CASCADE
subject_id            uuid, nullable, references subjects.id ON DELETE CASCADE
custom_subject_id     uuid, nullable, references custom_subjects.id ON DELETE SET NULL
semester              text, not null
handout_url           text, nullable
handout_filename      text, nullable
handout_uploaded_at   timestamptz, nullable
```

**Constraint:** exactly one of `subject_id` / `custom_subject_id` must be set —
enforced via CHECK constraint `user_subjects_subject_check`.

> `topic_schedule` column was present in an earlier version and has been
> dropped. Study plan data lives in `study_plans`.

#### `user_subject_exams` table

Stores exam dates per enrolled subject. Nova uses this for its `time_left`
urgency signal.

```
id                uuid, primary key, default gen_random_uuid()
user_subject_id   uuid, not null, references user_subjects.id ON DELETE CASCADE
exam_type         text, not null, check (quiz1|midsem|quiz2|compre)
exam_date         date, not null
created_at        timestamptz, not null, default now()
unique            (user_subject_id, exam_type)
```

RLS: scoped to student via `user_subject_id` join.

#### `topics` table

Canonical topic list extracted from PYQs and handouts. All free-text `topic`
columns across the schema have a corresponding `topic_id` FK to this table.

```
id                  uuid, primary key, default gen_random_uuid()
subject_id          uuid, nullable, references subjects.id
custom_subject_id   uuid, nullable, references custom_subjects.id
name                text, not null
created_at          timestamptz, not null, default now()
```

**Constraint:** exactly one of `subject_id` / `custom_subject_id` must be set.
Case-insensitive unique indexes prevent "Normalization" and "normalization"
from being stored as separate topics.

RLS: read-only for all authenticated users. Write access pending pipeline key
confirmation (service-role vs anon) — see [Tech Debt](#tech-debt) below.

#### `questions` table

```
id                  uuid, primary key, default gen_random_uuid()
question_text       text, not null
marks               integer, not null, default 0
question_type       text, not null — mcq|short_answer|long_answer|numerical
subject             text, not null  — legacy text, kept for pipeline compatibility
college             text, not null  — legacy text, kept for pipeline compatibility
paper_year          integer, nullable
academic_year       smallint, nullable
exam_type           text, nullable — quiz1|midsem|quiz2|compre|generated
embedding           vector(384), nullable — all-MiniLM-L6-v2
published           boolean, not null, default false
published_by        uuid, nullable, references users.id ON DELETE SET NULL
published_at        timestamptz, nullable
created_at          timestamptz, not null, default now()
options             jsonb, nullable — MCQ options array
correct_index       smallint, nullable — correct option index 0–3
subject_id          uuid, nullable, references subjects.id — canonical FK
campus_id           uuid, nullable, references campuses.id
source_pdf_id       uuid, nullable, references uploaded_pdfs.id
doc_type            text, nullable
topic               text, nullable — legacy free text, kept for pipeline compatibility
topic_id            uuid, nullable, references topics.id — canonical FK
has_diagram         boolean, not null, default false
sub_parts           jsonb, nullable
model_answer        text, nullable
answer_source       text, nullable
confidence_score    numeric, nullable
marks_inferred      boolean, not null, default false
```

`subject` and `topic` text columns coexist with their FK replacements
(`subject_id`, `topic_id`) during migration. New code should write both;
future cleanup will drop the text columns once the pipeline is fully
migrated.

#### `published_tests` table

```
id                uuid, primary key, default gen_random_uuid()
published_by      uuid, nullable, references users.id ON DELETE SET NULL
college           text, not null — legacy
subject           text, not null — legacy
subject_id        uuid, nullable — canonical FK
campus_id         uuid, nullable
exam_type         text, not null, check (quiz1|midsem|quiz2|compre|generated)
question_ids      uuid[], not null — plain array, not FK-enforced
upvotes           integer, not null, default 0
downvotes         integer, not null, default 0
attempts          integer, not null, default 0
created_at        timestamptz, not null, default now()
```

`question_ids` is a plain array — deleting a `questions` row will silently
leave a dangling ID here (see [Tech Debt](#tech-debt)).

A row is only inserted here when the generating request sets `persist: true`
— see [BACKEND.md](BACKEND.md#question-generation--upload-mainpy) for the
current (non-default) persist behavior on `/generate-batch` /
`/generate-open-batch`.

#### `post_votes` table

```
user_id           uuid, not null, references users.id ON DELETE CASCADE
post_id           uuid, not null, references published_tests.id ON DELETE CASCADE
vote              smallint, not null, check (1 or -1)
created_at        timestamptz, not null, default now()
primary key       (user_id, post_id)
```

#### `study_plans` table

```
id                uuid, primary key, default gen_random_uuid()
user_subject_id   uuid, not null, references user_subjects.id ON DELETE CASCADE
user_id           uuid, not null, references users.id ON DELETE CASCADE
subject_name      text, not null — denormalized for query convenience
handout_url       text, not null — which handout version this plan was generated from
topics            jsonb, not null — flat list of topic strings
weekly_plan       jsonb, not null — array of {week, topics, study_hours, focus}
raw_handout_data  jsonb, nullable — full extracted handout data, preserves all content
is_active         boolean, not null, default true
generated_at      timestamptz, not null, default now()
updated_at        timestamptz, not null, default now()
```

Only one plan per `user_subject_id` is active at a time. Uploading a new
handout deactivates the previous plan before inserting the new one. See
[FLUTTER.md](FLUTTER.md#subjects-and-handout-upload) for the trigger path and
[BACKEND.md](BACKEND.md#extract-plan-not-a-fastapi-route) for how (and where)
plan generation actually runs today.

#### `uploaded_pdfs` table **(schema only)**

```
id                    uuid, primary key, default gen_random_uuid()
uploaded_by           uuid, nullable, references users.id ON DELETE SET NULL
uploaded_as           text, not null, default 'student', check (student|admin)
storage_path          text, not null
doc_type              text, not null, check (pyq|tutorial|solution|lab|misc)
subject_id            uuid, nullable, references subjects.id
campus_id             uuid, nullable, references campuses.id
exam_type             text, nullable
paper_year            integer, nullable
topic                 text, nullable
topic_id              uuid, nullable, references topics.id
status                text, not null, default 'pending', check (pending|running|succeeded|partial|failed)
questions_extracted   integer, not null, default 0
questions_failed      integer, not null, default 0
created_at            timestamptz, not null, default now()
```

#### `test_attempts` table **(schema only)**

```
id                uuid, primary key, default gen_random_uuid()
test_id           uuid, not null, references published_tests.id ON DELETE CASCADE
user_id           uuid, not null, references users.id ON DELETE CASCADE
subject_id        uuid, nullable, references subjects.id
exam_type         text, nullable, check (quiz1|midsem|quiz2|compre)
attempt_number    smallint, not null, default 1
total_marks       integer, not null, default 0
obtained_marks    integer, not null, default 0
completed_at      timestamptz, not null, default now()
unique            (test_id, user_id, attempt_number)
```

#### `question_results` table **(schema only)**

```
id                  uuid, primary key, default gen_random_uuid()
attempt_id          uuid, not null, references test_attempts.id ON DELETE CASCADE
question_id         uuid, not null, references questions.id
topic               text, nullable — legacy free text
topic_id            uuid, nullable, references topics.id — canonical FK
is_correct          boolean, nullable
marks_available     integer, not null, default 0
marks_obtained      numeric, not null, default 0
self_rating         smallint, nullable, check (1–5)
error_category      text, nullable, check (concept_gap|practice_gap|careless)
ai_evaluation_id    uuid, nullable, references ai_evaluations.id ON DELETE SET NULL
created_at          timestamptz, not null, default now()
```

#### `ai_evaluations` table **(schema only)**

```
id                    uuid, primary key, default gen_random_uuid()
question_result_id    uuid, not null, references question_results.id ON DELETE CASCADE
user_id               uuid, not null, references users.id ON DELETE CASCADE
question_id           uuid, not null, references questions.id
answer_photo_url      text, nullable
extracted_text        text, nullable
model_answer_used     text, nullable
score_awarded         numeric, nullable
max_score             numeric, nullable
feedback_json         jsonb, nullable
evaluated_at          timestamptz, not null, default now()
```

#### `user_topic_weights` table

EMA-style weakness signal per topic per student.

```
id                  uuid, primary key, default gen_random_uuid()
user_id             uuid, not null, references users.id
subject_id          uuid, nullable, references subjects.id — null for custom subjects
custom_subject_id   uuid, nullable, references custom_subjects.id — null for catalog subjects
topic               text, not null — legacy free text
topic_id            uuid, nullable, references topics.id — canonical FK
weight              numeric, not null, default 0.5, check (0–1)
created_at          timestamptz, not null, default now()
updated_at          timestamptz, not null, default now()
unique              (user_id, subject_id, topic)
```

**Constraint:** exactly one of `subject_id` / `custom_subject_id` must be set
— enforced via CHECK constraint `user_topic_weights_subject_check`.

### Test attempt flow (no dedicated code yet)

A `test_attempts` row represents one student's attempt at a `published_tests`
entry. Each question answered within that attempt becomes a `question_results`
row, capturing correctness, marks, error category, and an optional
self-rating. For written/photographed answers, a `question_results` row can
link to an `ai_evaluations` row.

```
published_tests
      ↓ (student attempts)
test_attempts  (total_marks, obtained_marks, exam_type, completed_at)
      ↓ (one row per question)
question_results  (is_correct, marks_obtained, error_category, topic_id, self_rating)
      ↓ (optional, for photographed/handwritten answers)
ai_evaluations  (answer_photo_url → extracted_text → score_awarded, feedback_json)
```

No Flutter or FastAPI code writes to this flow yet — schema is live, UI/API
isn't. Same for `uploaded_pdfs`: it tracks any PDF through ingestion
independent of which feature triggered the upload, and `questions.source_pdf_id`
links extracted questions back to the source upload — see
[BACKEND.md](BACKEND.md#pdf-upload-pipeline) for the one real writer
(`run_upload_pyq`).

## Cascade Behavior Summary

| Parent deleted | Cascades to | Effect |
|---|---|---|
| `users` | `ai_evaluations`, `post_votes`, `study_plans`, `test_attempts`, `user_subjects`, `nova_*` tables | hard delete |
| `institutions` | `campuses`, `custom_subjects`, `subjects` | hard delete |
| `subjects` | `user_subjects` | hard delete — but blocked by `NO ACTION` from `questions`, `test_attempts`, `uploaded_pdfs` |
| `user_subjects` | `study_plans`, `user_subject_exams`, `staleness_tracker` | hard delete |
| `published_tests` | `post_votes`, `test_attempts` | hard delete |
| `test_attempts` | `question_results` | hard delete |
| `question_results` | `ai_evaluations` | hard delete |
| `users` (as `published_by` / `uploaded_by`) | `published_tests`, `questions`, `uploaded_pdfs` | `SET NULL` — content kept, authorship orphaned |
| `custom_subjects` | `user_subjects.custom_subject_id` | `SET NULL` — enrollment kept, link cleared |
| `ai_evaluations` | `question_results.ai_evaluation_id` | `SET NULL` |
| `questions` | `ai_evaluations`, `question_results` | `NO ACTION` — delete blocked while referenced |

## Model Answer Structure

Model answers (on `questions.model_answer`) are structured markdown,
calibrated to marks:

- **1–3 marks**: 2–3 sentences, bold key terms, no headings
- **4–6 marks**: direct answer + `### Steps` (computational) or `### Key points` (conceptual)
- **7+ marks**: full worked answer with `### Working`, `### Result`, or `### Approach / Explanation / Conclusion`

## Supabase Storage

Bucket: `handouts` (public)

RLS policies:
- `INSERT` — authenticated users only, `bucket_id = 'handouts'`
- `SELECT` — authenticated users only, `bucket_id = 'handouts'`

## RLS Conventions

- Student-owned tables are scoped `user_id = auth.uid()` (or a join through
  `user_subject_id` where there's no direct `user_id` column, e.g.
  `user_subject_exams`).
- `topics` is the one read-shared, write-restricted table — read-only for all
  authenticated users, write access still pending a decision on whether the
  pipeline connects via service-role or anon key.
- Cross-student RLS isolation is verified by `backend/tests/test_rls.py` — see
  [BACKEND.md](BACKEND.md#running-rls-isolation-tests) for how to run it and
  what it actually checks.
- Nova's own RLS pattern (`user_id = auth.uid()` on every Nova table, plus
  stricter read-only policies on `nova_unconfirmed_proposals` and
  `nova_chat_messages`) is documented in [NOVA.md](NOVA.md#nova-schema-tables).

## Auth Hardening Migration (`20261220153017`)

`20261220153017_auth_rpc_and_topics_hardening.sql`:

- `handle_vote` takes identity from `auth.uid()` (the `p_user_id` argument
  must be null or match, else `42501`) and locks the existing vote row with
  `FOR UPDATE`.
- EXECUTE grants: `handle_vote` and `save_onboarding_seed_context` →
  `authenticated` only (revoked from `PUBLIC`/`anon`); `get_nova_triggers` →
  `service_role` only. All three also get a fixed `search_path`.
- `topics` has RLS enabled with a SELECT-only policy; INSERT/UPDATE/DELETE
  are revoked from `anon`/`authenticated`.

The baseline migrations set no grants, so a local database built from
migrations alone differs from production until this migration is applied.

## Placement Tracks (`20261225100000`, `20261225110000`)

- **`20261225100000_os_track_seed.sql`** seeds the Operating Systems track
  from `docs/curriculum/os.md`: 18 `study_topics` (`scope 'base'`,
  `track 'os'`, stages `foundation` and `interview`, fixed ids
  `b05e0000-…`, a soft `target_week` of 1 to 5 each), their `study_topic_prereqs` and a primary and backup
  `study_resources` link each. Every insert is `ON CONFLICT DO NOTHING`, so
  running it twice changes nothing and a later fix to a row is never
  overwritten; it touches no student table.
- **`20261225110000_apply_study_plan_checked.sql`** adds:
  - `apply_study_plan_checked(p_user_id, p_today, p_until, p_tasks,
    p_why_log_id, p_levels, p_allow_empty)`: service role only. Takes the
    same per-user advisory lock as `apply_study_plan`
    (`'apply_study_plan:' || user_id`), compares `p_levels` (track → the level
    the planner used, or null for none) with `student_knowledge`, raises
    `SP003` when one differs, else returns `apply_study_plan(...)`, which is
    unchanged.
  - Triggers on `student_knowledge` (statement and row, `BEFORE INSERT OR
    UPDATE OR DELETE`) that take that lock for every write, so a level cannot
    change between the planner's read and its save. The migration's header
    explains the lock order.
- Students start, pause (`paused_at`) and resume tracks through their own
  `student_tracks` rows and set levels in their own `student_knowledge` rows
  (RLS: own rows only). SQL checks: `scripts/test_os_track.sql`.

## Student Gates (`20261226090000`)

`20261226090000_student_gates.sql` adds `student_gates`: deadlines the student
enters themselves (`kind` is `registration`, `proposal`, `form` or `other`).
`user_id` defaults to `auth.uid()`; `title` is 1 to 120 characters after
trimming; `due_date` is the last open day; `lead_days` (0 to 180, default 7)
is how early the app flags it; `source_url` and `checked_on` record where and
when the date was confirmed; `done_at` set means done. Indexed on
`(user_id, due_date)`. RLS: `authenticated` may select, insert, update and
delete its own rows only; `PUBLIC` and `anon` get nothing. The app shows every
open gate (`done_at` null) beside exams on the dashboard's Upcoming events
card, whatever its `due_date`: one whose date has passed stays, labelled
"Missed", until the student marks it done or deletes it. Past exams are not
shown. SQL checks: `scripts/test_student_gates.sql`.

## Student Goals (`20261227090000`)

`20261227090000_student_goals.sql` adds `student_goals`: weekly goal minimums
the student sets themselves (for example "Research, 180 min/week").
`user_id` defaults to `auth.uid()`; `title` is 1 to 60 characters after
trimming and unique per student ignoring case (unique index on
`(user_id, lower(btrim(title)))`); `weekly_minutes` (15 to 3000) is the
minimum per calendar week, Monday to Sunday. `updated_at` is kept by the
shared `set_updated_at` trigger. RLS: `authenticated` may select, insert,
update and delete its own rows only; `PUBLIC` and `anon` get nothing. Rows
go with their user (`ON DELETE CASCADE`).

The study planner reads a student's goals (service role, embedded in its
`users` read, so filtered to that user) and reserves their time before it
plans topics, as Nova tasks with `study_topic_id` null and `title` = `topic`
= the goal's title. `apply_study_plan` is unchanged. A goal is matched to its
tasks and focused time by title, so renaming a goal resets this week's
count. With no goals the plan is exactly what it was before. SQL checks:
`scripts/test_student_goals.sql`.

Superseded by `20261231090000_one_goal.sql` (below): the table and its rows
stay, but clients can only read it, and nothing reads it any more.

## One Goal Record (`20261231090000`)

`20261231090000_one_goal.sql` makes `career_units` the single goal record that
Nova chat, the weekly plan and deadlines share.

- `career_units.weekly_minutes`: null (no weekly time) or 15 to 3000. When set,
  the trimmed name is 1 to 60 characters and unique per student ignoring case
  (`career_units_user_goal_name_key` on `(user_id, lower(btrim(name)))` where
  `weekly_minutes` is not null). `career_units_user_active_name_uidx` stays:
  onboarding's `ON CONFLICT (user_id, name) WHERE paused_at IS NULL` uses it,
  and it is also why a paused weekly goal can sit beside an active unit of
  the same name with no weekly minutes (onboarding can add one). Resuming the
  goal (the app's Resume, or Nova confirming the interest) therefore first
  pauses those units, then resumes; rows are never deleted or merged, and a
  failed resume can simply be tried again. The planner reserves time only for confirmed, unpaused
  units with weekly minutes; "Remove" in the app clears `weekly_minutes` and
  never deletes the row (Nova's facts hang off it).
- Copy: every `student_goals` row went onto the same student's career unit of
  the same name (trimmed, ignoring case), setting `weekly_minutes`, confirming
  and un-pausing it; with several matches an unpaused one, then the newest;
  with none, a new confirmed unit (`source` `'student'`, the goal's
  `created_at`). The copy is `copy_student_goals_to_career_units(uuid[])`,
  callable by no client role, kept only for its SQL test and dropped with
  `student_goals`. One DO block locks `student_goals` (EXCLUSIVE), revokes
  client writes and runs the copy, in that order, so no goal saved during the
  update is missed.
- `student_goals`: client INSERT, UPDATE, DELETE revoked; SELECT of own rows
  stays. To be dropped later. It is **not a rollback copy**: it is frozen at
  the moment of the copy, and goals added, changed, paused or removed after
  it live only in `career_units`. After this migration, fix forward; do not
  go back to an older app or planner that reads or writes `student_goals`.
- `student_gates.career_unit_id`: optional goal. Composite foreign key
  `(career_unit_id, user_id)` to `career_units (id, user_id)` (unique
  constraint `career_units_id_user_id_key`), so a deadline can only name its
  own student's goal. `ON DELETE SET NULL (career_unit_id)`: deleting the goal
  keeps the deadline.
- Grants on `career_units`: `anon` nothing; `authenticated` SELECT, INSERT,
  UPDATE (own rows by RLS `own_career_units_only`; no client deletes);
  `service_role` SELECT, INSERT, UPDATE, DELETE.
- `student_semester_summary` lists goals from `career_units` with
  `weekly_minutes` set (paused ones included), in the same shape. Saved
  summaries are not rewritten.

SQL checks: `scripts/test_one_goal.sql`.

## Programming and DSA Tracks (`20270101090000`)

`20270101090000_programming_dsa_tracks.sql` seeds the `programming` and `dsa`
tracks from `docs/curriculum/programming-and-dsa.md` (a map of topics; Nova
chooses each student's route) and adds what they need:

- New columns, all additive and nullable (existing rows keep NULL):
  `study_topics.move_on_check` (at most 300 characters), `why_it_matters`,
  `how_deep`, `what_to_skip` (at most 200 each; not blank when set);
  `study_resources.sort_order` (default 0) and `study_resources.language`
  (NULL = any language, else a lowercase id such as `'cpp'`).
- `study_resources.kind` also allows `'practice'` (a linked problem). The
  CHECK is replaced by a wider one only while it lacks `'practice'`; no row
  changes. The app shows only `primary` and `backup` links.
- 49 base topics (15 `programming`, 34 `dsa`; fixed ids `b0a00000-…` and
  `b0d5a000-…`; `target_week` NULL; extras `is_optional`; `counter_total` =
  linked problems), 80 prerequisites (some `dsa` topics need `programming`
  ones) and 208 links. Every insert is `ON CONFLICT DO NOTHING`, so running it
  twice changes nothing and a later fix is never overwritten. It starts no
  track and touches no student table.
- Checks: `backend/tests/test_programming_dsa_curriculum.py` (document and
  migration match), `test_programming_dsa_planner.py` (plans of students who
  started neither track do not change) and
  `scripts/test_programming_dsa_tracks.sql` (on a database, rolled back).

## Level Check, Coding Language and Problem Results (`20270103090000`)

`20270103090000_level_check.sql` adds what the level check in
`docs/curriculum/programming-and-dsa.md` needs. It is additive: a student
with no saved language and no result gets the same plan and forecast as
before.

- New nullable columns, filled from the document: `study_resources.est_minutes`
  (minutes for a linked problem, 1–600; NULL for learning links) and
  `study_topics.move_on_check_not_cpp` (the move-on check for students not
  working in C++, for the 8 topics whose check names C++-only problems).
- Content, read-only for students (RLS `SELECT` only, no write grant; the
  service role only reads): `level_check_parts` (the 4 parts, in order, with
  their time), `level_check_problems` (11 problems, fixed ids `b01c0000-…`,
  each testing one topic) and `level_check_part_topics` (what passing a part,
  or passing a part above it, makes a topic: `known` or `likely_known`).
- `student_coding_language` (one row per student: `cpp`, `java`, `python` or
  `other`). The app writes it through RLS; Nova writes it only by confirming a
  `coding_language` proposal (`nova_confirm_coding_language`, service role
  only, keeps a value saved after the proposal was made).
- `student_problem_results`: one result (`alone`, `with_help`, `could_not`)
  for a level-check problem (one row per problem per student) or for a linked
  `practice` problem (many rows allowed). Exactly one of the two is set. The
  database sets `recorded_on` (today in India) and `created_at`. A signed-in
  student can change only the outcome, and only on `recorded_on`; after that
  the row stays (update or delete raises `PR001`). Deleting a student always
  goes through: rows removed by the cascade from `users` skip the rule. The service role reads
  results and never writes them. Results do not move any date yet.
- RLS: a student reads and writes only their own language and result rows
  (`user_id = auth.uid()`); `anon` has no access. The `proposal_type` CHECK
  is widened to `coding_language` only while it lacks it.
- Checks: `backend/tests/test_level_check_*.py` and
  `scripts/test_level_check.sql` (on a database, rolled back; runs both
  migrations, this one twice).

## CGPA in the Placement Check (`student_cgpa`)

`student_cgpa` (`20261228090000`, one row per student, written by the app's
CGPA target card on Profile) is also read by `GET /forecast/{user_id}` with the
service role, which has `SELECT` only. No migration was needed. The planner
still does not read it, and it never moves a date.

- Internship gate only: most companies ask for 7+ (student-reported, checked
  25 Dec 2026; `ForecastConfig.internship_cgpa_cutoff`). Below it the outlook
  is never `safe` or `likely`. With no row, or no completed credits, it is
  `not_known`: never a pass, so never `safe`.
- Placement gate: no cut-off is known yet, so there is no check.
- The same answer carries `provisional`, a first verdict from the stated
  study hours (`capacity_hour_mapping`) while no placement time is recorded.
  It needs a level-check result in `student_problem_results`, except in year 1.
  It never gives a finish date. Rules 11 and 12 in
  `backend/nova/services/placement_forecast.py`.

## Migrations

Migrations live under `supabase/migrations/`, timestamp-prefixed, applied in
order. This audit didn't change any migration or run `supabase db push` —
schema facts above were read directly from the live migration files, not
inferred. If you're adding a new table or column, follow the existing
migration file naming (`YYYYMMDDHHMMSS_description.sql`) and add RLS policies
in the same migration, not a follow-up one.

## Tech Debt

- **`published_tests.question_ids` is not a real foreign key.** Plain
  `uuid[]` array — deleting a `questions` row silently leaves a dangling ID.
  Fix before any question-deletion or moderation tooling is built.
- **`topics` RLS write policy not yet set.** Read-only for authenticated
  users today. Write policy (for pipeline inserts) is pending confirmation of
  whether the FastAPI backend connects via service-role or anon key. Fix
  before wiring the pipeline to write `topic_id` on question extraction.
- **Free-text `topic` columns — migration in progress.** `questions`,
  `question_results`, `uploaded_pdfs`, `user_topic_weights`, and
  `staleness_tracker` all have both a legacy `topic` text column and a new
  `topic_id` FK to `topics`. Old code writes to `topic` text; new code should
  write both. Text columns will be dropped once the pipeline is fully
  migrated.
- **`academic_year` filtering — not wired.** `academic_year` exists on
  `questions` and the Flutter `UserModel` but isn't used as a filter in
  Flutter or the pipeline. Needed before a year-scoped daily question plan
  can ship.

---

## Planned Tables

Everything below is **planned, not built**. All schema changes are
**additive** — no drops and no renames.

| Table | Purpose |
|---|---|
| `curriculum_topics` | Versioned, human-owned catalog of required topics, prerequisites, and order (section link + size for sheet-style DSA topics; verified page links for concept topics like OOP, DBMS, OS, CN) |
| `topic_practice_links` | Source registry (or equivalent table): ranked free, trusted links per topic with last-verified date and status; replaceable without losing progress (progress belongs to the topic, not the link) |
| `student_placement_profile` | Student placement state: goal dates, weekly hours, derived level, opt-in state |
| `topic_progress` | Per-student completion proof, `"already known"` with proof, and section counters (e.g. `"18 of 32"`) |
| `weekly_milestones` | Weekly placement pacing milestones (stored as data, not code) |
| `college_milestones` | Human-owned, versioned: one row per milestone for a college, with `stage` (e.g. `1-1`, `2-1`, `3-1`), `kind` (`subjects_preview`, `eligibility_gate`, `process_start`), `title`, short description, `rule` (e.g. metric `cgpa`, minimum value, measured at a stage), last-confirmed date, and who confirmed it. Cutoffs are data with a confirmed-on date, never hard-coded, because they change between years |
| `student_academics` | Private: self-reported CGPA per semester; own-row access only (RLS), optional, editable and deletable by the student; never shown to other students |

> **Current schema note:** the live schema has **no CGPA field** anywhere
> today, and the existing `subjects` table already has `academic_year`,
> `semester`, `credits`, and `campus_id` (verified in
> `00000000000000_baseline.sql`).
>
> **Example `college_milestones` entries** (product-owner-stated examples,
> **to confirm**, not facts about any year):
> - Online PS-I allotment: CGPA through `2-1`, minimum about `7.6` to `8`.
> - DSA preparation: main preparation window after `2-1`.
> - SI eligibility: CGPA above `7`.

### Planned Columns on `tasks`

The existing `tasks` table (added in
`20261012143354_add_tasks_and_complete_task_rpc.sql`) will receive three
nullable, additive columns:

- `milestone_id` (nullable FK to `weekly_milestones`)
- `resource_url` (nullable text)
- `topic_id` (nullable FK to `curriculum_topics` / `topics`)
