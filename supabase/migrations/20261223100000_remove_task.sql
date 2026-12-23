-- remove_task RPC: lets a signed-in student take one of their own tasks off
-- their plan. `tasks` has no UPDATE or DELETE grant for `authenticated` (see
-- 20261012143354_add_tasks_and_complete_task_rpc.sql), so this SECURITY
-- DEFINER function is the only client-side way to do it, in the same way
-- add_task is for creating and complete_task for finishing. Style, error
-- codes and grants mirror those two.
--
-- A removed task is never deleted: its status becomes 'dropped', the same
-- status apply_study_plan gives a Nova task it no longer needs. Everything
-- that reads tasks already hides dropped rows (today's list, the week's
-- planned/completed counts, add_task's per-week cap), and the planner never
-- reuses a dropped id. complete_task on a dropped task raises TK003, which
-- now also covers "the student removed it".
--
--   pending  -> dropped
--   missed   -> dropped
--   dropped  -> success, nothing changes (a repeated call is harmless)
--   done     -> TK001: finished work stays in the history
--
-- Study progress is not touched here. "Skip this topic" in the app writes
-- study_progress itself, through that table's own RLS, after this succeeds.
--
-- Error codes:
--   28000  not authenticated
--   22004  p_task_id is null
--   42501  no such task, or it belongs to another user (the two are not told
--          apart, so a task id of someone else is never confirmed)
--   TK001  the task is done and cannot be removed
--
-- Returns {"success": true, "status": "dropped"} when this call removed the
-- task, or {"success": true, "status": "already_dropped"} when it was removed
-- before.

CREATE OR REPLACE FUNCTION public.remove_task(p_task_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id uuid;
    v_task_user_id uuid;
    v_status text;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    IF p_task_id IS NULL THEN
        RAISE EXCEPTION 'p_task_id is required' USING ERRCODE = '22004';
    END IF;

    -- Locked FOR UPDATE, as in complete_task: a concurrent complete_task (or
    -- apply_study_plan) on the same row waits for this one to commit and then
    -- sees 'dropped', and this one waits for theirs and then sees 'done'.
    -- The two can never both win.
    SELECT user_id, status
    INTO v_task_user_id, v_status
    FROM public.tasks
    WHERE id = p_task_id
    FOR UPDATE;

    IF v_task_user_id IS NULL OR v_task_user_id <> v_user_id THEN
        RAISE EXCEPTION 'Task not found or unauthorized' USING ERRCODE = '42501';
    END IF;

    IF v_status = 'done' THEN
        RAISE EXCEPTION 'Task % is completed and cannot be removed', p_task_id USING ERRCODE = 'TK001';
    END IF;

    IF v_status = 'dropped' THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_dropped');
    END IF;

    -- pending or missed. completed_at is already NULL for both (see
    -- tasks_status_completion_check), so only the status changes.
    UPDATE public.tasks
    SET status = 'dropped'
    WHERE id = p_task_id;

    RETURN jsonb_build_object('success', true, 'status', 'dropped');
END;
$$;

-- Signed-in students only. service_role loses the default grant too: it has
-- no auth.uid(), so it could only ever get 28000.
REVOKE ALL ON FUNCTION public.remove_task(uuid) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.remove_task(uuid) TO authenticated;
