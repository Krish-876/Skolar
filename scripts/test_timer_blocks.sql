-- ============================================================
-- Task timers in blocks (20270105090000_timer_blocks.sql): log_task_block,
-- complete_task with p_segments, the 5-argument call old clients still make,
-- the overlap check, and get_activity_daily counting each block on its day.
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_timer_blocks.sql
--
-- Creates two users and their rows inside a transaction and ROLLS BACK.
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

-- One block that started p_ago before now() and ran p_seconds.
CREATE FUNCTION pg_temp.seg(p_ago interval, p_seconds integer) RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object('started_at', now() - p_ago, 'seconds', p_seconds)
$$;

-- The UTC date such a block ends on (a device in UTC would use it as its day).
CREATE FUNCTION pg_temp.end_day(p_ago interval, p_seconds integer) RETURNS date
LANGUAGE sql AS $$
    SELECT ((now() - p_ago + make_interval(secs => p_seconds)) AT TIME ZONE 'UTC')::date
$$;

-- How long before now() "Monday" minute p_min falls: 10:00 UTC three days
-- ago, plus p_min. Both Monday blocks end on that one UTC date whatever the
-- time of day the test runs (relative hours could straddle midnight), and
-- no other fixture block ends on it.
CREATE FUNCTION pg_temp.mon(p_min integer) RETURNS interval
LANGUAGE sql AS $$
    SELECT now() - ((((now() AT TIME ZONE 'UTC')::date - 3) + time '10:00'
                     + make_interval(mins => p_min)) AT TIME ZONE 'UTC')
$$;

-- log_task_block for a block that started p_ago before now(), on its UTC day.
CREATE FUNCTION pg_temp.log(p_id uuid, p_task uuid, p_ago interval, p_seconds integer) RETURNS text
LANGUAGE sql AS $$
    SELECT public.log_task_block(p_id, p_task, now() - p_ago, p_seconds,
                                 pg_temp.end_day(p_ago, p_seconds)) ->> 'status'
$$;

-- ---- the function itself ------------------------------------------------
SELECT pg_temp.ok(
    (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = 'complete_task') = 1,
    'exactly one complete_task, no overload');
SELECT pg_temp.ok(
    to_regprocedure('public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb)') IS NOT NULL,
    'the 6-argument complete_task exists');
SELECT pg_temp.ok(
    to_regprocedure('public.complete_task(uuid, uuid, integer, date, timestamptz)') IS NULL,
    'the 5-argument signature is gone');
SELECT pg_temp.ok(
    to_regclass('public.activity_log_user_started_idx') IS NOT NULL,
    'the overlap check has its (user_id, started_at) index');
SELECT pg_temp.ok(
    has_function_privilege('authenticated', 'public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb)', 'EXECUTE'),
    'authenticated can call complete_task');
SELECT pg_temp.ok(
    has_function_privilege('authenticated', 'public.log_task_block(uuid, uuid, timestamptz, integer, date)', 'EXECUTE')
    AND NOT has_function_privilege('anon', 'public.log_task_block(uuid, uuid, timestamptz, integer, date)', 'EXECUTE'),
    'authenticated can call log_task_block; anon cannot');
SELECT pg_temp.ok(
    NOT has_function_privilege('authenticated', 'public.activity_overlaps(uuid, jsonb)', 'EXECUTE')
    AND NOT has_function_privilege('authenticated', 'public.activity_day_ok(date, timestamptz)', 'EXECUTE'),
    'the helpers are internal');
SELECT pg_temp.ok(
    NOT has_function_privilege('anon', 'public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb)', 'EXECUTE'),
    'anon cannot call complete_task');

-- ---- fixtures -----------------------------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'blocks-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000b2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'blocks-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000b1', 'blocks-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000b2', 'blocks-b@example.test');

-- Tasks of student A, by letter (t1 = 2700 s, the others as noted):
--   ...a  2700 s, done in two blocks two days apart
--   ...b  1500 s, done (old call) between the blocks of a
--   ...c  1500 s, one block overlapping a's first block
--   ...d  1500 s, done (old call) three days ago
--   ...e  1800 s, a block overlapping d's session
--   ...f   600 s, old call inside a's second block
--   ...6   600 s, old call right after a's second block
--   ...7  1800 s, missed, completed from blocks
--   ...8  1800 s, missed, no blocks
--   ...9  1500 s, every invalid p_segments
--   ...10 1500 s, first block 80 days old
--   ...11 1500 s, old 5-argument call
--   ...12 1500 s, A's task that B tries to complete
--   ...13 1500 s, old call with completed_on four days back
--   ...14 1500 s, old call overlapping ...13, same completed_on
--   ...15 1500 s, a block overlapping a block of ...10 (which started 80 days ago)
INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason, status, origin) VALUES
    ('a1000000-0000-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date - 2, 'Maths', 'a', 2700, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-00000000000b', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date - 1, 'Physics', 'b', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-00000000000c', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'c', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-00000000000d', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date - 3, 'Maths', 'd', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-00000000000e', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'e', 1800, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-00000000000f', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'f', 600, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000006', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'f2', 600, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000007', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 14, current_date - 9, 'Chemistry', 'missed with blocks', 1800, 1, 'r', 'missed', 'nova'),
    ('a1000000-0000-0000-0000-000000000008', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 14, current_date - 9, 'Chemistry', 'missed no blocks', 1800, 1, 'r', 'missed', 'nova'),
    ('a1000000-0000-0000-0000-000000000009', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'invalid', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000010', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'old blocks', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000011', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'old call', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000012', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'not B''s', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000013', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'old date 1', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000014', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'old date 2', 1500, 1, 'r', 'pending', 'student'),
    ('a1000000-0000-0000-0000-000000000015', 'aaaaaaaa-0000-0000-0000-0000000000b1', current_date - 7, current_date, 'Maths', 'late overlap', 1500, 1, 'r', 'pending', 'student');

-- Stands in for Supabase's default table grants, which a local stack built
-- from the baseline dump lacks (rolled back with everything else). RLS still
-- limits the student to their own rows.
GRANT SELECT ON public.activity_log, public.tasks TO authenticated;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000b1","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000b1', true);

-- ---- old 5-argument call (old clients, queued completions) --------------
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-000000000011', 'c1000000-0000-0000-0000-000000000011',
                         1500, current_date, now() - interval '100 hours') ->> 'status' = 'done',
    'a 5-argument named-style call still completes a task');
SELECT pg_temp.ok(
    (SELECT kind = 'session' AND started_at = now() - interval '100 hours' AND duration_seconds = 1500
     FROM public.activity_log WHERE id = 'c1000000-0000-0000-0000-000000000011'),
    'a 5-argument completion writes one session row, as before');
-- Old rules unchanged for the old call.
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date, now() - interval '8 days')$q$,
    'TK005', '%more than 7 days ago%');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date, now() + interval '6 minutes')$q$,
    'TK005', '%in the future%');

-- ---- task B done between the blocks of task A ---------------------------
-- B: one interval 30 h ago, completed yesterday.
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-00000000000b', 'c1000000-0000-0000-0000-00000000000b',
                         1500, current_date - 1, now() - interval '30 hours') ->> 'status' = 'done',
    'task B completes');

-- A: block 1 50 h ago (1500 s), block 2 an hour ago (1200 s), resumed on a
-- later day. Its span covers B, but no block overlaps B: accepted. Blocks
-- are sent out of order on purpose; they are stored sorted.
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a',
                         2700, current_date, now() - interval '50 hours',
                         jsonb_build_array(pg_temp.seg('1 hour', 1200), pg_temp.seg('50 hours', 1500))) ->> 'status' = 'done',
    'task A with blocks around task B completes');
-- Its blocks were never reported (a completion queued by an older app): they
-- are stored as block rows, each on its own day, stepped back from
-- completed_on by the UTC days between its end and the last block's end.
SELECT pg_temp.ok(
    (SELECT array_agg(ARRAY[extract(epoch FROM now() - started_at)::int, duration_seconds,
                            completed_on - current_date] ORDER BY started_at)
     FROM public.activity_log WHERE task_id = 'a1000000-0000-0000-0000-00000000000a' AND kind = 'block')
    = ARRAY[ARRAY[50 * 3600, 1500, pg_temp.end_day('50 hours', 1500) - pg_temp.end_day('1 hour', 1200)],
            ARRAY[3600, 1200, 0]],
    'task A: one block row per block, each on its day, full time');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.activity_log
                WHERE task_id = 'a1000000-0000-0000-0000-00000000000a' AND kind = 'session'),
    'task A has no extra completion row');
SELECT pg_temp.ok(
    (SELECT status = 'done' FROM public.tasks WHERE id = 'a1000000-0000-0000-0000-00000000000a'),
    'task A is done');

-- Retry with the same client id: already completed, nothing new (checked
-- below: still two rows).
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-00000000000a', 'c1000000-0000-0000-0000-00000000000a',
                         2700, current_date, now() - interval '50 hours',
                         jsonb_build_array(pg_temp.seg('50 hours', 1500), pg_temp.seg('1 hour', 1200))) ->> 'status' = 'already_completed',
    'a queued retry of a block completion is idempotent');
SELECT pg_temp.ok(
    (SELECT count(*) = 2 FROM public.activity_log WHERE task_id = 'a1000000-0000-0000-0000-00000000000a'),
    'the retry wrote nothing');

-- ---- real overlaps are still refused ------------------------------------
-- C: a block 20 minutes into A's first block.
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-00000000000c', gen_random_uuid(), 1500, current_date,
        now() - interval '49 hours 40 minutes', jsonb_build_array(pg_temp.seg('49 hours 40 minutes', 1500)))$q$,
    'TK005', '%overlaps%');
-- F: an old call inside A's second block (an hour ago to 40 minutes ago).
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-00000000000f', gen_random_uuid(), 600, current_date, now() - interval '45 minutes')$q$,
    'TK005', '%overlaps%');
-- ...but right after A's second block it is fine (back to back allowed).
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-000000000006', 'c1000000-0000-0000-0000-000000000006',
                         600, current_date, now() - interval '40 minutes') ->> 'status' = 'done',
    'an old call right after a block is accepted');

-- D/E: the completed_on filter. D was completed three days ago; E's first
-- block overlaps it but E completes today, more than a day after D's date.
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-00000000000d', 'c1000000-0000-0000-0000-00000000000d',
                         1500, current_date - 3, now() - interval '74 hours') ->> 'status' = 'done',
    'task D completes');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-00000000000e', gen_random_uuid(), 1800, current_date,
        now() - interval '73 hours 50 minutes',
        jsonb_build_array(pg_temp.seg('73 hours 50 minutes', 1500), pg_temp.seg('3 hours', 300)))$q$,
    'TK005', '%overlaps%');

-- ---- missed tasks ---------------------------------------------------------
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000008', gen_random_uuid(), 1800, current_date, now() - interval '20 hours')$q$,
    'TK002');
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-000000000007', 'c1000000-0000-0000-0000-000000000007',
                         1800, current_date, now() - interval '20 hours',
                         jsonb_build_array(pg_temp.seg('20 hours', 900), pg_temp.seg('19 hours', 900))) ->> 'status' = 'done',
    'a missed task completes from saved blocks');
SELECT pg_temp.ok(
    (SELECT status = 'done' AND completed_at IS NOT NULL FROM public.tasks WHERE id = 'a1000000-0000-0000-0000-000000000007'),
    'the missed task is now done');

-- ---- invalid p_segments: all TK005, nothing written ---------------------
SELECT pg_temp.expect_error(  -- not an array
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', pg_temp.seg('5 hours', 1500))$q$, 'TK005');
SELECT pg_temp.expect_error(  -- empty
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', '[]'::jsonb)$q$, 'TK005');
SELECT pg_temp.expect_error(  -- element is not an object
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', '[1500]'::jsonb)$q$, 'TK005');
SELECT pg_temp.expect_error(  -- missing seconds
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', jsonb_build_array(jsonb_build_object('started_at', now() - interval '5 hours')))$q$, 'TK005');
SELECT pg_temp.expect_error(  -- started_at not a timestamp
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', '[{"started_at": "yesterday-ish", "seconds": 1500}]'::jsonb)$q$, 'TK005');
SELECT pg_temp.expect_error(  -- seconds not a whole number
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', jsonb_build_array(jsonb_build_object('started_at', now() - interval '5 hours', 'seconds', 1499.5)))$q$, 'TK005');
SELECT pg_temp.expect_error(  -- zero-length block
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 1500), pg_temp.seg('4 hours', 0)))$q$, 'TK005');
SELECT pg_temp.expect_error(  -- a block ends in the future
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 900), pg_temp.seg('4 minutes', 600)))$q$,
    'TK005', '%future%');
SELECT pg_temp.expect_error(  -- blocks overlap each other
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 900), pg_temp.seg('4 hours 50 minutes', 600)))$q$,
    'TK005', '%overlap each other%');
SELECT pg_temp.expect_error(  -- sum does not match p_duration_seconds
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 900), pg_temp.seg('4 hours', 700)))$q$,
    'TK005', '%add up%');
SELECT pg_temp.expect_error(  -- p_started_at is not the first block
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '4 hours', jsonb_build_array(pg_temp.seg('5 hours', 900), pg_temp.seg('4 hours', 600)))$q$,
    'TK005', '%first block%');
SELECT pg_temp.expect_error(  -- first block more than 90 days old
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '95 days', jsonb_build_array(pg_temp.seg('95 days', 900), pg_temp.seg('9 hours', 600)))$q$,
    'TK005', 'First block % is more than 90 days old');
SELECT pg_temp.expect_error(  -- latest block more than 7 days old
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, current_date,
        now() - interval '9 days', jsonb_build_array(pg_temp.seg('9 days', 900), pg_temp.seg('8 days', 600)))$q$,
    'TK005', '%Latest block%more than 7 days ago%');
SELECT pg_temp.expect_error(  -- blocks shorter than the task's timer
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1200, current_date,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 600), pg_temp.seg('4 hours', 600)))$q$,
    'TK005', '%shorter than task timer%');
SELECT pg_temp.ok(
    (SELECT status = 'pending' FROM public.tasks WHERE id = 'a1000000-0000-0000-0000-000000000009')
    AND NOT EXISTS (SELECT 1 FROM public.activity_log WHERE task_id = 'a1000000-0000-0000-0000-000000000009'),
    'no invalid call wrote anything');

-- ---- 7 days from the latest block, up to 90 days from the first ---------
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-000000000010', 'c1000000-0000-0000-0000-000000000010',
                         1500, current_date, now() - interval '80 days',
                         jsonb_build_array(pg_temp.seg('80 days', 900), pg_temp.seg('10 hours', 600))) ->> 'status' = 'done',
    'a first block 80 days old is accepted when the latest is recent');

-- ---- candidates are found by start time, not by completed_on -------------
-- completed_on is the client's word. Two old calls 3 h and 2 h 50 min ago
-- (overlapping), both claiming a date four days back: the second is refused.
SELECT pg_temp.ok(
    public.complete_task('a1000000-0000-0000-0000-000000000013', 'c1000000-0000-0000-0000-000000000013',
                         1500, current_date - 4, now() - interval '3 hours') ->> 'status' = 'done',
    'an old call with completed_on four days back completes');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000014', gen_random_uuid(), 1500,
        current_date - 4, now() - interval '2 hours 50 minutes')$q$,
    'TK005', '%overlaps%');
-- A session whose first block was 80 days ago is still a candidate for its
-- recent blocks: ...10 has a block 10 h ago (600 s), and this one overlaps it.
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000015', gen_random_uuid(), 1500, current_date,
        now() - interval '9 hours 58 minutes',
        jsonb_build_array(pg_temp.seg('9 hours 58 minutes', 900), pg_temp.seg('8 hours', 600)))$q$,
    'TK005', '%overlaps%');

-- ---- other checks are unchanged ------------------------------------------
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-00000000000a', gen_random_uuid(), 2700, current_date,
        now() - interval '12 hours', jsonb_build_array(pg_temp.seg('12 hours', 2700)))$q$, 'TK001');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 0, current_date,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 1500)))$q$, '22003');
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000009', gen_random_uuid(), 1500, NULL,
        now() - interval '5 hours', jsonb_build_array(pg_temp.seg('5 hours', 1500)))$q$, '22004');

-- Another student cannot complete A's task, blocks or not.
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000b2","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-0000000000b2', true);
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000012', gen_random_uuid(), 1500, current_date,
        now() - interval '6 hours', jsonb_build_array(pg_temp.seg('6 hours', 1500)))$q$, '42501');

-- Not signed in.
SELECT set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('a1000000-0000-0000-0000-000000000012', gen_random_uuid(), 1500, current_date,
        now() - interval '6 hours', jsonb_build_array(pg_temp.seg('6 hours', 1500)))$q$, '28000');
SELECT pg_temp.expect_error(
    $q$SELECT pg_temp.log(gen_random_uuid(), 'a1000000-0000-0000-0000-000000000012', '6 hours', 600)$q$, '28000');

RESET ROLE;

-- ==== log_task_block: each block on its own day (student C) ===============
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('cccccccc-0000-0000-0000-0000000000b3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'blocks-c@example.test');
INSERT INTO public.users (id, email) VALUES
    ('cccccccc-0000-0000-0000-0000000000b3', 'blocks-c@example.test');
-- C's own focus threshold is 30 minutes: higher than a block.
INSERT INTO public.nova_config (user_id, key, value)
VALUES ('cccccccc-0000-0000-0000-0000000000b3', 'focus_min_duration_seconds', '1800'::jsonb);

-- C's tasks (blocks start this long before now()):
--   ...c1 4500 s  blocks 54 h, 53 h (1500 each), 1 h (1500): 75 min, "Mon/Wed"
--   ...c2 1500 s  never finished: one 900 s block 30 h ago
--   ...c3 1500 s  dropped after a block 20 h ago (600 s); block sent late
--   ...c4  600 s  the 2x cap: blocks 10 h, 9 h, 8 h (900 each)
--   ...c5 1200 s  blocks logged, completion without block ids (old app)
--   ...c6 1500 s  refused blocks
INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason, status, origin) VALUES
    ('c1000000-0000-0000-0000-0000000000c1', 'cccccccc-0000-0000-0000-0000000000b3', current_date - 7, current_date - 2, 'Maths', 'mon wed', 4500, 1, 'r', 'pending', 'student'),
    ('c1000000-0000-0000-0000-0000000000c2', 'cccccccc-0000-0000-0000-0000000000b3', current_date - 7, current_date - 1, 'Maths', 'never finished', 1500, 1, 'r', 'pending', 'student'),
    ('c1000000-0000-0000-0000-0000000000c3', 'cccccccc-0000-0000-0000-0000000000b3', current_date - 7, current_date, 'Maths', 'dropped', 1500, 1, 'r', 'dropped', 'nova'),
    ('c1000000-0000-0000-0000-0000000000c4', 'cccccccc-0000-0000-0000-0000000000b3', current_date - 7, current_date, 'Maths', 'cap', 600, 1, 'r', 'pending', 'student'),
    ('c1000000-0000-0000-0000-0000000000c5', 'cccccccc-0000-0000-0000-0000000000b3', current_date - 7, current_date, 'Maths', 'no ids', 1200, 1, 'r', 'pending', 'student'),
    ('c1000000-0000-0000-0000-0000000000c6', 'cccccccc-0000-0000-0000-0000000000b3', current_date - 7, current_date, 'Maths', 'refused', 1500, 1, 'r', 'pending', 'student');

-- Stand-in for the default grants (see above).
GRANT SELECT ON public.nova_config TO authenticated;
GRANT INSERT ON public.activity_log TO authenticated;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-0000000000b3","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-0000000000b3', true);

-- ---- Monday / Wednesday: 50 min three days ago, 25 min today -------------
-- The first two blocks were done three days ago (10:00 and 11:00 UTC) and
-- sent only now (offline): they keep their own day.
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c1', 'c1000000-0000-0000-0000-0000000000c1', pg_temp.mon(0), 1500) = 'logged', 'block 1 logged');
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c2', 'c1000000-0000-0000-0000-0000000000c1', pg_temp.mon(60), 1500) = 'logged', 'block 2 logged');
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c3', 'c1000000-0000-0000-0000-0000000000c1', '1 hour', 1500) = 'logged', 'block 3 logged');

-- Retry of the same block (same id), and the same block under a new id.
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c1', 'c1000000-0000-0000-0000-0000000000c1', pg_temp.mon(0), 1500) = 'already_logged',
    'the same block id again is already logged');
SELECT pg_temp.ok(pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c1', pg_temp.mon(0), 1500) = 'already_logged',
    'the same block under another id is already logged');

-- The task is completed from its logged blocks: marked done, nothing added.
SELECT pg_temp.ok(
    public.complete_task('c1000000-0000-0000-0000-0000000000c1', 'd1000000-0000-0000-0000-0000000000c1',
        4500, current_date, now() - pg_temp.mon(0),
        jsonb_build_array(
            pg_temp.seg(pg_temp.mon(0), 1500) || jsonb_build_object('id', 'b1000000-0000-0000-0000-0000000000c1', 'day', pg_temp.end_day(pg_temp.mon(0), 1500)),
            pg_temp.seg(pg_temp.mon(60), 1500) || jsonb_build_object('id', 'b1000000-0000-0000-0000-0000000000c2', 'day', pg_temp.end_day(pg_temp.mon(60), 1500)),
            pg_temp.seg('1 hour', 1500) || jsonb_build_object('id', 'b1000000-0000-0000-0000-0000000000c3', 'day', pg_temp.end_day('1 hour', 1500))))
    ->> 'status' = 'done',
    'the task is completed from its logged blocks');
SELECT pg_temp.ok(
    (SELECT count(*) = 3 AND sum(duration_seconds) = 4500 AND bool_and(kind = 'block')
     FROM public.activity_log WHERE task_id = 'c1000000-0000-0000-0000-0000000000c1'),
    'no double counting: still three blocks, 75 minutes');
SELECT pg_temp.ok(
    (SELECT status = 'done' FROM public.tasks WHERE id = 'c1000000-0000-0000-0000-0000000000c1'),
    'the task is done');
SELECT pg_temp.ok(
    public.complete_task('c1000000-0000-0000-0000-0000000000c1', 'd1000000-0000-0000-0000-0000000000c1',
        4500, current_date, now() - pg_temp.mon(0),
        jsonb_build_array(pg_temp.seg(pg_temp.mon(0), 1500), pg_temp.seg(pg_temp.mon(60), 1500), pg_temp.seg('1 hour', 1500)))
    ->> 'status' = 'already_completed',
    'a retry of that completion is already completed');
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c3', 'c1000000-0000-0000-0000-0000000000c1', '1 hour', 1500) = 'already_logged',
    'a block report arriving after the completion adds nothing');

-- Monday 50, Wednesday 25 (three days apart here), one task studied each day.
SELECT pg_temp.ok(
    (SELECT counted_focus_seconds = 3000 AND sessions = 1
     FROM public.get_activity_daily(current_date - 10, current_date + 1)
     WHERE day = pg_temp.end_day(pg_temp.mon(0), 1500))
    AND (SELECT counted_focus_seconds >= 1500
         FROM public.get_activity_daily(current_date - 10, current_date + 1)
         WHERE day = pg_temp.end_day('1 hour', 1500)),
    'each block counts on its own day: 50 min, then 25');

-- ---- a task never finished: its block still counts -------------------------
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c4', 'c1000000-0000-0000-0000-0000000000c2', '30 hours', 900) = 'logged', 'unfinished block logged');
SELECT pg_temp.ok(
    (SELECT status = 'pending' FROM public.tasks WHERE id = 'c1000000-0000-0000-0000-0000000000c2')
    AND (SELECT counted_focus_seconds >= 900 FROM public.get_activity_daily(current_date - 10, current_date + 1)
         WHERE day = pg_temp.end_day('30 hours', 900)),
    'a block of a task never finished counts on its day, under a 30-min threshold');

-- ---- a dropped task: a block sent after the drop still counts ---------------
SELECT pg_temp.ok(pg_temp.log('b1000000-0000-0000-0000-0000000000c5', 'c1000000-0000-0000-0000-0000000000c3', '20 hours', 600) = 'logged',
    'a block of a dropped task is accepted');

-- ---- the 2x cap ----------------------------------------------------------------
SELECT pg_temp.ok(pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c4', '10 hours', 900) = 'logged', 'cap: block 1');
SELECT pg_temp.ok(pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c4', '9 hours', 900) = 'logged', 'cap: block 2');
SELECT pg_temp.ok(pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c4', '8 hours', 900) = 'not_counted', 'cap: block 3 counts nothing');
SELECT pg_temp.ok(
    (SELECT sum(duration_seconds) = 1200 FROM public.activity_log WHERE task_id = 'c1000000-0000-0000-0000-0000000000c4'),
    'a task never counts more than twice its timer');

-- ---- a completion without block ids is matched by start ----------------------
SELECT pg_temp.ok(pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c5', '7 hours', 600) = 'logged', 'c5 block 1');
SELECT pg_temp.ok(pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c5', '6 hours', 600) = 'logged', 'c5 block 2');
SELECT pg_temp.ok(
    public.complete_task('c1000000-0000-0000-0000-0000000000c5', gen_random_uuid(), 1200, current_date,
        now() - interval '7 hours', jsonb_build_array(pg_temp.seg('7 hours', 600), pg_temp.seg('6 hours', 600)))
    ->> 'status' = 'done',
    'blocks logged earlier are matched by their start');
SELECT pg_temp.ok(
    (SELECT count(*) = 2 AND sum(duration_seconds) = 1200 FROM public.activity_log
     WHERE task_id = 'c1000000-0000-0000-0000-0000000000c5'),
    'and not counted twice');

-- ---- refused blocks: nothing written --------------------------------------------
SELECT pg_temp.expect_error(  -- overlaps block 3 of c1 (1 h ago, 25 min)
    $q$SELECT pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c6', '50 minutes', 600)$q$, 'TK005', '%overlaps%');
SELECT pg_temp.expect_error(  -- day two days off its end
    $q$SELECT public.log_task_block(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c6',
        now() - interval '4 hours', 600, current_date - 3)$q$, 'TK005', '%does not match%');
SELECT pg_temp.expect_error(  -- started more than 7 days ago
    $q$SELECT pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c6', '8 days', 600)$q$, 'TK005', '%more than 7 days ago%');
SELECT pg_temp.expect_error(  -- ends in the future
    $q$SELECT pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c6', '4 minutes', 600)$q$, 'TK005', '%future%');
SELECT pg_temp.expect_error(  -- zero length
    $q$SELECT pg_temp.log(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c6', '4 hours', 0)$q$, '22003');
SELECT pg_temp.expect_error(  -- a missing argument
    $q$SELECT public.log_task_block(gen_random_uuid(), 'c1000000-0000-0000-0000-0000000000c6', NULL, 600, current_date)$q$, '22004');
SELECT pg_temp.expect_error(  -- a block id another row already uses
    $q$SELECT pg_temp.log('b1000000-0000-0000-0000-0000000000c1', 'c1000000-0000-0000-0000-0000000000c6', '4 hours', 600)$q$, 'TK005', '%already used%');
SELECT pg_temp.expect_error(  -- another student's task
    $q$SELECT pg_temp.log(gen_random_uuid(), 'a1000000-0000-0000-0000-000000000012', '4 hours', 600)$q$, '42501');
SELECT pg_temp.expect_error(  -- a task that does not exist
    $q$SELECT pg_temp.log(gen_random_uuid(), gen_random_uuid(), '4 hours', 600)$q$, '42501');
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.activity_log WHERE task_id = 'c1000000-0000-0000-0000-0000000000c6'),
    'no refused block wrote anything');

-- ---- an old 5-argument call overlapping a logged block is refused -----------------
SELECT pg_temp.expect_error(
    $q$SELECT public.complete_task('c1000000-0000-0000-0000-0000000000c6', gen_random_uuid(), 1500, current_date,
        now() - interval '30 hours 5 minutes')$q$, 'TK005', '%overlaps%');

-- ---- the client cannot write blocks itself ---------------------------------------
SELECT pg_temp.expect_error(
    $q$INSERT INTO public.activity_log (user_id, completed_on, duration_seconds, kind)
       VALUES ('cccccccc-0000-0000-0000-0000000000b3', current_date, 600, 'block')$q$, '42501');

-- ---- the threshold is for ad-hoc sessions only -----------------------------------
INSERT INTO public.activity_log (user_id, completed_on, duration_seconds)
VALUES ('cccccccc-0000-0000-0000-0000000000b3', current_date - 9, 600);
SELECT pg_temp.ok(
    NOT EXISTS (SELECT 1 FROM public.get_activity_daily(current_date - 9, current_date - 9)),
    'a 10-minute ad-hoc session under a 30-minute threshold does not count');

RESET ROLE;

\echo 'test_timer_blocks: all assertions passed'
ROLLBACK;
