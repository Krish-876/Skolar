-- ============================================================
-- student_semesters functions, RLS and user_subjects rules
-- (20261230090000_student_semesters.sql).
--
-- HOW TO RUN (against a local/dev DB with the migrations applied, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_student_semesters.sql
-- The backfill has its own script: scripts/test_student_semesters_backfill.sql
-- (run it before the migration is applied).
--
-- Creates users and their rows inside a transaction and ROLLS BACK. "Today" is
-- pinned per scenario by replacing public.student_today() inside the
-- transaction. Fails (ON_ERROR_STOP) if any assertion does not hold.
--
-- Covers: 1 January rollover, closing early and late, break, double close,
-- reopen, retake, year 5, exam still ahead, own tasks untouched, another user
-- refused, closed semesters kept, dates, credits and results.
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

-- "Today", pinned (rolled back with the rest).
CREATE OR REPLACE FUNCTION public.student_today() RETURNS date
LANGUAGE sql STABLE SET search_path = public, pg_temp
AS $$ SELECT current_setting('skolar.test_today')::date $$;

-- ---- fixtures -----------------------------------------------------------
INSERT INTO public.institutions (id, name, short_name) VALUES
    ('11111111-0000-0000-0000-000000000001', 'Semester Institute', 'SI'),
    ('11111111-0000-0000-0000-000000000002', 'Other Institute', 'OI');
INSERT INTO public.campuses (id, institution_id, name, short_name) VALUES
    ('22222222-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001', 'Main', 'M'),
    ('22222222-0000-0000-0000-000000000002', '11111111-0000-0000-0000-000000000002', 'Other', 'O');
INSERT INTO public.subjects (id, institution_id, campus_id, name, short_name, academic_year, semester, credits) VALUES
    ('33333333-0000-0000-0000-00000000000a', '11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Operating Systems', 'OS', 3, 1, 4),
    ('33333333-0000-0000-0000-00000000000b', '11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Databases', 'DBMS', 3, 1, 3),
    ('33333333-0000-0000-0000-00000000000c', '11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Networks', 'CN', 3, 2, 3),
    ('33333333-0000-0000-0000-00000000000e', '11111111-0000-0000-0000-000000000002', '22222222-0000-0000-0000-000000000002', 'Elsewhere', 'EL', 3, 2, 3);
INSERT INTO public.custom_subjects (id, institution_id, course_code, name, credits) VALUES
    ('44444444-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001', 'SI F201', 'Elective', 2);

INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sem-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sem-b@example.test'),
    ('cccccccc-0000-0000-0000-0000000000cc', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sem-c@example.test'),
    ('dddddddd-0000-0000-0000-0000000000dd', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sem-d@example.test');
INSERT INTO public.users (id, email, campus_id, institution_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'sem-a@example.test', '22222222-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'sem-b@example.test', '22222222-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001'),
    ('cccccccc-0000-0000-0000-0000000000cc', 'sem-c@example.test', '22222222-0000-0000-0000-000000000001', '11111111-0000-0000-0000-000000000001'),
    ('dddddddd-0000-0000-0000-0000000000dd', 'sem-d@example.test', NULL, NULL);
INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 8.00, 60, 8.50);

-- ---- labels: 1 January rollover ------------------------------------------
-- An even semester belongs to the year it ends in, an odd one to the year it
-- starts in, so the label never depends on the day it is asked.
SELECT pg_temp.ok(public.semester_label_for(1, '2026-08-01', '2026-12-18') = '2026-S1', 'odd 2026');
SELECT pg_temp.ok(public.semester_label_for(2, '2027-01-06', '2027-05-15') = '2027-S2', 'even 2027');
SELECT pg_temp.ok(public.semester_label_for(2, '2026-12-28', '2027-05-15') = '2027-S2', 'even starting in December is still 2027-S2');
SELECT pg_temp.ok(public.semester_label_key('2026-S1') < public.semester_label_key('2027-S2')
              AND public.semester_label_key('2027-S2') < public.semester_label_key('2027-S1'), 'label order');
SELECT pg_temp.ok(public.semester_label_key('Spring') IS NULL, 'unreadable label');

-- ---- A: onboarding --------------------------------------------------------
SELECT set_config('skolar.test_today', '2026-08-10', true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

SELECT pg_temp.ok((public.open_first_semester(3, 1, '2026-08-01', '2026-12-18', 20) ->> 'status') = 'created',
    'first semester created');
-- Corrected during onboarding: no subjects and no history yet, so it is replaced.
SELECT pg_temp.ok((public.open_first_semester(3, 1, '2026-07-25', '2026-12-18') ->> 'status') = 'updated',
    'first semester corrected');
SELECT pg_temp.ok((SELECT label = '2026-S1' AND starts_on = '2026-07-25' AND credits = 20 AND closed_at IS NULL
    FROM public.student_semesters), 'A sees one open semester, credits kept');
RESET ROLE;
SELECT pg_temp.ok((SELECT academic_year = 3 AND current_semester = 1 AND semester_credits = 20
    FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'users in step after onboarding');

-- Subjects of the open semester, added by the student.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
INSERT INTO public.user_subjects (id, user_id, subject_id, custom_subject_id, semester) VALUES
    ('55555555-0000-0000-0000-00000000000a', 'aaaaaaaa-0000-0000-0000-0000000000aa', '33333333-0000-0000-0000-00000000000a', NULL, '2026-S1'),
    ('55555555-0000-0000-0000-00000000000b', 'aaaaaaaa-0000-0000-0000-0000000000aa', '33333333-0000-0000-0000-00000000000b', NULL, '2026-S1'),
    ('55555555-0000-0000-0000-00000000000f', 'aaaaaaaa-0000-0000-0000-0000000000aa', NULL, '44444444-0000-0000-0000-000000000001', '2026-S1');
-- A semester that is not theirs (or does not exist) is refused.
SELECT pg_temp.expect_error($$INSERT INTO public.user_subjects (user_id, subject_id, semester)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '33333333-0000-0000-0000-00000000000c', '2027-S2')$$, '42501');
RESET ROLE;

INSERT INTO public.user_subject_exams (user_subject_id, exam_type, exam_date) VALUES
    ('55555555-0000-0000-0000-00000000000a', 'compre', '2026-12-10'),   -- OS: over by the close
    ('55555555-0000-0000-0000-00000000000b', 'compre', '2027-01-03');   -- DBMS: still ahead at the close
INSERT INTO public.career_units (id, user_id, name, weekly_minutes, confirmed_at, source, created_at) VALUES
    ('77777777-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', 'DSA practice', 180, '2026-08-02', 'student', '2026-08-02');
INSERT INTO public.student_gates (user_id, title, kind, due_date, done_at) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Internship form', 'form', '2026-11-01', '2026-10-30 10:00+05:30'),
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Project proposal', 'proposal', '2026-12-01', NULL),
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'Next term form', 'form', '2027-03-01', NULL);

INSERT INTO public.tasks (id, user_id, week_start, planned_for, user_subject_id, study_topic_id, topic, title,
                          timer_seconds, priority, reason, status, origin, completed_at) VALUES
    ('66666666-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-12-20', '2026-12-27', '55555555-0000-0000-0000-00000000000a', NULL, 'OS', 'Nova OS', 1800, 1, 'r', 'pending', 'nova', NULL),
    ('66666666-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-12-20', '2026-12-27', '55555555-0000-0000-0000-00000000000b', NULL, 'DBMS', 'Nova DBMS', 1800, 1, 'r', 'pending', 'nova', NULL),
    ('66666666-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-12-20', '2026-12-27', '55555555-0000-0000-0000-00000000000a', NULL, 'OS', 'My OS notes', 1800, 1, 'r', 'pending', 'student', NULL),
    ('66666666-0000-0000-0000-000000000004', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-08', '2026-11-10', '55555555-0000-0000-0000-00000000000a', NULL, 'OS', 'Nova OS done', 1800, 1, 'r', 'done', 'nova', '2026-11-10 18:00+05:30'),
    ('66666666-0000-0000-0000-000000000005', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-12-20', '2026-12-27', NULL, NULL, 'DSA practice', 'DSA practice', 1800, 1, 'r', 'pending', 'nova', NULL),
    ('66666666-0000-0000-0000-000000000006', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-08', '2026-11-11', '55555555-0000-0000-0000-00000000000a', NULL, 'OS', 'Nova OS missed', 1800, 1, 'r', 'missed', 'nova', NULL),
    ('66666666-0000-0000-0000-000000000007', 'aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-08', '2026-11-12', NULL, NULL, 'DSA practice', 'DSA practice', 3000, 1, 'r', 'done', 'nova', '2026-11-12 18:00+05:30');
INSERT INTO public.activity_log (user_id, completed_on, duration_seconds, task_id) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-10', 1800, '66666666-0000-0000-0000-000000000004'),  -- OS, 30 min
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-12', 3000, '66666666-0000-0000-0000-000000000007'),  -- goal, 50 min
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '2026-07-20', 600, NULL),    -- before the semester
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '2026-11-10', 40, NULL),     -- under the 60 s minimum
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '2026-12-24', 600, NULL);    -- after ends_on, before the close
INSERT INTO public.study_topics (id, scope, campus_id, subject_id, name, est_minutes) VALUES
    ('88888888-0000-0000-0000-000000000001', 'college', '22222222-0000-0000-0000-000000000001', '33333333-0000-0000-0000-00000000000a', 'Paging', 60),
    ('88888888-0000-0000-0000-000000000002', 'college', '22222222-0000-0000-0000-000000000001', '33333333-0000-0000-0000-00000000000a', 'Scheduling', 60);
INSERT INTO public.study_progress (user_id, study_topic_id, status) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '88888888-0000-0000-0000-000000000001', 'done'),
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '88888888-0000-0000-0000-000000000002', 'in_progress');
-- Date the "done" event inside the semester (the table is append-only, so its
-- triggers are paused for this one fixture update).
SET LOCAL session_replication_role = replica;
UPDATE public.study_progress_events SET created_at = '2026-11-11 12:00+05:30'
 WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
SET LOCAL session_replication_role = origin;

CREATE TEMP TABLE before_close AS
SELECT id, status, updated_at FROM public.tasks WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
GRANT SELECT ON before_close TO authenticated;

-- ---- A: close late (ends 18 Dec, closed 25 Dec), next starts 6 Jan --------
SELECT set_config('skolar.test_today', '2026-12-25', true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);

-- Bad input and a semester that is not later.
SELECT pg_temp.expect_error($$SELECT public.close_semester(6, 2, '2027-01-06', '2027-05-15')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.close_semester(3, 3, '2027-01-06', '2027-05-15')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.close_semester(3, 2, '2027-05-15', '2027-01-06')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.close_semester(3, 2, NULL, '2027-05-15')$$, '22004');
SELECT pg_temp.expect_error($$SELECT public.close_semester(2, 2, '2026-01-06', '2026-05-15')$$, 'SM002');
-- A subject from another campus is refused, and nothing changes.
SELECT pg_temp.expect_error($$SELECT public.close_semester(3, 2, '2027-01-06', '2027-05-15',
    ARRAY['33333333-0000-0000-0000-00000000000e']::uuid[])$$, '42501');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(closed_at IS NULL) FROM public.student_semesters),
    'a refused close changes nothing');

-- The close: CN and a retake of OS ticked.
CREATE TEMP TABLE close1 AS
SELECT public.close_semester(3, 2, '2027-01-06', '2027-05-15',
    ARRAY['33333333-0000-0000-0000-00000000000c', '33333333-0000-0000-0000-00000000000a',
          '33333333-0000-0000-0000-00000000000c']::uuid[]) AS r;
SELECT pg_temp.ok((SELECT r ->> 'status' = 'closed' AND (r ->> 'tasks_dropped')::integer = 1
                      AND r #>> '{semester,label}' = '2027-S2' AND r #>> '{closed,label}' = '2026-S1'
                     FROM close1), 'closed 2026-S1, opened 2027-S2, one task dropped');

-- Summary.
SELECT pg_temp.ok((SELECT
        summary ->> 'starts_on' = '2026-07-25' AND summary ->> 'ends_on' = '2026-12-18'
    AND summary ->> 'counted_to' = '2026-12-25'
    AND (summary ->> 'credits')::integer = 20
    AND (summary ->> 'total_focused_minutes')::integer = 90
    AND (summary ->> 'tasks_done')::integer = 2
    AND jsonb_array_length(summary -> 'subjects') = 3
    AND summary -> 'goals' = '[{"title": "DSA practice", "weekly_minutes": 180, "focused_minutes": 50}]'::jsonb
    AND summary #> '{deadlines,done}' = '[{"title": "Internship form", "due_date": "2026-11-01"}]'::jsonb
    AND summary #> '{deadlines,missed}' = '[{"title": "Project proposal", "due_date": "2026-12-01"}]'::jsonb
    AND summary -> 'cgpa' = '{"current_cgpa": 8.00, "target_cgpa": 8.50, "credits_completed": 60}'::jsonb
    FROM public.student_semesters WHERE label = '2026-S1'), 'summary totals');
SELECT pg_temp.ok((SELECT s ->> 'short_name' = 'OS' AND (s ->> 'credits')::integer = 4
        AND (s ->> 'focused_minutes')::integer = 30 AND (s ->> 'topics_done')::integer = 1
        AND s -> 'exams' = '[{"date": "2026-12-10", "type": "compre"}]'::jsonb
    FROM public.student_semesters, jsonb_array_elements(summary -> 'subjects') s
    WHERE label = '2026-S1' AND s ->> 'name' = 'Operating Systems'), 'summary: OS');
SELECT pg_temp.ok((SELECT (s ->> 'credits')::integer = 2 AND s ->> 'short_name' = 'SI F201'
    FROM public.student_semesters, jsonb_array_elements(summary -> 'subjects') s
    WHERE label = '2026-S1' AND s ->> 'name' = 'Elective'), 'summary: custom subject');

-- Tasks: only the pending Nova task of OS (no exam ahead) is dropped. DBMS has
-- an exam ahead and stays in the plan; the student's own task, done, missed and
-- goal tasks are untouched.
SELECT pg_temp.ok((SELECT status = 'dropped' FROM public.tasks WHERE id = '66666666-0000-0000-0000-000000000001'),
    'Nova task of an old subject dropped');
SELECT pg_temp.ok((SELECT status = 'pending' FROM public.tasks WHERE id = '66666666-0000-0000-0000-000000000002'),
    'exam still ahead: its task stays');
SELECT pg_temp.ok((SELECT bool_and(t.status = b.status AND t.updated_at = b.updated_at)
    FROM public.tasks t JOIN before_close b USING (id)
    WHERE t.id <> '66666666-0000-0000-0000-000000000001'), 'every other task untouched, own task included');

-- Subjects: the old ones stay with their exam dates; the new semester has the
-- ticked ones once each, OS as a retake.
SELECT pg_temp.ok((SELECT count(*) = 3 FROM public.user_subjects WHERE semester = '2026-S1'), 'old subjects kept');
SELECT pg_temp.ok((SELECT array_agg(subject_id ORDER BY subject_id) =
        ARRAY['33333333-0000-0000-0000-00000000000a', '33333333-0000-0000-0000-00000000000c']::uuid[]
    FROM public.user_subjects WHERE semester = '2027-S2'), 'ticked subjects added, OS retaken');
-- The same subject twice in one semester is still refused.
SELECT pg_temp.expect_error($$INSERT INTO public.user_subjects (user_id, subject_id, semester)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '33333333-0000-0000-0000-00000000000a', '2027-S2')$$, '23505');

-- Double close: the same call again changes nothing.
CREATE TEMP TABLE snap AS
SELECT (SELECT jsonb_agg(to_jsonb(s) ORDER BY id) FROM public.student_semesters s) AS sems,
       (SELECT jsonb_agg(to_jsonb(u) ORDER BY id) FROM public.user_subjects u) AS subs,
       (SELECT jsonb_agg(to_jsonb(t) ORDER BY id) FROM public.tasks t) AS tasks;
SELECT pg_temp.ok((public.close_semester(3, 2, '2027-01-06', '2027-05-15',
    ARRAY['33333333-0000-0000-0000-00000000000b']::uuid[]) ->> 'status') = 'unchanged', 'second close: unchanged');
SELECT pg_temp.ok((SELECT
        (SELECT jsonb_agg(to_jsonb(s) ORDER BY id) FROM public.student_semesters s) = sems
    AND (SELECT jsonb_agg(to_jsonb(u) ORDER BY id) FROM public.user_subjects u) = subs
    AND (SELECT jsonb_agg(to_jsonb(t) ORDER BY id) FROM public.tasks t) = tasks FROM snap),
    'second close changed nothing');

-- Break: the new semester starts on 6 January; adding subjects meanwhile is fine.
SELECT pg_temp.ok((SELECT starts_on > public.student_today() FROM public.student_semesters WHERE closed_at IS NULL),
    'on break until the new semester starts');

-- Closed semesters stay: their rows cannot be deleted, added to or moved, only
-- their handouts updated.
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.user_subjects WHERE semester = '2026-S1'$$) = 0,
    'closed semester subjects cannot be deleted');
SELECT pg_temp.expect_error($$INSERT INTO public.user_subjects (user_id, custom_subject_id, semester)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '44444444-0000-0000-0000-000000000001', '2026-S1')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.user_subjects SET semester = '2027-S2'
    WHERE id = '55555555-0000-0000-0000-00000000000b'$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.user_subjects SET handout_filename = 'os.pdf'
    WHERE id = '55555555-0000-0000-0000-00000000000a'$$) = 1, 'handout of an old subject can be updated');
-- No direct writes to semesters.
SELECT pg_temp.expect_error($$UPDATE public.student_semesters SET closed_at = NULL$$, '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.student_semesters$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '2028-S2', 4, 2, '2028-01-06', '2028-05-15')$$, '42501');
RESET ROLE;

-- (as the owner: local stacks have no baseline grants on user_subject_exams)
SELECT pg_temp.ok((SELECT count(*) = 2 FROM public.user_subject_exams), 'exam dates kept');
SELECT pg_temp.ok((SELECT academic_year = 3 AND current_semester = 2 AND semester_credits IS NULL
    FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'users in step after close');

-- ---- A: reopen ------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
SELECT pg_temp.expect_error($$SELECT public.reopen_last_semester()$$, 'SM003');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.user_subjects WHERE semester = '2027-S2'$$) = 2,
    'subjects of the open semester can be removed');
SELECT pg_temp.ok((public.reopen_last_semester() #>> '{semester,label}') = '2026-S1', 'reopened 2026-S1');
SELECT pg_temp.ok((SELECT count(*) = 1 AND bool_and(label = '2026-S1' AND closed_at IS NULL AND summary IS NOT NULL)
    FROM public.student_semesters), 'the empty new semester is gone, the old one is open with its summary');
SELECT pg_temp.expect_error($$SELECT public.reopen_last_semester()$$, 'SM003');
SELECT pg_temp.ok((SELECT count(*) = 3 FROM public.user_subjects WHERE semester = '2026-S1'), 'subjects back');
RESET ROLE;
SELECT pg_temp.ok((SELECT academic_year = 3 AND current_semester = 1 AND semester_credits = 20
    FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'users back in step');

-- Close again with no subjects (allowed), then the result.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
SELECT pg_temp.ok((public.close_semester(3, 2, '2027-01-06', '2027-05-15') ->> 'status') = 'closed',
    'close with no subjects');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.user_subjects WHERE semester = '2027-S2'), 'no subjects');

-- ---- A: results (grade-sheet CGPA and credits, stored as they are) ------
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, 8.4, 80)$$,
    (SELECT id FROM public.student_semesters WHERE label = '2027-S2')), 'SM006');
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, 10.5, 80)$$,
    (SELECT id FROM public.student_semesters WHERE label = '2026-S1')), '22023');
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, 8.123, 80)$$,
    (SELECT id FROM public.student_semesters WHERE label = '2026-S1')), '22023');
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, 8.4, 0)$$,
    (SELECT id FROM public.student_semesters WHERE label = '2026-S1')), '22023');
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, 8.4, 80, 11)$$,
    (SELECT id FROM public.student_semesters WHERE label = '2026-S1')), '22023');
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, NULL, 80)$$,
    (SELECT id FROM public.student_semesters WHERE label = '2026-S1')), '22004');
-- The latest closed semester replaces the CGPA data with the grade sheet's
-- values: never added to, never derived from the SGPA.
SELECT pg_temp.ok((public.add_semester_result((SELECT id FROM public.student_semesters WHERE label = '2026-S1'), 8.40, 80, 9.20)
    ->> 'cgpa_updated')::boolean, 'latest closed semester updates student_cgpa');
SELECT pg_temp.ok((SELECT current_cgpa = 8.40 AND credits_completed = 80 AND target_cgpa = 8.50 FROM public.student_cgpa),
    'CGPA and credits replaced as entered, target kept');
SELECT pg_temp.ok((SELECT summary -> 'result' = '{"cgpa": 8.40, "credits_completed": 80, "sgpa": 9.20, "in_cgpa": true}'::jsonb
    FROM public.student_semesters WHERE label = '2026-S1'), 'result stored on the semester, SGPA included');
-- The student then updates the CGPA card; sending the same result again does
-- not overwrite it (no double counting).
RESET ROLE;
UPDATE public.student_cgpa SET current_cgpa = 8.45 WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
SELECT pg_temp.ok(NOT (public.add_semester_result((SELECT id FROM public.student_semesters WHERE label = '2026-S1'), 8.40, 80, 9.20)
    ->> 'cgpa_updated')::boolean, 'same result again: unchanged');
SELECT pg_temp.ok((SELECT current_cgpa = 8.45 AND credits_completed = 80 FROM public.student_cgpa),
    'the card''s own value is kept');
-- A corrected result replaces it again (no SGPA this time).
SELECT public.add_semester_result((SELECT id FROM public.student_semesters WHERE label = '2026-S1'), 8.35, 81);
SELECT pg_temp.ok((SELECT current_cgpa = 8.35 AND credits_completed = 81 FROM public.student_cgpa), 'corrected: 8.35 over 81');
SELECT pg_temp.ok((SELECT summary -> 'result' = '{"cgpa": 8.35, "credits_completed": 81, "sgpa": null, "in_cgpa": true}'::jsonb
    FROM public.student_semesters WHERE label = '2026-S1'), 'SGPA is optional');

-- Reopen and close again: the result stays on the semester.
SELECT public.reopen_last_semester();
SELECT public.close_semester(3, 2, '2027-01-06', '2027-05-15');
SELECT pg_temp.ok((SELECT summary -> 'result' = '{"cgpa": 8.35, "credits_completed": 81, "sgpa": null, "in_cgpa": true}'::jsonb
    FROM public.student_semesters WHERE label = '2026-S1'), 'result survives reopen and close');

-- ---- A: dates and credits of the open semester --------------------------
SELECT pg_temp.ok((public.update_semester_dates('2027-01-04', '2027-05-20') #>> '{semester,starts_on}') = '2027-01-04',
    'dates updated');
SELECT pg_temp.expect_error($$SELECT public.update_semester_dates('2027-12-20', '2028-05-10')$$, 'SM005');
SELECT pg_temp.expect_error($$SELECT public.update_semester_dates('2026-07-01', '2027-05-10')$$, 'SM002');
SELECT pg_temp.expect_error($$SELECT public.update_semester_dates('2027-05-20', '2027-01-04')$$, '22023');
SELECT pg_temp.ok((public.set_semester_credits(18) #>> '{semester,credits}')::integer = 18, 'credits set');
SELECT pg_temp.expect_error($$SELECT public.set_semester_credits(101)$$, '22023');
-- An older app still writes users.semester_credits: it reaches the open semester.
-- (Run as the owner: local stacks lack the SELECT grant on users that the
-- client's .eq('id', ...) filter needs; hosted projects have it.)
RESET ROLE;
UPDATE public.users SET semester_credits = 19 WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
SELECT pg_temp.ok((SELECT credits = 19 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND closed_at IS NULL),
    'users.semester_credits reaches the open semester');
SELECT pg_temp.ok((SELECT credits = 20 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND label = '2026-S1'), 'closed credits unchanged');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
-- Onboarding again with history: the open semester is kept.
SELECT pg_temp.ok((public.open_first_semester(1, 1, '2026-08-01', '2026-12-18') ->> 'status') = 'kept',
    'onboarding again keeps the semesters');
SELECT pg_temp.ok((SELECT label = '2027-S2' FROM public.student_semesters WHERE closed_at IS NULL), 'still 2027-S2');
RESET ROLE;

-- ---- B: closing early --------------------------------------------------------
INSERT INTO public.activity_log (user_id, completed_on, duration_seconds) VALUES
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '2026-12-05', 600),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '2026-12-15', 600);
SELECT set_config('skolar.test_today', '2026-12-10', true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000bb","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-0000000000bb', true);
SELECT pg_temp.expect_error($$SELECT public.close_semester(2, 2, '2027-01-06', '2027-05-15')$$, 'SM001');
SELECT public.open_first_semester(2, 1, '2026-08-01', '2026-12-18');
SELECT pg_temp.ok((public.close_semester(2, 2, '2027-01-06', '2027-05-15') #>> '{closed,summary,counted_to}') = '2026-12-10',
    'closed early: counted to today');
SELECT pg_temp.ok((SELECT (summary ->> 'total_focused_minutes')::integer = 10
    FROM public.student_semesters WHERE label = '2026-S1'), 'closed early: later sessions not counted');

-- ---- another user refused ------------------------------------------------
SELECT pg_temp.ok((SELECT count(*) = 2 AND bool_and(user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb')
    FROM public.student_semesters), 'B sees only their own semesters');
SELECT pg_temp.ok((SELECT count(*) = 0 FROM public.user_subjects
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'B sees none of A''s subjects');
SELECT pg_temp.expect_error($$SELECT public.add_semester_result(NULL, 8, 20)$$, '22004');
RESET ROLE;
CREATE TEMP TABLE a_closed AS SELECT id FROM public.student_semesters
 WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND label = '2026-S1';
GRANT SELECT ON a_closed TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-0000000000bb","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-0000000000bb', true);
SELECT pg_temp.expect_error(format($$SELECT public.add_semester_result(%L, 9, 20)$$, (SELECT id FROM a_closed)), '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.user_subjects (user_id, subject_id, semester)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '33333333-0000-0000-0000-00000000000b', '2027-S2')$$, '42501');
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.user_subjects
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$) = 0, 'B cannot delete A''s subjects');
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.user_subjects SET handout_filename = 'x.pdf'
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$) = 0, 'B cannot update A''s subjects');
RESET ROLE;
SELECT pg_temp.ok((SELECT credits = 19 AND starts_on = '2027-01-04'
    FROM public.student_semesters WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND closed_at IS NULL),
    'A''s open semester unchanged by B');
SELECT pg_temp.ok((SELECT current_cgpa = 8.35 FROM public.student_cgpa
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'A''s CGPA unchanged by B');

-- anon: nothing.
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.student_semesters$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.close_semester(3, 2, '2027-01-06', '2027-05-15')$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.reopen_last_semester()$$, '42501');
SELECT pg_temp.expect_error($$SELECT public.open_first_semester(1, 1, '2026-08-01', '2026-12-18')$$, '42501');
RESET ROLE;
-- Signed in without a user id.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT public.close_semester(3, 2, '2027-01-06', '2027-05-15')$$, '28000');
RESET ROLE;

-- ---- C: closing late after the next semester has started; year 5 ----------
SELECT set_config('skolar.test_today', '2027-01-20', true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-0000000000cc","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-0000000000cc', true);
SELECT public.open_first_semester(5, 1, '2026-08-01', '2026-12-18');
SELECT pg_temp.ok((public.close_semester(5, 2, '2027-01-06', '2027-05-15') #>> '{closed,summary,counted_to}') = '2027-01-05',
    'closed late: counted to the day before the next semester');
SELECT pg_temp.ok((SELECT year_of_study = 5 AND semester = 2 FROM public.student_semesters WHERE closed_at IS NULL),
    'year 5 allowed');
SELECT pg_temp.expect_error($$SELECT public.close_semester(6, 1, '2027-08-01', '2027-12-18')$$, '22023');
SELECT pg_temp.expect_error($$SELECT public.open_first_semester(0, 1, '2026-08-01', '2026-12-18')$$, '22023');

-- No CGPA target: the result is stored in the summary only.
SELECT pg_temp.ok(NOT (public.add_semester_result((SELECT id FROM public.student_semesters WHERE label = '2026-S1'), 7.90, 150)
    ->> 'cgpa_updated')::boolean, 'no target: summary only');
SELECT pg_temp.ok((SELECT summary -> 'result' = '{"cgpa": 7.90, "credits_completed": 150, "sgpa": null, "in_cgpa": false}'::jsonb
    FROM public.student_semesters WHERE label = '2026-S1'), 'stored, not in the CGPA');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_cgpa), 'no student_cgpa row created');
RESET ROLE;
INSERT INTO public.student_cgpa (user_id, current_cgpa, credits_completed, target_cgpa) VALUES
    ('cccccccc-0000-0000-0000-0000000000cc', 7.50, 140, 8.00);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"cccccccc-0000-0000-0000-0000000000cc","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'cccccccc-0000-0000-0000-0000000000cc', true);
-- Only the latest closed semester updates student_cgpa: close 2027-S2 so that
-- 2026-S1 is no longer the latest.
SELECT public.close_semester(5, 1, '2027-08-01', '2027-12-18');
SELECT pg_temp.ok(NOT (public.add_semester_result((SELECT id FROM public.student_semesters WHERE label = '2026-S1'), 7.95, 152)
    ->> 'cgpa_updated')::boolean, 'an older semester only stores its result');
SELECT pg_temp.ok((SELECT current_cgpa = 7.50 AND credits_completed = 140 FROM public.student_cgpa), 'CGPA untouched');
SELECT pg_temp.ok((public.add_semester_result((SELECT id FROM public.student_semesters WHERE label = '2027-S2'), 8.05, 170, 8.90)
    ->> 'cgpa_updated')::boolean, 'the latest closed semester updates it');
SELECT pg_temp.ok((SELECT current_cgpa = 8.05 AND credits_completed = 170 AND target_cgpa = 8.00 FROM public.student_cgpa),
    'replaced with the latest grade sheet');
RESET ROLE;
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.subjects (institution_id, campus_id, name, academic_year, semester)
    VALUES ('11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Dual degree thesis', 5, 1)$$) = 1,
    'year 5 catalog subject');
SELECT pg_temp.expect_error($$INSERT INTO public.subjects (institution_id, campus_id, name, academic_year, semester)
    VALUES ('11111111-0000-0000-0000-000000000001', '22222222-0000-0000-0000-000000000001', 'Year six', 6, 1)$$, '23514');
SELECT pg_temp.ok((SELECT pg_get_constraintdef(oid) FROM pg_constraint
    WHERE conname = 'questions_academic_year_check') ~ '<= 5', 'questions allow year 5');
SELECT pg_temp.ok((SELECT academic_year = 5 AND current_semester = 1
    FROM public.users WHERE id = 'cccccccc-0000-0000-0000-0000000000cc'), 'users in step: year 5');

-- ---- table checks --------------------------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on)
    VALUES ('dddddddd-0000-0000-0000-0000000000dd', '2026-S1', 1, 2, '2026-08-01', '2026-12-18')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on, closed_at)
    VALUES ('dddddddd-0000-0000-0000-0000000000dd', '2026-S1', 1, 1, '2026-08-01', '2026-12-18', now())$$, '23514');
INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on)
VALUES ('dddddddd-0000-0000-0000-0000000000dd', '2026-S1', 1, 1, '2026-08-01', '2026-12-18');
SELECT pg_temp.expect_error($$INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on)
    VALUES ('dddddddd-0000-0000-0000-0000000000dd', '2027-S2', 1, 2, '2027-01-06', '2027-05-15')$$, '23505');

-- service_role reads semesters (the planner and Nova) but cannot write them.
SET LOCAL ROLE service_role;
SELECT pg_temp.ok((SELECT count(*) > 0 FROM public.student_semesters), 'service_role reads');
SELECT pg_temp.expect_error($$UPDATE public.student_semesters SET credits = 1$$, '42501');
RESET ROLE;

-- Deleting an account takes its semesters and subjects with it.
DELETE FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_semesters
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'semesters go with their user');

SELECT 'student_semesters: OK' AS result;
ROLLBACK;
