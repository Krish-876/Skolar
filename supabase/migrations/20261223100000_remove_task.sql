-- remove_task RPC: lets a signed-in student take one of their own tasks off
-- their plan, and with p_skip_topic also skip the task's study topic in the
-- same transaction. `tasks` has no UPDATE or DELETE grant for `authenticated`
-- (see 20261012143354_add_tasks_and_complete_task_rpc.sql), so this SECURITY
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
--   dropped  -> success, the task does not change (a repeated call is harmless)
--   done     -> TK001: finished work stays in the history
--
-- p_skip_topic ("Skip this topic" in the app): study_progress of the caller
-- and the task's study_topic_id becomes 'skipped', inserted when there is no
-- row. A topic that is done stays done: the write itself refuses it (ON
-- CONFLICT ... DO UPDATE ... WHERE status <> 'done'), so a concurrent "mark
-- done" can never be overwritten. It applies even when the task was dropped
-- before, so a retry of a call whose reply was lost still skips the topic.
-- A task with no topic is only removed. The change reaches
-- study_progress_events through that table's own trigger.
--
-- The study_progress RLS policies only allow progress on a topic the student
-- can read. This function bypasses RLS, so it checks the same rule (the
-- study_topics_select policy) itself, and never writes progress for a topic
-- the student cannot read. Such a topic (deactivated after it was planned)
-- does not block the student: the task is still removed, nothing is written
-- to study_progress, and the result says 'unavailable'. Nova does not plan a
-- deactivated topic again anyway.
--
-- The whole call is one transaction: if the progress write fails, the task
-- update before it is rolled back too, and nothing changes.
--
-- Error codes:
--   28000  not authenticated
--   22004  p_task_id or p_skip_topic is null
--   42501  no such task, or it belongs to another user (the two are not told
--          apart, so a task id of someone else is never confirmed)
--   TK001  the task is done and cannot be removed
--
-- Returns {"success": true, "status": ..., "topic": ...}:
--   status  'dropped' when this call removed the task, 'already_dropped' when
--           it was removed before
--   topic   'skipped'        the topic is skipped now (or already was)
--           'already_done'   the topic is done and was left as it is
--           'none'           p_skip_topic, but the task has no topic
--           'unavailable'    p_skip_topic, but the student can no longer read
--                            the topic; nothing was written for it
--           'not_requested'  p_skip_topic is false

CREATE OR REPLACE FUNCTION public.remove_task(p_task_id uuid, p_skip_topic boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id uuid;
    v_task_user_id uuid;
    v_status text;
    v_topic_id uuid;
    v_result text;
    v_topic text := 'not_requested';
    v_written integer;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    IF p_task_id IS NULL THEN
        RAISE EXCEPTION 'p_task_id is required' USING ERRCODE = '22004';
    END IF;

    IF p_skip_topic IS NULL THEN
        RAISE EXCEPTION 'p_skip_topic must be true or false' USING ERRCODE = '22004';
    END IF;

    -- Locked FOR UPDATE, as in complete_task: a concurrent complete_task (or
    -- apply_study_plan) on the same row waits for this one to commit and then
    -- sees 'dropped', and this one waits for theirs and then sees 'done'.
    -- The two can never both win.
    SELECT user_id, status, study_topic_id
    INTO v_task_user_id, v_status, v_topic_id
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
        v_result := 'already_dropped';
    ELSE
        -- pending or missed. completed_at is already NULL for both (see
        -- tasks_status_completion_check), so only the status changes.
        UPDATE public.tasks
        SET status = 'dropped'
        WHERE id = p_task_id;
        v_result := 'dropped';
    END IF;

    IF p_skip_topic THEN
        IF v_topic_id IS NULL THEN
            v_topic := 'none';
        -- The study_topics_select policy, for the caller.
        ELSIF NOT EXISTS (
            SELECT 1 FROM public.study_topics t
            WHERE t.id = v_topic_id
              AND (
                  (t.scope = 'base' AND t.is_active)
                  OR (t.scope = 'college' AND t.is_active AND t.campus_id = (
                      SELECT u.campus_id FROM public.users u WHERE u.id = v_user_id
                  ))
                  OR (t.scope = 'student' AND t.user_id = v_user_id)
              )
        ) THEN
            v_topic := 'unavailable';
        ELSE
            -- An already skipped row is not written again either, so a retry
            -- adds no event and leaves updated_at alone.
            INSERT INTO public.study_progress AS p (user_id, study_topic_id, status)
            VALUES (v_user_id, v_topic_id, 'skipped')
            ON CONFLICT (user_id, study_topic_id) DO UPDATE
            SET status = 'skipped'
            WHERE p.status NOT IN ('done', 'skipped');
            GET DIAGNOSTICS v_written = ROW_COUNT;

            IF v_written = 1 THEN
                v_topic := 'skipped';
            ELSE
                -- Not written: the row is done or skipped. The conflicting row
                -- is locked by the statement above, so it cannot change now.
                SELECT CASE WHEN p.status = 'done' THEN 'already_done' ELSE 'skipped' END
                INTO v_topic
                FROM public.study_progress p
                WHERE p.user_id = v_user_id AND p.study_topic_id = v_topic_id;
            END IF;
        END IF;
    END IF;

    RETURN jsonb_build_object('success', true, 'status', v_result, 'topic', v_topic);
END;
$$;

-- Signed-in students only. service_role loses the default grant too: it has
-- no auth.uid(), so it could only ever get 28000.
REVOKE ALL ON FUNCTION public.remove_task(uuid, boolean) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.remove_task(uuid, boolean) TO authenticated;
