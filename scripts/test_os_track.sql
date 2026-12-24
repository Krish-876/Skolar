-- ============================================================
-- The Operating Systems track seed (20261225100000_os_track_seed.sql) and safe plan saving
-- (20261225110000_apply_study_plan_checked.sql).
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod). The seed is run
-- again from inside this script, so pass its path:
--   psql "$SUPABASE_DB_URL" -v seed=supabase/migrations/20261225100000_os_track_seed.sql \
--        -f scripts/test_os_track.sql
--
-- Creates two users and their rows inside a transaction and ROLLS BACK.
-- Fails (ON_ERROR_STOP) if any assertion does not hold.
-- Concurrency (the lock really makes writers wait, and no deadlock with
-- nova_confirm_knowledge_level) needs two sessions: backend/tests/test_os_track_local_stack.py.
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

-- Whether this session holds the plan lock of p_user (the bigint advisory lock of
-- apply_study_plan: classid = high 32 bits, objid = low 32 bits).
CREATE FUNCTION pg_temp.holds_plan_lock(p_user uuid) RETURNS boolean
LANGUAGE sql AS $$
    SELECT EXISTS (
        SELECT 1 FROM pg_locks l,
             LATERAL (SELECT hashtextextended('apply_study_plan:' || p_user::text, 0) AS k) h
        WHERE l.locktype = 'advisory' AND l.pid = pg_backend_pid() AND l.granted AND l.objsubid = 1
          AND l.classid::bigint = ((h.k >> 32) & 4294967295) AND l.objid::bigint = (h.k & 4294967295)
    )
$$;

CREATE FUNCTION pg_temp.os_snapshot() RETURNS text
LANGUAGE sql AS $$
    SELECT md5(
        (SELECT string_agg(t::text, '|' ORDER BY t.id) FROM public.study_topics t WHERE t.track = 'os')
        || (SELECT string_agg(p::text, '|' ORDER BY p.topic_id, p.prereq_id) FROM public.study_topic_prereqs p
            WHERE p.topic_id IN (SELECT id FROM public.study_topics WHERE track = 'os'))
        || (SELECT string_agg(r::text, '|' ORDER BY r.id) FROM public.study_resources r
            WHERE r.study_topic_id IN (SELECT id FROM public.study_topics WHERE track = 'os'))
    )
$$;

-- ---- the seed ---------------------------------------------------------------
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track = 'os') = 18, '18 os topics');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track = 'os'
    AND scope = 'base' AND is_active AND campus_id IS NULL AND user_id IS NULL) = 18, 'all base and active');
SELECT pg_temp.ok((SELECT count(*) FILTER (WHERE stage = 'foundation') = 12
    AND count(*) FILTER (WHERE stage = 'interview') = 6 FROM public.study_topics WHERE track = 'os'),
    '12 foundation and 6 interview topics');
-- Soft weeks, counted from student_tracks.started_on: F1-F5 1, F6-F9 2, F10-F12 3, I1-I3 4, I4-I6 5.
SELECT pg_temp.ok((SELECT string_agg(target_week::text, ',' ORDER BY sort_order)
    FROM public.study_topics WHERE track = 'os') = '1,1,1,1,1,2,2,2,2,3,3,3,4,4,4,5,5,5',
    'every topic has its soft week');
SELECT pg_temp.ok(NOT EXISTS (
    SELECT 1 FROM public.study_topic_prereqs p
    JOIN public.study_topics t ON t.id = p.topic_id JOIN public.study_topics f ON f.id = p.prereq_id
    WHERE t.track = 'os' AND f.target_week > t.target_week),
    'no topic is in an earlier week than a prerequisite');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_resources r JOIN public.study_topics t
    ON t.id = r.study_topic_id WHERE t.track = 'os' AND r.is_active AND r.url LIKE 'https://%') = 36,
    'a primary and a backup https link per topic');
SELECT pg_temp.ok(NOT EXISTS (
    SELECT 1 FROM public.study_topics t WHERE t.track = 'os' AND t.stage = 'interview'
      AND NOT EXISTS (SELECT 1 FROM public.study_topic_prereqs p JOIN public.study_topics f ON f.id = p.prereq_id
                      WHERE p.topic_id = t.id AND f.stage = 'foundation')),
    'every interview topic has a foundation prerequisite');
-- No cycles: every topic reaches a topic without prerequisites in at most 18 steps.
SELECT pg_temp.ok(NOT EXISTS (
    WITH RECURSIVE walk(start_id, at_id, depth) AS (
        SELECT p.topic_id, p.prereq_id, 1 FROM public.study_topic_prereqs p
        JOIN public.study_topics t ON t.id = p.topic_id WHERE t.track = 'os'
        UNION ALL
        SELECT w.start_id, p.prereq_id, w.depth + 1 FROM walk w
        JOIN public.study_topic_prereqs p ON p.topic_id = w.at_id WHERE w.depth < 20
    ) SELECT 1 FROM walk WHERE at_id = start_id OR depth >= 20), 'no prerequisite cycle');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_tracks WHERE track = 'os')
    AND NOT EXISTS (SELECT 1 FROM public.student_knowledge WHERE track = 'os'),
    'the seed starts no track and sets no level');

-- ---- fixtures -----------------------------------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000005aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'os-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000005bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'os-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000005aa', 'os-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000005bb', 'os-b@example.test');
INSERT INTO public.nova_why_log (id, user_id, entry_type, reasoning_summary) VALUES
    ('aaaaaaaa-1111-0000-0000-0000000005aa', 'aaaaaaaa-0000-0000-0000-0000000005aa', 'one_off_override', 'test');

-- ---- the lock on student_knowledge writes ---------------------------------------
-- Checked first, while this transaction holds no plan lock yet.
SELECT pg_temp.ok(NOT pg_temp.holds_plan_lock('aaaaaaaa-0000-0000-0000-0000000005aa'), 'no lock for A yet');
SELECT pg_temp.ok(NOT pg_temp.holds_plan_lock('bbbbbbbb-0000-0000-0000-0000000005bb'), 'no lock for B yet');

-- B's level, written by the service role (no signed-in user): the row trigger takes B's lock.
SET LOCAL ROLE service_role;
INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000005bb', 'os', 'comfortable');
RESET ROLE;
SELECT pg_temp.ok(pg_temp.holds_plan_lock('bbbbbbbb-0000-0000-0000-0000000005bb'), 'a service-role write takes the lock');
SELECT pg_temp.ok(NOT pg_temp.holds_plan_lock('aaaaaaaa-0000-0000-0000-0000000005aa'), '... only of its own student');

-- A, signed in, through RLS: starts the track, saves a level, finishes a topic with proof.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000005aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000005aa', true);
INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000005aa', 'os', 'learning');
SELECT pg_temp.ok(pg_temp.holds_plan_lock('aaaaaaaa-0000-0000-0000-0000000005aa'), 'an app write takes the lock');
SELECT pg_temp.expect_error($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000005bb', 'dbms', 'learning')$$, '42501');
INSERT INTO public.student_tracks (user_id, track, started_on)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000005aa', 'os', current_date);
SELECT pg_temp.expect_error($$INSERT INTO public.student_tracks (user_id, track, started_on)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000005bb', 'os', current_date)$$, '42501');
UPDATE public.student_tracks SET paused_at = now() WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa' AND track = 'os';
UPDATE public.student_tracks SET paused_at = NULL WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa' AND track = 'os';
INSERT INTO public.study_progress (user_id, study_topic_id, status, proof_url, proof_note)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000005aa', 'b05e0000-0000-4000-8000-000000001001', 'done',
            'https://example.test/notes', 'My notes');
SELECT pg_temp.expect_error($$INSERT INTO public.study_progress (user_id, study_topic_id, status, proof_url)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000005aa', 'b05e0000-0000-4000-8000-000000001002', 'done',
            'http://example.test/notes')$$, '23514');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', '{}', true)$$, '42501');
-- A student cannot change the seed.
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track = 'os') = 18, 'A reads the topics');
UPDATE public.study_topics SET name = 'changed' WHERE track = 'os';
SELECT pg_temp.expect_error($$DELETE FROM public.study_resources$$, '42501');
RESET ROLE;
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_topics WHERE track = 'os' AND name = 'changed'),
    'a student cannot rename a base topic');
SELECT pg_temp.ok((SELECT paused_at IS NULL FROM public.student_tracks
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa' AND track = 'os'), 'pause then resume keeps the row');

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true), set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', '{}', true)$$, '42501');
RESET ROLE;

-- ---- running the seed again changes nothing and keeps progress --------------------
CREATE TEMP TABLE before_seed AS SELECT pg_temp.os_snapshot() AS snap;
\i :seed
SELECT pg_temp.ok((SELECT snap FROM before_seed) = pg_temp.os_snapshot(), 'the second run changes nothing');
-- Even a topic changed since the first run is not overwritten.
UPDATE public.study_topics SET est_minutes = 99 WHERE id = 'b05e0000-0000-4000-8000-000000001002';
\i :seed
SELECT pg_temp.ok((SELECT est_minutes FROM public.study_topics WHERE id = 'b05e0000-0000-4000-8000-000000001002') = 99,
    'an existing row is never overwritten');
SELECT pg_temp.ok((SELECT status = 'done' AND proof_url = 'https://example.test/notes' AND proof_note = 'My notes'
    FROM public.study_progress WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa'
      AND study_topic_id = 'b05e0000-0000-4000-8000-000000001001'), 'progress and proof are kept');
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa'
    AND track = 'os') = 'learning', 'the level is kept');

-- ---- apply_study_plan_checked ----------------------------------------------------
-- As the backend: the service role.
SET LOCAL ROLE service_role;
CREATE TEMP TABLE plan_task AS SELECT jsonb_build_array(jsonb_build_object(
    'id', 'aaaaaaaa-3333-0000-0000-0000000005aa', 'planned_for', current_date + 1,
    'title', 'Processes', 'topic', 'Operating Systems', 'timer_seconds', 1800,
    'study_topic_id', 'b05e0000-0000-4000-8000-000000001002')) AS tasks;
RESET ROLE;
GRANT SELECT ON plan_task TO service_role;
SET LOCAL ROLE service_role;

SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, (SELECT tasks FROM plan_task), 'aaaaaaaa-1111-0000-0000-0000000005aa',
    '{"os": "comfortable"}')$$, 'SP003');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, (SELECT tasks FROM plan_task), 'aaaaaaaa-1111-0000-0000-0000000005aa',
    '{"os": null}')$$, 'SP003');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, (SELECT tasks FROM plan_task), 'aaaaaaaa-1111-0000-0000-0000000005aa',
    '{"os": "learning", "dbms": "learning"}')$$, 'SP003');
-- Another student's level is not this student's level.
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('bbbbbbbb-0000-0000-0000-0000000005bb',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa',
    '{"os": "learning"}', true)$$, 'SP003');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', '[]', true)$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', '{"os": "expert"}', true)$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', '{"os": 1}', true)$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', NULL, true)$$, '22004');
RESET ROLE;
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.tasks WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa'),
    'a refused plan applies nothing');

SET LOCAL ROLE service_role;
SELECT pg_temp.ok((public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, (SELECT tasks FROM plan_task), 'aaaaaaaa-1111-0000-0000-0000000005aa',
    '{"os": "learning", "dbms": null}') ->> 'added')::int = 1, 'matching levels: the plan is applied');
-- apply_study_plan's own errors come through unchanged.
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan_checked('aaaaaaaa-0000-0000-0000-0000000005aa',
    current_date, current_date + 6, '[]', 'aaaaaaaa-1111-0000-0000-0000000005aa', '{}')$$, '22023');
RESET ROLE;
SELECT pg_temp.ok((SELECT origin = 'nova' AND status = 'pending' FROM public.tasks
    WHERE id = 'aaaaaaaa-3333-0000-0000-0000000005aa'), 'the task was written by apply_study_plan');
SELECT pg_temp.ok((SELECT count(*) FROM pg_proc WHERE proname = 'apply_study_plan'
    AND pronamespace = 'public'::regnamespace) = 1, 'apply_study_plan still has one definition');

-- ---- nova_confirm_knowledge_level still works with the lock trigger -------------------
INSERT INTO public.nova_unconfirmed_proposals (id, user_id, turn_id, proposal_type, payload, proposed_summary) VALUES
    ('aaaaaaaa-4444-0000-0000-0000000005aa', 'aaaaaaaa-0000-0000-0000-0000000005aa', gen_random_uuid(),
     'knowledge_level', '{"track": "os", "level": "comfortable"}', 'You are comfortable with OS');
SET LOCAL ROLE service_role;
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000005aa',
    'aaaaaaaa-4444-0000-0000-0000000005aa') = 'confirmed', 'confirming a level still works');
RESET ROLE;
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000005aa'
    AND track = 'os') = 'comfortable', 'the confirmed level is saved');

SELECT 'os track: OK' AS result;
ROLLBACK;
