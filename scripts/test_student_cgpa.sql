-- ============================================================
-- student_cgpa RLS and checks (20261228090000_student_cgpa.sql).
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_cgpa.sql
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
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'cgpa-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'cgpa-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'cgpa-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'cgpa-b@example.test');
INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa) VALUES
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 8.60, 80, 8.75);

-- ---- checks (as the table owner) -----------------------------------------
-- CGPAs 0 to 10.
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 10.01, 20, 9)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', -0.01, 20, 9)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 8, 20, 10.01)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 8, 20, -0.01)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 8, 20)$$, '23502');
-- credits_completed 0 to 400.
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 8, 401, 9)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 8, -1, 9)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 8, NULL, 9)$$, '23502');
-- current_cgpa may be null only with no completed credits.
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', NULL, 1, 9)$$, '23514');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', NULL, 0, 9)$$) = 1,
    'null current_cgpa with 0 completed credits is allowed');
DELETE FROM public.student_cgpa WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
-- Edges are allowed.
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 0, 400, 10)$$) = 1,
    'CGPA 0 and 10, 400 credits are allowed');
DELETE FROM public.student_cgpa WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
-- One row per student.
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 8, 20, 9)$$, '23505');
-- user_id must be a user.
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', 8, 20, 9)$$, '23503');
-- updated_at moves on update.
UPDATE public.student_cgpa SET updated_at = '2020-01-01' WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb';
SELECT pg_temp.ok((SELECT updated_at > '2020-01-02' FROM public.student_cgpa
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'updated_at is set by the trigger');

-- ---- student A ------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

-- user_id defaults to the caller.
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_cgpa (current_cgpa, credits_completed, target_cgpa)
    VALUES (7.5, 40, 8)$$) = 1, 'A inserts own row');
SELECT pg_temp.ok((SELECT user_id FROM public.student_cgpa) = 'aaaaaaaa-0000-0000-0000-0000000000aa',
    'user_id defaults to auth.uid()');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (current_cgpa, credits_completed, target_cgpa)
    VALUES (7.5, 40, 8)$$, '23505');
-- Upsert on the primary key, as the app saves.
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 7.75, 60, 8.25)
    ON CONFLICT (user_id) DO UPDATE SET current_cgpa = excluded.current_cgpa,
        credits_completed = excluded.credits_completed, target_cgpa = excluded.target_cgpa$$) = 1,
    'A upserts own row');
SELECT pg_temp.ok((SELECT target_cgpa = 8.25 AND credits_completed = 60 FROM public.student_cgpa),
    'upsert updated the row');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_cgpa SET target_cgpa = 8.5
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$) = 1, 'A edits own row');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_cgpa) = 1, 'A sees only own row');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_cgpa
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'A cannot read B''s row');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 5, 20, 5)
    ON CONFLICT (user_id) DO UPDATE SET target_cgpa = excluded.target_cgpa$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.student_cgpa SET user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_cgpa SET target_cgpa = 1
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'$$) = 0, 'A cannot update B''s row');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_cgpa
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'$$) = 0, 'A cannot delete B''s row');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_cgpa
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$) = 1, 'A deletes own row');
RESET ROLE;

SELECT pg_temp.ok((SELECT current_cgpa = 8.60 AND credits_completed = 80 AND target_cgpa = 8.75
    FROM public.student_cgpa WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'),
    'B''s row is unchanged');

-- ---- anon -----------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.student_cgpa$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 5, 20, 5)$$, '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.student_cgpa$$, '42501');
RESET ROLE;

-- ---- service_role: read only ----------------------------------------------
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.ok((SELECT count(*) FROM public.student_cgpa
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb') = 1, 'service_role reads rows');
SELECT pg_temp.expect_error($$INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 5, 20, 5)$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.student_cgpa SET target_cgpa = 1$$, '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.student_cgpa$$, '42501');
RESET ROLE;

-- ---- users table untouched -------------------------------------------------
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'users' AND column_name ILIKE '%cgpa%'),
    'users has no CGPA column');

-- ---- cascade --------------------------------------------------------------
DELETE FROM public.users WHERE id = 'bbbbbbbb-0000-0000-0000-0000000000bb';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_cgpa
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'the row goes with its user');

SELECT 'student_cgpa: OK' AS result;
ROLLBACK;
