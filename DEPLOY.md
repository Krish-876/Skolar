# Deploying Nova and the app for the pilot

This covers a pilot of 10 to 20 students: the Nova API (`backend/nova`) in one
container, and an Android release build of the app that talks to it over
https. Supabase (database and sign-in) is already hosted and isn't covered here.

## The one-process rule

**Run Nova as one process: one uvicorn worker in one container, with
autoscaling off.** Chat sessions, plan locks and rate limits are kept in that
process's memory. With a second worker or replica, one student could save two
plans at once, and every rate limit would double. The image already starts one
worker. On the host, set the instance count to exactly 1 (minimum 1, maximum 1).

One small instance, about 0.5 vCPU and 512 MB of RAM, should be enough for 20
students. That's an estimate: it hasn't been load-tested. Most of each request
is spent waiting on Groq and Supabase. The image is about 280 MB.

### What a restart loses

A restart or redeploy is safe. Checked against the code and
`backend/tests/test_nova_chat_history.py::test_history_survives_a_restart`:

| Kept (it lives in the database) | Lost (it lives in memory) |
| --- | --- |
| Chat history. A new session reloads the recent turns into Nova's context, and the app reloads the visible chat. | The facts cache. It's fetched again on each student's next request. |
| The last good study plan (`nova_why_log`). | Starter suggestions (cached 6 h). Each student's next visit makes one extra model call. |
| Weekly plans. Saves are keyed by the app's request id, so repeating a save never adds a second set. | Rate-limit counters. A student can get up to one extra window of requests right after a restart. |
| | Token and profile caches (30 s and 60 s). They're checked again. |
| | A reply still being written. It's never saved. The app says Nova couldn't be reached and offers **Try again**. |

Because of this, nothing needed fixing. Avoid redeploying during busy hours
anyway: a reply in progress at that moment is lost.

## Server variables

Set these on the host as secrets. Only the names appear here: never commit
values, and never put them in the app. The image never reads a `.env` file.

| Variable | Needed | What it is |
| --- | --- | --- |
| `SUPABASE_URL` | **required** | The Supabase project URL. |
| `SUPABASE_KEY` | **required** | The Supabase service-role key. It's server-only, because it bypasses row-level security. |
| `GROQ_API_KEY` | **required** | The Groq key for chat and plans. |
| `GROQ_API_KEY_2` | optional | A backup Groq key, used when the first one is rate limited. Groq's limits apply to the whole organization, so it only helps if it comes from a **different** organization (see "Groq plan"). |
| `CEREBRAS_API_KEY` | optional | The shadow-eval tier. Leave it unset for the pilot. |
| `OPENROUTER_API_KEY` | optional | The reasoning shadow tier. Leave it unset for the pilot. |
| `NOVA_ADVISOR_PROMPT` | optional | `1` turns on the advisor prompt. The default is off. |
| `SKOLAR_RATE_LIMIT_NOVA_REQUESTS` | optional | Nova calls (chat, plans) per student per window. The default is 30. |
| `SKOLAR_RATE_LIMIT_NOVA_WINDOW_SECONDS` | optional | The window length. The default is 60. |
| `ALLOWED_ORIGINS` | optional | Comma-separated browser origins. The Android app sends no Origin header, so leave it unset unless a web build is used. |
| `PORT` | set by most hosts | The port to listen on. The default is 8080. |
| `FORWARDED_ALLOW_IPS` | optional | The proxy addresses uvicorn trusts for `X-Forwarded-*`. Set it only if you want real client addresses in the access log (see below). |
| `LOG_EXCEPTION_MESSAGES` | local only | `1` shows exception messages in logs, for local debugging. It's ignored when `ENV=production`, so it has no effect in the image. Don't set it on the host. |
| `ENV` | preset | The image sets `production`, which turns off `/docs`, `/redoc` and `/openapi.json`. Don't override it on the host. |

If a required variable is missing, Nova refuses to start. The log names each
missing variable and never shows a value:

```
Nova API cannot start. Missing required environment variable(s): SUPABASE_KEY, GROQ_API_KEY
```

### Behind the host's proxy

- **Rate limits** are counted per verified student id, not per IP address. The
  proxy's shared address and any `X-Forwarded-For` header have no effect on
  them.
- **CORS** only matters for browsers. Unknown origins get no CORS headers, and
  credentials are never combined with `*`.
- **API docs** are off because of `ENV=production`.
- **Client addresses** aren't used by Nova. Unless `FORWARDED_ALLOW_IPS` is set,
  the access log shows the proxy's address.
- **TLS** ends at the host. The app refuses to build for production without an
  https URL.

### Health check

`GET /health` is public and fast: it makes no network call and builds no
client. It reports only whether each setting is present, never its value:

```json
{"status": "ok", "supabase": true, "groq": true, "groq_backup": false}
```

Point the host's health check at `/health`. The image also has a Docker
`HEALTHCHECK`.

### Logs

Errors are logged with their traceback (files, lines, code) and the exception
type. Exception messages are replaced with `(message hidden)`, because a
database or model error can quote chat text, tokens or names. This is done in
`backend/shared/log_redaction.py`. Nova's own log lines name only the kind of
failure. The access log shows paths, which include the student's id (a UUID)
but no name or chat text.

To see the messages while debugging on your own machine, set
`LOG_EXCEPTION_MESSAGES=1` in the environment or in `backend/.env`. Only the
exact value `1` counts. Nova logs a warning at startup when it's on. It's
ignored whenever `ENV=production`, including in the image, so it can't turn on
by mistake in the pilot. Hidden is the default.

### Groq plan

Groq's free plan allows 100 requests a day for the whole organization, not per
key. Shared by 20 students, that's 5 requests each per day, and a chat reply,
a study plan and the starter suggestions each use at least one. **The pilot needs
a paid Groq plan.** Check its limits before the pilot starts.

A second key (`GROQ_API_KEY_2`) from the same organization adds nothing: both
keys draw on the same organization limit. It only adds capacity if it comes
from a separate organization, with its own plan. When the limit is reached,
students see "Nova has used up its AI requests for now", and their chat and
plans are kept.

## Build and run the server

Build from `backend/`. Its `.dockerignore` lets in only `nova/` and `shared/`,
so `.env`, tests, evals and the other services stay out of the image.

```sh
cd backend
docker build -f nova/Dockerfile -t skolar-nova:$(git rev-parse --short HEAD) .
```

Try it locally. Keep the env file outside the repository, or use
`-e NAME=value` for each variable:

```sh
docker run --rm -p 8080:8080 --env-file /path/outside/repo/nova.env skolar-nova:<tag>
curl http://localhost:8080/health
```

On the host:

- Deploy the image.
- Set the variables above as secrets.
- Set the instance count to 1 and turn autoscaling off.
- Point the health check at `/health`.
- Let the host set `PORT`.

Tag every image with its git commit, so a rollback has a target.

## Build the app

`ENVIRONMENT` decides which servers the app uses:

| Build | `ENVIRONMENT` | Result |
| --- | --- | --- |
| debug or profile (`flutter run`) | not set, or `development` | Development: `http://localhost:8080` (Nova) and `http://localhost:8090` (PYQ), so `flutter run` and `adb reverse` work as before. |
| release | `production` or `staging` | Uses the https URLs below. |
| release | not set, or `development` | Refused. |
| any | anything else, for example `prod` | Refused. |

A development build may pass the URL defines to reach a laptop on the LAN, for
example `--dart-define=API_BASE_URL=http://192.168.1.20:8080`.

A production build needs an https `API_BASE_URL`. `PYQ_API_BASE_URL` is
optional. Leave it out while PYQ isn't deployed (see "PYQ service"); if you
give it, it must be https too:

```sh
flutter build apk --release \
  --dart-define=ENVIRONMENT=production \
  --dart-define=API_BASE_URL=https://<nova host>
  # add --dart-define=PYQ_API_BASE_URL=https://<pyq host> once PYQ is deployed
```

Use `flutter build appbundle` with the same defines for Play. If a build is
refused, the app doesn't start: it shows "This build of Skolar is not set up
correctly" and names the define to fix (`ENVIRONMENT`, `API_BASE_URL` or
`PYQ_API_BASE_URL`).

Cleartext (http) traffic is allowed only in debug and profile builds (see
`android/app/src/debug` and `android/app/src/profile`). Release builds are
https-only.

The Supabase URL and anon key in `lib/main.dart` are public by design.
Row-level security protects the data. The service-role key must never be in
the app.

## Rollback

- **Server:** redeploy the previous image tag. On most hosts that means
  selecting the previous revision or deploy. With plain Docker, run
  `docker run ... skolar-nova:<previous tag>`. Nothing is lost (see "What a
  restart loses"). This change adds no migration, so the database needs no
  rollback.
- **App:** keep the previous signed APK. Students install it over the new one.
  This needs the same signing key and a `versionCode` that's not lower, so
  rebuild the old commit with a higher build number:
  `flutter build apk --release --build-number=<n> ...`.
- If the new server must go back but the new app can stay, check that the old
  server still answers every endpoint the app calls.

## Pre-pilot checklist

- [ ] The Nova image is built from a tagged commit, and the tag is written down
      for rollback.
- [ ] On the host, the instance count is exactly 1 and autoscaling is off.
- [ ] `SUPABASE_URL`, `SUPABASE_KEY` and `GROQ_API_KEY` are set as secrets.
      `GROQ_API_KEY_2` is set only if it comes from a different Groq
      organization.
- [ ] `/health` over https answers `"status": "ok"`. `/docs` and
      `/openapi.json` answer 404.
- [ ] A test student can sign in, chat with Nova, make a study plan in chat,
      and preview and save "Plan my week".
- [ ] With the server stopped, chat and Plan my week say so plainly, and
      **Try again** works once it's back.
- [ ] A restart keeps the test student's chat history.
- [ ] Error logs from a forced failure show no chat text, tokens or names.
- [ ] Groq is on a paid plan, and its limits suit 20 students. The free plan's
      100 requests a day for the organization is not enough (see "Groq plan").
      A spent limit shows the "Nova has used up its AI requests" message.
- [ ] `LOG_EXCEPTION_MESSAGES` is not set on the host.
- [ ] The release APK is built with `ENVIRONMENT=production` and an https
      `API_BASE_URL` (plus `PYQ_API_BASE_URL` only if PYQ is deployed),
      signed with the release key (see below), and installed on a real phone.
- [ ] The Supabase auth redirect `io.supabase.skolar://login-callback` is
      allowed in the Supabase dashboard.
- [ ] PYQ is decided on. If it isn't deployed, the build leaves out
      `PYQ_API_BASE_URL`, and Exam Prediction, Mock Tests and PYQ upload show
      "Not available yet". Students are told about this.
- [ ] Someone watches the host's logs and Groq usage during the first week.

## What release signing still needs

`android/app/build.gradle.kts` still signs release builds with the debug key.
That's fine for a sideloaded pilot APK, but every later update has to use the
same key, and Play rejects it. Before a real release:

1. **Make an upload keystore.** Keep it and its passwords out of git:
   `key.properties` and `*.keystore` are already in `android/.gitignore`.
2. **Add the release signing config.** Add a `signingConfigs { create("release") { ... } }`
   block that reads `android/key.properties`, and point `buildTypes.release`
   at it instead of `debug`.
3. **Change `applicationId`.** It's still `com.example.nova`. Play rejects
   `com.example.*`, and the id can't change after the first upload.
4. **Raise the build number.** Raise `version:` in `pubspec.yaml` (`0.1.0+1`
   now) for every build you hand out.
5. **Turn on Play App Signing.** Do this if the app goes to Play, and keep a
   backup of the upload key.

## PYQ service

PYQ (`backend/pyq/rag`, port 8090) generates practice questions from past
papers. It isn't containerised, and the Nova image doesn't include it.

- **Image size:** about 1.5 to 2 GB if PyTorch is installed from the CPU-only
  index, and over 5 GB with PyPI's default Linux PyTorch, which brings CUDA
  libraries. The packages come to about 1.4 GB in the local Windows venv,
  where torch alone is about 530 MB. These are estimates: no PYQ image has
  been built.
- **Memory:** plan for 2 GB. The embedding model (all-MiniLM-L6-v2) and torch
  take roughly 0.5 to 1 GB once loaded. OCR of scanned papers (EasyOCR) can
  add about another 1 GB while it runs. `.doc` uploads also need LibreOffice
  (`soffice`) in the image. These are estimates too: they weren't measured.
- **Without PYQ, the app loses:**
  - **Exam Prediction:** predicted questions, the question bank and its stats.
  - **Mock Tests:** they're generated from PYQs. A test someone shared in the
    feed still opens, because it's read from Supabase.
  - **PYQ upload.**

  Everything else keeps working: Nova chat, study plans, Plan my week, tasks,
  subjects and reminders.

`PYQ_API_BASE_URL` is optional in staging and production builds:

- **Left out:** Exam Prediction, Mock Tests and PYQ upload say "Not available
  yet" and send no request.
- **Set but failing:** these screens show a plain message, such as "Couldn't
  reach the question service" or "The question service is having trouble
  right now", with a way to try again (**Try again** or **Retry**, depending
  on the screen). They never show technical text.
