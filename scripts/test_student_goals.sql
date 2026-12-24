-- ============================================================
-- student_goals RLS and checks (20261227090000_student_goals.sql).
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_goals.sql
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
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'goal-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'goal-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'goal-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'goal-b@example.test');
INSERT INTO public.student_goals (id, user_id, title, weekly_minutes) VALUES
    ('bbbbbbbb-1111-0000-0000-0000000000bb', 'bbbbbbbb-0000-0000-0000-0000000000bb', 'Research', 180);

-- ---- checks (as the table owner) -----------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '   ', 60)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', repeat('x', 61), 60)$$, '23514');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '  ' || repeat('y', 60) || '  ', 60)$$) = 1,
    '60 characters after trimming is allowed');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Too little', 14)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Too much', 3001)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'No minutes')$$, '23502');
-- Unique per student ignoring case and surrounding spaces; another student may reuse a title.
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', ' research ', 60)$$, '23505');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'RESEARCH', 60)$$) = 1,
    'another student may use the same title');
-- updated_at moves on update.
UPDATE public.student_goals SET updated_at = '2020-01-01' WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb';
SELECT pg_temp.ok((SELECT updated_at > '2020-01-02' FROM public.student_goals
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'), 'updated_at is set by the trigger');
DELETE FROM public.student_goals WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa';

-- ---- student A ------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

-- user_id defaults to the caller.
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_goals (id, title, weekly_minutes)
    VALUES ('aaaaaaaa-1111-0000-0000-0000000000aa', 'Reading', 120)$$) = 1,
    'A inserts own goal');
SELECT pg_temp.ok((SELECT user_id FROM public.student_goals
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa') = 'aaaaaaaa-0000-0000-0000-0000000000aa',
    'user_id defaults to auth.uid()');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (title, weekly_minutes)
    VALUES ('READING ', 60)$$, '23505');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_goals SET weekly_minutes = 150
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa'$$) = 1, 'A edits own goal');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_goals) = 1, 'A sees only own rows');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_goals
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'A cannot read B''s goals');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Planted', 60)$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.student_goals SET user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa'$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_goals SET weekly_minutes = 15
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'$$) = 0, 'A cannot update B''s goal');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_goals
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'$$) = 0, 'A cannot delete B''s goal');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_goals
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa'$$) = 1, 'A deletes own goal');
RESET ROLE;

SELECT pg_temp.ok((SELECT title = 'Research' AND weekly_minutes = 180 FROM public.student_goals
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'), 'B''s goal is unchanged');

-- ---- anon -----------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.student_goals$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (user_id, title, weekly_minutes)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Anon', 60)$$, '42501');
RESET ROLE;

-- ---- cascade --------------------------------------------------------------
DELETE FROM public.users WHERE id = 'bbbbbbbb-0000-0000-0000-0000000000bb';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_goals
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'), 'goals go with their user');

SELECT 'student_goals: OK' AS result;
ROLLBACK;
