-- One semester record per student. The open row (closed_at IS NULL) is the only
-- source of "current semester": the app, the planner and Nova read it, and no
-- code guesses the semester from the date any more. Dates are only guessed to
-- suggest them, from the 'usual_semester_dates' nova_config row below.
--
-- student_semesters
--   label          "2026-S1" (odd semester, June to December) or "2027-S2"
--                  (even semester, January to May), as user_subjects.semester
--                  always used. The year is starts_on's for an odd semester and
--                  ends_on's for an even one; the suffix is the semester.
--   year_of_study  1 to 5 (5 for dual degrees).
--   semester       1 (odd) or 2 (even).
--   starts_on      before this day the student is on break: the planner plans
--                  no college subjects.
--   ends_on        after this day the app asks whether the semester has ended.
--   credits        registered credits for the semester, 0 to 100 (moved here
--                  from users.semester_credits, which is kept in step).
--   closed_at      null for the open semester, at most one per student.
--   summary        written when the semester is closed (see
--                  student_semester_summary); "result" is added by
--                  add_semester_result.
--
-- Rows are never deleted or compressed: closing keeps every user_subjects row
-- (deleting one would also delete its exam dates). The only delete is in
-- reopen_last_semester, of the new semester it just opened, and only while it
-- has no subjects.
--
-- user_subjects
--   * (user_id, semester) now references student_semesters (user_id, label).
--   * The same catalog subject may be taken again in another semester (a
--     retake); still once per semester.
--   * Students add and remove subjects only in their open semester, and update
--     only the handout columns. Old rows and their exam dates stay.
--
-- Writes to student_semesters go only through these SECURITY DEFINER functions,
-- each one transaction, for the signed-in student only:
--   open_first_semester    onboarding creates the first semester.
--   close_semester         save the summary, close, open the next one (with
--                          the subjects ticked), drop pending Nova tasks of the
--                          old subjects. Calling it twice changes nothing.
--   reopen_last_semester   undo a close while the new semester has no subjects.
--   update_semester_dates  change the open semester's dates.
--   set_semester_credits   change the open semester's credits.
--   add_semester_result    record a closed semester's result (CGPA and credits
--                          from the grade sheet, SGPA optional); the latest
--                          closed semester's replaces student_cgpa.
--
-- users.academic_year and users.current_semester are kept in step with the open
-- semester by these functions until nothing reads them.
--
-- Error codes:
--   28000  not authenticated
--   22004  a required argument is null
--   22023  an argument is out of range
--   42501  a subject or semester the student may not use
--   SM001  the student has no open semester
--   SM002  the next semester does not come after the current one
--   SM003  the new semester already has subjects (reopen refused)
--   SM004  there is no closed semester to reopen
--   SM005  the new dates would change the semester's label
--   SM006  the semester is still open (add_semester_result)

-- ---------------------------------------------------------------------------
-- 1. Usual semester dates: the one place they are kept. Suggestions only.
-- ---------------------------------------------------------------------------
INSERT INTO public.nova_config (user_id, key, value)
VALUES (NULL, 'usual_semester_dates',
        '{"odd": {"start": "08-01", "end": "12-18"}, "even": {"start": "01-06", "end": "05-15"}}'::jsonb)
ON CONFLICT (key) WHERE user_id IS NULL DO NOTHING;

-- ---------------------------------------------------------------------------
-- 2. Year 5 for dual degrees wherever the year was limited to 4.
--    (users.academic_year already allows 5: 20260720130500.)
-- ---------------------------------------------------------------------------
ALTER TABLE public.subjects DROP CONSTRAINT IF EXISTS subjects_academic_year_check;
ALTER TABLE public.subjects ADD CONSTRAINT subjects_academic_year_check
    CHECK (academic_year BETWEEN 1 AND 5);
ALTER TABLE public.questions DROP CONSTRAINT IF EXISTS questions_academic_year_check;
ALTER TABLE public.questions ADD CONSTRAINT questions_academic_year_check
    CHECK (academic_year BETWEEN 1 AND 5);

-- ---------------------------------------------------------------------------
-- 3. Helpers
-- ---------------------------------------------------------------------------

-- Chronological key of a label: S2 of a year (Jan-May) comes before S1 (Aug-Dec).
CREATE FUNCTION public.semester_label_key(p_label text) RETURNS integer
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = public, pg_temp
AS $$
    SELECT CASE WHEN p_label ~ '^[0-9]{4}-S[12]$'
                THEN substr(p_label, 1, 4)::integer * 2 + CASE WHEN right(p_label, 1) = '1' THEN 1 ELSE 0 END
           END
$$;

-- The label of a semester from its number and dates.
CREATE FUNCTION public.semester_label_for(p_semester integer, p_starts_on date, p_ends_on date) RETURNS text
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = public, pg_temp
AS $$
    SELECT CASE p_semester
               WHEN 1 THEN extract(year FROM p_starts_on)::integer || '-S1'
               WHEN 2 THEN extract(year FROM p_ends_on)::integer || '-S2'
           END
$$;

-- The student's date. The backend uses the same zone (nova.services.local_date).
CREATE FUNCTION public.student_today() RETURNS date
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$ SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date $$;

GRANT EXECUTE ON FUNCTION public.semester_label_key(text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.semester_label_for(integer, date, date) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.student_today() TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. student_semesters
-- ---------------------------------------------------------------------------
CREATE TABLE public.student_semesters (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    label text NOT NULL CHECK (label ~ '^[0-9]{4}-S[12]$'),
    year_of_study smallint NOT NULL CHECK (year_of_study BETWEEN 1 AND 5),
    semester smallint NOT NULL CHECK (semester IN (1, 2)),
    starts_on date NOT NULL,
    ends_on date NOT NULL,
    credits smallint CHECK (credits BETWEEN 0 AND 100),
    closed_at timestamptz,
    summary jsonb CHECK (summary IS NULL OR jsonb_typeof(summary) = 'object'),
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT student_semesters_user_label_key UNIQUE (user_id, label),
    CONSTRAINT student_semesters_label_semester_check
        CHECK (right(label, 1)::smallint = semester),
    CONSTRAINT student_semesters_dates_check
        CHECK (ends_on > starts_on AND ends_on - starts_on <= 366),
    CONSTRAINT student_semesters_closed_summary_check
        CHECK (closed_at IS NULL OR summary IS NOT NULL)
);

COMMENT ON TABLE public.student_semesters IS
    'One row per student semester. The open row (closed_at null, at most one per student) is the current semester; closed rows keep a summary. Written only through the semester functions.';

CREATE UNIQUE INDEX student_semesters_one_open_idx
    ON public.student_semesters (user_id) WHERE closed_at IS NULL;

CREATE TRIGGER student_semesters_set_updated_at
    BEFORE UPDATE ON public.student_semesters
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_semesters ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_semesters FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.student_semesters TO authenticated, service_role;

CREATE POLICY student_semesters_select ON public.student_semesters
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- 5. Summary of a semester, from its start to p_to (inclusive)
-- ---------------------------------------------------------------------------
-- Internal: only the owner (the SECURITY DEFINER functions below) runs it.
-- Focused minutes count sessions of at least focus_min_duration_seconds, the
-- same threshold as get_activity_daily. Per subject: sessions on tasks of that
-- user_subjects row; topics done: topics of the subject whose status became
-- done in the window and is still done. Goals are matched to their Nova tasks
-- by title (trimmed, ignoring case), as the planner does. Deadlines: gates due
-- in the window, done or missed.
CREATE FUNCTION public.student_semester_summary(p_semester_id uuid, p_to date) RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
WITH s AS (
    SELECT * FROM public.student_semesters WHERE id = p_semester_id
),
min_focus AS (
    SELECT COALESCE((
        SELECT CASE WHEN (c.value #>> '{}') ~ '^[0-9]{1,9}$' THEN (c.value #>> '{}')::integer END
          FROM public.nova_config c, s
         WHERE c.key = 'focus_min_duration_seconds' AND (c.user_id = s.user_id OR c.user_id IS NULL)
         ORDER BY c.user_id NULLS LAST
         LIMIT 1), 0) AS seconds
),
-- Counted sessions in the window, with their task.
sessions AS (
    SELECT al.duration_seconds AS seconds, t.user_subject_id, t.origin, t.study_topic_id, t.title
      FROM s
      JOIN public.activity_log al
        ON al.user_id = s.user_id AND al.completed_on BETWEEN s.starts_on AND p_to
      CROSS JOIN min_focus m
      LEFT JOIN public.tasks t ON t.id = al.task_id AND t.user_id = s.user_id
     WHERE al.duration_seconds >= m.seconds
),
subjects AS (
    SELECT COALESCE(sub.name, cs.name) AS name,
           jsonb_build_object(
               'user_subject_id', us.id,
               'name', COALESCE(sub.name, cs.name),
               'short_name', COALESCE(sub.short_name, cs.course_code),
               'credits', COALESCE(sub.credits, cs.credits),
               'exams', COALESCE((
                   SELECT jsonb_agg(jsonb_build_object('type', e.exam_type, 'date', e.exam_date)
                                    ORDER BY e.exam_date, e.exam_type)
                     FROM public.user_subject_exams e
                    WHERE e.user_subject_id = us.id), '[]'::jsonb),
               'focused_minutes', COALESCE((
                   SELECT sum(ss.seconds) / 60 FROM sessions ss WHERE ss.user_subject_id = us.id), 0),
               'topics_done', (
                   SELECT count(DISTINCT ev.study_topic_id)
                     FROM public.study_progress_events ev
                     JOIN public.study_topics st ON st.id = ev.study_topic_id
                     JOIN public.study_progress sp
                       ON sp.user_id = s.user_id AND sp.study_topic_id = ev.study_topic_id
                    WHERE ev.user_id = s.user_id
                      AND ev.new_status = 'done'
                      AND sp.status = 'done'
                      AND (ev.created_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN s.starts_on AND p_to
                      AND ((us.subject_id IS NOT NULL AND st.subject_id = us.subject_id)
                        OR (us.custom_subject_id IS NOT NULL AND st.custom_subject_id = us.custom_subject_id)))
           ) AS subject
      FROM s
      JOIN public.user_subjects us ON us.user_id = s.user_id AND us.semester = s.label
      LEFT JOIN public.subjects sub ON sub.id = us.subject_id
      LEFT JOIN public.custom_subjects cs ON cs.id = us.custom_subject_id
),
goals AS (
    SELECT g.created_at, g.title,
           jsonb_build_object(
               'title', g.title,
               'weekly_minutes', g.weekly_minutes,
               'focused_minutes', COALESCE((
                   SELECT sum(ss.seconds) / 60
                     FROM sessions ss
                    WHERE ss.origin = 'nova' AND ss.study_topic_id IS NULL
                      AND lower(btrim(ss.title)) = lower(btrim(g.title))), 0)
           ) AS goal
      FROM s JOIN public.student_goals g ON g.user_id = s.user_id
),
gates AS (
    SELECT g.* FROM s JOIN public.student_gates g
        ON g.user_id = s.user_id AND g.due_date BETWEEN s.starts_on AND p_to
)
SELECT jsonb_build_object(
    'label', s.label,
    'year_of_study', s.year_of_study,
    'semester', s.semester,
    'starts_on', s.starts_on,
    'ends_on', s.ends_on,
    'counted_from', s.starts_on,
    'counted_to', p_to,
    'credits', s.credits,
    'subjects', COALESCE((SELECT jsonb_agg(subject ORDER BY name) FROM subjects), '[]'::jsonb),
    'total_focused_minutes', COALESCE((SELECT sum(seconds) / 60 FROM sessions), 0),
    'tasks_done', (
        SELECT count(*) FROM public.tasks t
         WHERE t.user_id = s.user_id AND t.status = 'done'
           AND (t.completed_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN s.starts_on AND p_to),
    'goals', COALESCE((SELECT jsonb_agg(goal ORDER BY created_at, title) FROM goals), '[]'::jsonb),
    'deadlines', jsonb_build_object(
        'done', COALESCE((SELECT jsonb_agg(jsonb_build_object('title', title, 'due_date', due_date)
                                           ORDER BY due_date, title)
                            FROM gates WHERE done_at IS NOT NULL), '[]'::jsonb),
        'missed', COALESCE((SELECT jsonb_agg(jsonb_build_object('title', title, 'due_date', due_date)
                                             ORDER BY due_date, title)
                              FROM gates WHERE done_at IS NULL), '[]'::jsonb)),
    'cgpa', (SELECT jsonb_build_object('current_cgpa', c.current_cgpa,
                                       'credits_completed', c.credits_completed,
                                       'target_cgpa', c.target_cgpa)
               FROM public.student_cgpa c WHERE c.user_id = s.user_id)
)
FROM s
$$;

REVOKE ALL ON FUNCTION public.student_semester_summary(uuid, date) FROM PUBLIC, anon, authenticated, service_role;

-- The open semester as the functions return it.
CREATE FUNCTION public.student_semester_json(s public.student_semesters) RETURNS jsonb
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$
    SELECT jsonb_build_object(
        'id', s.id, 'label', s.label, 'year_of_study', s.year_of_study, 'semester', s.semester,
        'starts_on', s.starts_on, 'ends_on', s.ends_on, 'credits', s.credits,
        'closed_at', s.closed_at, 'summary', s.summary)
$$;

REVOKE ALL ON FUNCTION public.student_semester_json(public.student_semesters) FROM PUBLIC, anon, authenticated, service_role;

-- Keeps users.academic_year / current_semester / semester_credits in step with
-- the open semester. Internal.
CREATE FUNCTION public.sync_user_semester_columns(p_user_id uuid) RETURNS void
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.users u
       SET academic_year = s.year_of_study,
           current_semester = s.semester,
           semester_credits = s.credits
      FROM public.student_semesters s
     WHERE u.id = p_user_id AND s.user_id = p_user_id AND s.closed_at IS NULL
       AND (u.academic_year, u.current_semester, u.semester_credits)
           IS DISTINCT FROM (s.year_of_study, s.semester, s.credits);
END $$;

REVOKE ALL ON FUNCTION public.sync_user_semester_columns(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Serialises one student's semester changes.
CREATE FUNCTION public.lock_student_semesters(p_user_id uuid) RETURNS void
LANGUAGE sql
SET search_path = public, pg_temp
AS $$ SELECT pg_advisory_xact_lock(hashtextextended('student_semesters:' || p_user_id::text, 0)) $$;

REVOKE ALL ON FUNCTION public.lock_student_semesters(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Checks a semester's number, year and dates; raises 22004/22023.
CREATE FUNCTION public.check_semester_args(p_year_of_study integer, p_semester integer,
                                           p_starts_on date, p_ends_on date) RETURNS void
LANGUAGE plpgsql IMMUTABLE
SET search_path = public, pg_temp
AS $$
BEGIN
    IF p_year_of_study IS NULL OR p_semester IS NULL OR p_starts_on IS NULL OR p_ends_on IS NULL THEN
        RAISE EXCEPTION 'year, semester and dates are required' USING ERRCODE = '22004';
    END IF;
    IF p_year_of_study NOT BETWEEN 1 AND 5 THEN
        RAISE EXCEPTION 'year of study must be 1 to 5' USING ERRCODE = '22023';
    END IF;
    IF p_semester NOT IN (1, 2) THEN
        RAISE EXCEPTION 'semester must be 1 or 2' USING ERRCODE = '22023';
    END IF;
    IF p_ends_on <= p_starts_on OR p_ends_on - p_starts_on > 366 THEN
        RAISE EXCEPTION 'the semester must end after it starts, within a year' USING ERRCODE = '22023';
    END IF;
END $$;

REVOKE ALL ON FUNCTION public.check_semester_args(integer, integer, date, date) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Backfill from users and user_subjects
-- ---------------------------------------------------------------------------
-- Every student with a year or any subject gets rows. The open semester is the
-- newest semester label of their subjects that is not later than today's (by
-- the rule the app and planner used until now: January to May is "YYYY-S2",
-- June to December "YYYY-S1"), or today's label when they have none. That is
-- what the planner treated as current. Every older label becomes a closed row
-- with a summary up to its end date.
--
-- user_subjects rows whose label does not parse, or is later than today's,
-- never counted as a semester; they are moved to the open semester, which is
-- where the Subjects page showed them. Nothing is deleted. The old unique index
-- (user_id, subject_id) guarantees this creates no duplicate.
--
-- Year of study: users.academic_year (1 when unset) for the open semester,
-- counted back one per academic year for older ones (at least 1). Dates: the
-- usual dates of that label. Credits: users.semester_credits on the open row.
DO $$
DECLARE
    v_today date := public.student_today();
    v_now_label text;
    v_usual jsonb;
BEGIN
    v_now_label := extract(year FROM v_today)::integer
                   || CASE WHEN extract(month FROM v_today) <= 5 THEN '-S2' ELSE '-S1' END;
    SELECT value INTO v_usual FROM public.nova_config
     WHERE key = 'usual_semester_dates' AND user_id IS NULL;

    CREATE TEMP TABLE _sem_open ON COMMIT DROP AS
    SELECT u.id AS user_id,
           COALESCE((
               SELECT us.semester
                 FROM public.user_subjects us
                WHERE us.user_id = u.id
                  AND public.semester_label_key(us.semester) <= public.semester_label_key(v_now_label)
                ORDER BY public.semester_label_key(us.semester) DESC
                LIMIT 1), v_now_label) AS open_label,
           LEAST(GREATEST(COALESCE(u.academic_year, 1), 1), 5)::integer AS open_year,
           CASE WHEN u.semester_credits BETWEEN 0 AND 100 THEN u.semester_credits END AS credits
      FROM public.users u
     WHERE u.academic_year IS NOT NULL
        OR EXISTS (SELECT 1 FROM public.user_subjects us WHERE us.user_id = u.id);

    UPDATE public.user_subjects us
       SET semester = o.open_label
      FROM _sem_open o
     WHERE us.user_id = o.user_id
       AND (public.semester_label_key(us.semester) IS NULL
            OR public.semester_label_key(us.semester) > public.semester_label_key(v_now_label));

    INSERT INTO public.student_semesters
        (user_id, label, year_of_study, semester, starts_on, ends_on, credits, closed_at, summary)
    SELECT l.user_id, l.label,
           GREATEST(1, o.open_year
                       - ((public.semester_label_key(o.open_label) - 1) / 2
                          - (public.semester_label_key(l.label) - 1) / 2)),
           right(l.label, 1)::smallint,
           make_date(substr(l.label, 1, 4)::integer,
                     split_part(v_usual #>> ARRAY[k.kind, 'start'], '-', 1)::integer,
                     split_part(v_usual #>> ARRAY[k.kind, 'start'], '-', 2)::integer),
           make_date(substr(l.label, 1, 4)::integer,
                     split_part(v_usual #>> ARRAY[k.kind, 'end'], '-', 1)::integer,
                     split_part(v_usual #>> ARRAY[k.kind, 'end'], '-', 2)::integer),
           CASE WHEN l.label = o.open_label THEN o.credits END,
           CASE WHEN l.label = o.open_label THEN NULL ELSE now() END,
           CASE WHEN l.label = o.open_label THEN NULL ELSE '{}'::jsonb END
      FROM (
        SELECT user_id, open_label AS label FROM _sem_open
        UNION
        SELECT us.user_id, us.semester FROM public.user_subjects us JOIN _sem_open o USING (user_id)
      ) l
      JOIN _sem_open o USING (user_id)
      CROSS JOIN LATERAL (SELECT CASE WHEN right(l.label, 1) = '1' THEN 'odd' ELSE 'even' END AS kind) k;

    -- Closed rows: the summary up to their end date.
    UPDATE public.student_semesters s
       SET summary = public.student_semester_summary(s.id, s.ends_on)
                     || jsonb_build_object('backfilled', true)
     WHERE s.closed_at IS NOT NULL;

    UPDATE public.users u
       SET academic_year = s.year_of_study,
           current_semester = s.semester
      FROM public.student_semesters s
     WHERE s.user_id = u.id AND s.closed_at IS NULL
       AND (u.academic_year, u.current_semester) IS DISTINCT FROM (s.year_of_study, s.semester);
END $$;

-- ---------------------------------------------------------------------------
-- 7. user_subjects: semester foreign key, retakes, open-semester-only writes
-- ---------------------------------------------------------------------------
ALTER TABLE public.user_subjects
    ADD CONSTRAINT user_subjects_semester_fkey
    FOREIGN KEY (user_id, semester) REFERENCES public.student_semesters (user_id, label);

CREATE INDEX user_subjects_user_semester_idx ON public.user_subjects (user_id, semester);

-- A retake is the same subject in another semester; still once per semester.
DROP INDEX public.user_subjects_user_subject_uidx;
CREATE UNIQUE INDEX user_subjects_user_subject_semester_uidx
    ON public.user_subjects (user_id, subject_id, semester) WHERE subject_id IS NOT NULL;

-- Students add and remove subjects only in their open semester: a closed
-- semester's rows, and with them their exam dates, stay. Foreign-key cascades
-- (deleting the account) are not subject to RLS.
DROP POLICY user_subjects_own ON public.user_subjects;

CREATE POLICY user_subjects_select ON public.user_subjects
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY user_subjects_insert ON public.user_subjects
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.student_semesters s
                     WHERE s.user_id = (select auth.uid()) AND s.label = user_subjects.semester AND s.closed_at IS NULL)
    );

CREATE POLICY user_subjects_update ON public.user_subjects
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY user_subjects_delete ON public.user_subjects
    FOR DELETE TO authenticated
    USING (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.student_semesters s
                     WHERE s.user_id = (select auth.uid()) AND s.label = user_subjects.semester AND s.closed_at IS NULL)
    );

-- The app only updates the handout columns; nothing moves a row to another
-- semester or subject. Grants are stated in full (hosted projects already have
-- Supabase's default grants, local stacks built from the baseline do not);
-- anon gets nothing, as no policy applies to it any more.
REVOKE ALL ON TABLE public.user_subjects FROM anon;
REVOKE UPDATE ON TABLE public.user_subjects FROM authenticated;
GRANT SELECT, INSERT, DELETE ON TABLE public.user_subjects TO authenticated;
GRANT UPDATE (handout_url, handout_uploaded_at, handout_filename) ON TABLE public.user_subjects TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_subjects TO service_role;

-- ---------------------------------------------------------------------------
-- 8. users.semester_credits written by an older app reaches the open semester
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.users_semester_credits_to_semester() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.student_semesters
       SET credits = NEW.semester_credits
     WHERE user_id = NEW.id AND closed_at IS NULL
       AND credits IS DISTINCT FROM NEW.semester_credits;
    RETURN NULL;
END $$;

REVOKE ALL ON FUNCTION public.users_semester_credits_to_semester() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER users_semester_credits_to_semester
    AFTER UPDATE OF semester_credits ON public.users
    FOR EACH ROW
    WHEN (OLD.semester_credits IS DISTINCT FROM NEW.semester_credits)
    EXECUTE FUNCTION public.users_semester_credits_to_semester();

-- ---------------------------------------------------------------------------
-- 9. Functions
-- ---------------------------------------------------------------------------

-- Onboarding: creates the first (open) semester. When the student already has
-- one that they can still correct (no closed semester, no subjects), it is
-- replaced by what they entered now; otherwise it is kept. p_credits, when
-- given, goes on the open semester either way.
-- Returns {"status": "created" | "updated" | "kept", "semester": {...}}.
CREATE FUNCTION public.open_first_semester(
    p_year_of_study integer, p_semester integer, p_starts_on date, p_ends_on date,
    p_credits integer DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_label text;
    v_open public.student_semesters%ROWTYPE;
    v_status text;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    PERFORM public.check_semester_args(p_year_of_study, p_semester, p_starts_on, p_ends_on);
    IF p_credits IS NOT NULL AND p_credits NOT BETWEEN 0 AND 100 THEN
        RAISE EXCEPTION 'credits must be 0 to 100' USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = v_uid) THEN
        RAISE EXCEPTION 'Profile not found' USING ERRCODE = '42501';
    END IF;
    PERFORM public.lock_student_semesters(v_uid);
    v_label := public.semester_label_for(p_semester, p_starts_on, p_ends_on);

    SELECT * INTO v_open FROM public.student_semesters
     WHERE user_id = v_uid AND closed_at IS NULL FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on, credits)
        VALUES (v_uid, v_label, p_year_of_study, p_semester, p_starts_on, p_ends_on, p_credits)
        RETURNING * INTO v_open;
        v_status := 'created';
    ELSIF NOT EXISTS (SELECT 1 FROM public.student_semesters WHERE user_id = v_uid AND closed_at IS NOT NULL)
      AND NOT EXISTS (SELECT 1 FROM public.user_subjects WHERE user_id = v_uid AND semester = v_open.label) THEN
        UPDATE public.student_semesters
           SET label = v_label, year_of_study = p_year_of_study, semester = p_semester,
               starts_on = p_starts_on, ends_on = p_ends_on,
               credits = COALESCE(p_credits, credits)
         WHERE id = v_open.id
        RETURNING * INTO v_open;
        v_status := 'updated';
    ELSE
        IF p_credits IS NOT NULL THEN
            UPDATE public.student_semesters SET credits = p_credits WHERE id = v_open.id
            RETURNING * INTO v_open;
        END IF;
        v_status := 'kept';
    END IF;

    PERFORM public.sync_user_semester_columns(v_uid);
    RETURN jsonb_build_object('status', v_status, 'semester', public.student_semester_json(v_open));
END $$;

-- Closes the open semester and opens the next one.
--   1. Saves the summary (from the start of the semester to today, or to the
--      day before the next one starts if that is earlier) and closes it.
--   2. Opens the next semester with the catalog subjects in p_subject_ids
--      (of the student's campus or institution). No subjects is allowed.
--   3. Pending Nova tasks of the closed semester's subjects become dropped,
--      except for a subject with an exam today or later: it stays in the plan.
--      The student's own tasks are never touched.
-- Calling it again with a next semester that is already the open one changes
-- nothing (status "unchanged"), so a repeated tap or retry is harmless.
-- Returns {"status": "closed" | "unchanged", "closed": {...} | null,
--          "semester": {...}, "tasks_dropped": n}.
CREATE FUNCTION public.close_semester(
    p_year_of_study integer, p_semester integer, p_starts_on date, p_ends_on date,
    p_subject_ids uuid[] DEFAULT '{}'
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_today date := public.student_today();
    v_label text;
    v_old public.student_semesters%ROWTYPE;
    v_new public.student_semesters%ROWTYPE;
    v_ids uuid[];
    v_campus uuid;
    v_institution uuid;
    v_to date;
    v_result jsonb;
    v_dropped integer;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    PERFORM public.check_semester_args(p_year_of_study, p_semester, p_starts_on, p_ends_on);
    PERFORM public.lock_student_semesters(v_uid);
    v_label := public.semester_label_for(p_semester, p_starts_on, p_ends_on);

    SELECT * INTO v_old FROM public.student_semesters
     WHERE user_id = v_uid AND closed_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No open semester' USING ERRCODE = 'SM001';
    END IF;

    IF v_old.label = v_label THEN
        RETURN jsonb_build_object('status', 'unchanged', 'closed', NULL,
                                  'semester', public.student_semester_json(v_old), 'tasks_dropped', 0);
    END IF;

    IF public.semester_label_key(v_label) <= public.semester_label_key(v_old.label)
       OR p_starts_on <= v_old.starts_on THEN
        RAISE EXCEPTION 'The next semester must come after %', v_old.label USING ERRCODE = 'SM002';
    END IF;

    SELECT COALESCE(array_agg(DISTINCT x), '{}') INTO v_ids
      FROM unnest(COALESCE(p_subject_ids, '{}')) x WHERE x IS NOT NULL;
    IF cardinality(v_ids) > 0 THEN
        SELECT campus_id, institution_id INTO v_campus, v_institution FROM public.users WHERE id = v_uid;
        IF (SELECT count(*) FROM public.subjects sub
             WHERE sub.id = ANY (v_ids)
               AND ((v_campus IS NOT NULL AND sub.campus_id = v_campus)
                 OR (sub.campus_id IS NULL AND v_institution IS NOT NULL AND sub.institution_id = v_institution)))
           <> cardinality(v_ids) THEN
            RAISE EXCEPTION 'A subject is not in your catalog' USING ERRCODE = '42501';
        END IF;
    END IF;

    v_to := LEAST(v_today, p_starts_on - 1);
    UPDATE public.student_semesters
       SET closed_at = now(),
           summary = public.student_semester_summary(v_old.id, v_to)
                     || CASE WHEN v_old.summary ? 'result'
                             THEN jsonb_build_object('result', v_old.summary -> 'result')
                             ELSE '{}'::jsonb END
     WHERE id = v_old.id
    RETURNING * INTO v_old;

    INSERT INTO public.student_semesters (user_id, label, year_of_study, semester, starts_on, ends_on)
    VALUES (v_uid, v_label, p_year_of_study, p_semester, p_starts_on, p_ends_on)
    RETURNING * INTO v_new;

    INSERT INTO public.user_subjects (user_id, subject_id, semester)
    SELECT v_uid, x, v_label FROM unnest(v_ids) x;

    UPDATE public.tasks t
       SET status = 'dropped'
     WHERE t.user_id = v_uid
       AND t.origin = 'nova'
       AND t.status = 'pending'
       AND t.user_subject_id IN (
           SELECT us.id FROM public.user_subjects us
            WHERE us.user_id = v_uid AND us.semester = v_old.label
              AND NOT EXISTS (SELECT 1 FROM public.user_subject_exams e
                               WHERE e.user_subject_id = us.id AND e.exam_date >= v_today));
    GET DIAGNOSTICS v_dropped = ROW_COUNT;

    PERFORM public.sync_user_semester_columns(v_uid);

    v_result := jsonb_build_object(
        'status', 'closed',
        'closed', public.student_semester_json(v_old),
        'semester', public.student_semester_json(v_new),
        'tasks_dropped', v_dropped);
    RETURN v_result;
END $$;

-- Undoes the last close while the new semester has no subjects: the new, empty
-- semester is removed and the last closed one is open again (its summary is
-- kept and rewritten at the next close). Tasks dropped by the close stay
-- dropped; the next plan schedules the subjects again.
-- Returns {"semester": {...}}.
CREATE FUNCTION public.reopen_last_semester() RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_open public.student_semesters%ROWTYPE;
    v_last public.student_semesters%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    PERFORM public.lock_student_semesters(v_uid);

    SELECT * INTO v_open FROM public.student_semesters
     WHERE user_id = v_uid AND closed_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No open semester' USING ERRCODE = 'SM001';
    END IF;
    IF EXISTS (SELECT 1 FROM public.user_subjects WHERE user_id = v_uid AND semester = v_open.label) THEN
        RAISE EXCEPTION '% already has subjects', v_open.label USING ERRCODE = 'SM003';
    END IF;

    SELECT * INTO v_last FROM public.student_semesters
     WHERE user_id = v_uid AND closed_at IS NOT NULL
     ORDER BY public.semester_label_key(label) DESC
     LIMIT 1
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No closed semester to reopen' USING ERRCODE = 'SM004';
    END IF;

    DELETE FROM public.student_semesters WHERE id = v_open.id;
    UPDATE public.student_semesters SET closed_at = NULL WHERE id = v_last.id
    RETURNING * INTO v_last;

    PERFORM public.sync_user_semester_columns(v_uid);
    RETURN jsonb_build_object('semester', public.student_semester_json(v_last));
END $$;

-- Changes the open semester's dates. The label stays: dates that would give a
-- different label are refused (SM005), and so is a start not after the
-- previous semester's start (SM002).
-- Returns {"semester": {...}}.
CREATE FUNCTION public.update_semester_dates(p_starts_on date, p_ends_on date) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_open public.student_semesters%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    PERFORM public.lock_student_semesters(v_uid);

    SELECT * INTO v_open FROM public.student_semesters
     WHERE user_id = v_uid AND closed_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No open semester' USING ERRCODE = 'SM001';
    END IF;
    PERFORM public.check_semester_args(v_open.year_of_study, v_open.semester, p_starts_on, p_ends_on);
    IF public.semester_label_for(v_open.semester, p_starts_on, p_ends_on) <> v_open.label THEN
        RAISE EXCEPTION 'Those dates belong to another semester than %', v_open.label USING ERRCODE = 'SM005';
    END IF;
    IF EXISTS (SELECT 1 FROM public.student_semesters
                WHERE user_id = v_uid AND closed_at IS NOT NULL AND starts_on >= p_starts_on) THEN
        RAISE EXCEPTION 'The semester must start after the previous one' USING ERRCODE = 'SM002';
    END IF;

    UPDATE public.student_semesters SET starts_on = p_starts_on, ends_on = p_ends_on
     WHERE id = v_open.id
    RETURNING * INTO v_open;
    RETURN jsonb_build_object('semester', public.student_semester_json(v_open));
END $$;

-- Sets the open semester's registered credits (null clears them).
-- Returns {"semester": {...}}.
CREATE FUNCTION public.set_semester_credits(p_credits integer) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_open public.student_semesters%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    IF p_credits IS NOT NULL AND p_credits NOT BETWEEN 0 AND 100 THEN
        RAISE EXCEPTION 'credits must be 0 to 100' USING ERRCODE = '22023';
    END IF;
    PERFORM public.lock_student_semesters(v_uid);

    UPDATE public.student_semesters SET credits = p_credits
     WHERE user_id = v_uid AND closed_at IS NULL
    RETURNING * INTO v_open;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No open semester' USING ERRCODE = 'SM001';
    END IF;

    PERFORM public.sync_user_semester_columns(v_uid);
    RETURN jsonb_build_object('semester', public.student_semester_json(v_open));
END $$;

-- Records a closed semester's result as the student's grade sheet shows it:
-- the new CGPA and total credits completed, and optionally the SGPA. Nothing
-- is calculated from the SGPA (it would double-count a CGPA the student already
-- updated, and be wrong for retakes).
--   * Always stored in the semester's summary under "result".
--   * Only for the latest closed semester, and only when the student has a
--     student_cgpa row (a target), the CGPA and credits replace current_cgpa
--     and credits_completed as they are. Older semesters only store theirs.
--   * The same result again changes nothing.
-- Returns {"result": {...}, "cgpa_updated": bool, "cgpa": {...} | null}.
CREATE FUNCTION public.add_semester_result(
    p_semester_id uuid, p_cgpa numeric, p_credits_completed integer, p_sgpa numeric DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_sem public.student_semesters%ROWTYPE;
    v_latest boolean;
    v_cgpa public.student_cgpa%ROWTYPE;
    v_updated boolean := false;
    v_result jsonb;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    IF p_semester_id IS NULL OR p_cgpa IS NULL OR p_credits_completed IS NULL THEN
        RAISE EXCEPTION 'semester, CGPA and credits completed are required' USING ERRCODE = '22004';
    END IF;
    IF p_cgpa NOT BETWEEN 0 AND 10 OR round(p_cgpa, 2) <> p_cgpa THEN
        RAISE EXCEPTION 'CGPA must be 0 to 10 with at most 2 decimals' USING ERRCODE = '22023';
    END IF;
    IF p_sgpa IS NOT NULL AND (p_sgpa NOT BETWEEN 0 AND 10 OR round(p_sgpa, 2) <> p_sgpa) THEN
        RAISE EXCEPTION 'SGPA must be 0 to 10 with at most 2 decimals' USING ERRCODE = '22023';
    END IF;
    IF p_credits_completed NOT BETWEEN 1 AND 400 THEN
        RAISE EXCEPTION 'credits completed must be 1 to 400' USING ERRCODE = '22023';
    END IF;
    PERFORM public.lock_student_semesters(v_uid);

    SELECT * INTO v_sem FROM public.student_semesters
     WHERE id = p_semester_id AND user_id = v_uid FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No such semester' USING ERRCODE = '42501';
    END IF;
    IF v_sem.closed_at IS NULL THEN
        RAISE EXCEPTION 'Close the semester before adding its result' USING ERRCODE = 'SM006';
    END IF;

    v_result := jsonb_build_object('cgpa', p_cgpa, 'credits_completed', p_credits_completed, 'sgpa', p_sgpa);
    IF (v_sem.summary -> 'result') - 'in_cgpa' = v_result THEN
        SELECT * INTO v_cgpa FROM public.student_cgpa WHERE user_id = v_uid;
        RETURN jsonb_build_object('result', v_sem.summary -> 'result', 'cgpa_updated', false,
            'cgpa', CASE WHEN v_cgpa.user_id IS NULL THEN NULL ELSE jsonb_build_object(
                'current_cgpa', v_cgpa.current_cgpa, 'credits_completed', v_cgpa.credits_completed,
                'target_cgpa', v_cgpa.target_cgpa) END);
    END IF;

    v_latest := NOT EXISTS (
        SELECT 1 FROM public.student_semesters
         WHERE user_id = v_uid AND closed_at IS NOT NULL AND id <> v_sem.id
           AND public.semester_label_key(label) > public.semester_label_key(v_sem.label));

    SELECT * INTO v_cgpa FROM public.student_cgpa WHERE user_id = v_uid FOR UPDATE;
    IF v_latest AND FOUND THEN
        UPDATE public.student_cgpa
           SET current_cgpa = p_cgpa, credits_completed = p_credits_completed
         WHERE user_id = v_uid
        RETURNING * INTO v_cgpa;
        v_updated := true;
    END IF;

    v_result := v_result || jsonb_build_object('in_cgpa', v_updated);
    UPDATE public.student_semesters
       SET summary = COALESCE(summary, '{}'::jsonb) || jsonb_build_object('result', v_result)
     WHERE id = v_sem.id;

    RETURN jsonb_build_object('result', v_result, 'cgpa_updated', v_updated,
        'cgpa', CASE WHEN v_cgpa.user_id IS NULL THEN NULL ELSE jsonb_build_object(
            'current_cgpa', v_cgpa.current_cgpa, 'credits_completed', v_cgpa.credits_completed,
            'target_cgpa', v_cgpa.target_cgpa) END);
END $$;

REVOKE ALL ON FUNCTION public.open_first_semester(integer, integer, date, date, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.close_semester(integer, integer, date, date, uuid[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.reopen_last_semester() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.update_semester_dates(date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_semester_credits(integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.add_semester_result(uuid, numeric, integer, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.open_first_semester(integer, integer, date, date, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.close_semester(integer, integer, date, date, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reopen_last_semester() TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_semester_dates(date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_semester_credits(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_semester_result(uuid, numeric, integer, numeric) TO authenticated;

COMMENT ON COLUMN public.users.academic_year IS
    'Kept in step with the open student_semesters row (year_of_study). Read student_semesters instead.';
COMMENT ON COLUMN public.users.current_semester IS
    'Kept in step with the open student_semesters row (semester). Read student_semesters instead.';
COMMENT ON COLUMN public.users.semester_credits IS
    'Kept in step with the open student_semesters row (credits). Read and write student_semesters instead.';
