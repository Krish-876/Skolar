-- ============================================================
-- The level check, the coding language and problem results (20270103090000_level_check.sql):
-- content, row-level security on the student's own rows, the same-day correction rule and
-- nova_confirm_coding_language.
--
-- HOW TO RUN (against a local/dev DB, never prod). Both migrations are run from inside this
-- script (the level check needs the programming and DSA seed), the level check twice, so pass
-- both paths. It works whether or not they were applied before:
--   psql "$SUPABASE_DB_URL" -v seed=supabase/migrations/20270101090000_programming_dsa_tracks.sql \
--        -v migration=supabase/migrations/20270103090000_level_check.sql -f scripts/test_level_check.sql
--
-- Everything runs inside one transaction that is ROLLED BACK, so the database is left as it was.
-- Fails (ON_ERROR_STOP) if any assertion does not hold.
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

GRANT EXECUTE ON FUNCTION pg_temp.expect_error(text, text) TO authenticated, anon, service_role;
GRANT EXECUTE ON FUNCTION pg_temp.ok(boolean, text) TO authenticated, anon, service_role;

\i :seed
\i :migration
\i :migration

-- A database built from migrations alone lacks Supabase's default grants, so a student cannot read
-- even their own users row, which study_topics' row-level security looks up (campus). Production
-- has these grants; give them here (rolled back with everything else) so the policies run as there.
GRANT SELECT ON TABLE public.users TO authenticated;
GRANT SELECT, UPDATE ON TABLE public.nova_unconfirmed_proposals TO service_role;

-- ---- content ------------------------------------------------------------------
SELECT pg_temp.ok((SELECT count(*) FROM public.level_check_parts) = 4, '4 parts');
SELECT pg_temp.ok((SELECT count(*) FROM public.level_check_problems) = 11, '11 level-check problems');
SELECT pg_temp.ok((SELECT count(*) FROM public.level_check_part_topics) = 40, '40 part topics');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_resources WHERE kind = 'practice' AND est_minutes IS NULL
                   AND study_topic_id IN (SELECT id FROM public.study_topics WHERE track IN ('programming', 'dsa'))) = 0,
    'every linked problem has its minutes');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_resources WHERE kind <> 'practice' AND est_minutes IS NOT NULL) = 0,
    'learning links have no minutes');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE move_on_check_not_cpp IS NOT NULL) = 8,
    '8 checks for other languages');
SELECT pg_temp.ok((SELECT est_minutes FROM public.study_resources WHERE title = '1A Theatre Square') = 30,
    'a CF 1000 problem is 30 minutes');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_coding_language) = 0
                  AND (SELECT count(*) FROM public.student_problem_results) = 0, 'no student row is created');

-- ---- two students -------------------------------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-00000000c0aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lc-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-00000000c0bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lc-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'lc-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-00000000c0bb', 'lc-b@example.test');

-- B's rows, and one of A's results from an earlier day, written as the database owner (no
-- signed-in student: the day rule does not apply). The backend itself may not write results.
SET LOCAL ROLE service_role;
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', 'b01c0000-0000-4000-8000-000000000103', 'alone')$$, '42501');
SELECT pg_temp.ok((SELECT count(*) FROM public.level_check_part_topics) = 40, 'the backend reads the level check');
RESET ROLE;
INSERT INTO public.student_coding_language (user_id, language) VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', 'java');
INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', 'b01c0000-0000-4000-8000-000000000101', 'alone');
INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome, recorded_on)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'b01c0000-0000-4000-8000-000000000201', 'with_help',
            (now() AT TIME ZONE 'Asia/Kolkata')::date - 1);

-- ---- A, signed in ---------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-00000000c0aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-00000000c0aa', true);

-- The language: own row only.
INSERT INTO public.student_coding_language (user_id, language) VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'python');
UPDATE public.student_coding_language SET language = 'other' WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000c0aa';
SELECT pg_temp.expect_error($$INSERT INTO public.student_coding_language (user_id, language)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', 'cpp')$$, '42501');  -- refused before B's row is even seen
SELECT pg_temp.expect_error($$INSERT INTO public.student_coding_language (user_id, language)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'rust')$$, '23514');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_coding_language) = 1, 'A sees only A''s language');
UPDATE public.student_coding_language SET language = 'cpp' WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb';
DELETE FROM public.student_coding_language WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb';

-- Results: own rows only, one row per level-check problem, dates set by the database.
INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome, recorded_on, created_at)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'b01c0000-0000-4000-8000-000000000101', 'with_help',
            '2020-01-01', '2020-01-01');
SELECT pg_temp.ok((SELECT recorded_on = (now() AT TIME ZONE 'Asia/Kolkata')::date AND created_at = now()
                   FROM public.student_problem_results
                   WHERE level_check_problem_id = 'b01c0000-0000-4000-8000-000000000101'),
    'recorded_on is today in India and created_at is now, whatever the app sends');
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'b01c0000-0000-4000-8000-000000000101', 'alone')$$, '23505');
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', 'b01c0000-0000-4000-8000-000000000102', 'alone')$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, outcome)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'alone')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, level_check_problem_id, study_resource_id, outcome)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'b01c0000-0000-4000-8000-000000000102',
            (SELECT id FROM public.study_resources WHERE title = '1A Theatre Square'), 'alone')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, level_check_problem_id, outcome)
    VALUES ('aaaaaaaa-0000-0000-0000-00000000c0aa', 'b01c0000-0000-4000-8000-000000000102', 'maybe')$$, '23514');
-- A linked problem may be answered many times; a learning link is not a problem.
INSERT INTO public.student_problem_results (user_id, study_resource_id, outcome)
    SELECT 'aaaaaaaa-0000-0000-0000-00000000c0aa', id, 'could_not' FROM public.study_resources WHERE title = '1A Theatre Square';
INSERT INTO public.student_problem_results (user_id, study_resource_id, outcome)
    SELECT 'aaaaaaaa-0000-0000-0000-00000000c0aa', id, 'alone' FROM public.study_resources WHERE title = '1A Theatre Square';
SELECT pg_temp.expect_error($$INSERT INTO public.student_problem_results (user_id, study_resource_id, outcome)
    SELECT 'aaaaaaaa-0000-0000-0000-00000000c0aa', id, 'alone' FROM public.study_resources
    WHERE kind = 'primary' AND url LIKE '%learncpp.com%' LIMIT 1$$, '42501');

-- Same-day correction: only the outcome changes.
UPDATE public.student_problem_results
    SET outcome = 'alone', level_check_problem_id = 'b01c0000-0000-4000-8000-000000000102', recorded_on = '2020-01-01'
    WHERE level_check_problem_id = 'b01c0000-0000-4000-8000-000000000101';
SELECT pg_temp.ok((SELECT outcome = 'alone' AND recorded_on = (now() AT TIME ZONE 'Asia/Kolkata')::date
                   FROM public.student_problem_results
                   WHERE level_check_problem_id = 'b01c0000-0000-4000-8000-000000000101'),
    'a same-day correction changes the outcome and nothing else');
-- A result from an earlier day stays.
SELECT pg_temp.expect_error($$UPDATE public.student_problem_results SET outcome = 'alone'
    WHERE level_check_problem_id = 'b01c0000-0000-4000-8000-000000000201'$$, 'PR001');
SELECT pg_temp.expect_error($$DELETE FROM public.student_problem_results
    WHERE level_check_problem_id = 'b01c0000-0000-4000-8000-000000000201'$$, 'PR001');
DELETE FROM public.student_problem_results WHERE outcome = 'could_not';  -- today's: allowed

SELECT pg_temp.ok((SELECT count(*) FROM public.student_problem_results) = 3, 'A sees only A''s results');
UPDATE public.student_problem_results SET outcome = 'could_not' WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb';
DELETE FROM public.student_problem_results WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb';

-- The level check is read-only for students.
SELECT pg_temp.ok((SELECT count(*) FROM public.level_check_problems) = 11, 'A reads the level check');
SELECT pg_temp.expect_error($$INSERT INTO public.level_check_parts (part, position, track, name, minutes)
    VALUES ('dsa_hard', 9, 'dsa', 'x', 1)$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.level_check_problems SET title = 'x'$$, '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.level_check_part_topics$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.nova_confirm_coding_language('aaaaaaaa-0000-0000-0000-00000000c0aa',
    gen_random_uuid())$$, '42501');
RESET ROLE;

SELECT pg_temp.ok((SELECT language FROM public.student_coding_language WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb') = 'java',
    'A cannot change B''s language');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_problem_results WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb'
                   AND outcome = 'alone') = 1, 'A cannot change or delete B''s results');

-- Anonymous visitors read nothing.
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true), set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT * FROM public.student_problem_results$$, '42501');
SELECT pg_temp.expect_error($$SELECT * FROM public.student_coding_language$$, '42501');
SELECT pg_temp.expect_error($$SELECT * FROM public.level_check_parts$$, '42501');
RESET ROLE;

-- ---- coding_language proposals ------------------------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals (user_id, turn_id, proposal_type, payload, proposed_summary)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', gen_random_uuid(), 'coding_language', '{"language": "rust"}', 'x')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals (user_id, turn_id, proposal_type, payload, proposed_summary,
    status, resolved_at, resulting_row_id)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000c0bb', gen_random_uuid(), 'coding_language', '{"language": "java"}', 'x',
            'confirmed', now(), gen_random_uuid())$$, '23514');
INSERT INTO public.nova_unconfirmed_proposals (id, user_id, turn_id, proposal_type, payload, proposed_summary) VALUES
    ('cccccccc-0000-0000-0000-00000000c001', 'bbbbbbbb-0000-0000-0000-00000000c0bb', gen_random_uuid(), 'knowledge_level',
     '{"track": "os", "level": "learning"}', 'still accepted');
-- A's proposal, made an hour before A's language was saved in the app: the app's is kept.
INSERT INTO public.nova_unconfirmed_proposals (id, user_id, turn_id, proposal_type, payload, proposed_summary, created_at) VALUES
    ('cccccccc-0000-0000-0000-00000000c002', 'aaaaaaaa-0000-0000-0000-00000000c0aa', gen_random_uuid(), 'coding_language',
     '{"language": "java"}', 'You code in Java', now() - interval '1 hour');
-- B's new student, no language yet.
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('dddddddd-0000-0000-0000-00000000c0dd', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'lc-d@example.test');
INSERT INTO public.users (id, email) VALUES ('dddddddd-0000-0000-0000-00000000c0dd', 'lc-d@example.test');
INSERT INTO public.nova_unconfirmed_proposals (id, user_id, turn_id, proposal_type, payload, proposed_summary) VALUES
    ('cccccccc-0000-0000-0000-00000000c003', 'dddddddd-0000-0000-0000-00000000c0dd', gen_random_uuid(), 'coding_language',
     '{"language": "python"}', 'You code in Python');

SET LOCAL ROLE service_role;
SELECT pg_temp.ok(public.nova_confirm_coding_language('aaaaaaaa-0000-0000-0000-00000000c0aa', 'cccccccc-0000-0000-0000-00000000c002')
    = 'superseded', 'a language saved after the proposal is kept');
SELECT pg_temp.ok(public.nova_confirm_coding_language('dddddddd-0000-0000-0000-00000000c0dd', 'cccccccc-0000-0000-0000-00000000c003')
    = 'confirmed', 'a first language is saved');
SELECT pg_temp.ok(public.nova_confirm_coding_language('dddddddd-0000-0000-0000-00000000c0dd', 'cccccccc-0000-0000-0000-00000000c003')
    = 'not_found', 'a proposal is confirmed once');
SELECT pg_temp.ok(public.nova_confirm_coding_language('aaaaaaaa-0000-0000-0000-00000000c0aa', 'cccccccc-0000-0000-0000-00000000c003')
    = 'not_found', 'another student''s proposal is not found');
RESET ROLE;
SELECT pg_temp.ok((SELECT language FROM public.student_coding_language WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000c0aa') = 'other',
    'A keeps the language saved in the app');
SELECT pg_temp.ok((SELECT language FROM public.student_coding_language WHERE user_id = 'dddddddd-0000-0000-0000-00000000c0dd') = 'python',
    'the confirmed language is the one the app reads');
SELECT pg_temp.ok((SELECT status FROM public.nova_unconfirmed_proposals WHERE id = 'cccccccc-0000-0000-0000-00000000c002') = 'rejected'
                  AND (SELECT status FROM public.nova_unconfirmed_proposals WHERE id = 'cccccccc-0000-0000-0000-00000000c003') = 'confirmed',
    'both proposals are resolved');

-- ---- deleting a student is never blocked by the day rule ------------------------------------
-- A has a result from an earlier day (which A could not delete) and is deleted while A is the
-- signed-in user, through public.users and through auth.users; the cascade removes the rows.
SELECT pg_temp.ok((SELECT count(*) FROM public.student_problem_results
                   WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000c0aa'
                     AND recorded_on < (now() AT TIME ZONE 'Asia/Kolkata')::date) = 1, 'A has an old result');
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-00000000c0aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-00000000c0aa', true);
SAVEPOINT delete_through_users;
DELETE FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-00000000c0aa';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_problem_results
                              WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000c0aa'),
    'deleting public.users removes the student''s old results');
ROLLBACK TO SAVEPOINT delete_through_users;
DELETE FROM auth.users WHERE id = 'aaaaaaaa-0000-0000-0000-00000000c0aa';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_problem_results
                              WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000c0aa')
                  AND NOT EXISTS (SELECT 1 FROM public.student_coding_language
                                  WHERE user_id = 'aaaaaaaa-0000-0000-0000-00000000c0aa'),
    'deleting the auth user removes the student''s old results and language');
-- B, still there, signed in: B's own delete of an old result is still refused.
SELECT set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
UPDATE public.student_problem_results SET recorded_on = recorded_on - 3
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-00000000c0bb","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-00000000c0bb', true);
SELECT pg_temp.expect_error($$DELETE FROM public.student_problem_results
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-00000000c0bb'$$, 'PR001');
RESET ROLE;

\echo 'test_level_check.sql: all assertions passed'
ROLLBACK;
