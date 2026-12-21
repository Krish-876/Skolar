-- Server-side sanity rules for completing a task whose timer ran on the device.
--
-- The timer runs locally (monotonic stopwatch, no network call at start). When
-- it finishes the client calls complete_task with the time the timer started
-- and how long it ran. The server cannot watch the timer, so it checks that
-- the claim is plausible instead:
--   * p_started_at is not in the future (5 minutes of clock skew allowed) and
--     is not older than 7 days (room for a completion queued while offline);
--   * the claimed duration covers the task's own timer;
--   * the claimed interval [p_started_at, p_started_at + duration] does not
--     overlap another session of the same user that recorded its start time
--     (a student cannot have been in two timers at once). Only rows with a
--     started_at are compared: older rows and ad-hoc sessions logged from the
--     client carry no start time and are not checked;
--   * the logged duration is capped at twice the task's timer.
-- These are guards against buggy clients and casual cheating, not a defence
-- against a client that is willing to lie consistently.
--
-- Error codes:
--   TK005  p_started_at out of the allowed window (more than 5 minutes ahead
--          or more than 7 days old), duration below the task's timer, or the
--          interval overlaps another session with a recorded start.
--   (everything else is unchanged: 28000, 22003, 22004, 42501, TK001-TK003)
--   TK004 is no longer raised: "duration below timer" is now TK005.
--
-- This migration replaces the earlier draft that used start_task_session /
-- cancel_task_session and tasks.session_started_at; none of that was ever
-- applied.

-- 1. activity_log.started_at: when the session began, for overlap checks.
-- NULL for rows that predate it and for ad-hoc sessions logged straight from
-- the client; those are not part of the overlap check.
ALTER TABLE public.activity_log
    ADD COLUMN IF NOT EXISTS started_at timestamptz;

-- 2. complete_task gains p_started_at. A different argument list would create
-- an overload and leave the old 4-argument function callable (with none of
-- the new checks), so the old one is dropped first.
DROP FUNCTION IF EXISTS public.complete_task(uuid, uuid, integer, date);

CREATE FUNCTION public.complete_task(
    p_task_id uuid,
    p_client_id uuid,
    p_duration_seconds integer,
    p_completed_on date,
    p_started_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id uuid;
    v_task_user_id uuid;
    v_status text;
    v_timer_seconds integer;
    v_duration integer;
    v_existing_activity_id uuid;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    -- Validate duration is in the same absolute range as activity_log's own
    -- CHECK (duration_seconds > 0 AND duration_seconds <= 86400); the insert
    -- below would fail on this anyway, but a dedicated error code here is
    -- more useful to the client than a generic constraint-violation message.
    IF p_duration_seconds <= 0 OR p_duration_seconds > 86400 THEN
        RAISE EXCEPTION 'Invalid duration: %', p_duration_seconds USING ERRCODE = '22003';
    END IF;

    -- p_completed_on is device-local and has no server-side default (unlike
    -- the old CURRENT_DATE behavior) - a null here would otherwise surface
    -- as a confusing NOT NULL constraint violation on the activity_log
    -- insert several steps down, instead of a clear error at the top.
    IF p_completed_on IS NULL THEN
        RAISE EXCEPTION 'p_completed_on is required' USING ERRCODE = '22004';
    END IF;

    IF p_started_at IS NULL THEN
        RAISE EXCEPTION 'p_started_at is required' USING ERRCODE = '22004';
    END IF;

    -- 1. Idempotent retry: same client_id, same user, same task already
    -- recorded. Scoped to all three (not just id = p_client_id) so a
    -- client_id reused against a different task or user can't be
    -- mistaken for "already done" -- that path falls through to the
    -- ownership/status checks below instead. Checked before the new rules on
    -- purpose: a queued retry that arrives hours later, after the first
    -- attempt actually succeeded, must still succeed.
    SELECT id INTO v_existing_activity_id
    FROM public.activity_log
    WHERE id = p_client_id
      AND user_id = v_user_id
      AND task_id = p_task_id;

    IF v_existing_activity_id IS NOT NULL THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_completed');
    END IF;

    -- 2. Task existence and ownership. Locked FOR UPDATE: two concurrent
    -- complete_task calls for the same task must not both read status =
    -- 'pending' before either commits - the second call blocks here until
    -- the first's UPDATE (step 7) commits, then re-reads the now-'done'
    -- row and hits the TK001 check below instead of racing past it.
    SELECT user_id, status, timer_seconds
    INTO v_task_user_id, v_status, v_timer_seconds
    FROM public.tasks
    WHERE id = p_task_id
    FOR UPDATE;

    IF v_task_user_id IS NULL OR v_task_user_id <> v_user_id THEN
        RAISE EXCEPTION 'Task not found or unauthorized' USING ERRCODE = '42501';
    END IF;

    -- 3. Only a pending task can be completed. dropped/missed/done are
    -- rejected with distinct codes so the client can tell them apart
    -- (e.g. "this was dropped by Nova" vs "you already did this").
    IF v_status = 'done' THEN
        RAISE EXCEPTION 'Task % is already completed', p_task_id USING ERRCODE = 'TK001';
    ELSIF v_status = 'missed' THEN
        RAISE EXCEPTION 'Task % was missed and can no longer be completed directly', p_task_id USING ERRCODE = 'TK002';
    ELSIF v_status = 'dropped' THEN
        RAISE EXCEPTION 'Task % was dropped and can no longer be completed', p_task_id USING ERRCODE = 'TK003';
    END IF;

    -- 4. The reported start must be plausible: not meaningfully in the future
    -- (5 minutes of device clock skew allowed) and not older than 7 days (a
    -- completion queued on the device while offline may arrive late).
    IF p_started_at > now() + interval '5 minutes' THEN
        RAISE EXCEPTION 'Start time % is in the future', p_started_at USING ERRCODE = 'TK005';
    END IF;

    IF p_started_at < now() - interval '7 days' THEN
        RAISE EXCEPTION 'Start time % is more than 7 days ago', p_started_at USING ERRCODE = 'TK005';
    END IF;

    -- 5. The reported duration must cover the task's own timer.
    IF p_duration_seconds < v_timer_seconds THEN
        RAISE EXCEPTION 'Duration % is shorter than task timer %', p_duration_seconds, v_timer_seconds USING ERRCODE = 'TK005';
    END IF;

    -- What gets logged is capped at twice the task's timer: a timer left
    -- running does not turn one task into hours of focus time.
    v_duration := LEAST(p_duration_seconds, v_timer_seconds * 2);

    -- 6. No overlap with another session of this user that has a recorded
    -- start. Strict inequalities: back-to-back sessions are fine. Rows
    -- without started_at (older rows, ad-hoc sessions) are not compared. The
    -- completed_on range lets the (user_id, completed_on) index narrow the
    -- scan; overlapping sessions finish on the same or an adjacent
    -- device-local date. A per-user advisory lock serialises concurrent
    -- completions so two overlapping tasks cannot both pass this check and
    -- both insert.
    PERFORM pg_advisory_xact_lock(hashtextextended('complete_task:' || v_user_id::text, 0));

    IF EXISTS (
        SELECT 1
        FROM public.activity_log al
        WHERE al.user_id = v_user_id
          AND al.completed_on BETWEEN p_completed_on - 1 AND p_completed_on + 1
          AND al.started_at IS NOT NULL
          AND al.started_at < p_started_at + make_interval(secs => v_duration)
          AND al.started_at + make_interval(secs => al.duration_seconds) > p_started_at
    ) THEN
        RAISE EXCEPTION 'Session overlaps another completed session' USING ERRCODE = 'TK005';
    END IF;

    -- 7. Atomic insert + task update.
    INSERT INTO public.activity_log (
        id,
        user_id,
        completed_on,
        duration_seconds,
        task_id,
        started_at
    ) VALUES (
        p_client_id,
        v_user_id,
        p_completed_on,
        v_duration,
        p_task_id,
        p_started_at
    );

    UPDATE public.tasks
    SET status = 'done',
        completed_at = now()
    WHERE id = p_task_id;

    RETURN jsonb_build_object('success', true, 'status', 'done');
END;
$$;

REVOKE ALL ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz) TO authenticated;
