-- Safe saving of a weekly plan when knowledge levels change while it is being made.
--
-- The weekly planner reads student_knowledge, decides which interview topics to hold back, and
-- then saves through apply_study_plan, which drops pending nova tasks the new plan does not list. If
-- a level changed in between, tasks could be dropped for a level the student no longer has.
--
-- 1. apply_study_plan_checked(..., p_levels): takes the same per-user advisory lock as
--    apply_study_plan, compares p_levels (the levels the planner used) with the current rows, raises
--    SP003 when any differs, and otherwise calls apply_study_plan unchanged. apply_study_plan itself
--    is not changed.
-- 2. Every write to student_knowledge takes that same lock, so no level can change between the
--    comparison and the end of the plan's transaction.
--
-- Additive: no existing table, column, policy or function changes. Callers of apply_study_plan are
-- unaffected; the lock on student_knowledge writes only makes them wait for a plan being saved.
--
-- p_levels is a JSON object: track -> level ('not_started' | 'learning' | 'comfortable'), or JSON
-- null for "no row" (unknown). Only the tracks it lists are compared; the planner lists every track
-- whose level it read or used. An empty object compares nothing.
--
-- Error codes (besides those of apply_study_plan):
--   22004  p_user_id or p_levels is null
--   22023  p_levels is not an object, or a value is not one of the levels or null
--   54000  p_levels lists more than 100 tracks
--   SP003  a level differs from p_levels: nothing is applied
--
-- Lock order, and why this cannot deadlock with nova_confirm_knowledge_level:
--   apply_study_plan_checked  advisory lock -> reads student_knowledge (no row locks) ->
--                             apply_study_plan (same lock again: advisory locks are re-entrant
--                             within a transaction) -> tasks rows
--   nova_confirm_knowledge_level  proposal row -> advisory lock (BEFORE INSERT row trigger) ->
--                             student_knowledge row -> the same proposal row again
--   app writes (authenticated)    advisory lock (BEFORE statement trigger, before any row is
--                             touched) -> student_knowledge rows
--   A cycle would need a holder of the advisory lock to wait for a proposal row or a
--   student_knowledge row held by a transaction that is itself waiting for the advisory lock. The
--   plan path never touches proposals or student_knowledge rows; the app path takes the advisory
--   lock before any row lock; the confirm path takes it before its student_knowledge row. So no such
--   cycle exists.
--   The one remaining order is row -> advisory lock: a plain UPDATE or DELETE run WITHOUT a signed-in
--   user (service role or table owner; the backend does not do this), whose row trigger runs after
--   the row is locked. If that collided with an upsert of the same row, Postgres would detect the
--   deadlock and cancel one statement (40P01). It would not hang.

-- 1. The lock on every student_knowledge write.
CREATE FUNCTION public.student_knowledge_plan_lock_statement()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v_uid uuid := (SELECT auth.uid());
BEGIN
    -- A signed-in student may only write their own rows (RLS), so their lock is the only one needed,
    -- and it is taken before any row is locked.
    IF v_uid IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('apply_study_plan:' || v_uid::text, 0));
    END IF;
    RETURN NULL;
END
$$;

CREATE FUNCTION public.student_knowledge_plan_lock_row()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    -- Every role, every row: the lock of each student whose level is written. Taken again when the
    -- statement trigger already holds it, which is a no-op.
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('apply_study_plan:' || OLD.user_id::text, 0));
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('apply_study_plan:' || NEW.user_id::text, 0));
        RETURN NEW;
    END IF;
    RETURN OLD;
END
$$;

REVOKE ALL ON FUNCTION public.student_knowledge_plan_lock_statement() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.student_knowledge_plan_lock_row() FROM PUBLIC, anon, authenticated;

-- Named to fire before student_knowledge_set_updated_at (BEFORE row triggers run in name order).
CREATE TRIGGER student_knowledge_a_plan_lock_statement
    BEFORE INSERT OR UPDATE OR DELETE ON public.student_knowledge
    FOR EACH STATEMENT EXECUTE FUNCTION public.student_knowledge_plan_lock_statement();

CREATE TRIGGER student_knowledge_a_plan_lock_row
    BEFORE INSERT OR UPDATE OR DELETE ON public.student_knowledge
    FOR EACH ROW EXECUTE FUNCTION public.student_knowledge_plan_lock_row();

-- 2. apply_study_plan_checked (service_role only, like apply_study_plan).
CREATE FUNCTION public.apply_study_plan_checked(
    p_user_id uuid,
    p_today date,
    p_until date,
    p_tasks jsonb,
    p_why_log_id uuid,
    p_levels jsonb,
    p_allow_empty boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_track text;
    v_expected jsonb;
    v_current text;
BEGIN
    IF p_user_id IS NULL OR p_levels IS NULL THEN
        RAISE EXCEPTION 'p_user_id and p_levels are required' USING ERRCODE = '22004';
    END IF;

    IF jsonb_typeof(p_levels) <> 'object' THEN
        RAISE EXCEPTION 'p_levels must be an object' USING ERRCODE = '22023';
    END IF;

    IF (SELECT count(*) FROM jsonb_object_keys(p_levels)) > 100 THEN
        RAISE EXCEPTION 'p_levels lists too many tracks' USING ERRCODE = '54000';
    END IF;

    -- The same lock as apply_study_plan and every student_knowledge write: held until the end of
    -- the transaction, so the levels compared below are still the levels when the plan is applied.
    PERFORM pg_advisory_xact_lock(hashtextextended('apply_study_plan:' || p_user_id::text, 0));

    FOR v_track, v_expected IN SELECT key, value FROM jsonb_each(p_levels)
    LOOP
        IF NOT (jsonb_typeof(v_expected) = 'null'
                OR (jsonb_typeof(v_expected) = 'string'
                    AND v_expected #>> '{}' IN ('not_started', 'learning', 'comfortable'))) THEN
            RAISE EXCEPTION 'Invalid level in p_levels' USING ERRCODE = '22023';
        END IF;

        v_current := NULL;
        SELECT level INTO v_current
        FROM public.student_knowledge
        WHERE user_id = p_user_id AND track = v_track;

        IF v_current IS DISTINCT FROM (v_expected #>> '{}') THEN
            RAISE EXCEPTION 'Knowledge levels changed while the plan was being made' USING ERRCODE = 'SP003';
        END IF;
    END LOOP;

    RETURN public.apply_study_plan(p_user_id, p_today, p_until, p_tasks, p_why_log_id, p_allow_empty);
END
$$;

COMMENT ON FUNCTION public.apply_study_plan_checked(uuid, date, date, jsonb, uuid, jsonb, boolean) IS
    'Backend only. apply_study_plan, but first checks under the same per-user lock that the student''s levels still equal p_levels (track -> level or null); raises SP003 and applies nothing when one differs.';

REVOKE ALL ON FUNCTION public.apply_study_plan_checked(uuid, date, date, jsonb, uuid, jsonb, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_study_plan_checked(uuid, date, date, jsonb, uuid, jsonb, boolean) TO service_role;
