-- Task timers in blocks.
--
-- A task timer now runs in blocks of about 25 minutes. Each finished block is
-- saved on the device; nothing reaches the server until the blocks add up to
-- the task's timer. The last block then calls complete_task once, with every
-- block in p_segments: [{"started_at": timestamptz, "seconds": integer}, ...].
-- The blocks can be spread over several days, with breaks and other sessions
-- between them.
--
-- What changes in complete_task:
--   * p_segments jsonb DEFAULT NULL. Old clients, and completions an old
--     client queued while offline, call it with five arguments and are
--     checked exactly as before (one interval from p_started_at). The old
--     5-argument function is dropped, so there is no overload.
--   * With p_segments, every block is checked: well formed, not in the future
--     (5 minutes of clock skew allowed), not overlapping another block of the
--     same call, and the seconds add up to p_duration_seconds. p_started_at
--     must be the first block's start.
--   * The 7-day age limit applies to the latest block, not the first. The
--     first block may be at most 90 days old.
--   * The overlap check compares the actual blocks with the actual blocks of
--     earlier sessions (a row without segments is one interval), so a task
--     paused while another task was done in the gap is accepted.
--   * The overlap check narrows its candidates by started_at, which it can
--     bound from the blocks themselves, instead of by completed_on: that date
--     comes from the client and nothing ties it to when the session ran. A new
--     index on (user_id, started_at) serves it.
--   * A missed task can be completed when p_segments is given: the student
--     did the work in blocks before the planner marked it missed, and the
--     blocks are kept on the device whatever the task's status. Without
--     p_segments a missed task is still refused (TK002).
--
-- Error codes are unchanged: every problem with p_segments, and the 90-day
-- limit, is TK005, like the other timing checks. The 90-day message starts
-- with "First block" and says "more than 90 days old" so the client can show
-- its own text for it.
--
-- Known limitation (accepted for now): a task's focus time counts on the day
-- it is completed (activity_log.completed_on), not on the days its blocks
-- were done. Daily totals and the streak see nothing until the last block.

-- 1. activity_log.segments: the blocks a task session was made of, as
-- complete_task normalised them (sorted by start). NULL for rows without
-- blocks: older rows, 5-argument completions and ad-hoc sessions.
ALTER TABLE public.activity_log
    ADD COLUMN IF NOT EXISTS segments jsonb;

COMMENT ON COLUMN public.activity_log.segments IS
    'Blocks of a task session, [{started_at, seconds}] sorted by start, as '
    'written by complete_task. NULL: one interval from started_at.';

-- For complete_task's overlap check, which looks up a user's sessions by
-- start time. Rows without a start are never compared.
CREATE INDEX IF NOT EXISTS activity_log_user_started_idx
    ON public.activity_log (user_id, started_at)
    WHERE started_at IS NOT NULL;

-- 2. complete_task gains p_segments. Dropped first so the 5-argument version
-- does not stay callable next to the new one.
DROP FUNCTION IF EXISTS public.complete_task(uuid, uuid, integer, date, timestamptz);

CREATE FUNCTION public.complete_task(
    p_task_id uuid,
    p_client_id uuid,
    p_duration_seconds integer,
    p_completed_on date,
    p_started_at timestamptz,
    p_segments jsonb DEFAULT NULL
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
    -- The blocks of this call, normalised and sorted; with no p_segments, the
    -- one interval [p_started_at, p_started_at + logged duration].
    v_segments jsonb;
    v_first timestamptz;
    v_last timestamptz;
    v_end timestamptz;
    v_sum bigint;
    v_bad integer;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    -- Same absolute range as activity_log's own CHECK, with a clearer code.
    IF p_duration_seconds <= 0 OR p_duration_seconds > 86400 THEN
        RAISE EXCEPTION 'Invalid duration: %', p_duration_seconds USING ERRCODE = '22003';
    END IF;

    IF p_completed_on IS NULL THEN
        RAISE EXCEPTION 'p_completed_on is required' USING ERRCODE = '22004';
    END IF;

    IF p_started_at IS NULL THEN
        RAISE EXCEPTION 'p_started_at is required' USING ERRCODE = '22004';
    END IF;

    -- 1. Idempotent retry: same client_id, user and task already recorded.
    -- Checked before every other rule: a queued retry that arrives after the
    -- first attempt succeeded must still succeed.
    SELECT id INTO v_existing_activity_id
    FROM public.activity_log
    WHERE id = p_client_id
      AND user_id = v_user_id
      AND task_id = p_task_id;

    IF v_existing_activity_id IS NOT NULL THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_completed');
    END IF;

    -- 2. Task existence and ownership, locked so two concurrent completions
    -- of one task cannot both see it pending.
    SELECT user_id, status, timer_seconds
    INTO v_task_user_id, v_status, v_timer_seconds
    FROM public.tasks
    WHERE id = p_task_id
    FOR UPDATE;

    IF v_task_user_id IS NULL OR v_task_user_id <> v_user_id THEN
        RAISE EXCEPTION 'Task not found or unauthorized' USING ERRCODE = '42501';
    END IF;

    -- 3. Status. A missed task can still be completed from saved blocks.
    IF v_status = 'done' THEN
        RAISE EXCEPTION 'Task % is already completed', p_task_id USING ERRCODE = 'TK001';
    ELSIF v_status = 'missed' AND p_segments IS NULL THEN
        RAISE EXCEPTION 'Task % was missed and can no longer be completed directly', p_task_id USING ERRCODE = 'TK002';
    ELSIF v_status = 'dropped' THEN
        RAISE EXCEPTION 'Task % was dropped and can no longer be completed', p_task_id USING ERRCODE = 'TK003';
    END IF;

    -- 4. Timing.
    IF p_segments IS NULL THEN
        -- One interval, exactly as before: the start is not more than 5
        -- minutes ahead and not more than 7 days old.
        IF p_started_at > now() + interval '5 minutes' THEN
            RAISE EXCEPTION 'Start time % is in the future', p_started_at USING ERRCODE = 'TK005';
        END IF;
        IF p_started_at < now() - interval '7 days' THEN
            RAISE EXCEPTION 'Start time % is more than 7 days ago', p_started_at USING ERRCODE = 'TK005';
        END IF;
        v_first := p_started_at;
    ELSE
        IF jsonb_typeof(p_segments) <> 'array'
           OR jsonb_array_length(p_segments) = 0
           OR jsonb_array_length(p_segments) > 200 THEN
            RAISE EXCEPTION 'p_segments must be a non-empty array of at most 200 blocks' USING ERRCODE = 'TK005';
        END IF;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(p_segments) e
        WHERE jsonb_typeof(e) <> 'object'
           OR jsonb_typeof(e -> 'started_at') IS DISTINCT FROM 'string'
           OR jsonb_typeof(e -> 'seconds') IS DISTINCT FROM 'number';
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'Every block needs a started_at string and a seconds number' USING ERRCODE = 'TK005';
        END IF;

        -- Parse and sort. A start that is not a timestamp or seconds that are
        -- not a whole number raise a data exception (class 22): TK005 too.
        BEGIN
            SELECT jsonb_agg(
                       jsonb_build_object('started_at', s.started_at, 'seconds', s.seconds)
                       ORDER BY s.started_at),
                   min(s.started_at), max(s.started_at), sum(s.seconds)
            INTO v_segments, v_first, v_last, v_sum
            FROM (
                SELECT (e ->> 'started_at')::timestamptz AS started_at,
                       (e ->> 'seconds')::integer AS seconds
                FROM jsonb_array_elements(p_segments) e
            ) s;
        EXCEPTION WHEN data_exception THEN
            RAISE EXCEPTION 'A block has an invalid started_at or seconds' USING ERRCODE = 'TK005';
        END;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_segments) e
        WHERE (e ->> 'seconds')::integer <= 0
           OR (e ->> 'seconds')::integer > 86400;
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block has an invalid length' USING ERRCODE = 'TK005';
        END IF;

        -- Not in the future: every block has ended by now (5 minutes of skew).
        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_segments) e
        WHERE (e ->> 'started_at')::timestamptz
              + make_interval(secs => (e ->> 'seconds')::integer)
              > now() + interval '5 minutes';
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block ends in the future' USING ERRCODE = 'TK005';
        END IF;

        -- No two blocks of this call overlap (back to back is fine).
        SELECT count(*) INTO v_bad
        FROM (
            SELECT (e ->> 'started_at')::timestamptz AS s,
                   lag((e ->> 'started_at')::timestamptz
                       + make_interval(secs => (e ->> 'seconds')::integer))
                       OVER (ORDER BY (e ->> 'started_at')::timestamptz) AS prev_end
            FROM jsonb_array_elements(v_segments) e
        ) x
        WHERE x.s < x.prev_end;
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'Blocks overlap each other' USING ERRCODE = 'TK005';
        END IF;

        IF v_sum <> p_duration_seconds THEN
            RAISE EXCEPTION 'Blocks add up to % seconds, not %', v_sum, p_duration_seconds USING ERRCODE = 'TK005';
        END IF;

        IF p_started_at <> v_first THEN
            RAISE EXCEPTION 'p_started_at % is not the first block''s start %', p_started_at, v_first USING ERRCODE = 'TK005';
        END IF;

        IF v_first < now() - interval '90 days' THEN
            RAISE EXCEPTION 'First block % is more than 90 days old', v_first USING ERRCODE = 'TK005';
        END IF;

        -- The 7-day room for an offline queue counts from the latest block.
        IF v_last < now() - interval '7 days' THEN
            RAISE EXCEPTION 'Latest block % is more than 7 days ago', v_last USING ERRCODE = 'TK005';
        END IF;
    END IF;

    -- 5. The reported duration must cover the task's own timer.
    IF p_duration_seconds < v_timer_seconds THEN
        RAISE EXCEPTION 'Duration % is shorter than task timer %', p_duration_seconds, v_timer_seconds USING ERRCODE = 'TK005';
    END IF;

    -- What gets logged is capped at twice the task's timer.
    v_duration := LEAST(p_duration_seconds, v_timer_seconds * 2);

    IF p_segments IS NULL THEN
        v_segments := jsonb_build_array(
            jsonb_build_object('started_at', p_started_at, 'seconds', v_duration));
    END IF;

    -- When the last block of this call ends.
    SELECT max((e ->> 'started_at')::timestamptz
               + make_interval(secs => (e ->> 'seconds')::integer))
    INTO v_end
    FROM jsonb_array_elements(v_segments) e;

    -- 6. No overlap with another session of this user that has a recorded
    -- start. Each block of this call is compared with each block of the
    -- other session: its segments when it has them (only rows written by
    -- complete_task, i.e. with a task_id, are trusted to carry segments),
    -- otherwise the one interval [started_at, started_at + duration].
    -- Strict inequalities: back to back is fine.
    --
    -- Candidates are narrowed by started_at only; completed_on is the
    -- client's word and is not tied to when the session ran. Every interval
    -- of a session lies within [started_at, started_at + span], where span is
    -- at most a day for a row without segments (duration_seconds <= 86400)
    -- and under 90 days and 5 minutes for a row with segments (complete_task
    -- refused a first block more than 90 days old and any block ending in the
    -- future). So a session can only overlap [v_first, v_end] if it started
    -- before v_end and less than 91 days before v_first. The
    -- (user_id, started_at) index serves this. A per-user advisory lock
    -- serialises concurrent completions so two overlapping ones cannot both
    -- pass.
    PERFORM pg_advisory_xact_lock(hashtextextended('complete_task:' || v_user_id::text, 0));

    IF EXISTS (
        WITH mine AS (
            SELECT (e ->> 'started_at')::timestamptz AS s,
                   (e ->> 'started_at')::timestamptz
                       + make_interval(secs => (e ->> 'seconds')::integer) AS f
            FROM jsonb_array_elements(v_segments) e
        ),
        theirs AS (
            SELECT seg.s, seg.f
            FROM public.activity_log al
            CROSS JOIN LATERAL (
                SELECT (x ->> 'started_at')::timestamptz AS s,
                       (x ->> 'started_at')::timestamptz
                           + make_interval(secs => (x ->> 'seconds')::integer) AS f
                -- The CASE (not a WHERE) keeps jsonb_array_elements from ever
                -- seeing what a client put in an ad-hoc row's segments.
                FROM jsonb_array_elements(
                    CASE WHEN al.task_id IS NOT NULL
                              AND jsonb_typeof(al.segments) = 'array'
                         THEN al.segments ELSE '[]'::jsonb END) x
                UNION ALL
                SELECT al.started_at,
                       al.started_at + make_interval(secs => al.duration_seconds)
                WHERE NOT (al.task_id IS NOT NULL
                           AND COALESCE(jsonb_typeof(al.segments) = 'array', false))
            ) seg
            WHERE al.user_id = v_user_id
              AND al.started_at IS NOT NULL
              AND al.started_at < v_end
              AND al.started_at > v_first - interval '91 days'
        )
        SELECT 1
        FROM mine m
        JOIN theirs t ON t.s < m.f AND t.f > m.s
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
        started_at,
        segments
    ) VALUES (
        p_client_id,
        v_user_id,
        p_completed_on,
        v_duration,
        p_task_id,
        p_started_at,
        CASE WHEN p_segments IS NULL THEN NULL ELSE v_segments END
    );

    UPDATE public.tasks
    SET status = 'done',
        completed_at = now()
    WHERE id = p_task_id;

    RETURN jsonb_build_object('success', true, 'status', 'done');
END;
$$;

REVOKE ALL ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb) TO authenticated;
