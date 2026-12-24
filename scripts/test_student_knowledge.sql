-- ============================================================
-- student_knowledge RLS and checks, and study_topics.stage
-- (20261224100000_student_knowledge.sql).
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_knowledge.sql
--
-- Creates two users and their rows inside a transaction and ROLLS BACK.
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

CREATE FUNCTION pg_temp.affected(p_sql text) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE n integer;
BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;

-- ---- fixtures -----------------------------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'know-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'know-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'know-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'know-b@example.test');
INSERT INTO public.student_knowledge (user_id, track, level) VALUES
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'os', 'comfortable');

-- ---- checks (as the table owner) -----------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'os', 'expert')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '  ', 'learning')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'os', 'learning')$$, '23505');
SELECT pg_temp.ok(
    (SELECT is_nullable = 'YES' AND column_default IS NULL FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'study_topics' AND column_name = 'stage'),
    'study_topics.stage is nullable with no default');

-- ---- student A ------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'os', 'learning')$$) = 1, 'A inserts own level');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_knowledge SET level = 'comfortable'
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'os'$$) = 1, 'A updates own level');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_knowledge) = 1, 'A sees only own rows');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_knowledge
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'A cannot read B''s level');
SELECT pg_temp.expect_error($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'dsa', 'learning')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.student_knowledge SET user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_knowledge SET level = 'not_started'
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'$$) = 0, 'A cannot update B''s level');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_knowledge
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'$$) = 0, 'A cannot delete B''s level');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_knowledge
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$) = 1, 'A deletes own level');
RESET ROLE;

SELECT pg_temp.ok((SELECT level FROM public.student_knowledge
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb' AND track = 'os') = 'comfortable',
    'B''s row is unchanged');

-- ---- anon -----------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.student_knowledge$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_knowledge (user_id, track, level)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'web', 'learning')$$, '42501');
RESET ROLE;

SELECT 'student_knowledge: OK' AS result;
ROLLBACK;
