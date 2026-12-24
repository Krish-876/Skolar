-- What a student has (and has not) learnt, per track, and a stage on study topics.
-- Additive: no existing column, row, policy or function changes. No data is
-- inserted, and no level is ever derived from a student's year, branch or
-- enrolled subjects.
--
-- study_topics.stage
--   NULL          unclassified: the planner treats the topic exactly as before.
--   'foundation'  basics that interview work builds on.
--   'interview'   interview preparation. The weekly planner holds such a topic
--                 back until its foundation prerequisites are done, unless the
--                 student is 'comfortable' in its track (see
--                 backend/nova/services/study_planner_service.py).
--
-- student_knowledge
--   One row per (student, track): the student's own level in that track.
--   track uses the same values as study_topics.track (free text, same CHECK);
--   there is no foreign key because study_topics.track is not a key.
--   No row means UNKNOWN. Readers must treat a missing row (or a failed read)
--   as unknown, never as 'not_started' or as any other level.
--
-- Client access (anon gets nothing):
--   student_knowledge   SELECT/INSERT/UPDATE/DELETE: own rows only.

-- 1. study_topics.stage
ALTER TABLE public.study_topics
    ADD COLUMN stage text CHECK (stage IN ('foundation', 'interview'));

COMMENT ON COLUMN public.study_topics.stage IS
    'NULL = unclassified (planned as before); foundation = basics; interview = interview prep, held back until its foundation prerequisites are done unless the student is comfortable in the track.';

-- 2. student_knowledge
CREATE TABLE public.student_knowledge (
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    track text NOT NULL CHECK (btrim(track) <> ''),
    level text NOT NULL CHECK (level IN ('not_started', 'learning', 'comfortable')),
    updated_at timestamptz DEFAULT now() NOT NULL,
    PRIMARY KEY (user_id, track)
);

COMMENT ON TABLE public.student_knowledge IS
    'The student''s own level per track. No row = unknown. Never inferred from year, branch or enrolled subjects.';

CREATE TRIGGER student_knowledge_set_updated_at
    BEFORE UPDATE ON public.student_knowledge
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_knowledge ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_knowledge FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_knowledge TO authenticated;

CREATE POLICY student_knowledge_select ON public.student_knowledge
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY student_knowledge_insert ON public.student_knowledge
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_knowledge_update ON public.student_knowledge
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_knowledge_delete ON public.student_knowledge
    FOR DELETE TO authenticated
    USING (user_id = (select auth.uid()));
