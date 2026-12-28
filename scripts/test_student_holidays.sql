-- ============================================================
-- Holiday mode (20270104090000_student_holidays.sql): the student's day,
-- start_holiday / end_holiday, the exam choices, the table rules and RLS.
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_holidays.sql
--   or: docker exec -i supabase_db_Skolar psql -U postgres -q -v ON_ERROR_STOP=1 < scripts/test_student_holidays.sql
--
-- Creates users and rows inside a transaction and ROLLS BACK. Fails
-- (ON_ERROR_STOP) if any assertion does not hold.
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_code text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE <> p_code THEN
            RAISE EXCEPTION 'expected %, got % (%) from: %', p_code, SQLSTATE, SQLERRM, p_sql;
        END IF;
        RETURN;
    END;
    RAISE EXCEPTION 'expected %, but succeeded: %', p_code, p_sql;
END $$;

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_what text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'assertion failed: %', p_what; END IF;
END $$;

-- ---- the student's day: Asia/Kolkata, not UTC ------------------------------
-- 00:45 in India on 29 December is still 28 December in UTC.
SELECT pg_temp.ok(public.student_day('2026-12-28 19:15:00+00') = '2026-12-29',
                  '00:45 IST is the next day');
SELECT pg_temp.ok(('2026-12-28 19:15:00+00'::timestamptz AT TIME ZONE 'UTC')::date = '2026-12-28',
                  '...while the UTC date is still the 28th');
-- 05:29 IST: still the Indian day, UTC is the day before.
SELECT pg_temp.ok(public.student_day('2026-12-28 23:59:00+00') = '2026-12-29', '05:29 IST');
-- 18:29 UTC is 23:59 IST: same day in both.
SELECT pg_temp.ok(public.student_day('2026-12-28 18:29:00+00') = '2026-12-28', '23:59 IST');
SELECT pg_temp.ok(public.student_day('2026-12-28 18:30:00+00') = '2026-12-29', 'midnight IST');
SELECT pg_temp.ok(public.student_today() = public.student_day(now()), 'student_today uses student_day');

-- "Now", pinned to an instant (rolled back with the rest): the functions must
-- take their day from student_today(), so a holiday started at 00:45 IST
-- starts on the Indian day.
CREATE OR REPLACE FUNCTION public.student_today() RETURNS date
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $$ SELECT public.student_day(current_setting('skolar.test_now')::timestamptz) $$;

-- ---- fixtures -----------------------------------------------------------
INSERT INTO public.institutions (id, name, short_name) VALUES
    ('11111111-0000-0000-0000-0000000000e1', 'Holiday Institute', 'HI');
INSERT INTO public.campuses (id, institution_id, name, short_name) VALUES
    ('22222222-0000-0000-0000-0000000000e1', '11111111-0000-0000-0000-0000000000e1', 'Main', 'M');
INSERT INTO public.subjects (id, institution_id, campus_id, name, short_name, academic_year, semester, credits) VALUES
    ('33333333-0000-0000-0000-0000000000e1', '11111111-0000-0000-0000-0000000000e1', '22222222-0000-0000-0000-0000000000e1', 'Operating Systems', 'OS', 3, 2, 4),
    ('33333333-0000-0000-0000-0000000000e2', '11111111-0000-0000-0000-0000000000e1', '22222222-0000-0000-0000-0000000000e1', 'Databases', 'DBMS', 3, 2, 3);

INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'hol-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000e2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'hol-b@example.test');
INSERT INTO public.users (id, email, campus_id, institution_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000e1', 'hol-a@example.test', '22222222-0000-0000-0000-0000000000e1', '11111111-0000-0000-0000-0000000000e1'),
    ('bbbbbbbb-0000-0000-0000-0000000000e2', 'hol-b@example.test', '22222222-0000-0000-0000-0000000000e1', '11111111-0000-0000-0000-0000000000e1');

INSERT INTO public.student_semesters (id, user_id, label, year_of_study, semester, starts_on, ends_on) VALUES
    ('55555555-0000-0000-0000-0000000000e1', 'aaaaaaaa-0000-0000-0000-0000000000e1', '2027-S2', 3, 2, '2027-01-05', '2027-05-15'),
    ('55555555-0000-0000-0000-0000000000e2', 'bbbbbbbb-0000-0000-0000-0000000000e2', '2027-S2', 3, 2, '2027-01-05', '2027-05-15');
INSERT INTO public.user_subjects (id, user_id, semester, subject_id) VALUES
    ('66666666-0000-0000-0000-0000000000e1', 'aaaaaaaa-0000-0000-0000-0000000000e1', '2027-S2', '33333333-0000-0000-0000-0000000000e1'),
    ('66666666-0000-0000-0000-0000000000e2', 'aaaaaaaa-0000-0000-0000-0000000000e1', '2027-S2', '33333333-0000-0000-0000-0000000000e2'),
    ('66666666-0000-0000-0000-0000000000e3', 'bbbbbbbb-0000-0000-0000-0000000000e2', '2027-S2', '33333333-0000-0000-0000-0000000000e1');
INSERT INTO public.user_subject_exams (id, user_subject_id, exam_type, exam_date) VALUES
    ('77777777-0000-0000-0000-0000000000e1', '66666666-0000-0000-0000-0000000000e1', 'midsem', '2027-01-10'),
    ('77777777-0000-0000-0000-0000000000e2', '66666666-0000-0000-0000-0000000000e2', 'midsem', '2027-01-12'),
    ('77777777-0000-0000-0000-0000000000e3', '66666666-0000-0000-0000-0000000000e3', 'midsem', '2027-01-10');  -- B's

-- ---- not signed in -------------------------------------------------------
SELECT set_config('skolar.test_now', '2026-12-28 19:15:00+00', true);  -- 00:45 IST, 29 Dec
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false)$$, '28000');
SELECT pg_temp.expect_error($$SELECT public.end_holiday()$$, '28000');
RESET ROLE;

-- ---- A: argument checks ----------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000e1","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000e1', true);

SELECT pg_temp.expect_error($$SELECT public.start_holiday(NULL)$$, '22004');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(true)$$, '22004');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(true, 29)$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(true, 4201)$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, 300)$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL, NULL)$$, '22004');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL, '{}')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL, '[{"exam_id": "nope", "keep_prep": true}]')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL, '[{"exam_id": "77777777-0000-0000-0000-0000000000e1"}]')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL,
    '[{"exam_id": "77777777-0000-0000-0000-0000000000e1", "keep_prep": true},
      {"exam_id": "77777777-0000-0000-0000-0000000000e1", "keep_prep": false}]')$$, '22023');
-- B's exam, and one that does not exist
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL,
    '[{"exam_id": "77777777-0000-0000-0000-0000000000e3", "keep_prep": true}]')$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false, NULL,
    '[{"exam_id": "77777777-0000-0000-0000-0000000000ff", "keep_prep": true}]')$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.end_holiday()$$, 'HD002');

-- No direct writes, ever.
SELECT pg_temp.expect_error($$INSERT INTO public.student_holidays (user_id, started_on, keep_prep)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000e1', '2026-12-29', false)$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_holiday_exams (holiday_id, exam_id, user_id, keep_prep)
    VALUES (gen_random_uuid(), '77777777-0000-0000-0000-0000000000e1', 'aaaaaaaa-0000-0000-0000-0000000000e1', true)$$, '42501');

-- ---- A: start at 00:45 IST, keep prepping, one exam kept, one not ----------
SELECT pg_temp.ok((public.start_holiday(true, 600,
    '[{"exam_id": "77777777-0000-0000-0000-0000000000e1", "keep_prep": true},
      {"exam_id": "77777777-0000-0000-0000-0000000000e2", "keep_prep": false}]') ->> 'status') = 'started',
    'A started');
SELECT pg_temp.ok((SELECT started_on = '2026-12-29' AND ended_on IS NULL AND keep_prep
                          AND prep_minutes_per_week = 600
                     FROM public.student_holidays),
                  'started on the Indian day (29 Dec), not the UTC day');
SELECT pg_temp.ok((SELECT count(*) = 2
                          AND bool_and(keep_prep = (exam_id = '77777777-0000-0000-0000-0000000000e1'))
                     FROM public.student_holiday_exams),
                  'exam choices saved with the holiday');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false)$$, 'HD001');
RESET ROLE;

-- ---- B cannot see A's holiday, and starts its own -------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000e2","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-0000000000e2', true);
SELECT pg_temp.ok((SELECT count(*) = 0 FROM public.student_holidays), 'B sees no holiday of A');
SELECT pg_temp.ok((SELECT count(*) = 0 FROM public.student_holiday_exams), 'B sees no exam choice of A');
SELECT pg_temp.expect_error($$SELECT public.end_holiday()$$, 'HD002');
SELECT pg_temp.ok((public.start_holiday(false) -> 'holiday' ->> 'keep_prep') = 'false', 'B started, no prep');
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_holidays), 'B sees only its own');
RESET ROLE;

-- anon sees nothing
SET LOCAL ROLE anon;
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.student_holidays$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.start_holiday(false)$$, '42501');
RESET ROLE;

-- Table rules hold even for the owner.
SELECT pg_temp.expect_error($$INSERT INTO public.student_holidays (user_id, started_on, keep_prep)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000e1', '2027-01-20', false)$$, '23505');  -- second open
SELECT pg_temp.expect_error($$INSERT INTO public.student_holidays (user_id, started_on, ended_on, keep_prep)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000e1', '2026-12-01', '2026-12-01', false)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_holidays (user_id, started_on, ended_on, keep_prep)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000e1', '2026-12-01', '2026-12-05', true)$$, '23514');  -- no minutes
SELECT pg_temp.expect_error($$INSERT INTO public.student_holidays (user_id, started_on, ended_on, keep_prep, prep_minutes_per_week)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000e1', '2026-12-01', '2026-12-05', false, 60)$$, '23514');

-- ---- A: turn it off at 23:59 IST on 31 Dec (18:29 UTC) ---------------------
SELECT set_config('skolar.test_now', '2026-12-31 18:29:00+00', true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000e1","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000e1', true);
SELECT pg_temp.ok((public.end_holiday() ->> 'status') = 'ended', 'A ended');
SELECT pg_temp.ok((SELECT started_on = '2026-12-29' AND ended_on = '2026-12-31' FROM public.student_holidays),
                  'ended on 31 Dec: holiday covers 29 and 30 Dec, 31 Dec is a normal day');
SELECT pg_temp.expect_error($$SELECT public.end_holiday()$$, 'HD002');

-- Turned on again the same day (still 31 Dec in India): the same holiday
-- carries on with the new choices, no second row.
SELECT pg_temp.ok((public.start_holiday(false, NULL,
    '[{"exam_id": "77777777-0000-0000-0000-0000000000e2", "keep_prep": true}]') ->> 'status') = 'reopened',
    'A reopened');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(started_on = '2026-12-29' AND ended_on IS NULL
                                                    AND NOT keep_prep AND prep_minutes_per_week IS NULL)
                     FROM public.student_holidays),
                  'reopened, one row, new prep choice');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(exam_id = '77777777-0000-0000-0000-0000000000e2' AND keep_prep)
                     FROM public.student_holiday_exams),
                  'reopened with the new exam choices only');

-- ---- A: off at 00:30 IST on 1 Jan (UTC still 31 Dec) ------------------------
SELECT set_config('skolar.test_now', '2026-12-31 19:00:00+00', true);
SELECT pg_temp.ok((public.end_holiday() -> 'holiday' ->> 'ended_on') = '2027-01-01',
                  'ended on the Indian day (1 Jan), not the UTC day (31 Dec)');

-- On again on 1 Jan: reopened (ended today), then a fresh one on a later day.
SELECT pg_temp.ok((public.start_holiday(true, 120,
    '[{"exam_id": "77777777-0000-0000-0000-0000000000e2", "keep_prep": false}]') ->> 'status') = 'reopened',
    'reopened on 1 Jan');
SELECT set_config('skolar.test_now', '2027-01-03 06:00:00+00', true);
SELECT pg_temp.ok((public.end_holiday() ->> 'status') = 'ended', 'ended on 3 Jan');
SELECT set_config('skolar.test_now', '2027-01-05 06:00:00+00', true);
SELECT pg_temp.ok((public.start_holiday(false) ->> 'status') = 'started', 'a new holiday on 5 Jan');
SELECT pg_temp.ok((SELECT count(*) = 2 FROM public.student_holidays), 'two holidays: the old one and the new one');

-- Turned off on the day it started: deleted with its exam choices.
SELECT pg_temp.ok((public.end_holiday() ->> 'status') = 'removed', 'off the same day: removed');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(started_on = '2026-12-29' AND ended_on = '2027-01-03')
                     FROM public.student_holidays),
                  'only the earlier holiday is left');
RESET ROLE;

-- Deleting an exam removes its choice; the holiday stays.
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_holiday_exams
                    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000e1'), 'one exam choice before the delete');
DELETE FROM public.user_subject_exams WHERE id = '77777777-0000-0000-0000-0000000000e2';
SELECT pg_temp.ok((SELECT count(*) = 0 FROM public.student_holiday_exams
                    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000e1'), 'exam deleted: its choice goes');
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_holidays
                    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000e1'), 'the holiday stays');

ROLLBACK;

\echo 'test_student_holidays: all checks passed'
