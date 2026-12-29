-- ============================================================
-- Backfill of 20270106090000_focus_blocks.sql: every activity_log row that
-- exists before the migration gets its blocks.
--
-- HOW TO RUN (against a local/dev DB that has 20270105090000_timer_blocks.sql
-- but NOT 20270106090000_focus_blocks.sql; never prod), from the repo root:
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_focus_blocks_backfill.sql
--
-- Inserts rows, runs the migration and checks its blocks, all inside a
-- transaction that ROLLS BACK.
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_what text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'assertion failed: %', p_what; END IF;
END $$;

CREATE FUNCTION pg_temp.end_day(p_ago interval, p_seconds integer) RETURNS date
LANGUAGE sql AS $$
    SELECT ((now() - p_ago + make_interval(secs => p_seconds)) AT TIME ZONE 'UTC')::date
$$;

SELECT pg_temp.ok(to_regclass('public.focus_blocks') IS NULL,
                  'run this before 20270106090000_focus_blocks.sql');

INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fb-backfill@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000e1', 'fb-backfill@example.test');
INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason, status, origin, completed_at) VALUES
    ('e1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000e1', current_date - 7, current_date - 1, 'Maths', 'one interval', 1500, 1, 'r', 'done', 'student', now()),
    ('e1000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000e1', current_date - 7, current_date, 'Maths', 'blocks', 1000, 1, 'r', 'done', 'student', now());

INSERT INTO public.activity_log (id, user_id, completed_on, duration_seconds, task_id, started_at, segments) VALUES
    -- ad-hoc session, no start
    ('ea000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000e1', current_date - 4, 600, NULL, NULL, NULL),
    -- 5-argument completion
    ('ea000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000e1', current_date - 1, 1500,
     'e1000000-0000-0000-0000-000000000001', now() - interval '30 hours', NULL),
    -- completion with blocks: 2700 s of blocks, logged duration capped at 2 x 1000
    ('ea000000-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-0000000000e1', current_date, 2000,
     'e1000000-0000-0000-0000-000000000002', now() - interval '50 hours',
     jsonb_build_array(jsonb_build_object('started_at', now() - interval '50 hours', 'seconds', 1500),
                       jsonb_build_object('started_at', now() - interval '1 hour', 'seconds', 1200)));

\ir ../supabase/migrations/20270106090000_focus_blocks.sql

SELECT pg_temp.ok(
    (SELECT task_id IS NULL AND day = current_date - 4 AND started_at IS NULL
            AND seconds = 600 AND credited_seconds = 600
     FROM public.focus_blocks WHERE activity_id = 'ea000000-0000-0000-0000-000000000001'),
    'ad-hoc row: one block on completed_on');
SELECT pg_temp.ok(
    (SELECT task_id = 'e1000000-0000-0000-0000-000000000001' AND day = current_date - 1
            AND started_at = now() - interval '30 hours' AND seconds = 1500 AND credited_seconds = 1500
     FROM public.focus_blocks WHERE activity_id = 'ea000000-0000-0000-0000-000000000002'),
    '5-argument row: one block on completed_on');
SELECT pg_temp.ok(
    (SELECT array_agg(ARRAY[day - current_date, seconds, credited_seconds] ORDER BY started_at)
     FROM public.focus_blocks WHERE activity_id = 'ea000000-0000-0000-0000-000000000003')
    = ARRAY[ARRAY[-(pg_temp.end_day('1 hour', 1200) - pg_temp.end_day('50 hours', 1500)), 1500, 1500],
            ARRAY[0, 1200, 500]],
    'row with blocks: one block per segment, days stepped back from completed_on, credit trimmed to the logged duration');
SELECT pg_temp.ok(
    (SELECT count(*) = 4 FROM public.focus_blocks),
    'four blocks in all');

\echo 'test_focus_blocks_backfill: all assertions passed'
ROLLBACK;
