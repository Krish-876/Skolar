-- ============================================================
-- One goal record (20261231090000_one_goal.sql): the student_goals copy,
-- career_units checks and grants, student_gates.career_unit_id, and the
-- semester summary's goals.
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_one_goal.sql
--
-- Creates three users and their rows inside a transaction and ROLLS BACK.
-- The copy runs only for these users. Fails (ON_ERROR_STOP) if any assertion
-- does not hold.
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
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'one-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'one-b@example.test'),
    ('cccccccc-0000-0000-0000-0000000000cc', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'one-c@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'one-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'one-b@example.test'),
    ('cccccccc-0000-0000-0000-0000000000cc', 'one-c@example.test');

-- Career units that exist before the copy (as Nova or onboarding made them).
INSERT INTO public.career_units (id, user_id, name, confirmed_at, paused_at, source, created_at) VALUES
    -- matching: confirmed and unpaused, different case and spaces
    ('a0000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'dsa PRACTICE', '2026-07-01', NULL, 'onboarding', '2026-07-01'),
    -- paused
    ('a0000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'Reading', '2026-07-01', '2026-08-01', 'conversation', '2026-07-02'),
    -- unconfirmed
    ('a0000000-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'writing', NULL, NULL, 'conversation', '2026-07-03'),
    -- several matches: the newest is paused, two are unpaused (the newer one wins)
    ('a0000000-0000-0000-0000-000000000004', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'Interview prep', '2026-07-01', '2026-09-01', 'conversation', '2026-09-01'),
    ('a0000000-0000-0000-0000-000000000005', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'interview prep', '2026-07-01', NULL, 'conversation', '2026-07-01'),
    ('a0000000-0000-0000-0000-000000000006', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'Interview Prep ', '2026-07-01', NULL, 'conversation', '2026-08-01'),
    -- several matches, all paused: the newest wins
    ('a0000000-0000-0000-0000-000000000007', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'Kotlin', '2026-07-01', '2026-08-01', 'conversation', '2026-07-01'),
    ('a0000000-0000-0000-0000-000000000008', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'KOTLIN', '2026-07-01', '2026-08-02', 'conversation', '2026-08-05'),
    -- B's unit with A's goal name: never used for A
    ('b0000000-0000-0000-0000-000000000001', 'bbbbbbbb-0000-0000-0000-0000000000bb', 'Research', '2026-07-01', '2026-08-01', 'conversation', '2026-07-01');

INSERT INTO public.student_goals (user_id, title, weekly_minutes, created_at) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Research', 180, '2026-06-01'),            -- new
    ('aaaaaaaa-0000-0000-0000-0000000000aa', ' DSA practice ', 240, '2026-06-02'),      -- matching
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Reading', 90, '2026-06-03'),              -- paused
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Writing', 60, '2026-06-04'),              -- unconfirmed
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Interview prep', 120, '2026-06-05'),      -- several
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'kotlin', 45, '2026-06-06'),               -- several, all paused
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Research', 30, '2026-06-07');             -- B, own paused unit

-- ---- the copy -------------------------------------------------------------
SELECT public.copy_student_goals_to_career_units(
    ARRAY['aaaaaaaa-0000-0000-0000-0000000000aa', 'bbbbbbbb-0000-0000-0000-0000000000bb']::uuid[]);

-- new: a confirmed unit, source 'student', the goal's created_at, trimmed name
SELECT pg_temp.ok((SELECT count(*) = 1
                     AND bool_and(weekly_minutes = 180 AND confirmed_at IS NOT NULL AND paused_at IS NULL
                                  AND source = 'student' AND created_at = '2026-06-01')
                     FROM public.career_units
                    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND name = 'Research'),
                  'new goal: one confirmed unit with source student');
-- matching: the existing unit gets the minutes and keeps its name, source and confirmation
SELECT pg_temp.ok((SELECT weekly_minutes = 240 AND name = 'dsa PRACTICE' AND source = 'onboarding'
                          AND confirmed_at = '2026-07-01' AND paused_at IS NULL
                     FROM public.career_units WHERE id = 'a0000000-0000-0000-0000-000000000001'),
                  'matching goal: existing unit updated');
-- paused: un-paused
SELECT pg_temp.ok((SELECT weekly_minutes = 90 AND paused_at IS NULL
                     FROM public.career_units WHERE id = 'a0000000-0000-0000-0000-000000000002'),
                  'paused unit is un-paused');
-- unconfirmed: confirmed
SELECT pg_temp.ok((SELECT weekly_minutes = 60 AND confirmed_at IS NOT NULL
                     FROM public.career_units WHERE id = 'a0000000-0000-0000-0000-000000000003'),
                  'unconfirmed unit is confirmed');
-- several: the newest unpaused one; the others are untouched
SELECT pg_temp.ok((SELECT weekly_minutes = 120 FROM public.career_units
                    WHERE id = 'a0000000-0000-0000-0000-000000000006'), 'several: newest unpaused wins');
SELECT pg_temp.ok((SELECT bool_and(weekly_minutes IS NULL) FROM public.career_units
                    WHERE id IN ('a0000000-0000-0000-0000-000000000004', 'a0000000-0000-0000-0000-000000000005')),
                  'several: the others get no minutes');
SELECT pg_temp.ok((SELECT paused_at = '2026-09-01' FROM public.career_units
                    WHERE id = 'a0000000-0000-0000-0000-000000000004'), 'several: the paused one stays paused');
SELECT pg_temp.ok((SELECT weekly_minutes = 45 AND paused_at IS NULL FROM public.career_units
                    WHERE id = 'a0000000-0000-0000-0000-000000000008')
              AND (SELECT weekly_minutes IS NULL AND paused_at IS NOT NULL FROM public.career_units
                    WHERE id = 'a0000000-0000-0000-0000-000000000007'),
                  'several, all paused: the newest is used and un-paused');
-- B: own unit, never A's
SELECT pg_temp.ok((SELECT weekly_minutes = 30 AND paused_at IS NULL FROM public.career_units
                    WHERE id = 'b0000000-0000-0000-0000-000000000001'), 'B: own matching unit');
-- one weekly goal per student_goals row, and nothing else changed
SELECT pg_temp.ok((SELECT count(*) FROM public.career_units
                    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND weekly_minutes IS NOT NULL) = 6
              AND (SELECT count(*) FROM public.career_units
                    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa') = 9
              AND (SELECT count(*) FROM public.career_units
                    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb') = 1,
                  'one weekly goal per goal row; one new unit for A, none for B');
-- student_goals rows are kept
SELECT pg_temp.ok((SELECT count(*) FROM public.student_goals
                    WHERE user_id IN ('aaaaaaaa-0000-0000-0000-0000000000aa', 'bbbbbbbb-0000-0000-0000-0000000000bb')) = 7,
                  'student_goals rows are kept');

-- ---- checks (as the table owner) -----------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', 'Too little', 14)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', 'Too much', 3001)$$, '23514');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (user_id, name, weekly_minutes) VALUES
    ('cccccccc-0000-0000-0000-0000000000cc', 'Fifteen', 15),
    ('cccccccc-0000-0000-0000-0000000000cc', 'Three thousand', 3000),
    ('cccccccc-0000-0000-0000-0000000000cc', 'No weekly time', NULL)$$) = 3, '15, 3000 and null minutes are allowed');
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', '   ', 60)$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', repeat('x', 61), 60)$$, '23514');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', '  ' || repeat('y', 60) || '  ', 60)$$) = 1,
    '60 characters after trimming is allowed');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (user_id, name)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', repeat('z', 80))$$) = 1,
    'a long name is fine without weekly minutes (Nova interests)');
SELECT pg_temp.expect_error($$UPDATE public.career_units SET weekly_minutes = 60
    WHERE user_id = 'cccccccc-0000-0000-0000-0000000000cc' AND name = repeat('z', 80)$$, '23514');
-- Unique per student ignoring case and spaces, only among rows with minutes.
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', ' fifteen ', 60)$$, '23505');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (user_id, name)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', 'FIFTEEN')$$) = 1,
    'the same name without minutes is allowed');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (user_id, name, weekly_minutes)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', 'Research', 60)$$) = 1,
    'another student may use the same goal name');
-- Onboarding's ON CONFLICT still has its index.
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'public'
                           AND indexname = 'career_units_user_active_name_uidx'), 'onboarding index kept');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (user_id, name, confirmed_at, source)
    VALUES ('cccccccc-0000-0000-0000-0000000000cc', 'Fifteen', now(), 'onboarding')
    ON CONFLICT (user_id, name) WHERE paused_at IS NULL DO NOTHING$$) = 0, 'onboarding ON CONFLICT works');

-- ---- student A: own career units -----------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

SELECT pg_temp.ok((SELECT count(*) FROM public.career_units) = 9, 'A sees only own units');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (id, user_id, name, weekly_minutes, confirmed_at, source)
    VALUES ('a0000000-0000-0000-0000-0000000000a1', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'Open source', 150, now(), 'student')$$) = 1,
    'A adds a goal');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.career_units SET paused_at = now()
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$) = 1, 'A pauses a goal');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.career_units SET paused_at = NULL
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$) = 1, 'A resumes a goal');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.career_units SET weekly_minutes = NULL
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$) = 1, 'A removes the weekly time');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.career_units SET weekly_minutes = 150
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$) = 1, 'A sets it again');
-- Renaming to another goal's name (ignoring case) is refused.
SELECT pg_temp.expect_error($$UPDATE public.career_units SET name = 'RESEARCH'
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$, '23505');
-- Resuming into a clash is refused: while the Reading goal is paused, an
-- unpaused unit with the same exact name can appear (as Nova or onboarding may
-- add one); resuming the goal then breaks the onboarding index.
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.career_units SET paused_at = now()
    WHERE id = 'a0000000-0000-0000-0000-000000000002'$$) = 1, 'A pauses Reading');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.career_units (id, user_id, name, confirmed_at)
    VALUES ('a0000000-0000-0000-0000-0000000000a2', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'Reading', now())$$) = 1,
    'an unpaused Reading unit without minutes');
SELECT pg_temp.expect_error($$UPDATE public.career_units SET paused_at = NULL
    WHERE id = 'a0000000-0000-0000-0000-000000000002'$$, '23505');
-- No client deletes a career unit.
SELECT pg_temp.expect_error($$DELETE FROM public.career_units
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$, '42501');
-- B's rows are out of reach.
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.career_units SET weekly_minutes = 15
    WHERE id = 'b0000000-0000-0000-0000-000000000001'$$) = 0, 'A cannot update B''s unit');
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Planted')$$, '42501');
-- student_goals is read-only now.
SELECT pg_temp.ok((SELECT count(*) FROM public.student_goals) = 6, 'A still reads own student_goals');
SELECT pg_temp.expect_error($$INSERT INTO public.student_goals (title, weekly_minutes) VALUES ('New', 60)$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.student_goals SET weekly_minutes = 60$$, '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.student_goals$$, '42501');
-- The copy is internal.
SELECT pg_temp.expect_error($$SELECT public.copy_student_goals_to_career_units()$$, '42501');

-- ---- student A: deadlines linked to goals -----------------------------------
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_gates (id, title, kind, due_date, career_unit_id)
    VALUES ('a1000000-0000-0000-0000-000000000001', 'GSoC proposal', 'proposal', '2027-03-01',
            'a0000000-0000-0000-0000-0000000000a1')$$) = 1, 'A links a deadline to own goal');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.student_gates (id, title, kind, due_date)
    VALUES ('a1000000-0000-0000-0000-000000000002', 'No goal', 'form', '2027-03-02')$$) = 1,
    'a deadline needs no goal');
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (title, kind, due_date, career_unit_id)
    VALUES ('Theirs', 'form', '2027-03-01', 'b0000000-0000-0000-0000-000000000001')$$, '23503');
SELECT pg_temp.expect_error($$UPDATE public.student_gates SET career_unit_id = 'b0000000-0000-0000-0000-000000000001'
    WHERE id = 'a1000000-0000-0000-0000-000000000002'$$, '23503');
SELECT pg_temp.expect_error($$UPDATE public.student_gates SET career_unit_id = gen_random_uuid()
    WHERE id = 'a1000000-0000-0000-0000-000000000002'$$, '23503');
RESET ROLE;

-- Refused for the owner too: the database, not RLS, keeps goals per student.
SELECT pg_temp.expect_error($$INSERT INTO public.student_gates (user_id, title, kind, due_date, career_unit_id)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Theirs', 'form', '2027-03-01',
            'b0000000-0000-0000-0000-000000000001')$$, '23503');
-- A goal cannot move to another student while a deadline names it.
SELECT pg_temp.expect_error($$UPDATE public.career_units SET user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'
    WHERE id = 'a0000000-0000-0000-0000-0000000000a1'$$, '23503');
-- Deleting a goal clears only the link; the deadline stays as it was.
DELETE FROM public.career_units WHERE id = 'a0000000-0000-0000-0000-0000000000a1';
SELECT pg_temp.ok((SELECT career_unit_id IS NULL AND user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'
                          AND title = 'GSoC proposal' AND due_date = '2027-03-01' AND done_at IS NULL
                     FROM public.student_gates WHERE id = 'a1000000-0000-0000-0000-000000000001'),
                  'deleting the goal keeps the deadline');

-- ---- anon -----------------------------------------------------------------
SELECT pg_temp.ok(NOT has_table_privilege('anon', 'public.career_units',
                      'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER'), 'anon has no privilege');
SELECT pg_temp.ok(has_table_privilege('authenticated', 'public.career_units', 'SELECT, INSERT, UPDATE')
              AND NOT has_table_privilege('authenticated', 'public.career_units', 'DELETE')
              AND NOT has_table_privilege('authenticated', 'public.career_units', 'TRUNCATE'),
                  'authenticated: select, insert, update only');
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.career_units$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.career_units (user_id, name)
    VALUES ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Anon')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.career_units SET weekly_minutes = 60$$, '42501');
RESET ROLE;

-- ---- Nova's triggers see a goal added in the app ----------------------------
INSERT INTO public.career_units (id, user_id, name, weekly_minutes, confirmed_at, source) VALUES
    ('c0000000-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-0000000000cc', 'Robotics', 120, now(), 'student');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM public.get_nova_triggers('cccccccc-0000-0000-0000-0000000000cc')
                           WHERE trigger_reason = 'career_unit_new' AND unit_id = 'c0000000-0000-0000-0000-000000000001'
                             AND detail ->> 'source' = 'student'),
                  'get_nova_triggers: career_unit_new for an app goal');
UPDATE public.career_units SET paused_at = now() WHERE id = 'c0000000-0000-0000-0000-000000000001';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.get_nova_triggers('cccccccc-0000-0000-0000-0000000000cc')
                               WHERE unit_id = 'c0000000-0000-0000-0000-000000000001'),
                  'get_nova_triggers: nothing for a paused goal');

-- ---- semester summary -------------------------------------------------------
INSERT INTO public.student_semesters (id, user_id, label, year_of_study, semester, starts_on, ends_on, credits) VALUES
    ('a2000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-S1', 2, 1, '2026-07-25', '2026-12-18', 20);
INSERT INTO public.tasks (id, user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason,
                          status, origin, completed_at) VALUES
    ('a3000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-08', '2026-11-10',
     'Reading', 'reading ', 1800, 1, 'r', 'done', 'nova', '2026-11-10 18:00+05:30');
INSERT INTO public.activity_log (user_id, completed_on, duration_seconds, task_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-10', 1800, 'a3000000-0000-0000-0000-000000000001');
-- Reading is still paused (above): listed, as it keeps its weekly minutes.

SELECT pg_temp.ok(public.student_semester_summary('a2000000-0000-0000-0000-000000000001', '2026-12-18') -> 'goals'
    = '[{"title": "Research", "weekly_minutes": 180, "focused_minutes": 0},
        {"title": "dsa PRACTICE", "weekly_minutes": 240, "focused_minutes": 0},
        {"title": "Reading", "weekly_minutes": 90, "focused_minutes": 30},
        {"title": "writing", "weekly_minutes": 60, "focused_minutes": 0},
        {"title": "Interview Prep", "weekly_minutes": 120, "focused_minutes": 0},
        {"title": "KOTLIN", "weekly_minutes": 45, "focused_minutes": 0}]'::jsonb,
    'summary goals: career units with weekly minutes, oldest first, paused included, B''s excluded');
SELECT pg_temp.ok((SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(
        public.student_semester_summary('a2000000-0000-0000-0000-000000000001', '2026-12-18')) k)
    = ARRAY['cgpa', 'counted_from', 'counted_to', 'credits', 'deadlines', 'ends_on', 'goals', 'label',
            'semester', 'starts_on', 'subjects', 'tasks_done', 'total_focused_minutes', 'year_of_study'],
    'summary: same keys');
-- A unit without weekly minutes is not a weekly goal.
UPDATE public.career_units SET weekly_minutes = NULL WHERE id = 'a0000000-0000-0000-0000-000000000003';
SELECT pg_temp.ok(NOT (public.student_semester_summary('a2000000-0000-0000-0000-000000000001', '2026-12-18') -> 'goals')
    @> '[{"title": "writing"}]'::jsonb, 'summary: a removed goal is left out');

-- A saved summary is never rewritten.
INSERT INTO public.student_semesters (id, user_id, label, year_of_study, semester, starts_on, ends_on, credits,
                                      closed_at, summary) VALUES
    ('b2000000-0000-0000-0000-000000000001', 'bbbbbbbb-0000-0000-0000-0000000000bb', '2026-S1', 2, 1,
     '2026-07-25', '2026-12-18', 20, '2026-12-19',
     '{"goals": [{"title": "Old goal", "weekly_minutes": 60, "focused_minutes": 10}]}');
UPDATE public.career_units SET weekly_minutes = 300 WHERE id = 'b0000000-0000-0000-0000-000000000001';
SELECT pg_temp.ok((SELECT summary = '{"goals": [{"title": "Old goal", "weekly_minutes": 60, "focused_minutes": 10}]}'::jsonb
                     FROM public.student_semesters WHERE id = 'b2000000-0000-0000-0000-000000000001'),
                  'saved summary unchanged');

-- ---- cascade --------------------------------------------------------------
-- A student with a goal-linked deadline can still be deleted.
INSERT INTO public.student_gates (user_id, title, kind, due_date, career_unit_id) VALUES
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'Linked', 'form', '2027-01-10', 'b0000000-0000-0000-0000-000000000001');
DELETE FROM public.users WHERE id = 'bbbbbbbb-0000-0000-0000-0000000000bb';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.career_units WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb')
              AND NOT EXISTS (SELECT 1 FROM public.student_gates WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'),
                  'units and deadlines go with their user');

SELECT 'one_goal: OK' AS result;
ROLLBACK;
