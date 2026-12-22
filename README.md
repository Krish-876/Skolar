# Skolar

An AI-powered student companion built with Flutter, moving from exam
preparation to a placement-readiness companion. Existing exam-prep features
help students track syllabus progress, attempt mock tests calibrated to their
college difficulty level using Diverse In-Context Learning (DICL) over
college PYQs, get AI-driven predictions, and visualize performance — all
with college-email authentication for secure, college-specific access and
data isolation.

Nova, an AI mentor, reasons over a fresh daily facts snapshot (exam urgency,
weakness type, capacity, career relevance, history) to tell a student where
to put their hours — with no hardcoded priority rules.

---

## Direction (Planned)

Everything in this section is **planned, not built**:

- **Plan and track, never teach or host:** Skolar plans and tracks; it does
  not teach, host, copy, or assess learning content. It links out to free,
  trusted sources only (for example `takeuforward.org`, `geeksforgeeks.org`,
  MIT Missing Semester) and records proof of completion, not mastery.
- **Three layers:**
  1. **Catalog:** required topics, prerequisites, order; human-owned and
     versioned.
  2. **Source registry:** ranked trusted links per topic with last-verified
     date and status; replaceable without losing progress (progress belongs
     to the topic, not the link).
  3. **Student state:** progress, goal dates, weekly hours.
- **Syllabus-gated:** a student's plan contains only topics from subjects
  of their current year (from their enrolled courses) plus topics they
  explicitly opt into. Nothing from higher years is suggested unprompted.
  When all required topics for their current subjects are done or marked
  "already known" (with proof), Nova asks once, via the proposals gate,
  whether to move to higher-level subjects; if no, it does not ask again
  until the next semester or until the student asks.
- **Topic formats:** sheet-style topics (DSA) store the section link and
  size, with a student counter (e.g. `"18 of 32"`); concept topics (OOP,
  DBMS, OS, CN) list specific verified pages. Skolar never mirrors other
  people's problem lists.
- **Planner scope:** the planner changes order and pace only, never which
  topics are required; `"already known"` with proof is the only way to skip
  a topic.
- **Timeline context (BPHC first, college-neutral core):** placement pacing
  is stored as data, not code. No year's schedule is hard-coded.

### Road ahead (Planned)

From the first semester, a student sees upcoming college milestones: the next semesters' subjects, CGPA-dependent gates, and when each process
starts. Nova turns each gate into a goal and nudges only when the student
is at risk of missing it. Previewing next semester's subjects is
information only (it does not add subjects to the student's plan), so it
does not conflict with the syllabus-gated rule above.

Example milestones (product-owner-stated examples, **to confirm**, not
facts about any year):

- **Online PS-I allotment:** CGPA through 2-1, minimum about 7.6 to 8.
- **DSA preparation:** main preparation window after 2-1.
- **SI eligibility:** CGPA above 7.

### Road ahead (Planned)

From the first semester, a student sees upcoming college milestones: the
next semesters' subjects, CGPA-dependent gates, and when each process
starts. Nova turns each gate into a goal and nudges only when the student
is at risk of missing it. Previewing next semester's subjects is
information only (it does not add subjects to the student's plan), so it
does not conflict with the syllabus-gated rule above.

Example milestones (product-owner-stated examples, **to confirm**, not
facts about any year):

- **Online PS-I allotment:** CGPA through 2-1, minimum about 7.6 to 8.
- **DSA preparation:** main preparation window after 2-1.
- **SI eligibility:** CGPA above 7.

---

## Documentation Map

This README is a short entry point. Full reference docs:

| Doc | Covers |
|---|---|
| [FLUTTER.md](FLUTTER.md) | Clean Architecture, folder structure, tech stack, running/codegen, every feature (Mock Tests, Exam Prediction, Focus Session, Community Feed, Subjects, Profile, Dashboard, Math Game, Auth) |
| [BACKEND.md](BACKEND.md) | The three backend services, ports, run commands, the DICL question-generation pipeline, PYQ batch upload tooling, RLS test running, CI |
| [NOVA.md](NOVA.md) | Nova's API service, the proposals confirmation-gate flow, the chat UI, the CLI prototype, the trigger layer, Nova's own schema |
| [DATABASE.md](DATABASE.md) | Core Supabase schema, cascade behavior, storage, RLS conventions, migrations |
| [`backend/pyq/ONBOARDING.md`](backend/pyq/ONBOARDING.md) | File-by-file map and setup for the question-generation pipeline codebase specifically — read this before touching `backend/pyq/rag/` |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | Deep dive on the Clean Architecture principles referenced above |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | Contribution guidelines |

Each doc above cross-links to the others where relevant — start wherever
matches what you're touching.

---

## Quick Start

**Flutter app:**

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter run
```

**Backend** — there are three separate services; run whichever you need
(see [BACKEND.md](BACKEND.md) and [NOVA.md](NOVA.md) for full detail, env
vars, and `--host 0.0.0.0` guidance for physical-device testing):

Server keys go only in `backend/.env` (copy `.env.example` there). Flutter must
never package them: anything inside an app build can be read by whoever has the
app.

```bash
cd backend
pip install -r requirements.txt          # pyq/rag pipeline
uvicorn pyq.rag.main:app --reload --port 8090

pip install -r nova/requirements.txt     # Nova API (chat, facts, reasoning, proposals)
uvicorn nova.api.main:app --reload --port 8080

uvicorn app.main:app --reload --port 8001   # Nova trigger-check
```

`Environment.development.apiBaseUrl` in `lib/core/config/environment.dart`
points at `http://localhost:8080` (the Nova API) by default; `pyqApiBaseUrl`
is `http://localhost:8090`, the PYQ service's port.

**Auth:** backend routes require a Supabase access token
(`Authorization: Bearer <token>`), verified with `supabase.auth.get_user`.
`/health` is the only public route (plus `/docs`, `/openapi.json`, `/redoc`
bypass the transport gate; all three are turned off when `ENV=production`). See [BACKEND.md](BACKEND.md#environment-variables).

---

## Status Snapshot

**Built:** magic-link + password + Google auth (Supabase Auth), onboarding
with a single seed-context RPC, mock test platform (4 exam types), exam
prediction / question bank browser, focus session (Pomodoro), community
feed, subjects + handout upload + study plan generation, math game, dashboard
UI (dummy data — real Nova-backed data is stubbed, not wired), Nova chat UI
with proposal confirmation cards, Nova API service (chat/facts/reasoning/proposals
— authenticated, see [NOVA.md](NOVA.md#auth-and-scope)), Nova
trigger-check service (authenticated), PYQ batch upload tooling, RLS
isolation test suite.

**In review, not merged:** AI-assisted subject matching — see
[NOVA.md](NOVA.md#ai-subject-matching-in-review-not-merged).

**Schema live, no UI/code yet:** `test_attempts` / `question_results` /
`ai_evaluations` (test attempt flow), most of [Nova — Still To Build](NOVA.md#nova--still-to-build).

**Known gaps worth knowing before you build on top of something:** Compre Part
A results never reach the community feed
([FLUTTER.md](FLUTTER.md#tech-debt)); `/extract-plan` isn't a real FastAPI
route, it's a Supabase Edge Function
([BACKEND.md](BACKEND.md#post-extract-plan--not-a-fastapi-route)). Full
tech-debt lists live at the bottom of each linked doc.

---

## Roadmap (condensed)

```
Phase 1 — Foundation (complete)
Phase 2 — AI Pipeline (complete): DICL question generation, FastAPI backend, Supabase, Railway
Phase 3 — Core Features (complete): mock tests, exam prediction, feed, focus session
Phase 4 — Auth and Backend (complete): auth, onboarding, subjects, Nova schema foundations,
    Nova CLI prototype, RLS test suite, PYQ batch upload
Phase 5 — Personalisation (in progress):
    ✅ Nova chat UI + reasoning endpoint + proposals confirmation-gate flow
    ✅ Backend auth: every route except `/health` requires a Supabase access token
       (`Authorization: Bearer`), verified with `supabase.auth.get_user`
    ⬜ Study plan display UI, test_attempts/question_results/ai_evaluations wired into the app
    ⬜ Trigger layer called from anywhere (currently live but unused)
Phase 6 — ML Extension (planned): full top-15→MMR DICL, fine-tuning experiments
Phase 7 — Placement companion (planned): catalog/source-registry/student-state layers,
    syllabus-gated planner, placement triggers, and placement-readiness UI
```

---

*Built by Krishna — BITS Pilani Hyderabad, B.Tech CSE 2024–2028*
