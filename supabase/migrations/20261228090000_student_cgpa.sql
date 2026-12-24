-- CGPA target: the CGPA a student wants to reach and where they stand now,
-- for the Profile page's "CGPA target" card. Additive: no existing table,
-- column, policy or function changes (public.users included), and no data is
-- inserted.
--
-- student_cgpa (one row per student)
--   current_cgpa       CGPA so far, 0 to 10. Null only before any credits are
--                      completed (credits_completed = 0).
--   credits_completed  credits counted in current_cgpa, 0 to 400.
--   target_cgpa        the CGPA the student wants, 0 to 10.
--
-- The app reads this row with users.semester_credits (this semester's
-- registered credits, already client-writable) to show the SGPA needed this
-- semester. Nothing else reads it: the planner does not, and it is never
-- turned into study time.
--
-- Access (anon gets nothing):
--   authenticated  SELECT/INSERT/UPDATE/DELETE: own row only.
--   service_role   SELECT only.

CREATE TABLE public.student_cgpa (
    user_id uuid DEFAULT auth.uid() PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
    current_cgpa numeric(4,2) CHECK (current_cgpa BETWEEN 0 AND 10),
    credits_completed smallint DEFAULT 0 NOT NULL CHECK (credits_completed BETWEEN 0 AND 400),
    target_cgpa numeric(4,2) NOT NULL CHECK (target_cgpa BETWEEN 0 AND 10),
    updated_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT student_cgpa_current_known
        CHECK (current_cgpa IS NOT NULL OR credits_completed = 0)
);

COMMENT ON TABLE public.student_cgpa IS
    'Student-entered CGPA target with current CGPA and completed credits. The Profile page shows the SGPA needed this semester (with users.semester_credits). Not used by the planner.';

CREATE TRIGGER student_cgpa_set_updated_at
    BEFORE UPDATE ON public.student_cgpa
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_cgpa ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_cgpa FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_cgpa TO authenticated;
GRANT SELECT ON TABLE public.student_cgpa TO service_role;

CREATE POLICY student_cgpa_select ON public.student_cgpa
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY student_cgpa_insert ON public.student_cgpa
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_cgpa_update ON public.student_cgpa
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_cgpa_delete ON public.student_cgpa
    FOR DELETE TO authenticated
    USING (user_id = (select auth.uid()));
