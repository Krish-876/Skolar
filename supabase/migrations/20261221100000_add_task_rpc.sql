-- add_task RPC: lets a signed-in student create their own task directly.
-- `tasks` has no INSERT grant for `authenticated` (see
-- 20261012143354_add_tasks_and_complete_task_rpc.sql), so this SECURITY
-- DEFINER function is the only client-side write path, in the same way
-- complete_task is for completion. Style, error codes and grants mirror
-- complete_task.
--
-- Error codes:
--   28000  not authenticated
--   22004  a required argument is null / empty (title, topic, planned_for, ...)
--   22003  timer_seconds / priority out of range
--   22023  planned_for outside the allowed window
--   42501  user_subject_id is not the caller's, or p_client_id belongs to
--          another user's task
--
-- Idempotency: p_client_id becomes tasks.id (the same trick complete_task
-- uses with activity_log.id), so no new column or index is needed. A repeat
-- call with the same p_client_id from the same user returns the existing row
-- unchanged and creates nothing.
--
-- Parameter order: PostgreSQL requires defaulted parameters to come last, so
-- the required p_client_id sits before the optional ones. Clients call this
-- through PostgREST with named arguments, so order does not matter to them.

CREATE OR REPLACE FUNCTION public.add_task(
    p_title text,
    p_topic text,
    p_planned_for date,
    p_timer_seconds integer,
    p_client_id uuid,
    p_user_subject_id uuid DEFAULT NULL,
    p_priority integer DEFAULT 1,
    p_reason text DEFAULT NULL
)
RETURNS public.tasks
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id uuid;
    v_title text;
    v_topic text;
    v_reason text;
    v_start_day integer;
    v_week_start date;
    v_task public.tasks;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    IF p_client_id IS NULL THEN
        RAISE EXCEPTION 'p_client_id is required' USING ERRCODE = '22004';
    END IF;

    -- 1. Idempotent retry, checked before any other validation so a retry
    -- still gets its row back even if, say, planned_for has since slid out of
    -- the window. A row with this id owned by someone else is never returned
    -- (and its existence is not confirmed beyond the 42501 below).
    SELECT * INTO v_task
    FROM public.tasks
    WHERE id = p_client_id AND user_id = v_user_id;

    IF FOUND THEN
        RETURN v_task;
    END IF;

    -- 2. Validation. Mirrors the table's own CHECKs so the client gets a
    -- dedicated code instead of a generic constraint-violation message.
    v_title := btrim(p_title);
    IF v_title IS NULL OR v_title = '' THEN
        RAISE EXCEPTION 'title must not be empty' USING ERRCODE = '22004';
    END IF;

    v_topic := btrim(p_topic);
    IF v_topic IS NULL OR v_topic = '' THEN
        RAISE EXCEPTION 'topic must not be empty' USING ERRCODE = '22004';
    END IF;

    IF p_planned_for IS NULL THEN
        RAISE EXCEPTION 'p_planned_for is required' USING ERRCODE = '22004';
    END IF;

    -- Window: 14 days back to 366 days ahead of the server date. planned_for
    -- is device-local, so the server date can be a day off in either
    -- direction; the margin on both sides dwarfs that. Backfilling a
    -- forgotten task from last week is allowed; planning a year out is too.
    IF p_planned_for < CURRENT_DATE - 14 OR p_planned_for > CURRENT_DATE + 366 THEN
        RAISE EXCEPTION 'planned_for % is outside the allowed window', p_planned_for
            USING ERRCODE = '22023';
    END IF;

    -- Same range as tasks_timer_seconds check (60 .. 86400).
    IF p_timer_seconds IS NULL OR p_timer_seconds < 60 OR p_timer_seconds > 86400 THEN
        RAISE EXCEPTION 'Invalid timer_seconds: %', p_timer_seconds USING ERRCODE = '22003';
    END IF;

    -- tasks.priority has no default, only CHECK (priority >= 1); 1 is the
    -- lowest legal value.
    IF p_priority IS NULL OR p_priority < 1 THEN
        RAISE EXCEPTION 'Invalid priority: %', p_priority USING ERRCODE = '22003';
    END IF;

    -- tasks.reason is NOT NULL, so a missing reason gets a fixed marker.
    v_reason := COALESCE(NULLIF(btrim(p_reason), ''), 'Added by student');

    -- 3. Subject ownership. Same code as complete_task's "not yours" path.
    IF p_user_subject_id IS NOT NULL THEN
        PERFORM 1
        FROM public.user_subjects
        WHERE id = p_user_subject_id AND user_id = v_user_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Subject not found or unauthorized' USING ERRCODE = '42501';
        END IF;
    END IF;

    -- 4. week_start from the user's week start day: the user's own
    -- nova_config row, else the global row, else 7 (Sunday). Only values that
    -- are integers 1..7 count, so a malformed user override falls through to
    -- the global row instead of poisoning the result. Same arithmetic as
    -- backend/nova/services/week_utils.py week_start_for:
    --   offset = (isoweekday - start_day) mod 7; week_start = date - offset
    SELECT (value #>> '{}')::integer
    INTO v_start_day
    FROM public.nova_config
    WHERE key = 'week_start_day'
      AND (user_id = v_user_id OR user_id IS NULL)
      AND (value #>> '{}') ~ '^[1-7]$'
    ORDER BY user_id NULLS LAST   -- user override beats global
    LIMIT 1;

    v_start_day := COALESCE(v_start_day, 7);

    v_week_start := p_planned_for
        - (((EXTRACT(ISODOW FROM p_planned_for)::integer - v_start_day) % 7 + 7) % 7);

    -- 5. Insert. ON CONFLICT covers two concurrent first-time calls with the
    -- same client id: the loser inserts nothing and falls into the re-read.
    INSERT INTO public.tasks (
        id, user_id, week_start, planned_for, user_subject_id,
        topic, title, timer_seconds, priority, reason
    ) VALUES (
        p_client_id, v_user_id, v_week_start, p_planned_for, p_user_subject_id,
        v_topic, v_title, p_timer_seconds, p_priority, v_reason
    )
    ON CONFLICT (id) DO NOTHING
    RETURNING * INTO v_task;

    IF v_task.id IS NULL THEN
        SELECT * INTO v_task
        FROM public.tasks
        WHERE id = p_client_id AND user_id = v_user_id;

        IF NOT FOUND THEN
            -- The id exists but belongs to another user.
            RAISE EXCEPTION 'Client id already in use' USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN v_task;
END;
$$;

REVOKE ALL ON FUNCTION public.add_task(text, text, date, integer, uuid, uuid, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_task(text, text, date, integer, uuid, uuid, integer, text) TO authenticated, service_role;
