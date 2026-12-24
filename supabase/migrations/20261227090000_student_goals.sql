-- Weekly goal minimums: time the student wants to give a goal every calendar
-- week (Monday to Sunday), such as "Research, 180 min/week". Additive: no
-- existing table, column, policy or function changes (apply_study_plan
-- included), and no data is inserted.
--
-- student_goals
--   title           the goal's name, also the title and topic of its planned
--                   tasks. Unique per student ignoring case (after trimming).
--                   The planner matches a goal to its tasks by this title, so
--                   renaming a goal resets the current week's count.
--   weekly_minutes  the minimum per calendar week, 15 to 3000.
--
-- The study planner (backend, service role) reads the student's rows and
-- reserves time for them before it plans topics. With no rows the plan is
-- exactly what it was before this table existed.
--
-- Client access (anon gets nothing):
--   student_goals   SELECT/INSERT/UPDATE/DELETE: own rows only.

CREATE TABLE public.student_goals (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid DEFAULT auth.uid() NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    title text NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 60),
    weekly_minutes integer NOT NULL CHECK (weekly_minutes BETWEEN 15 AND 3000),
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL
);

COMMENT ON TABLE public.student_goals IS
    'Student-entered weekly goal minimums (title, minutes per Monday-Sunday week). The study planner reserves this time before planning topics; goal tasks are matched by title.';

-- One goal per title per student, ignoring case and surrounding spaces. Also
-- serves the planner's per-student read.
CREATE UNIQUE INDEX student_goals_user_title_key
    ON public.student_goals (user_id, lower(btrim(title)));

CREATE TRIGGER student_goals_set_updated_at
    BEFORE UPDATE ON public.student_goals
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_goals ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_goals FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_goals TO authenticated;

CREATE POLICY student_goals_select ON public.student_goals
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY student_goals_insert ON public.student_goals
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_goals_update ON public.student_goals
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_goals_delete ON public.student_goals
    FOR DELETE TO authenticated
    USING (user_id = (select auth.uid()));
