-- ============================================================
-- Backfill of 20261230090000_student_semesters.sql.
--
-- HOW TO RUN (against a local/dev DB where 20261230090000 is NOT applied yet,
-- never prod), from the repository root:
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_semesters_backfill.sql
--
-- Inserts students in the shapes the old app left behind, runs the migration
-- inside a transaction, checks the result and ROLLS BACK. "Today" is pinned to
-- 2026-12-25 (Asia/Kolkata) for the run. Fails (ON_ERROR_STOP) if any
-- assertion does not hold.
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_what text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'assertion failed: %', p_what; END IF;
END $$;

-- ---- fixtures -----------------------------------------------------------
INSERT INTO public.institutions (id, name, short_name) VALUES
    ('11111111-0000-0000-0000-000000000001', 'Backfill Institute', 'BI');
INSERT INTO public.campuses (id, institution_id, name, short_name) VALUES
    ('22222222-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001', 'Main', 'M');
INSERT INTO public.subjects (id, institution_id, campus_id, name, short_name, academic_year, semester, credits) VALUES
    ('33333333-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Operating Systems', 'OS', 3, 1, 4),
    ('33333333-0000-0000-0000-000000000002', '11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Networks', 'CN', 3, 2, 3);
INSERT INTO public.custom_subjects (id, institution_id, course_code, name, credits) VALUES
    ('44444444-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001', 'BF F101', 'Old Elective', 3),
    ('44444444-0000-0000-0000-000000000002', '11111111-0000-0000-0000-000000000001', 'BF F102', 'Odd Label Elective', 2);

INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'bf-a@example.test'),
    ('aaaaaaaa-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'bf-b@example.test'),
    ('aaaaaaaa-0000-0000-0000-0000000000a3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'bf-c@example.test'),
    ('aaaaaaaa-0000-0000-0000-0000000000a4', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'bf-d@example.test');
-- A: year 3 with a stale current_semester (2 in December) and credits.
-- B: year 1, no subjects yet.  C: never finished onboarding.  D: no year, one old subject.
INSERT INTO public.users (id, email, academic_year, current_semester, semester_credits, campus_id, institution_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000a1', 'bf-a@example.test', 3, 2, 22, '22222222-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001'),
    ('aaaaaaaa-0000-0000-0000-0000000000a2', 'bf-b@example.test', 1, 1, NULL, NULL, NULL),
    ('aaaaaaaa-0000-0000-0000-0000000000a3', 'bf-c@example.test', NULL, NULL, NULL, NULL, NULL),
    ('aaaaaaaa-0000-0000-0000-0000000000a4', 'bf-d@example.test', NULL, NULL, 500, NULL, NULL);

INSERT INTO public.user_subjects (id, user_id, subject_id, custom_subject_id, semester) VALUES
    -- A: this semester's catalog subject, last semester's elective, an unreadable label
    -- and a label from the future (both shown on the Subjects page as current).
    ('55555555-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000a1', '33333333-0000-0000-0000-000000000001', NULL, '2026-S1'),
    ('55555555-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000a1', NULL, '44444444-0000-0000-0000-000000000001', '2026-S2'),
    ('55555555-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-0000000000a1', NULL, '44444444-0000-0000-0000-000000000002', 'Spring'),
    ('55555555-0000-0000-0000-000000000004', 'aaaaaaaa-0000-0000-0000-0000000000a1', '33333333-0000-0000-0000-000000000002', NULL, '2027-S2'),
    -- D: one subject from a year ago.
    ('55555555-0000-0000-0000-000000000005', 'aaaaaaaa-0000-0000-0000-0000000000a4', NULL, '44444444-0000-0000-0000-000000000001', '2025-S1');
INSERT INTO public.user_subject_exams (user_subject_id, exam_type, exam_date) VALUES
    ('55555555-0000-0000-0000-000000000002', 'compre', '2026-05-08');

-- A focused 30 minutes on the old elective in March 2026, and 50 seconds (below
-- the 60 s minimum) the same day.
INSERT INTO public.tasks (id, user_id, week_start, planned_for, user_subject_id, topic, title,
                          timer_seconds, priority, reason, status, origin, completed_at) VALUES
    ('66666666-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000a1', '2026-03-01', '2026-03-02',
     '55555555-0000-0000-0000-000000000002', 'Old Elective', 'Revise', 1800, 1, 'r', 'done', 'nova', '2026-03-02 10:00+05:30');
INSERT INTO public.activity_log (user_id, completed_on, duration_seconds, task_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000a1', '2026-03-02', 1800, '66666666-0000-0000-0000-000000000001'),
    ('aaaaaaaa-0000-0000-0000-0000000000a1', '2026-03-02', 50, NULL);

-- Pin "today" to 2026-12-25 for the migration (rolled back with everything else).
SELECT set_config('skolar.test_today', '2026-12-25', true);

-- ---- run the migration ----------------------------------------------------
-- student_today() is created by the migration; replace it right after with the
-- pinned date by running the migration text with that one definition swapped.
\set migration `cat supabase/migrations/20261230090000_student_semesters.sql`
SELECT set_config('skolar.migration', :'migration', true) IS NOT NULL AS migration_loaded;
DO $do$
DECLARE
    v_sql text := current_setting('skolar.migration');
BEGIN
    v_sql := replace(v_sql,
        $q$AS $$ SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date $$;$q$,
        $q$AS $$ SELECT current_setting('skolar.test_today')::date $$;$q$);
    IF v_sql = current_setting('skolar.migration') THEN
        RAISE EXCEPTION 'could not pin student_today() in the migration text';
    END IF;
    EXECUTE v_sql;
END $do$;

-- ---- checks -------------------------------------------------------------
-- A: open 2026-S1 (newest label not later than today's), year 3, semester 1, credits 22.
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a1' AND closed_at IS NULL
      AND label = '2026-S1' AND year_of_study = 3 AND semester = 1 AND credits = 22
      AND starts_on = '2026-08-01' AND ends_on = '2026-12-18' AND summary IS NULL),
    'A: open semester 2026-S1, year 3, usual dates, credits moved');
-- A: 2026-S2 (Jan-May 2026) closed, one academic year back = year 2, with a summary.
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a1' AND closed_at IS NOT NULL
      AND label = '2026-S2' AND year_of_study = 2 AND semester = 2
      AND starts_on = '2026-01-06' AND ends_on = '2026-05-15'),
    'A: 2026-S2 closed, year 2');
SELECT pg_temp.ok((SELECT count(*) = 2 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a1'), 'A: two semesters, nothing else');
SELECT pg_temp.ok((
    SELECT (summary ->> 'backfilled')::boolean
       AND (summary ->> 'total_focused_minutes')::integer = 30
       AND (summary ->> 'tasks_done')::integer = 1
       AND jsonb_array_length(summary -> 'subjects') = 1
       AND summary #>> '{subjects,0,name}' = 'Old Elective'
       AND (summary #>> '{subjects,0,credits}')::integer = 3
       AND (summary #>> '{subjects,0,focused_minutes}')::integer = 30
       AND summary #>> '{subjects,0,exams,0,date}' = '2026-05-08'
      FROM public.student_semesters
     WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a1' AND label = '2026-S2'),
    'A: closed semester summary from its own rows');
-- A: the unreadable and the future label moved to the open semester; nothing deleted.
SELECT pg_temp.ok((SELECT array_agg(semester ORDER BY id) = ARRAY['2026-S1', '2026-S2', '2026-S1', '2026-S1']
    FROM public.user_subjects WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a1'),
    'A: odd labels moved to the open semester, other rows unchanged');
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.user_subject_exams
    WHERE user_subject_id = '55555555-0000-0000-0000-000000000002'), 'A: exam dates kept');
-- A: users kept in step (the stale current_semester 2 is now 1).
SELECT pg_temp.ok((SELECT academic_year = 3 AND current_semester = 1 AND semester_credits = 22
    FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000a1'), 'A: users in step');

-- B: open 2026-S1 year 1 with no subjects.
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a2' AND closed_at IS NULL
      AND label = '2026-S1' AND year_of_study = 1 AND credits IS NULL),
    'B: open 2026-S1, year 1');
-- C: nothing to backfill.
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a3'), 'C: no rows');
-- D: open at their newest label, year 1, out-of-range credits not copied.
SELECT pg_temp.ok((SELECT count(*) = 1 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000a4' AND closed_at IS NULL
      AND label = '2025-S1' AND year_of_study = 1 AND credits IS NULL),
    'D: open 2025-S1, year 1, no credits');
SELECT pg_temp.ok((SELECT academic_year = 1 AND current_semester = 1
    FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000a4'), 'D: users in step');

-- Every user_subjects row has its semester; a row with an unknown semester is refused.
SELECT pg_temp.ok(NOT EXISTS (
    SELECT 1 FROM public.user_subjects us
     WHERE NOT EXISTS (SELECT 1 FROM public.student_semesters s
                        WHERE s.user_id = us.user_id AND s.label = us.semester)),
    'every user_subjects row references a semester');
DO $$
BEGIN
    INSERT INTO public.user_subjects (user_id, custom_subject_id, semester)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000a2', '44444444-0000-0000-0000-000000000001', '2027-S2');
    RAISE EXCEPTION 'insert into an unknown semester succeeded';
EXCEPTION WHEN foreign_key_violation THEN NULL;
END $$;

SELECT 'student_semesters backfill: OK' AS result;
ROLLBACK;
