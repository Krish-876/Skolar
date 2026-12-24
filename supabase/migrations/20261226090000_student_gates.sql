-- Window gates: deadlines the student enters themselves (a registration,
-- proposal or form that closes on a date). Additive: no existing table,
-- column, policy or function changes, and no data is inserted.
--
-- student_gates
--   due_date    the last day the window is open (a calendar date).
--   lead_days   how many days before due_date the app starts flagging it.
--   source_url  where the student read the deadline, if they kept it.
--   checked_on  the day the student last confirmed the date at the source.
--   done_at     set when the student marks it done. Until then the gate is
--               shown, even after due_date (as "Missed"); done gates are not.
--
-- Client access (anon gets nothing):
--   student_gates   SELECT/INSERT/UPDATE/DELETE: own rows only.

CREATE TABLE public.student_gates (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid DEFAULT auth.uid() NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    title text NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 120),
    kind text NOT NULL CHECK (kind IN ('registration', 'proposal', 'form', 'other')),
    due_date date NOT NULL,
    lead_days integer DEFAULT 7 NOT NULL CHECK (lead_days BETWEEN 0 AND 180),
    source_url text,
    checked_on date,
    done_at timestamptz,
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL
);

COMMENT ON TABLE public.student_gates IS
    'Student-entered deadlines (registration, proposal, form). Shown as upcoming events until done_at is set or the row is deleted; after due_date it is shown as missed.';

CREATE INDEX student_gates_user_due_idx ON public.student_gates (user_id, due_date);

CREATE TRIGGER student_gates_set_updated_at
    BEFORE UPDATE ON public.student_gates
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_gates ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_gates FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_gates TO authenticated;

CREATE POLICY student_gates_select ON public.student_gates
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY student_gates_insert ON public.student_gates
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_gates_update ON public.student_gates
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_gates_delete ON public.student_gates
    FOR DELETE TO authenticated
    USING (user_id = (select auth.uid()));
