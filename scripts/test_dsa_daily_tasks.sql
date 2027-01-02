-- ============================================================
-- Daily DSA tasks (20270107090000_dsa_daily_tasks.sql): plan_today,
-- record_problem_result, start_topic_check, the drop trigger, the url key,
-- the table rules and RLS.
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_dsa_daily_tasks.sql
--   or: docker exec -i supabase_db_Skolar psql -U postgres -q -v ON_ERROR_STOP=1 < scripts/test_dsa_daily_tasks.sql
--
-- Creates users and rows inside a transaction and ROLLS BACK. Fails
-- (ON_ERROR_STOP) if any assertion does not hold.
--
-- Calendar used below (2027): Mon 11 Jan .. Sun 17 Jan .. Wed 20 Jan.
-- Student A's week starts on Monday and Sunday is a rest day.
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

-- "Now", pinned to noon IST of a chosen day (rolled back with the rest).
CREATE OR REPLACE FUNCTION public.student_today() RETURNS date
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $$ SELECT public.student_day(current_setting('skolar.test_now')::timestamptz) $$;

CREATE FUNCTION pg_temp.at(p_day date) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM set_config('skolar.test_now', p_day::text || ' 06:30:00+00', true);
END $$;

-- Signed in as p_uid (auth.uid() reads these claims).
CREATE FUNCTION pg_temp.login(p_uid uuid) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM set_config('request.jwt.claims',
                       json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    PERFORM set_config('request.jwt.claim.sub', COALESCE(p_uid::text, ''), true);
END $$;

CREATE FUNCTION pg_temp.plan(p_day date) RETURNS jsonb
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_temp.at(p_day);
    RETURN public.plan_today(p_day);
END $$;

-- The task of p_title not answered yet (at most one per problem).
CREATE FUNCTION pg_temp.task(p_uid uuid, p_title text) RETURNS uuid
LANGUAGE sql AS $$
    SELECT t.id FROM public.tasks t JOIN public.dsa_problems p ON p.id = t.problem_id
     WHERE t.user_id = p_uid AND p.title = p_title AND t.status IN ('pending', 'done')
       AND NOT EXISTS (SELECT 1 FROM public.dsa_problem_answers a WHERE a.task_id = t.id)
$$;

-- What complete_task does to the task row, on day p_day.
CREATE FUNCTION pg_temp.done(p_uid uuid, p_title text, p_day date) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE v uuid := pg_temp.task(p_uid, p_title);
BEGIN
    PERFORM pg_temp.ok(v IS NOT NULL, 'an open task for ' || p_title);
    UPDATE public.tasks SET status = 'done', completed_at = (p_day::text || ' 06:30:00+00')::timestamptz
     WHERE id = v;
END $$;

CREATE FUNCTION pg_temp.answer(p_uid uuid, p_title text, p_outcome text) RETURNS jsonb
LANGUAGE sql AS $$ SELECT public.record_problem_result(pg_temp.task(p_uid, p_title), p_outcome) $$;

CREATE FUNCTION pg_temp.st(p_uid uuid, p_title text) RETURNS public.dsa_problems
LANGUAGE sql AS $$ SELECT * FROM public.dsa_problems WHERE user_id = p_uid AND title = p_title $$;

-- Problem tasks on p_day that hold a slot, as 'title:slot' in title order.
CREATE FUNCTION pg_temp.day(p_uid uuid, p_day date) RETURNS text
LANGUAGE sql AS $$
    SELECT COALESCE(string_agg(t.title || ':' || t.problem_slot, ' ' ORDER BY t.title), '')
      FROM public.tasks t
     WHERE t.user_id = p_uid AND t.planned_for = p_day AND t.problem_slot IS NOT NULL
       AND t.status IN ('pending', 'done')
$$;

-- ---- the url key ----------------------------------------------------------
-- Same cases as backend/tests/test_dsa_problems_to_sql.py.
SELECT pg_temp.ok(public.dsa_url_key(u) = k, u || ' -> ' || k || ' (got ' || public.dsa_url_key(u) || ')')
  FROM (VALUES
    ('https://leetcode.com/problems/two-sum/', 'https://leetcode.com/problems/two-sum'),
    ('https://leetcode.com/problems/two-sum/description/', 'https://leetcode.com/problems/two-sum'),
    ('http://www.LeetCode.com/problems/Two-Sum?envType=study-plan#x', 'https://leetcode.com/problems/two-sum'),
    ('  https://leetcode.com/problems/two-sum  ', 'https://leetcode.com/problems/two-sum'),
    ('https://www.geeksforgeeks.org/problems/kadane/1/', 'https://www.geeksforgeeks.org/problems/kadane/1'),
    ('https://site.example/p?id=3&utm_source=x#top', 'https://site.example/p?id=3'),
    ('https://site.example/p/?utm_source=x&UTM_medium=y', 'https://site.example/p'),
    ('https://site.example/p?id=3', 'https://site.example/p?id=3'),
    ('https://site.example/p?id=4', 'https://site.example/p?id=4'),
    ('https://site.example/', 'https://site.example'),
    ('https://Site.Example/P', 'https://Site.Example/P')
  ) AS c(u, k);

-- ---- fixtures -----------------------------------------------------------
INSERT INTO public.institutions (id, name, short_name) VALUES
    ('11111111-0000-0000-0000-0000000000d1', 'DSA Institute', 'DI');
INSERT INTO public.campuses (id, institution_id, name, short_name) VALUES
    ('22222222-0000-0000-0000-0000000000d1', '11111111-0000-0000-0000-0000000000d1', 'Main', 'M');
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'dsa-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'dsa-b@example.test');
INSERT INTO public.users (id, email, campus_id, institution_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 'dsa-a@example.test', '22222222-0000-0000-0000-0000000000d1', '11111111-0000-0000-0000-0000000000d1'),
    ('bbbbbbbb-0000-0000-0000-0000000000d2', 'dsa-b@example.test', '22222222-0000-0000-0000-0000000000d1', '11111111-0000-0000-0000-0000000000d1');

-- A: week starts Monday; Sunday has 0 study minutes. B: no settings of its own.
DELETE FROM public.nova_config
 WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1' AND key IN ('week_start_day', 'capacity_hour_mapping');
INSERT INTO public.nova_config (user_id, key, value) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 'week_start_day', '1'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 'capacity_hour_mapping',
     '{"minutes_by_weekday": {"1": 120, "2": 120, "3": 120, "4": 120, "5": 120, "6": 120, "7": 0}}');
-- B must not depend on a global map in this database: give it an explicit one
-- with every day a study day.
INSERT INTO public.nova_config (user_id, key, value) VALUES
    ('bbbbbbbb-0000-0000-0000-0000000000d2', 'capacity_hour_mapping',
     '{"minutes_by_weekday": {"1": 60, "2": 60, "3": 60, "4": 60, "5": 60, "6": 60, "7": 60}}')
ON CONFLICT (user_id, key) DO UPDATE SET value = EXCLUDED.value;

INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  1, 'Arrays', 'A1', 'https://www.leetcode.com/problems/two-sum', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  2, 'Arrays', 'A2', 'https://leetcode.com/problems/a2', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  3, 'Arrays', 'A3', 'https://leetcode.com/problems/a3', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  4, 'Graphs', 'G1', 'https://leetcode.com/problems/g1', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  5, 'Graphs', 'G2', 'https://leetcode.com/problems/g2', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  6, 'Graphs', 'G3', 'https://leetcode.com/problems/g3', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  7, 'Graphs', 'G4', 'https://leetcode.com/problems/g4', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  8, 'Graphs', 'G5', 'https://leetcode.com/problems/g5', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1',  9, 'Trees',  'T1', 'https://leetcode.com/problems/t1', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 10, 'Trees',  'T2', 'https://leetcode.com/problems/t2', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 11, 'Trees',  'T3', 'https://leetcode.com/problems/t3', 'new'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 12, 'Old',    'R1', 'https://example.test/r1', 'revision'),
    ('aaaaaaaa-0000-0000-0000-0000000000d1', 13, 'Old',    'R2', 'https://example.test/r2', 'revision'),
    ('bbbbbbbb-0000-0000-0000-0000000000d2',  1, 'Ladder', 'L1', 'https://leetcode.com/problems/l1', 'new'),
    ('bbbbbbbb-0000-0000-0000-0000000000d2',  2, 'Ladder', 'L2', 'https://leetcode.com/problems/l2', 'new');

-- ---- duplicate url ---------------------------------------------------------
-- The same LeetCode problem written another way.
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 99, 'Arrays', 'dup',
            'https://leetcode.com/problems/two-sum/description/?envType=daily', 'revision')$$, '23505');
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 99, 'Old', 'dup', 'https://example.test/r1/#notes', 'new')$$, '23505');
-- Another student may list it.
INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
VALUES ('bbbbbbbb-0000-0000-0000-0000000000d2', 3, 'Ladder', 'B-two-sum', 'https://leetcode.com/problems/two-sum/', 'new');
DELETE FROM public.dsa_problems WHERE title = 'B-two-sum';
-- Table rules
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 99, 'X', 'bad', 'ftp://example.test/x', 'new')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 99, 'X', 'bad', 'https://example.test/x', 'easy')$$, '23514');
-- Topics are stored trimmed (start_topic_check trims what it is given).
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 99, ' Graphs ', 'bad', 'https://example.test/x', 'new')$$, '23514');

-- ---- argument checks -------------------------------------------------------
SELECT pg_temp.at('2027-01-11');
SELECT pg_temp.login(NULL);
SELECT pg_temp.expect_error($$SELECT public.plan_today('2027-01-11')$$, '28000');
SELECT pg_temp.expect_error($$SELECT public.record_problem_result(gen_random_uuid(), 'solved_alone')$$, '28000');
SELECT pg_temp.expect_error($$SELECT public.start_topic_check('Arrays', '2027-01-11')$$, '28000');
SELECT pg_temp.login('aaaaaaaa-0000-0000-0000-0000000000d1');
SELECT pg_temp.expect_error($$SELECT public.plan_today(NULL)$$, '22004');
SELECT pg_temp.expect_error($$SELECT public.plan_today('2027-01-13')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.plan_today('2027-01-09')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.start_topic_check(' ', '2027-01-11')$$, '22004');
SELECT pg_temp.expect_error($$SELECT public.record_problem_result(gen_random_uuid(), 'easy')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.record_problem_result(gen_random_uuid(), 'solved_alone')$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.start_topic_check('Nope', '2027-01-11')$$, 'DS004');
-- Nothing was planned by the failed calls.
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.tasks WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1'),
                  'no tasks before the first plan');

-- ---- Mon 11: run twice on one day ----------------------------------------
-- A plain task of the student's own, to show other tasks are never moved.
INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason)
VALUES ('cccccccc-0000-0000-0000-0000000000d1', 'aaaaaaaa-0000-0000-0000-0000000000d1',
        '2027-01-04', '2027-01-08', 'OS', 'Read chapter 3', 1800, 1, 'mine');

SELECT pg_temp.ok(pg_temp.plan('2027-01-11') = '{"status": "planned", "date": "2027-01-11", "moved": 0, "created": 3}',
                  'first run creates 2 new + 1 revision');
SELECT pg_temp.ok(pg_temp.plan('2027-01-11') = '{"status": "planned", "date": "2027-01-11", "moved": 0, "created": 0}',
                  'second run the same day changes nothing');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-11') = 'A1:new A2:new R1:revision',
                  'first two new in list order, and the first imported revision (none due)');
SELECT pg_temp.ok(count(*) = 3, 'exactly 3 problem tasks after two runs')
  FROM public.tasks WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1' AND problem_id IS NOT NULL;
SELECT pg_temp.ok(bool_and(origin = 'student' AND week_start = '2027-01-11' AND status = 'pending'
                           AND timer_seconds = CASE problem_slot WHEN 'new' THEN 2700 ELSE 1200 END),
                  'student tasks of 45 and 20 minutes, in the Monday week')
  FROM public.tasks WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1' AND problem_id IS NOT NULL;
SELECT pg_temp.ok((pg_temp.st('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1')).status = 'scheduled', 'A1 scheduled');
SELECT pg_temp.ok(planned_for = '2027-01-08', 'the plain task is not moved')
  FROM public.tasks WHERE id = 'cccccccc-0000-0000-0000-0000000000d1';

-- Answers
SELECT pg_temp.expect_error(format('SELECT public.record_problem_result(%L, %L)',
    pg_temp.task('aaaaaaaa-0000-0000-0000-0000000000d1', 'A2'), 'solved_alone'), 'DS002');
SELECT pg_temp.expect_error($$SELECT public.record_problem_result('cccccccc-0000-0000-0000-0000000000d1', 'solved_alone')$$, 'DS001');

SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1', '2027-01-11');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'R1', '2027-01-11');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1', 'needed_help')
                  = '{"status": "recorded", "problem_status": "reviewing", "next_review_on": "2027-01-12", "topic_check": null}',
                  'needed help: ladder stage 1, due the next day');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'R1', 'solved_alone') ->> 'problem_status' = 'done',
                  'an imported revision solved alone is done');
-- The same answer again is harmless; a different one is refused.
SELECT pg_temp.ok(public.record_problem_result(t.id, 'needed_help') ->> 'status' = 'already_recorded', 'repeat answer')
  FROM public.tasks t JOIN public.dsa_problems p ON p.id = t.problem_id
 WHERE p.title = 'A1' AND t.planned_for = '2027-01-11';
SELECT pg_temp.expect_error(format('SELECT public.record_problem_result(%L, %L)', t.id, 'solved_alone'), 'DS003')
  FROM public.tasks t JOIN public.dsa_problems p ON p.id = t.problem_id
 WHERE p.title = 'A1' AND t.planned_for = '2027-01-11';
-- Done ones still fill the day.
SELECT pg_temp.ok(pg_temp.plan('2027-01-11') ->> 'created' = '0', 'done tasks count for the day');

-- Another student's task
SELECT pg_temp.login('bbbbbbbb-0000-0000-0000-0000000000d2');
SELECT pg_temp.expect_error(format('SELECT public.record_problem_result(%L, %L)',
    pg_temp.task('aaaaaaaa-0000-0000-0000-0000000000d1', 'A2'), 'solved_alone'), '42501');
SELECT pg_temp.login('aaaaaaaa-0000-0000-0000-0000000000d1');

-- ---- Tue 12: unfinished task moves, due revision comes first -------------
SELECT pg_temp.ok(pg_temp.plan('2027-01-12') = '{"status": "planned", "date": "2027-01-12", "moved": 1, "created": 2}',
                  'A2 moved; one new and one revision added');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-12') = 'A1:revision A2:new A3:new',
                  'the due ladder revision wins over the imported R2');
SELECT pg_temp.ok(planned_for = '2027-01-12' AND week_start = '2027-01-11' AND reschedule_count = 1,
                  'the moved task got the new day, its week and a reschedule')
  FROM public.tasks WHERE id = pg_temp.task('aaaaaaaa-0000-0000-0000-0000000000d1', 'A2');

SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1', '2027-01-12');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1', 'solved_alone') ->> 'next_review_on' = '2027-01-19',
                  'review 1 solved alone: review 2 seven days later');
SELECT pg_temp.ok((pg_temp.st('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1')).review_stage = 2, 'A1 at stage 2');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'A2', '2027-01-12');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'A2', 'solved_alone') ->> 'problem_status' = 'done',
                  'a new problem solved alone is done');
-- A3 is completed but not answered (the answer is still queued on the phone).
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'A3', '2027-01-12');

-- ---- Wed 13: done-but-unanswered is never picked again -------------------
SELECT pg_temp.ok(pg_temp.plan('2027-01-13') ->> 'created' = '3', 'three new tasks on Wednesday');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-13') = 'G1:new G2:new R2:revision',
                  'A3 (unanswered) skipped; no ladder revision due, so the imported R2');
SELECT pg_temp.ok(count(*) = 1, 'A3 has only its first task')
  FROM public.tasks t JOIN public.dsa_problems p ON p.id = t.problem_id WHERE p.title = 'A3';
-- The question was closed on the 12th: on the 13th A3 is still asked about,
-- although the dashboard only plans today's tasks.
SELECT pg_temp.ok(array_agg(title) = '{A3}' AND bool_and(planned_for = '2027-01-12' AND problem_slot = 'new'
                                                         AND url = 'https://leetcode.com/problems/a3'),
                  'unanswered_problem_tasks lists the done, unanswered A3 from an earlier day')
  FROM public.unanswered_problem_tasks();
SELECT pg_temp.login('bbbbbbbb-0000-0000-0000-0000000000d2');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.unanswered_problem_tasks()), 'B does not see A''s tasks');
SELECT pg_temp.login('aaaaaaaa-0000-0000-0000-0000000000d1');
-- The late answer counts from the day of the completion, not of the answer.
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'A3', 'needed_help') ->> 'next_review_on' = '2027-01-13',
                  'next review counted from the completion on the 12th');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.unanswered_problem_tasks()), 'answered: no longer listed');
SELECT pg_temp.ok(pg_temp.plan('2027-01-13') ->> 'created' = '0', 'the revision slot is already taken today');

-- ---- three missed days, then a rest day ------------------------------------
-- Nothing is done on Wednesday; the app is not opened Thu, Fri or Sat.
SELECT pg_temp.ok(pg_temp.plan('2027-01-17') = '{"status": "rest", "date": "2027-01-17", "moved": 0, "created": 0}',
                  'Sunday is a rest day: nothing moves, nothing is created');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-13') = 'G1:new G2:new R2:revision',
                  'the unfinished tasks stay on Wednesday over the rest day');
SELECT pg_temp.ok(pg_temp.plan('2027-01-18') = '{"status": "planned", "date": "2027-01-18", "moved": 3, "created": 0}',
                  'Monday: the 3 unfinished tasks move, and they fill the day');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-18') = 'G1:new G2:new R2:revision',
                  'the same three tasks, no duplicates');
SELECT pg_temp.ok(bool_and(week_start = '2027-01-18' AND reschedule_count = 1), 'moved into the new week, once')
  FROM public.tasks WHERE planned_for = '2027-01-18' AND user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1';
SELECT pg_temp.ok(planned_for = '2027-01-08', 'the plain task is still not moved')
  FROM public.tasks WHERE id = 'cccccccc-0000-0000-0000-0000000000d1';

SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'G1', '2027-01-18');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'G2', '2027-01-18');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'R2', '2027-01-18');
SELECT pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'G1', 'solved_alone');
SELECT pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'G2', 'solved_alone');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'R2', 'needed_help') ->> 'next_review_on' = '2027-01-19',
                  'an imported revision that needed help goes on the ladder');

-- ---- topic check that passes ------------------------------------------------
-- Today's new tasks already exist: the check waits for the next study day.
SELECT pg_temp.ok(public.start_topic_check('Graphs', '2027-01-18') = '{"status": "queued", "planned_for": null}',
                  'queued, not added today');
SELECT pg_temp.ok(public.start_topic_check(' Graphs ', '2027-01-18') ->> 'status' = 'already_queued', 'asked twice');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-18') = 'G1:new G2:new R2:revision',
                  'nothing dropped or added to make room');
SELECT pg_temp.expect_error($$SELECT public.start_topic_check('Arrays', '2027-01-18')$$, 'DS004');

-- Tue 19 is a holiday without prep: nothing at all, the check keeps waiting.
INSERT INTO public.student_holidays (user_id, started_on, keep_prep)
VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-19', false);
SELECT pg_temp.ok(pg_temp.plan('2027-01-19') = '{"status": "holiday", "date": "2027-01-19", "moved": 0, "created": 0}',
                  'no tasks during a holiday');
SELECT pg_temp.ok(status = 'queued', 'check still queued') FROM public.dsa_topic_checks WHERE topic = 'Graphs';
-- A "keep prepping" holiday plans as usual.
UPDATE public.student_holidays SET keep_prep = true, prep_minutes_per_week = 300
 WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1';
SELECT pg_temp.ok(pg_temp.plan('2027-01-19') ->> 'created' = '3', 'keep-prep holiday: planned');
DELETE FROM public.student_holidays WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1';
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-19') = 'A3:revision G3:new G4:new',
                  'the check''s two problems, and the oldest due revision (A3, due the 13th)');
SELECT pg_temp.ok(status = 'scheduled' AND planned_for = '2027-01-19', 'check scheduled')
  FROM public.dsa_topic_checks WHERE topic = 'Graphs';
SELECT pg_temp.ok(reason = 'Topic check: Graphs', 'check task reason')
  FROM public.tasks WHERE id = pg_temp.task('aaaaaaaa-0000-0000-0000-0000000000d1', 'G3');

SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'G3', '2027-01-19');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'G4', '2027-01-19');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'G3', 'solved_alone') -> 'topic_check' = 'null',
                  'one of two: not decided yet');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'G4', 'solved_alone') ->> 'topic_check' = 'passed',
                  'both solved alone: passed');
SELECT pg_temp.ok((pg_temp.st('aaaaaaaa-0000-0000-0000-0000000000d1', 'G5')).status = 'skipped', 'the rest of the topic is skipped');
SELECT pg_temp.ok(status = 'passed', 'check passed') FROM public.dsa_topic_checks WHERE topic = 'Graphs';
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'A3', '2027-01-19');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'A3', 'solved_alone') ->> 'next_review_on' = '2027-01-26',
                  'A3 review 1 solved alone: +7 days');

-- ---- topic check that fails --------------------------------------------------
-- Wed 20, before the dashboard planned the day: the check starts right away.
SELECT pg_temp.at('2027-01-20');
SELECT pg_temp.ok(public.start_topic_check('Trees', '2027-01-20') = '{"status": "scheduled", "planned_for": "2027-01-20"}',
                  'no new tasks today yet: scheduled today');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-20') = 'A1:revision T1:new T2:new',
                  'T1, T2 for the check; A1 and R2 are both due the 19th, A1 is first in the list');
SELECT pg_temp.ok(pg_temp.plan('2027-01-20') ->> 'created' = '0', 'the dashboard''s plan adds nothing more');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'T1', '2027-01-20');
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'T2', '2027-01-20');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'T1', 'needed_help') ->> 'topic_check' = 'failed',
                  'needed help: failed');
SELECT pg_temp.ok(pg_temp.answer('aaaaaaaa-0000-0000-0000-0000000000d1', 'T2', 'solved_alone') -> 'topic_check' = 'null',
                  'a failed check stays failed');
SELECT pg_temp.ok((pg_temp.st('aaaaaaaa-0000-0000-0000-0000000000d1', 'T3')).status = 'todo', 'the topic goes on as usual');
SELECT pg_temp.ok((pg_temp.st('aaaaaaaa-0000-0000-0000-0000000000d1', 'T1')).status = 'reviewing', 'T1 is on the ladder');
SELECT pg_temp.ok(status = 'failed', 'check failed') FROM public.dsa_topic_checks WHERE topic = 'Trees';

-- ---- a removed task skips its problem ----------------------------------------
SELECT pg_temp.ok(public.remove_task(pg_temp.task('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1')) ->> 'status' = 'dropped',
                  'remove_task works on a problem task');
SELECT pg_temp.ok((pg_temp.st('aaaaaaaa-0000-0000-0000-0000000000d1', 'A1')).status = 'skipped', 'removed: problem skipped');
-- The removed task no longer fills the slot: the next plan tops it up.
SELECT pg_temp.ok(pg_temp.plan('2027-01-20') ->> 'created' = '1', 'a removed task leaves its slot free');
SELECT pg_temp.ok(pg_temp.day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-20') = 'R2:revision T1:new T2:new',
                  'R2 (due) fills the revision slot');

-- A removed topic-check task cancels the check.
SELECT pg_temp.at('2027-01-21');
SELECT pg_temp.login('bbbbbbbb-0000-0000-0000-0000000000d2');
SELECT pg_temp.ok(public.start_topic_check('Ladder', '2027-01-21') ->> 'status' = 'scheduled', 'B: check scheduled');
SELECT public.remove_task(pg_temp.task('bbbbbbbb-0000-0000-0000-0000000000d2', 'L1'));
SELECT pg_temp.ok(status = 'cancelled', 'removing a check task cancels the check')
  FROM public.dsa_topic_checks WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000d2';
SELECT pg_temp.ok((pg_temp.st('bbbbbbbb-0000-0000-0000-0000000000d2', 'L1')).status = 'skipped', 'and skips that problem');

-- ---- the whole ladder (B, L2) --------------------------------------------------
SELECT pg_temp.done('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', '2027-01-21');
SELECT pg_temp.ok(pg_temp.answer('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', 'needed_help') ->> 'next_review_on' = '2027-01-22', '+1 day');
SELECT pg_temp.ok(pg_temp.plan('2027-01-22') ->> 'created' = '1', 'B: the revision on the 22nd');
SELECT pg_temp.done('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', '2027-01-23');  -- done a day late
SELECT pg_temp.ok(pg_temp.answer('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', 'solved_alone') ->> 'next_review_on' = '2027-01-30',
                  '+7 days from the completion on the 23rd');
SELECT pg_temp.ok(pg_temp.plan('2027-01-29') ->> 'created' = '0', 'not due before the 30th');
SELECT pg_temp.ok(pg_temp.plan('2027-01-30') ->> 'created' = '1', 'due on the 30th');
SELECT pg_temp.done('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', '2027-01-30');
SELECT pg_temp.ok(pg_temp.answer('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', 'needed_help') ->> 'next_review_on' = '2027-01-31',
                  'needed help on a revision restarts the ladder');
SELECT pg_temp.ok((pg_temp.st('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2')).review_stage = 1, 'back to stage 1');
SELECT pg_temp.ok(pg_temp.plan('2027-01-31') ->> 'created' = '1', '');
SELECT pg_temp.done('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', '2027-01-31');
SELECT pg_temp.answer('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', 'solved_alone');  -- stage 2, due 7 Feb
SELECT pg_temp.ok(pg_temp.plan('2027-02-07') ->> 'created' = '1', '');
SELECT pg_temp.done('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', '2027-02-07');
SELECT pg_temp.ok(pg_temp.answer('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', 'solved_alone') ->> 'next_review_on' = '2027-03-09',
                  '+30 days');
SELECT pg_temp.ok(pg_temp.plan('2027-03-09') ->> 'created' = '1', '');
SELECT pg_temp.done('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', '2027-03-09');
SELECT pg_temp.ok(pg_temp.answer('bbbbbbbb-0000-0000-0000-0000000000d2', 'L2', 'solved_alone')
                  = '{"status": "recorded", "problem_status": "done", "next_review_on": null, "topic_check": null}',
                  'the third review solved alone ends the ladder');
SELECT pg_temp.ok(pg_temp.plan('2027-03-10') ->> 'created' = '0', 'nothing left for B');

-- ---- one topic check per day (C) ---------------------------------------------
-- C studies every day. Mon 1 Feb: F1 and F2 fill the new slots, so two checks
-- asked for that day both wait.
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('cccccccc-0000-0000-0000-0000000000d3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'dsa-c@example.test');
INSERT INTO public.users (id, email, campus_id, institution_id) VALUES
    ('cccccccc-0000-0000-0000-0000000000d3', 'dsa-c@example.test', '22222222-0000-0000-0000-0000000000d1', '11111111-0000-0000-0000-0000000000d1');
INSERT INTO public.nova_config (user_id, key, value) VALUES
    ('cccccccc-0000-0000-0000-0000000000d3', 'capacity_hour_mapping',
     '{"minutes_by_weekday": {"1": 60, "2": 60, "3": 60, "4": 60, "5": 60, "6": 60, "7": 60}}')
ON CONFLICT (user_id, key) DO UPDATE SET value = EXCLUDED.value;
INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind) VALUES
    ('cccccccc-0000-0000-0000-0000000000d3', 1, 'Fill',  'F1', 'https://leetcode.com/problems/f1', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 2, 'Fill',  'F2', 'https://leetcode.com/problems/f2', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 3, 'Heaps', 'H1', 'https://leetcode.com/problems/h1', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 4, 'Heaps', 'H2', 'https://leetcode.com/problems/h2', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 5, 'Tries', 'X1', 'https://leetcode.com/problems/x1', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 6, 'Tries', 'X2', 'https://leetcode.com/problems/x2', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 7, 'Tries', 'X3', 'https://leetcode.com/problems/x3', 'new'),
    ('cccccccc-0000-0000-0000-0000000000d3', 8, 'Tries', 'X4', 'https://leetcode.com/problems/x4', 'new');
SELECT pg_temp.login('cccccccc-0000-0000-0000-0000000000d3');
SELECT pg_temp.ok(pg_temp.plan('2027-02-01') ->> 'created' = '2', 'C: F1 and F2 on the 1st');
SELECT pg_temp.ok(public.start_topic_check('Heaps', '2027-02-01') ->> 'status' = 'queued', 'C: Heaps waits');
SELECT pg_temp.ok(public.start_topic_check('Tries', '2027-02-01') ->> 'status' = 'queued', 'C: Tries waits');
-- Tue 2: the first call schedules Heaps only; the second call adds nothing.
SELECT pg_temp.ok(pg_temp.plan('2027-02-02') = '{"status": "planned", "date": "2027-02-02", "moved": 2, "created": 2}',
                  'C: F1, F2 moved and the Heaps check scheduled');
SELECT pg_temp.ok(pg_temp.plan('2027-02-02') = '{"status": "planned", "date": "2027-02-02", "moved": 0, "created": 0}',
                  'C: a second call creates nothing');
SELECT pg_temp.ok(pg_temp.day('cccccccc-0000-0000-0000-0000000000d3', '2027-02-02') = 'F1:new F2:new H1:new H2:new', 'C: no Tries tasks on the 2nd');
SELECT pg_temp.ok(string_agg(topic || ':' || status, ' ' ORDER BY topic) = 'Heaps:scheduled Tries:queued',
                  'C: one check per day, Tries still waits')
  FROM public.dsa_topic_checks WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3';
-- Wed 3: Tries gets its day.
SELECT pg_temp.plan('2027-02-03');
SELECT pg_temp.ok(status = 'scheduled' AND planned_for = '2027-02-03', 'C: Tries scheduled on the 3rd')
  FROM public.dsa_topic_checks WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND topic = 'Tries';

-- ---- a deleted check problem cancels the check (C) ---------------------------
SELECT pg_temp.done('cccccccc-0000-0000-0000-0000000000d3', 'X2', '2027-02-03');
SELECT pg_temp.answer('cccccccc-0000-0000-0000-0000000000d3', 'X2', 'solved_alone');
DELETE FROM public.dsa_problems WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND title = 'X1';
SELECT pg_temp.ok(status = 'cancelled' AND decided_on = '2027-02-03' AND problem_1 IS NULL,
                  'C: deleting a check problem cancels the check')
  FROM public.dsa_topic_checks WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND topic = 'Tries';
SELECT pg_temp.ok(title = 'X1' AND problem_id IS NULL AND status = 'pending', 'C: its task is kept, unlinked')
  FROM public.tasks WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND title = 'X1';
-- The topic is no longer blocked: a new check can be asked for. The 3rd
-- already had its check, so it waits for the 4th.
SELECT pg_temp.ok(public.start_topic_check('Tries', '2027-02-03') = '{"status": "queued", "planned_for": null}',
                  'C: Tries can be checked again');
SELECT pg_temp.ok(pg_temp.plan('2027-02-04') ->> 'created' <> '0', 'C: plans the 4th');
SELECT pg_temp.ok(status = 'scheduled' AND planned_for = '2027-02-04', 'C: the new Tries check on the 4th')
  FROM public.dsa_topic_checks WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND topic = 'Tries' AND status <> 'cancelled';
-- A deleted problem of a decided check changes nothing.
DELETE FROM public.dsa_problems WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND title = 'F1';
SELECT pg_temp.ok(count(*) = 1, 'C: only the Tries check was cancelled')
  FROM public.dsa_topic_checks WHERE user_id = 'cccccccc-0000-0000-0000-0000000000d3' AND status = 'cancelled';

-- ---- RLS and grants ----------------------------------------------------------
SELECT pg_temp.at('2027-01-20');
SET LOCAL ROLE anon;
SELECT pg_temp.expect_error($$SELECT public.plan_today('2027-01-20')$$, '42501');
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.dsa_problems$$, '42501');
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.unanswered_problem_tasks()$$, '42501');
RESET ROLE;

-- R2's revision task, done on the 20th and not answered.
SELECT pg_temp.done('aaaaaaaa-0000-0000-0000-0000000000d1', 'R2', '2027-01-20');
SET LOCAL ROLE authenticated;
SELECT pg_temp.login('aaaaaaaa-0000-0000-0000-0000000000d1');
SELECT pg_temp.ok((public.plan_today('2027-01-20') ->> 'status') = 'planned', 'authenticated may call plan_today');
SELECT pg_temp.ok(array_agg(title) = '{R2}', 'the student sees their own unanswered task (under RLS)')
  FROM public.unanswered_problem_tasks();
SELECT pg_temp.ok(count(*) = 13 AND bool_and(user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1'), 'A sees only own problems')
  FROM public.dsa_problems;
SELECT pg_temp.ok(count(*) > 0 AND bool_and(user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1'), 'A sees only own answers')
  FROM public.dsa_problem_answers;
SELECT pg_temp.ok(count(*) = 2, 'A sees only own checks') FROM public.dsa_topic_checks;
INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 14, 'Heaps', 'H1', 'https://leetcode.com/problems/h1', 'new');
UPDATE public.dsa_problems SET title = 'H1 renamed' WHERE title = 'H1';
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000d2', 1, 'X', 'X', 'https://example.test/x', 'new')$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problems (user_id, position, topic, title, url, kind, status)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 1, 'X', 'X', 'https://example.test/x', 'new', 'done')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.dsa_problems SET status = 'done' WHERE title = 'T3'$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.dsa_problems SET next_review_on = '2027-01-20' WHERE title = 'T3'$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_problem_answers (task_id, user_id, outcome, completed_on)
    VALUES (gen_random_uuid(), 'aaaaaaaa-0000-0000-0000-0000000000d1', 'solved_alone', '2027-01-20')$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.dsa_topic_checks (user_id, topic, queued_on)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000d1', 'Heaps', '2027-01-20')$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.dsa_plan_day('aaaaaaaa-0000-0000-0000-0000000000d1', '2027-01-20')$$, '42501');
-- B's rows cannot be changed or deleted from A's session.
UPDATE public.dsa_problems SET title = 'hacked' WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000d2';
DELETE FROM public.dsa_problems WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000d2';
DELETE FROM public.dsa_problems WHERE title = 'H1 renamed';
RESET ROLE;
SELECT pg_temp.ok(count(*) = 2 AND bool_and(title <> 'hacked'), 'B''s problems untouched')
  FROM public.dsa_problems WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000d2';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.dsa_problems WHERE title = 'H1 renamed'), 'A deleted own problem');

-- A deleted problem keeps its tasks (unlinked) in their slot.
DELETE FROM public.dsa_problems WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1' AND title = 'T2';
SELECT pg_temp.ok(problem_id IS NULL AND problem_slot = 'new', 'task kept, unlinked')
  FROM public.tasks WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000d1' AND title = 'T2';

\echo 'test_dsa_daily_tasks: all assertions passed'
ROLLBACK;
