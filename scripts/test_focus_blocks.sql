-- ============================================================
-- Focus time on the day it was done (20270106090000_focus_blocks.sql):
-- log_task_block, complete_task writing focus_blocks, the 2x timer credit,
-- retries and late blocks, dropped/missed tasks, the 7-day limit, the
-- threshold, ad-hoc sessions and get_activity_daily by block day.
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_focus_blocks.sql
--
-- Creates three users and their rows inside a transaction and ROLLS BACK.
-- now() is fixed for the whole transaction, so every time below is relative
-- to it. Fails (ON_ERROR_STOP) if any assertion does not hold.
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_code text, p_like text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE <> p_code THEN
            RAISE EXCEPTION 'expected %, got % (%) from: %', p_code, SQLSTATE, SQLERRM, p_sql;
        END IF;
        IF p_like IS NOT NULL AND SQLERRM NOT LIKE p_like THEN
            RAISE EXCEPTION 'expected a message like %, got % from: %', p_like, SQLERRM, p_sql;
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

-- UTC date a block that started p_ago before now() and ran p_seconds ended on.
CREATE FUNCTION pg_temp.end_day(p_ago interval, p_seconds integer) RETURNS date
LANGUAGE sql AS $$
    SELECT ((now() - p_ago + make_interval(secs => p_seconds)) AT TIME ZONE 'UTC')::date
$$;

-- One block for p_segments; p_day defaults to the UTC date it ended.
CREATE FUNCTION pg_temp.blk(p_ago interval, p_seconds integer, p_day date DEFAULT NULL) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object('started_at', now() - p_ago, 'seconds', p_seconds,
                              'day', COALESCE(p_day, pg_temp.end_day(p_ago, p_seconds)))
$$;

-- The same, the way #212's client sends it: no day.
CREATE FUNCTION pg_temp.seg(p_ago interval, p_seconds integer) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object('started_at', now() - p_ago, 'seconds', p_seconds)
$$;

-- log_task_block for a block that started p_ago before now().
CREATE FUNCTION pg_temp.log(p_block uuid, p_task uuid, p_ago interval, p_seconds integer, p_day date DEFAULT NULL) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT public.log_task_block(p_block, p_task, now() - p_ago, p_seconds,
                                 COALESCE(p_day, pg_temp.end_day(p_ago, p_seconds)))
$$;

CREATE FUNCTION pg_temp.as_user(p_uid text) RETURNS void
LANGUAGE sql AS $$
    SELECT set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true),
           set_config('request.jwt.claim.sub', p_uid, true);
$$;

-- ---- objects and privileges -----------------------------------------------
SELECT pg_temp.ok(to_regclass('public.focus_blocks') IS NOT NULL, 'focus_blocks exists');
SELECT pg_temp.ok(
    has_function_privilege('authenticated', 'public.log_task_block(uuid, uuid, timestamptz, integer, date)', 'EXECUTE'),
    'authenticated can call log_task_block');
SELECT pg_temp.ok(
    NOT has_function_privilege('anon', 'public.log_task_block(uuid, uuid, timestamptz, integer, date)', 'EXECUTE'),
    'anon cannot call log_task_block');
SELECT pg_temp.ok(
    NOT has_function_privilege('authenticated', 'public.activity_daily(uuid, date, date)', 'EXECUTE')
    AND has_function_privilege('service_role', 'public.activity_daily(uuid, date, date)', 'EXECUTE'),
    'activity_daily is for the service role only');
SELECT pg_temp.ok(
    has_function_privilege('authenticated', 'public.get_activity_daily(date, date)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.get_activity_daily(date, date)', 'EXECUTE'),
    'get_activity_daily: authenticated yes, anon no');
SELECT pg_temp.ok(
    NOT has_function_privilege('authenticated', 'public.credit_task_blocks(uuid)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.focus_blocks_overlap(uuid, uuid, jsonb, boolean)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.focus_block_day_ok(date, timestamptz)', 'EXECUTE'),
    'the helpers are internal');
SELECT pg_temp.ok(
    NOT has_table_privilege('authenticated', 'public.focus_blocks', 'INSERT')
    AND NOT has_table_privilege('authenticated', 'public.focus_blocks', 'UPDATE')
    AND NOT has_table_privilege('authenticated', 'public.focus_blocks', 'DELETE')
    AND has_table_privilege('authenticated', 'public.focus_blocks', 'SELECT')
    AND NOT has_table_privilege('anon', 'public.focus_blocks', 'SELECT'),
    'students can only read focus_blocks; anon nothing');

-- ---- fixtures -------------------------------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fb-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000f2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fb-b@example.test'),
    ('cccccccc-0000-0000-0000-0000000000f3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fb-c@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000f1', 'fb-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000f2', 'fb-b@example.test'),
    ('cccccccc-0000-0000-0000-0000000000f3', 'fb-c@example.test');

-- Student C has a 600 s focus threshold of their own.
INSERT INTO public.nova_config (user_id, key, value)
VALUES ('cccccccc-0000-0000-0000-0000000000f3', 'focus_min_duration_seconds', '600'::jsonb);

-- Student A's tasks (times are how long before now() each block started):
--   ..01 3000 s  blocks 74 h (1500), 50 h (1200), 1 h (300); later 40 h (600)
--   ..02  600 s  blocks 30 h (900), 20 h (900), 10 h (600): the 2x cap
--   ..03 1500 s  dropped, block 6 h (1500)
--   ..04 1800 s  missed, block 5 h (600)
--   ..06 1500 s  block 8 days 2 h (900) and 4 h (600): the 7-day limit
--   ..07 1500 s  every refused block
--   ..08 1500 s  unfinished block 3 h, completed as 2 h 59 min
-- Student B: ..b1 2700 s, completed without days; ..b2 and ..b3 1500 s,
--   old calls 3 h and 2 h 50 min ago, both dated four days back.
-- Student C: ..c1 900 s unfinished 300 s block; ..c2 1200 s two blocks.
INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason, status, origin) VALUES
    ('f1000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 7, current_date - 3, 'Maths', 'three days', 3000, 1, 'r', 'pending', 'student'),
    ('f1000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 7, current_date - 1, 'Maths', 'cap', 600, 1, 'r', 'pending', 'student'),
    ('f1000000-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 7, current_date, 'Maths', 'dropped', 1500, 1, 'r', 'dropped', 'nova'),
    ('f1000000-0000-0000-0000-000000000004', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 14, current_date - 9, 'Maths', 'missed', 1800, 1, 'r', 'missed', 'nova'),
    ('f1000000-0000-0000-0000-000000000006', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 14, current_date - 8, 'Maths', 'old block', 1500, 1, 'r', 'pending', 'student'),
    ('f1000000-0000-0000-0000-000000000007', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 7, current_date, 'Maths', 'refused', 1500, 1, 'r', 'pending', 'student'),
    ('f1000000-0000-0000-0000-000000000008', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date - 7, current_date, 'Maths', 're-recorded', 1500, 1, 'r', 'pending', 'student'),
    ('f2000000-0000-0000-0000-0000000000b1', 'bbbbbbbb-0000-0000-0000-0000000000f2', current_date - 7, current_date, 'Maths', 'no days', 2700, 1, 'r', 'pending', 'student'),
    ('f2000000-0000-0000-0000-0000000000b2', 'bbbbbbbb-0000-0000-0000-0000000000f2', current_date - 7, current_date, 'Maths', 'old date 1', 1500, 1, 'r', 'pending', 'student'),
    ('f2000000-0000-0000-0000-0000000000b3', 'bbbbbbbb-0000-0000-0000-0000000000f2', current_date - 7, current_date, 'Maths', 'old date 2', 1500, 1, 'r', 'pending', 'student'),
    ('f3000000-0000-0000-0000-0000000000c1', 'cccccccc-0000-0000-0000-0000000000f3', current_date - 7, current_date, 'Maths', 'short unfinished', 900, 1, 'r', 'pending', 'student'),
    ('f3000000-0000-0000-0000-0000000000c2', 'cccccccc-0000-0000-0000-0000000000f3', current_date - 7, current_date, 'Maths', 'short last block', 1200, 1, 'r', 'pending', 'student');

-- Stands in for Supabase's default table grants, which a local stack built
-- from the baseline dump lacks (rolled back with everything else). RLS still
-- limits the student to their own rows.
GRANT SELECT ON public.activity_log, public.tasks TO authenticated;
GRANT INSERT ON public.activity_log TO authenticated;

SET LOCAL ROLE authenticated;
SELECT pg_temp.as_user('aaaaaaaa-0000-0000-0000-0000000000f1');

-- ---- a task done over three days ------------------------------------------
-- Blocks 1 and 2 are reported when saved; they count on their own days at
-- once, with no finished session yet.
SELECT pg_temp.ok(
    pg_temp.log('fb000000-0000-0000-0000-000000000011', 'f1000000-0000-0000-0000-000000000001',
                '74 hours', 1500, current_date - 3) ->> 'status' = 'logged',
    'block 1 of task 01 is logged');
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000012', 'f1000000-0000-0000-0000-000000000001',
                 '50 hours', 1200, current_date - 2) ->> 'credited_seconds')::integer = 1200,
    'block 2 of task 01 is logged and fully credited');
SELECT pg_temp.ok(
    (SELECT array_agg(ARRAY[day - current_date, sessions, counted_focus_seconds] ORDER BY day)
     FROM public.get_activity_daily(current_date - 10, current_date + 1))
    = ARRAY[ARRAY[-3, 0, 1500], ARRAY[-2, 0, 1200]]::bigint[][],
    'unfinished blocks count on their own days, with no session');

-- The last block finishes the task: the two reported blocks are attached,
-- not stored again.
SELECT pg_temp.ok(
    public.complete_task('f1000000-0000-0000-0000-000000000001', 'ca000000-0000-0000-0000-000000000001',
                         3000, current_date, now() - interval '74 hours',
                         jsonb_build_array(pg_temp.blk('74 hours', 1500, current_date - 3),
                                           pg_temp.blk('50 hours', 1200, current_date - 2),
                                           pg_temp.blk('1 hour', 300, current_date))) ->> 'status' = 'done',
    'task 01 completes');
SELECT pg_temp.ok(
    (SELECT count(*) = 3
            AND bool_and(activity_id = 'ca000000-0000-0000-0000-000000000001')
            AND sum(credited_seconds) = 3000
     FROM public.focus_blocks WHERE task_id = 'f1000000-0000-0000-0000-000000000001'),
    'task 01 has three blocks, all attached to its session, 3000 s credited');
SELECT pg_temp.ok(
    (SELECT array_agg(ARRAY[day - current_date, sessions, counted_focus_seconds] ORDER BY day)
     FROM public.get_activity_daily(current_date - 10, current_date + 1))
    = ARRAY[ARRAY[-3, 0, 1500], ARRAY[-2, 0, 1200], ARRAY[0, 1, 300]]::bigint[][],
    'each block on its own day; the session counts on the day it was completed');
SELECT pg_temp.ok(
    (SELECT segments = jsonb_build_array(
                jsonb_build_object('started_at', now() - interval '74 hours', 'seconds', 1500),
                jsonb_build_object('started_at', now() - interval '50 hours', 'seconds', 1200),
                jsonb_build_object('started_at', now() - interval '1 hour', 'seconds', 300))
     FROM public.activity_log WHERE id = 'ca000000-0000-0000-0000-000000000001'),
    'activity_log.segments keeps only started_at and seconds');

-- ---- nothing counts twice ---------------------------------------------------
SELECT pg_temp.ok(
    pg_temp.log('fb000000-0000-0000-0000-000000000011', 'f1000000-0000-0000-0000-000000000001',
                '74 hours', 1500, current_date - 3) ->> 'status' = 'already_logged',
    'the same block id again: already logged');
SELECT pg_temp.ok(
    pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000001',
                '50 hours', 1200, current_date - 2) ->> 'status' = 'already_logged',
    'the same block under a new id: already logged');
SELECT pg_temp.ok(
    pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000001',
                '1 hour', 300, current_date) ->> 'status' = 'already_logged',
    'the last block arriving after its completion: already logged');
SELECT pg_temp.ok(
    public.complete_task('f1000000-0000-0000-0000-000000000001', 'ca000000-0000-0000-0000-000000000001',
                         3000, current_date, now() - interval '74 hours',
                         jsonb_build_array(pg_temp.blk('74 hours', 1500, current_date - 3),
                                           pg_temp.blk('50 hours', 1200, current_date - 2),
                                           pg_temp.blk('1 hour', 300, current_date))) ->> 'status' = 'already_completed',
    'a retried completion is idempotent');
SELECT pg_temp.ok(
    (SELECT count(*) = 3 AND sum(credited_seconds) = 3000
     FROM public.focus_blocks WHERE task_id = 'f1000000-0000-0000-0000-000000000001'),
    'still three blocks and 3000 s after every retry');

-- A block of a done task that was not in its completion still counts, within
-- the cap (2 x 3000).
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000013', 'f1000000-0000-0000-0000-000000000001',
                 '40 hours', 600) ->> 'credited_seconds')::integer = 600,
    'a further block of a done task is credited');

-- ---- the 2x timer cap holds for unfinished blocks ---------------------------
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000021', 'f1000000-0000-0000-0000-000000000002',
                 '30 hours', 900) ->> 'credited_seconds')::integer = 900,
    'task 02 block 1: 900 of 1200');
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000022', 'f1000000-0000-0000-0000-000000000002',
                 '20 hours', 900) ->> 'credited_seconds')::integer = 300,
    'task 02 block 2: only 300 left under 2 x 600');
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000023', 'f1000000-0000-0000-0000-000000000002',
                 '10 hours', 600) ->> 'credited_seconds')::integer = 0,
    'task 02 block 3: nothing left');
SELECT pg_temp.ok(
    public.complete_task('f1000000-0000-0000-0000-000000000002', 'ca000000-0000-0000-0000-000000000002',
                         2400, current_date, now() - interval '30 hours',
                         jsonb_build_array(pg_temp.blk('30 hours', 900), pg_temp.blk('20 hours', 900),
                                           pg_temp.blk('10 hours', 600))) ->> 'status' = 'done',
    'task 02 completes');
SELECT pg_temp.ok(
    (SELECT count(*) = 3 AND sum(credited_seconds) = 1200 AND sum(seconds) = 2400
     FROM public.focus_blocks WHERE task_id = 'f1000000-0000-0000-0000-000000000002')
    AND (SELECT duration_seconds = 1200 FROM public.activity_log WHERE id = 'ca000000-0000-0000-0000-000000000002'),
    'task 02: 1200 s credited and logged, whatever the order of calls');

-- ---- dropped and missed tasks keep their time -------------------------------
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000031', 'f1000000-0000-0000-0000-000000000003',
                 '6 hours', 1500) ->> 'credited_seconds')::integer = 1500,
    'a block of a dropped task is accepted and counts');
SELECT pg_temp.ok(
    (pg_temp.log('fb000000-0000-0000-0000-000000000041', 'f1000000-0000-0000-0000-000000000004',
                 '5 hours', 600) ->> 'credited_seconds')::integer = 600,
    'a block of a missed task is accepted and counts');

-- ---- the 7-day limit --------------------------------------------------------
SELECT pg_temp.expect_error(
    $q$SELECT pg_temp.log('fb000000-0000-0000-0000-000000000061', 'f1000000-0000-0000-0000-000000000006', '8 days 2 hours', 900)$q$,
    'TK005', '%more than 7 days ago%');
-- ...but its time still arrives with the completion, on its own day.
SELECT pg_temp.ok(
    public.complete_task('f1000000-0000-0000-0000-000000000006', 'ca000000-0000-0000-0000-000000000006',
                         1500, current_date, now() - interval '8 days 2 hours',
                         jsonb_build_array(pg_temp.blk('8 days 2 hours', 900), pg_temp.blk('4 hours', 600))) ->> 'status' = 'done',
    'a completion with a block older than 7 days is accepted (latest block recent)');
SELECT pg_temp.ok(
    (SELECT day = pg_temp.end_day('8 days 2 hours', 900) AND credited_seconds = 900
     FROM public.focus_blocks
     WHERE task_id = 'f1000000-0000-0000-0000-000000000006' AND started_at = now() - interval '8 days 2 hours'),
    'the old block counts on the day it was done');

-- ---- refused blocks ---------------------------------------------------------
SELECT pg_temp.expect_error(  -- day two days off its UTC date
    $q$SELECT pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', '2 hours', 600, pg_temp.end_day('2 hours', 600) + 2)$q$,
    'TK005', '%does not match%');
SELECT pg_temp.expect_error(  -- ends in the future
    $q$SELECT pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', '4 minutes', 600)$q$,
    'TK005', '%future%');
SELECT pg_temp.expect_error(  -- zero length
    $q$SELECT pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', '2 hours', 0)$q$,
    'TK005', '%length%');
SELECT pg_temp.expect_error(  -- a missing argument
    $q$SELECT public.log_task_block(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', now() - interval '2 hours', 600, NULL)$q$,
    '22004');
SELECT pg_temp.expect_error(  -- overlaps the dropped task's block (6 h .. 5 h 35)
    $q$SELECT pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', '6 hours 10 minutes', 1500)$q$,
    'TK005', '%overlaps%');
SELECT pg_temp.expect_error(  -- a task that does not exist
    $q$SELECT pg_temp.log(gen_random_uuid(), gen_random_uuid(), '2 hours', 600)$q$,
    '42501');
-- complete_task: a day off, and an overlap with another task's unfinished block.
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('f1000000-0000-0000-0000-000000000007', gen_random_uuid(), 1500, current_date,
        now() - interval '2 hours', jsonb_build_array(pg_temp.blk('2 hours', 1500, current_date - 3)))$q$,
    'TK005', '%day does not match%');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('f1000000-0000-0000-0000-000000000007', gen_random_uuid(), 1500, current_date,
        now() - interval '2 hours', '[{"started_at": "2026-01-01T00:00:00Z", "seconds": 1500, "day": 5}]'::jsonb)$q$,
    'TK005');
SELECT pg_temp.expect_error(  -- the missed task's unfinished block is 5 h .. 4 h 50
    $q$SELECT public.complete_task('f1000000-0000-0000-0000-000000000007', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours 5 minutes', jsonb_build_array(pg_temp.blk('5 hours 5 minutes', 1500)))$q$,
    'TK005', '%overlaps%');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.focus_blocks WHERE task_id = 'f1000000-0000-0000-0000-000000000007')
    AND (SELECT status = 'pending' FROM public.tasks WHERE id = 'f1000000-0000-0000-0000-000000000007'),
    'no refused call wrote anything');

-- ---- an unfinished block recorded differently is replaced -------------------
SELECT pg_temp.ok(
    pg_temp.log('fb000000-0000-0000-0000-000000000081', 'f1000000-0000-0000-0000-000000000008',
                '3 hours', 1500) ->> 'status' = 'logged',
    'task 08 block logged');
SELECT pg_temp.ok(
    public.complete_task('f1000000-0000-0000-0000-000000000008', 'ca000000-0000-0000-0000-000000000008',
                         1500, current_date, now() - interval '2 hours 59 minutes',
                         jsonb_build_array(pg_temp.blk('2 hours 59 minutes', 1500))) ->> 'status' = 'done',
    'task 08 completes over its own unfinished block');
SELECT pg_temp.ok(
    (SELECT count(*) = 1 AND min(started_at) = now() - interval '2 hours 59 minutes'
            AND bool_and(activity_id IS NOT NULL)
     FROM public.focus_blocks WHERE task_id = 'f1000000-0000-0000-0000-000000000008'),
    'task 08: one block, the completion''s');

-- ---- ad-hoc sessions (inserted by the client) -------------------------------
INSERT INTO public.activity_log (id, user_id, completed_on, duration_seconds)
VALUES ('ca000000-0000-0000-0000-0000000000ad', 'aaaaaaaa-0000-0000-0000-0000000000f1', current_date, 600);
SELECT pg_temp.ok(
    (SELECT task_id IS NULL AND day = current_date AND seconds = 600 AND credited_seconds = 600
            AND started_at IS NULL
     FROM public.focus_blocks WHERE activity_id = 'ca000000-0000-0000-0000-0000000000ad'),
    'an ad-hoc session gets one block on its completed_on');
SELECT pg_temp.expect_error(
    $q$INSERT INTO public.focus_blocks (user_id, day, seconds, credited_seconds)
       VALUES ('aaaaaaaa-0000-0000-0000-0000000000f1', current_date, 600, 600)$q$,
    '42501');

-- ---- student B ---------------------------------------------------------------
SELECT pg_temp.as_user('bbbbbbbb-0000-0000-0000-0000000000f2');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.focus_blocks),
    'B sees none of A''s blocks');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.get_activity_daily(current_date - 10, current_date + 1)),
    'B has no days');
SELECT pg_temp.expect_error(
    $q$SELECT pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', '2 hours', 600)$q$,
    '42501');

-- A completion queued by #212's client: blocks without a day. The last block
-- is on completed_on; the first steps back by the UTC days between them.
SELECT pg_temp.ok(
    public.complete_task('f2000000-0000-0000-0000-0000000000b1', 'cb000000-0000-0000-0000-0000000000b1',
                         2700, current_date, now() - interval '50 hours',
                         jsonb_build_array(pg_temp.seg('50 hours', 1500), pg_temp.seg('1 hour', 1200))) ->> 'status' = 'done',
    'a completion without days is accepted');
SELECT pg_temp.ok(
    (SELECT array_agg(day ORDER BY started_at) FROM public.focus_blocks
     WHERE task_id = 'f2000000-0000-0000-0000-0000000000b1')
    = ARRAY[current_date - (pg_temp.end_day('1 hour', 1200) - pg_temp.end_day('50 hours', 1500)), current_date],
    'days derived from completed_on');

-- Overlap candidates are found by start time, not by day: completed_on is
-- the client's word. Two old calls 3 h and 2 h 50 min ago (overlapping),
-- both claiming a date four days back: the second is refused.
SELECT pg_temp.ok(
    public.complete_task('f2000000-0000-0000-0000-0000000000b2', 'cb000000-0000-0000-0000-0000000000b2',
                         1500, current_date - 4, now() - interval '3 hours') ->> 'status' = 'done',
    'an old call with completed_on four days back completes');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('f2000000-0000-0000-0000-0000000000b3', gen_random_uuid(), 1500,
        current_date - 4, now() - interval '2 hours 50 minutes')$q$,
    'TK005', '%overlaps%');

-- ---- student C: the threshold (600 s) -----------------------------------------
SELECT pg_temp.as_user('cccccccc-0000-0000-0000-0000000000f3');
-- An unfinished 300 s block is below the threshold on its own.
SELECT pg_temp.ok(
    pg_temp.log('fb000000-0000-0000-0000-0000000000c1', 'f3000000-0000-0000-0000-0000000000c1',
                '3 hours', 300, current_date) ->> 'status' = 'logged',
    'C''s short block is logged');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.get_activity_daily(current_date - 10, current_date + 1)),
    'an unfinished block below the threshold does not count');
-- A finished 1200 s session counts in full, its 300 s last block too.
SELECT pg_temp.ok(
    public.complete_task('f3000000-0000-0000-0000-0000000000c2', 'cc000000-0000-0000-0000-0000000000c2',
                         1200, current_date, now() - interval '26 hours',
                         jsonb_build_array(pg_temp.blk('26 hours', 900, current_date - 1),
                                           pg_temp.blk('1 hour', 300, current_date))) ->> 'status' = 'done',
    'C''s task completes');
SELECT pg_temp.ok(
    (SELECT array_agg(ARRAY[day - current_date, sessions, counted_focus_seconds] ORDER BY day)
     FROM public.get_activity_daily(current_date - 10, current_date + 1))
    = ARRAY[ARRAY[-1, 0, 900], ARRAY[0, 1, 300]]::bigint[][],
    'a short last block of a counted session counts; the short unfinished one does not');

-- Not signed in.
SELECT set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error(
    $q$SELECT pg_temp.log(gen_random_uuid(), 'f1000000-0000-0000-0000-000000000007', '2 hours', 600)$q$,
    '28000');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.get_activity_daily(current_date - 10, current_date + 1)),
    'no days when not signed in');

RESET ROLE;

-- ---- the backend's call (service role): the same days as the app -----------
-- Stand-in for the service role's default grants (see above).
GRANT SELECT ON public.nova_config, public.activity_log TO service_role;
SET LOCAL ROLE service_role;
SELECT pg_temp.ok(
    (SELECT array_agg(ARRAY[day - current_date, sessions, counted_focus_seconds] ORDER BY day)
     FROM public.activity_daily('cccccccc-0000-0000-0000-0000000000f3', current_date - 10, current_date + 1))
    = ARRAY[ARRAY[-1, 0, 900], ARRAY[0, 1, 300]]::bigint[][],
    'activity_daily gives the service role the same days');
RESET ROLE;

\echo 'test_focus_blocks: all assertions passed'
ROLLBACK;
