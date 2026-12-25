-- One goal record: career_units is the single "goal" that Nova chat, the
-- weekly plan and deadlines all use. Before this, career_units (Nova's career
-- interests), student_goals (weekly minimums) and student_gates (deadlines)
-- were unconnected.
--
-- career_units
--   weekly_minutes  null (no weekly time) or 15 to 3000 minutes per Monday to
--                   Sunday week. When set, the trimmed name is 1 to 60
--                   characters and unique per student ignoring case. The
--                   planner reserves this time for confirmed, unpaused rows; a
--                   paused goal reserves nothing. "Remove" in the app clears
--                   weekly_minutes and never deletes the row: Nova's facts
--                   (staleness, flags, history, why log) hang off it.
--   career_units_user_active_name_uidx is kept: onboarding's ON CONFLICT
--   (user_id, name) WHERE paused_at IS NULL uses it.
--
-- student_goals
--   Every row is copied to a career unit of the same student with the same
--   name (trimmed, ignoring case): weekly_minutes is set, and the unit is
--   confirmed and un-paused, as the student is using it now. Several matches:
--   an unpaused one first, then the newest. No match: a confirmed unit is
--   inserted with source 'student' (keeping the goal's created_at, so the
--   planner serves goals in the same order). The table and its rows stay, but
--   clients can no longer write to it. It will be dropped later.
--
-- student_gates
--   career_unit_id  optional goal of the deadline. A composite foreign key on
--                   (career_unit_id, user_id) means a gate can only name its
--                   own student's goal. Deleting the goal clears only
--                   career_unit_id; the deadline stays.
--
-- student_semester_summary
--   Its goals now come from career_units with weekly_minutes set, in the same
--   output shape. Saved summaries are not rewritten.
--
-- Client access on career_units: anon gets nothing; signed-in students keep
-- SELECT, INSERT and UPDATE on their own rows (RLS own_career_units_only).
-- No client deletes career units.

-- ---------------------------------------------------------------------------
-- 1. career_units.weekly_minutes
-- ---------------------------------------------------------------------------
ALTER TABLE public.career_units
    ADD COLUMN weekly_minutes integer,
    ADD CONSTRAINT career_units_weekly_minutes_check
        CHECK (weekly_minutes IS NULL OR weekly_minutes BETWEEN 15 AND 3000),
    ADD CONSTRAINT career_units_goal_name_check
        CHECK (weekly_minutes IS NULL OR char_length(btrim(name)) BETWEEN 1 AND 60);

COMMENT ON COLUMN public.career_units.weekly_minutes IS
    'Minutes per Monday-Sunday week the planner reserves for this goal (confirmed, unpaused rows only). Null: no weekly time. Clearing it is how a weekly goal is removed; the row is never deleted.';

-- One weekly goal per name per student, ignoring case and surrounding spaces.
CREATE UNIQUE INDEX career_units_user_goal_name_key
    ON public.career_units (user_id, lower(btrim(name)))
    WHERE weekly_minutes IS NOT NULL;

-- Target of student_gates' composite foreign key (id alone is already unique).
ALTER TABLE public.career_units
    ADD CONSTRAINT career_units_id_user_id_key UNIQUE (id, user_id);

-- ---------------------------------------------------------------------------
-- 2. The copy of student_goals into career_units (run in section 3)
-- ---------------------------------------------------------------------------
-- A function only so scripts/test_one_goal.sql can run this exact copy on its
-- own fixture students (p_user_ids; null = everyone, as below). Internal: no
-- client role may call it. Dropped together with student_goals.
CREATE FUNCTION public.copy_student_goals_to_career_units(p_user_ids uuid[] DEFAULT NULL) RETURNS void
LANGUAGE sql
SET search_path = public, pg_temp
AS $$
WITH matched AS (
    SELECT g.user_id,
           btrim(g.title) AS name,
           g.weekly_minutes,
           g.created_at,
           (SELECT cu.id
              FROM public.career_units cu
             WHERE cu.user_id = g.user_id
               AND lower(btrim(cu.name)) = lower(btrim(g.title))
             ORDER BY (cu.paused_at IS NULL) DESC, cu.created_at DESC, cu.id DESC
             LIMIT 1) AS unit_id
      FROM public.student_goals g
     WHERE p_user_ids IS NULL OR g.user_id = ANY (p_user_ids)
),
updated AS (
    UPDATE public.career_units cu
       SET weekly_minutes = m.weekly_minutes,
           confirmed_at = COALESCE(cu.confirmed_at, now()),
           paused_at = NULL,
           updated_at = now()
      FROM matched m
     WHERE cu.id = m.unit_id
    RETURNING cu.id
)
INSERT INTO public.career_units (user_id, name, weekly_minutes, confirmed_at, source, created_at)
SELECT m.user_id, m.name, m.weekly_minutes, now(), 'student', m.created_at
  FROM matched m
 WHERE m.unit_id IS NULL;
$$;

REVOKE ALL ON FUNCTION public.copy_student_goals_to_career_units(uuid[]) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 3. student_goals: lock, make read-only for clients, then copy
-- ---------------------------------------------------------------------------
-- One block, in this order, so no goal saved while the migration runs is
-- missed: the EXCLUSIVE lock waits for writes already in progress to commit
-- and blocks new ones (plain reads still work); once client writes are
-- revoked, the copy reads every row there will ever be. The lock is held
-- until the migration's transaction ends.
DO $$
BEGIN
    LOCK TABLE public.student_goals IN EXCLUSIVE MODE;
    REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.student_goals FROM PUBLIC, anon, authenticated;
    PERFORM public.copy_student_goals_to_career_units();
END
$$;

COMMENT ON TABLE public.student_goals IS
    'Deprecated: copied to career_units.weekly_minutes by 20261231090000_one_goal.sql and no longer read by the app, the planner or the semester summary. Clients can only read it. To be dropped.';

-- ---------------------------------------------------------------------------
-- 4. student_gates.career_unit_id
-- ---------------------------------------------------------------------------
ALTER TABLE public.student_gates
    ADD COLUMN career_unit_id uuid,
    ADD CONSTRAINT student_gates_career_unit_fkey
        FOREIGN KEY (career_unit_id, user_id)
        REFERENCES public.career_units (id, user_id)
        ON DELETE SET NULL (career_unit_id);

COMMENT ON COLUMN public.student_gates.career_unit_id IS
    'Optional goal (career_units row of the same student) this deadline belongs to. Cleared, not deleted, when the goal is deleted.';

CREATE INDEX student_gates_career_unit_idx
    ON public.student_gates (career_unit_id)
    WHERE career_unit_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 5. career_units grants
-- ---------------------------------------------------------------------------
REVOKE ALL ON TABLE public.career_units FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON TABLE public.career_units TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.career_units TO service_role;

-- ---------------------------------------------------------------------------
-- 6. student_semester_summary: goals from career_units
-- ---------------------------------------------------------------------------
-- Unchanged except the goals CTE, which reads career_units with weekly_minutes
-- set (paused ones included: the summary lists the goals the student kept).
-- Only close_semester and the semesters migration's backfill call it, so the
-- summaries already saved stay as they are.
CREATE OR REPLACE FUNCTION public.student_semester_summary(p_semester_id uuid, p_to date) RETURNS jsonb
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
    SELECT g.created_at, btrim(g.name) AS title,
           jsonb_build_object(
               'title', btrim(g.name),
               'weekly_minutes', g.weekly_minutes,
               'focused_minutes', COALESCE((
                   SELECT sum(ss.seconds) / 60
                     FROM sessions ss
                    WHERE ss.origin = 'nova' AND ss.study_topic_id IS NULL
                      AND lower(btrim(ss.title)) = lower(btrim(g.name))), 0)
           ) AS goal
      FROM s JOIN public.career_units g
        ON g.user_id = s.user_id AND g.weekly_minutes IS NOT NULL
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
