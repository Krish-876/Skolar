-- ============================================================
-- Study tables, RLS and apply_study_plan
-- (20261222120000_study_topics_and_apply_study_plan.sql).
--
-- HOW TO RUN (against a local/dev DB, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_study_schema.sql
--
-- Creates two campuses, two users and their data inside a transaction and
-- ROLLS BACK. Fails (ON_ERROR_STOP) if any assertion does not hold.
--
-- Ids: users a.../b..., campuses ca.../cb..., topics 1..., tasks 2...
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

-- ---- helpers ------------------------------------------------------------
-- Runs a statement that must fail with the given SQLSTATE. The inner block is
-- a subtransaction, so whatever the statement did is rolled back.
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

-- Rows a statement affected.
CREATE FUNCTION pg_temp.affected(p_sql text) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE n integer;
BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;

CREATE FUNCTION pg_temp.tid(n integer) RETURNS uuid LANGUAGE sql AS
$$ SELECT ('20000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;

-- One element of p_tasks; p_extra overrides or adds keys.
CREATE FUNCTION pg_temp.item(n integer, p_day integer, p_extra jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql AS
$$ SELECT jsonb_build_object('id', pg_temp.tid(n), 'planned_for', CURRENT_DATE + p_day,
                             'title', 'task ' || n, 'topic', 'maths', 'timer_seconds', 1500) || p_extra $$;

-- apply_study_plan for user A with p_today = today and A's why_log.
CREATE FUNCTION pg_temp.apply(p_tasks jsonb, p_allow_empty boolean DEFAULT false) RETURNS jsonb LANGUAGE sql AS
$$ SELECT public.apply_study_plan('aaaaaaaa-0000-0000-0000-00000000000a', CURRENT_DATE, CURRENT_DATE + 13,
                                  p_tasks, 'aaaaaaaa-1111-0000-0000-00000000000a', p_allow_empty) $$;

-- Every row of both users including its physical location, so even a no-op
-- UPDATE shows up as a change.
CREATE FUNCTION pg_temp.snapshot() RETURNS text LANGUAGE sql AS
$$ SELECT coalesce(string_agg(t.ctid::text || t::text, E'\n' ORDER BY t.id), '') FROM public.tasks t
   WHERE user_id IN ('aaaaaaaa-0000-0000-0000-00000000000a', 'bbbbbbbb-0000-0000-0000-00000000000b') $$;

CREATE FUNCTION pg_temp.seed_task(
    n integer, p_day integer, p_origin text DEFAULT 'nova', p_status text DEFAULT 'pending',
    p_user uuid DEFAULT 'aaaaaaaa-0000-0000-0000-00000000000a'
) RETURNS void LANGUAGE sql AS
$$ INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds,
                             priority, reason, origin, status, completed_at)
   VALUES (pg_temp.tid(n), p_user, CURRENT_DATE + p_day, CURRENT_DATE + p_day, 'maths', 'task ' || n, 1500,
           1, 'Planned by Nova', p_origin, p_status, CASE WHEN p_status = 'done' THEN now() END) $$;

-- ---- fixtures -----------------------------------------------------------
INSERT INTO public.institutions (id, name, short_name)
VALUES ('cccccccc-0000-0000-0000-000000000000', 'Study Test Institute', 'study-test-inst');
INSERT INTO public.campuses (id, institution_id, name, short_name) VALUES
    ('ca000000-0000-0000-0000-00000000000a', 'cccccccc-0000-0000-0000-000000000000', 'Campus A', 'study-test-a'),
    ('cb000000-0000-0000-0000-00000000000b', 'cccccccc-0000-0000-0000-000000000000', 'Campus B', 'study-test-b');

INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'study-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'study-b@example.test');
INSERT INTO public.users (id, email, campus_id) VALUES
    ('aaaaaaaa-0000-0000-0000-00000000000a', 'study-a@example.test', 'ca000000-0000-0000-0000-00000000000a'),
    ('bbbbbbbb-0000-0000-0000-00000000000b', 'study-b@example.test', 'cb000000-0000-0000-0000-00000000000b');

INSERT INTO public.nova_why_log (id, user_id, entry_type, reasoning_summary) VALUES
    ('aaaaaaaa-1111-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-00000000000a', 'one_off_override', 'test'),
    ('bbbbbbbb-1111-0000-0000-00000000000b', 'bbbbbbbb-0000-0000-0000-00000000000b', 'one_off_override', 'test');

INSERT INTO public.subjects (id, institution_id, name, academic_year)
VALUES ('5ab00000-0000-0000-0000-000000000000', 'cccccccc-0000-0000-0000-000000000000', 'Study Test Subject', 1);
INSERT INTO public.custom_subjects (id, institution_id, course_code, name)
VALUES ('c5000000-0000-0000-0000-000000000000', 'cccccccc-0000-0000-0000-000000000000', 'STUDY-TEST', 'Custom');
INSERT INTO public.user_subjects (id, user_id, subject_id, semester) VALUES
    ('a5000000-0000-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-00000000000a', '5ab00000-0000-0000-0000-000000000000', 'test'),
    ('b5000000-0000-0000-0000-00000000000b', 'bbbbbbbb-0000-0000-0000-00000000000b', '5ab00000-0000-0000-0000-000000000000', 'test');

-- Week starts Monday for A, so a 14-day plan always spans several weeks.
INSERT INTO public.nova_config (user_id, key, value)
VALUES ('aaaaaaaa-0000-0000-0000-00000000000a', 'week_start_day', '1');

-- 1 base, 2 base inactive, 3 campus A, 4 campus B, 5 student A, 6 student B,
-- 8 campus A inactive
INSERT INTO public.study_topics (id, scope, campus_id, user_id, track, name, est_minutes, is_active)
SELECT ('10000000-0000-0000-0000-00000000000' || n)::uuid, scope, campus_id::uuid, user_id::uuid,
       'study-test', 'topic ' || n, 60, active
FROM (VALUES
    (1, 'base', NULL, NULL, true),
    (2, 'base', NULL, NULL, false),
    (3, 'college', 'ca000000-0000-0000-0000-00000000000a', NULL, true),
    (4, 'college', 'cb000000-0000-0000-0000-00000000000b', NULL, true),
    (5, 'student', NULL, 'aaaaaaaa-0000-0000-0000-00000000000a', true),
    (6, 'student', NULL, 'bbbbbbbb-0000-0000-0000-00000000000b', true),
    (8, 'college', 'ca000000-0000-0000-0000-00000000000a', NULL, false)
) AS v(n, scope, campus_id, user_id, active);

-- topic N requires topic 1 (and 1 requires 3).
INSERT INTO public.study_topic_prereqs (topic_id, prereq_id)
SELECT id, '10000000-0000-0000-0000-000000000001' FROM public.study_topics
WHERE track = 'study-test' AND id <> '10000000-0000-0000-0000-000000000001';
INSERT INTO public.study_resources (study_topic_id, title, url, kind)
SELECT id, 'res ' || name, 'https://example.test/r', 'primary' FROM public.study_topics WHERE track = 'study-test';
INSERT INTO public.study_resources (study_topic_id, title, url, kind, is_active)
VALUES ('10000000-0000-0000-0000-000000000001', 'retired', 'https://example.test/old', 'backup', false);
INSERT INTO public.study_progress (user_id, study_topic_id) VALUES
    ('bbbbbbbb-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-000000000001'),
    ('bbbbbbbb-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-000000000006'),
    ('aaaaaaaa-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-000000000004');  -- unreadable to A

-- ---- 1. table constraints -----------------------------------------------
SELECT pg_temp.expect_error(format(
    'INSERT INTO public.study_topics (scope, campus_id, user_id, subject_id, custom_subject_id, track, name, est_minutes, counter_total, exam_type)
     VALUES (%s)', v), '23514')
FROM (VALUES
    ($v$'base', 'ca000000-0000-0000-0000-00000000000a', NULL, NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'base', NULL, 'aaaaaaaa-0000-0000-0000-00000000000a', NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'college', NULL, NULL, NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'college', 'ca000000-0000-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-00000000000a', NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'student', NULL, NULL, NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'student', 'ca000000-0000-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-00000000000a', NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'other', NULL, NULL, NULL, NULL, 't', 'n', 1, NULL, NULL$v$),
    ($v$'base', NULL, NULL, '5ab00000-0000-0000-0000-000000000000', 'c5000000-0000-0000-0000-000000000000', NULL, 'n', 1, NULL, NULL$v$),
    ($v$'base', NULL, NULL, NULL, NULL, NULL, 'n', 1, NULL, NULL$v$),
    ($v$'base', NULL, NULL, NULL, NULL, 't', 'n', 0, NULL, NULL$v$),
    ($v$'base', NULL, NULL, NULL, NULL, 't', 'n', 1, 0, NULL$v$),
    ($v$'base', NULL, NULL, NULL, NULL, 't', 'n', 1, NULL, 'final'$v$)
) AS bad(v);

SELECT pg_temp.expect_error($$INSERT INTO public.study_topic_prereqs VALUES
    ('10000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.study_topic_prereqs VALUES
    ('10000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001')$$, '23505');
SELECT pg_temp.expect_error($$INSERT INTO public.study_resources (study_topic_id, title, url, kind)
    VALUES ('10000000-0000-0000-0000-000000000001', 't', 'http://example.test', 'primary')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.study_resources (study_topic_id, title, url, kind)
    VALUES ('10000000-0000-0000-0000-000000000001', 't', 'https://example.test', 'other')$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_progress SET counter_done = -1$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_progress SET status = 'skipped'$$, '23514');

-- ---- 2. schema rules ----------------------------------------------------
SELECT pg_temp.ok(bool_and(c.relrowsecurity), 'RLS enabled on every new table')
FROM pg_class c WHERE c.oid IN ('public.study_topics'::regclass, 'public.study_topic_prereqs'::regclass,
                                'public.study_resources'::regclass, 'public.study_progress'::regclass);

SELECT pg_temp.ok(count(*) = 0, 'every auth.uid() in the new policies is wrapped in (select ...)')
FROM pg_policies
WHERE schemaname = 'public' AND tablename LIKE 'study\_%' AND tablename <> 'study_plans'
  AND (SELECT count(*) FROM regexp_matches(coalesce(qual, '') || coalesce(with_check, ''), 'uid\(\)', 'g'))
      <> (SELECT count(*) FROM regexp_matches(coalesce(qual, '') || coalesce(with_check, ''), 'SELECT (auth\.)?uid\(\)', 'g'));

-- Every foreign key of the new tables / columns leads some index.
SELECT pg_temp.ok(count(*) = 0, 'unindexed foreign key: ' || coalesce(string_agg(c.conname, ', '), ''))
FROM pg_constraint c
WHERE c.contype = 'f'
  AND (c.conrelid IN ('public.study_topics'::regclass, 'public.study_topic_prereqs'::regclass,
                      'public.study_resources'::regclass, 'public.study_progress'::regclass)
       OR c.conname = 'tasks_study_topic_id_fkey')
  AND NOT EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.conrelid AND i.indkey[0] = c.conkey[1]);

SELECT pg_temp.ok(
    NOT has_function_privilege('anon', f, 'execute') AND NOT has_function_privilege('authenticated', f, 'execute')
    AND has_function_privilege('service_role', f, 'execute'), 'apply_study_plan is service_role only')
FROM (SELECT 'public.apply_study_plan(uuid,date,date,jsonb,uuid,boolean)'::regprocedure AS f) x;
SELECT pg_temp.ok(prosecdef AND proconfig @> ARRAY['search_path=public, pg_temp'], 'definer with fixed search_path')
FROM pg_proc WHERE proname = 'apply_study_plan';

-- ---- 3. RLS: user A (campus A) ------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-00000000000a","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-00000000000a', true);

SELECT pg_temp.ok(string_agg(right(id::text, 1), '' ORDER BY id) = '135', 'A reads base, campus A, own')
FROM public.study_topics WHERE track = 'study-test';
SELECT pg_temp.ok(string_agg(right(topic_id::text, 1), '' ORDER BY topic_id) = '35', 'A prereqs follow topic_id')
FROM public.study_topic_prereqs;
SELECT pg_temp.ok(string_agg(right(study_topic_id::text, 1), '' ORDER BY study_topic_id) = '135', 'A resources')
FROM public.study_resources;
SELECT pg_temp.ok(count(*) = 0, 'A sees neither B progress nor own progress on an unreadable topic')
FROM public.study_progress;

-- topics: own student rows only
INSERT INTO public.study_topics (id, scope, user_id, track, name, est_minutes)
VALUES ('10000000-0000-0000-0000-000000000007', 'student', 'aaaaaaaa-0000-0000-0000-00000000000a', 'mine', 'n', 5);
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.study_topics SET name = 'edited'
    WHERE id = '10000000-0000-0000-0000-000000000007'$$) = 1, 'A updates own topic');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.study_topics
    WHERE id = '10000000-0000-0000-0000-000000000007'$$) = 1, 'A deletes own topic');
SELECT pg_temp.ok(pg_temp.affected(format('%s WHERE id = %L', stmt, '10000000-0000-0000-0000-00000000000' || n)) = 0,
                  stmt || ' must not reach topic ' || n)
FROM unnest(ARRAY[1, 2, 3, 4, 6, 8]) n,
     unnest(ARRAY[$$UPDATE public.study_topics SET name = 'hijack'$$, 'DELETE FROM public.study_topics']) stmt;
SELECT pg_temp.expect_error(format(
    'INSERT INTO public.study_topics (scope, campus_id, user_id, track, name, est_minutes) VALUES (%s, %L, %L, 1)',
    v, 't', 'n'), '42501')
FROM (VALUES
    ($v$'base', NULL, NULL$v$),
    ($v$'college', 'ca000000-0000-0000-0000-00000000000a', NULL$v$),
    ($v$'student', NULL, 'bbbbbbbb-0000-0000-0000-00000000000b'$v$)
) AS bad(v);
SELECT pg_temp.expect_error($$UPDATE public.study_topics SET scope = 'base', user_id = NULL
    WHERE id = '10000000-0000-0000-0000-000000000005'$$, '42501');

-- prereqs and resources: no writes at all
SELECT pg_temp.expect_error(s, '42501') FROM unnest(ARRAY[
    $$INSERT INTO public.study_topic_prereqs VALUES ('10000000-0000-0000-0000-000000000005', '10000000-0000-0000-0000-000000000003')$$,
    $$UPDATE public.study_topic_prereqs SET prereq_id = prereq_id$$,
    $$DELETE FROM public.study_topic_prereqs$$,
    $$INSERT INTO public.study_resources (study_topic_id, title, url, kind) VALUES ('10000000-0000-0000-0000-000000000005', 't', 'https://x.test', 'primary')$$,
    $$UPDATE public.study_resources SET title = 'x'$$,
    $$DELETE FROM public.study_resources$$
]) s;

-- progress: own rows, readable topics
INSERT INTO public.study_progress (user_id, study_topic_id)
SELECT 'aaaaaaaa-0000-0000-0000-00000000000a', ('10000000-0000-0000-0000-00000000000' || n)::uuid
FROM unnest(ARRAY[1, 3, 5]) n;
SELECT pg_temp.expect_error(format(
    'INSERT INTO public.study_progress (user_id, study_topic_id) VALUES (%L, %L)',
    'aaaaaaaa-0000-0000-0000-00000000000a', '10000000-0000-0000-0000-00000000000' || n), '42501')
FROM unnest(ARRAY[2, 6, 8]) n;
SELECT pg_temp.expect_error($$INSERT INTO public.study_progress (user_id, study_topic_id)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000000b', '10000000-0000-0000-0000-000000000003')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.study_progress SET study_topic_id = '10000000-0000-0000-0000-000000000006'
    WHERE study_topic_id = '10000000-0000-0000-0000-000000000005'$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.study_progress SET status = 'done'$$) = 3, 'A updates 3 own rows');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.study_progress$$) = 3, 'A deletes only own readable rows');

-- tasks stay read-only for clients, including the new columns
SELECT pg_temp.expect_error($$UPDATE public.tasks SET origin = 'nova'$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan(
    'aaaaaaaa-0000-0000-0000-00000000000a', CURRENT_DATE, CURRENT_DATE, '[]',
    'aaaaaaaa-1111-0000-0000-00000000000a')$$, '42501');

-- ---- 4. RLS: user B (campus B), then anon -------------------------------
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-00000000000b","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-00000000000b', true);
SELECT pg_temp.ok(string_agg(right(id::text, 1), '' ORDER BY id) = '146', 'B reads base, campus B, own')
FROM public.study_topics WHERE track = 'study-test';
SELECT pg_temp.ok(string_agg(right(study_topic_id::text, 1), '' ORDER BY study_topic_id) = '16', 'B reads own progress')
FROM public.study_progress;

SET LOCAL ROLE anon;
SELECT pg_temp.expect_error('SELECT 1 FROM public.' || t, '42501')
FROM unnest(ARRAY['study_topics', 'study_topic_prereqs', 'study_resources', 'study_progress']) t;
RESET ROLE;

-- ---- 5. add_task rows are 'student' -------------------------------------
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-00000000000a","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-00000000000a', true);
SELECT pg_temp.ok((public.add_task('mine', 'maths', CURRENT_DATE + 2, 1500, pg_temp.tid(900))).origin = 'student',
                  'add_task labels nothing, so the default applies');

-- ---- 6. apply_study_plan: argument checks -------------------------------
CREATE TEMP TABLE before_checks AS SELECT pg_temp.snapshot() AS s;
SELECT pg_temp.expect_error(format(
    'SELECT public.apply_study_plan(%L, CURRENT_DATE + %s, CURRENT_DATE + %s, %L, %L)',
    'aaaaaaaa-0000-0000-0000-00000000000a', t, u, '[]', 'aaaaaaaa-1111-0000-0000-00000000000a'), '22023')
FROM (VALUES (2, 5), (-2, 5), (0, -1), (0, 14)) AS v(t, u);
SELECT public.apply_study_plan('aaaaaaaa-0000-0000-0000-00000000000a', CURRENT_DATE + t, CURRENT_DATE + t + 13,
                               '[]', 'aaaaaaaa-1111-0000-0000-00000000000a', true)
FROM (VALUES (-1), (1)) AS v(t);  -- one day either side is accepted

SELECT pg_temp.expect_error($$SELECT pg_temp.apply('{}')$$, '22023');
SELECT pg_temp.expect_error($$SELECT pg_temp.apply(NULL)$$, '22004');
SELECT pg_temp.expect_error(format('SELECT pg_temp.apply(%L, %s)', '[]', flag), '22023')
FROM unnest(ARRAY['false', 'NULL']) flag;
SELECT pg_temp.expect_error($$SELECT pg_temp.apply((SELECT jsonb_agg(pg_temp.item(n, 1)) FROM generate_series(1, 101) n))$$, '54000');
SELECT pg_temp.expect_error(format('SELECT pg_temp.apply(%L)', jsonb_build_array(v)), c)
FROM (VALUES
    (pg_temp.item(1, 1) - 'id', '22004'),
    (pg_temp.item(1, 1) - 'planned_for', '22004'),
    (pg_temp.item(1, 1, '{"title": "  "}'), '22004'),
    (pg_temp.item(1, 1, '{"topic": ""}'), '22004'),
    (pg_temp.item(1, 1) - 'timer_seconds', '22004'),
    (pg_temp.item(1, -1), '22023'),
    (pg_temp.item(1, 14), '22023'),
    (pg_temp.item(1, 1, '{"timer_seconds": 59}'), '22003'),
    (pg_temp.item(1, 1, '{"timer_seconds": 86401}'), '22003'),
    (pg_temp.item(1, 1, '{"priority": 0}'), '22003'),
    (pg_temp.item(1, 1, '{"user_subject_id": "b5000000-0000-0000-0000-00000000000b"}'), '42501'),
    (pg_temp.item(1, 1, '{"study_topic_id": "10000000-0000-0000-0000-000000000002"}'), '42501'),
    (pg_temp.item(1, 1, '{"study_topic_id": "10000000-0000-0000-0000-000000000004"}'), '42501'),
    (pg_temp.item(1, 1, '{"study_topic_id": "10000000-0000-0000-0000-000000000006"}'), '42501'),
    (pg_temp.item(1, 1, '{"study_topic_id": "10000000-0000-0000-0000-000000000008"}'), '42501')
) AS bad(v, c);
SELECT pg_temp.expect_error($$SELECT pg_temp.apply(jsonb_build_array(pg_temp.item(1, 1), pg_temp.item(1, 2)))$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan('aaaaaaaa-0000-0000-0000-00000000000a',
    CURRENT_DATE, CURRENT_DATE, '[]', 'bbbbbbbb-1111-0000-0000-00000000000b', true)$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.apply_study_plan('dddddddd-0000-0000-0000-00000000000d',
    CURRENT_DATE, CURRENT_DATE, '[]', 'aaaaaaaa-1111-0000-0000-00000000000a', true)$$, '42501');
SELECT pg_temp.ok((SELECT s FROM before_checks) = pg_temp.snapshot(), 'rejected calls wrote nothing');

-- focus floor comes from nova_config, as in add_task
SAVEPOINT floor;
INSERT INTO public.nova_config (user_id, key, value)
VALUES ('aaaaaaaa-0000-0000-0000-00000000000a', 'focus_min_duration_seconds', '600');
SELECT pg_temp.expect_error($$SELECT pg_temp.apply(jsonb_build_array(pg_temp.item(1, 1, '{"timer_seconds": 599}')))$$, '22003');
SELECT pg_temp.ok((pg_temp.apply(jsonb_build_array(pg_temp.item(1, 1, '{"timer_seconds": 600}'))) ->> 'added')::int = 1,
                  'the floor itself is accepted');
ROLLBACK TO floor;

-- ---- 7. apply_study_plan: the plan rules --------------------------------
SELECT pg_temp.seed_task(n, d, o, s) FROM (VALUES
    (10, 0, 'nova', 'pending'),       -- today, listed with other content
    (11, 0, 'nova', 'pending'),       -- today, not listed
    (12, 0, 'nova', 'done'),          -- today, finished, listed -> skipped
    (20, 3, 'nova', 'pending'),       -- future, listed and changed
    (21, 1, 'nova', 'pending'),       -- tomorrow, not listed -> dropped
    (22, 13, 'nova', 'pending'),      -- p_until, not listed -> dropped
    (23, 14, 'nova', 'pending'),      -- beyond p_until -> kept
    (24, 4, 'student', 'pending'),    -- student, not listed -> kept
    (30, -3, 'nova', 'pending'),      -- overdue, listed -> moved
    (31, -7, 'nova', 'pending'),      -- exactly 7 days, not listed -> pending
    (32, -8, 'nova', 'pending'),      -- over 7 days, not listed -> missed
    (33, -9, 'student', 'pending'),   -- old student task -> untouched
    (34, -9, 'nova', 'done'),         -- old finished task -> untouched
    (40, 2, 'nova', 'done'),
    (41, 2, 'nova', 'missed'),
    (42, 2, 'nova', 'dropped'),
    (43, 2, 'student', 'pending'),
    (44, 2, 'student', 'done')
) AS v(n, d, o, s);
SELECT pg_temp.seed_task(50, 2, 'nova', 'pending', 'bbbbbbbb-0000-0000-0000-00000000000b');
SELECT pg_temp.seed_task(51, 2, 'nova', 'done', 'bbbbbbbb-0000-0000-0000-00000000000b');

-- Collisions, each after valid work, so the failure is halfway through: a new
-- row has been inserted and an existing one updated by the time it happens.
CREATE TEMP TABLE before_plan AS SELECT pg_temp.snapshot() AS s;
SELECT pg_temp.expect_error(format(
    'SELECT pg_temp.apply(jsonb_build_array(pg_temp.item(100, 1), pg_temp.item(20, 5), pg_temp.item(%s, 2)))', n), c)
FROM (VALUES (24, '42501'), (43, '42501'), (44, '42501'), (900, '42501'), (33, '42501'), (50, '42501'),
             (51, '42501'), (41, 'TK002'), (42, 'TK003')) AS v(n, c);
SELECT pg_temp.ok((SELECT s FROM before_plan) = pg_temp.snapshot(), 'a failure halfway changes nothing');

CREATE TEMP TABLE plan AS SELECT jsonb_build_array(
    pg_temp.item(10, 5, '{"title": "changed"}'),
    pg_temp.item(20, 5, '{"title": "changed", "user_subject_id": "a5000000-0000-0000-0000-00000000000a",
                          "study_topic_id": "10000000-0000-0000-0000-000000000003"}'),
    pg_temp.item(30, 2),
    pg_temp.item(12, 0),                                                     -- done -> skipped
    pg_temp.item(40, 6, '{"title": "changed"}'),                             -- done -> skipped
    pg_temp.item(100, 0),                                                    -- new, today
    pg_temp.item(101, 1, '{"study_topic_id": "10000000-0000-0000-0000-000000000001"}'),
    pg_temp.item(102, 8, '{"study_topic_id": "10000000-0000-0000-0000-000000000005"}'),
    pg_temp.item(103, 13, '{"priority": 3, "reason": "because"}')
) AS p;
CREATE TEMP TABLE today_before AS
    SELECT id, ctid::text || t::text AS r FROM public.tasks t WHERE id IN (pg_temp.tid(10), pg_temp.tid(11));
CREATE TEMP TABLE done_before AS
    SELECT id, ctid::text || t::text AS r FROM public.tasks t WHERE id IN (pg_temp.tid(12), pg_temp.tid(40));
CREATE TEMP TABLE result AS SELECT pg_temp.apply((SELECT p FROM plan)) AS r;

SELECT pg_temp.ok(
    (r ->> 'added')::int = 4 AND (r ->> 'updated')::int = 2 AND (r ->> 'dropped')::int = 2 AND (r ->> 'missed')::int = 1,
    'counts: ' || r::text) FROM result;
SELECT pg_temp.ok(
    r -> 'added_ids' = to_jsonb(ARRAY[pg_temp.tid(100), pg_temp.tid(101), pg_temp.tid(102), pg_temp.tid(103)])
    AND r -> 'updated_ids' = to_jsonb(ARRAY[pg_temp.tid(20), pg_temp.tid(30)])
    AND r -> 'dropped_ids' @> to_jsonb(ARRAY[pg_temp.tid(21), pg_temp.tid(22)])
    AND r -> 'missed_ids' = to_jsonb(ARRAY[pg_temp.tid(32)]),
    'ids: ' || r::text) FROM result;

SELECT pg_temp.ok(
    (r ->> 'skipped')::int = 2 AND r -> 'skipped_ids' = to_jsonb(ARRAY[pg_temp.tid(12), pg_temp.tid(40)]),
    'skipped: ' || r::text) FROM result;
SELECT pg_temp.ok(count(*) = 2, 'finished tasks are unchanged')
FROM public.tasks t JOIN done_before b ON b.id = t.id AND b.r = t.ctid::text || t::text;
SELECT pg_temp.ok(count(*) = 2, 'existing tasks for today are unchanged')
FROM public.tasks t JOIN today_before b ON b.id = t.id AND b.r = t.ctid::text || t::text;
SELECT pg_temp.ok(status = 'pending' AND origin = 'nova' AND planned_for = CURRENT_DATE, 'added for today')
FROM public.tasks WHERE id = pg_temp.tid(100);
SELECT pg_temp.ok(
    title = 'changed' AND planned_for = CURRENT_DATE + 5 AND reschedule_count = 0 AND origin = 'nova'
    AND user_subject_id = 'a5000000-0000-0000-0000-00000000000a'
    AND study_topic_id = '10000000-0000-0000-0000-000000000003'
    AND why_log_id = 'aaaaaaaa-1111-0000-0000-00000000000a', 'future task updated, not counted as a reschedule')
FROM public.tasks WHERE id = pg_temp.tid(20);
SELECT pg_temp.ok(status = 'pending' AND planned_for = CURRENT_DATE + 2 AND reschedule_count = 1,
                  'overdue task moved forward') FROM public.tasks WHERE id = pg_temp.tid(30);
SELECT pg_temp.ok(priority = 3 AND reason = 'because', 'priority and reason stored')
FROM public.tasks WHERE id = pg_temp.tid(103);
SELECT pg_temp.ok(
    string_agg(right(id::text, 3) || ':' || status, ',' ORDER BY id) =
    '021:dropped,022:dropped,023:pending,024:pending,031:pending,032:missed,033:pending,034:done',
    'unlisted tasks: ' || string_agg(right(id::text, 3) || ':' || status, ',' ORDER BY id))
FROM public.tasks
WHERE id IN (SELECT pg_temp.tid(n) FROM unnest(ARRAY[21, 22, 23, 24, 31, 32, 33, 34]) n);

-- week_start: Monday rule, and the plan crosses at least one boundary
SELECT pg_temp.ok(bool_and(week_start = date_trunc('week', planned_for)::date), 'week_start is the Monday')
FROM public.tasks WHERE id IN (SELECT pg_temp.tid(n) FROM unnest(ARRAY[20, 30, 100, 101, 102, 103]) n);
SELECT pg_temp.ok(count(DISTINCT week_start) >= 2, 'the plan spans weeks')
FROM public.tasks WHERE id IN (pg_temp.tid(100), pg_temp.tid(103));

-- the same call twice
CREATE TEMP TABLE after_first AS SELECT pg_temp.snapshot() AS s;
SELECT pg_temp.ok(
    (r ->> 'added')::int + (r ->> 'updated')::int + (r ->> 'dropped')::int + (r ->> 'missed')::int = 0
    AND (r ->> 'skipped')::int = 2,
    'second call reports nothing: ' || r::text)
FROM (SELECT pg_temp.apply((SELECT p FROM plan)) AS r) x;
SELECT pg_temp.ok((SELECT s FROM after_first) = pg_temp.snapshot(), 'second call writes nothing');

-- moving a task across a week boundary recomputes week_start
SELECT pg_temp.apply(jsonb_build_array(pg_temp.item(101, 8)));
SELECT pg_temp.ok(week_start = date_trunc('week', CURRENT_DATE + 8)::date, 'week_start follows the move')
FROM public.tasks WHERE id = pg_temp.tid(101);

-- an allowed empty plan drops every pending nova task after today, and nothing else
SELECT pg_temp.apply('[]', true);
SELECT pg_temp.ok(count(*) = 0, 'no future nova task left pending')
FROM public.tasks
WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000000a' AND origin = 'nova' AND status = 'pending'
  AND planned_for BETWEEN CURRENT_DATE + 1 AND CURRENT_DATE + 13;
SELECT pg_temp.ok(count(*) = 8, 'today, student, other user and beyond-range rows are still pending')
FROM public.tasks
WHERE status = 'pending'
  AND id IN (SELECT pg_temp.tid(n) FROM unnest(ARRAY[10, 11, 23, 24, 43, 50, 100, 900]) n);

-- deleting a topic keeps the task and clears the link
SELECT pg_temp.apply(jsonb_build_array(pg_temp.item(200, 1, '{"study_topic_id": "10000000-0000-0000-0000-000000000005"}')));
DELETE FROM public.study_topics WHERE id = '10000000-0000-0000-0000-000000000005';
SELECT pg_temp.ok(study_topic_id IS NULL, 'ON DELETE SET NULL') FROM public.tasks WHERE id = pg_temp.tid(200);

SELECT 'study schema + apply_study_plan: OK' AS result;
ROLLBACK;
