-- ============================================================
-- student_gates RLS and checks (20261226090000_student_gates.sql).
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_gates.sql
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
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'gate-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'gate-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'gate-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'gate-b@example.test');
INSERT INTO public.student_gates (id, user_id, title, kind, due_date) VALUES
    ('bbbbbbbb-1111-0000-0000-0000000000bb', 'bbbbbbbb-0000-0000-0000-0000000000bb', 'B registration', 'registration', '2027-01-15');

-- ---- checks (as the table owner) -----------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '   ', 'form', '2027-01-01')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', repeat('x', 121), 'form', '2027-01-01')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Bad kind', 'exam', '2027-01-01')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date, lead_days)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Too early', 'form', '2027-01-01', 181)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date, lead_days)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Negative', 'form', '2027-01-01', -1)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'No date', 'form')$$, '23502');
SELECT pg_temp.ok(
    (SELECT lead_days = 7 AND done_at IS NULL FROM public.student_gates
     WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'),
    'lead_days defaults to 7, done_at to null');

-- ---- student A ------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

-- user_id defaults to the caller.
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_gates (id, title, kind, due_date)
    VALUES ('aaaaaaaa-1111-0000-0000-0000000000aa', 'Course registration', 'registration', '2027-01-10')$$) = 1,
    'A inserts own gate');
SELECT pg_temp.ok((SELECT user_id FROM public.student_gates
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa') = 'aaaaaaaa-0000-0000-0000-0000000000aa',
    'user_id defaults to auth.uid()');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_gates SET done_at = now()
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa'$$) = 1, 'A marks own gate done');
SELECT pg_temp.ok((SELECT count(*) FROM public.student_gates) = 1, 'A sees only own rows');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_gates
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'A cannot read B''s gates');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Planted', 'form', '2027-01-01')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.student_gates SET user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa'$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.student_gates SET title = 'Hijacked'
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'$$) = 0, 'A cannot update B''s gate');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_gates
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'$$) = 0, 'A cannot delete B''s gate');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.student_gates
    WHERE id = 'aaaaaaaa-1111-0000-0000-0000000000aa'$$) = 1, 'A deletes own gate');
RESET ROLE;

SELECT pg_temp.ok((SELECT title = 'B registration' AND done_at IS NULL FROM public.student_gates
    WHERE id = 'bbbbbbbb-1111-0000-0000-0000000000bb'), 'B''s gate is unchanged');

-- ---- anon -----------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.student_gates$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Anon', 'form', '2027-01-01')$$, '42501');
RESET ROLE;

SELECT 'student_gates: OK' AS result;
ROLLBACK;
