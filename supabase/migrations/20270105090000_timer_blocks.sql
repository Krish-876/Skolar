-- Task timers in blocks, each counted on the day it was done.
--
-- A task timer now runs in blocks of about 25 minutes. Each finished block
-- is saved on the device and reported on its own with log_task_block, which
-- writes one activity_log row (kind = 'block') dated by the block's own
-- device-local day. When the blocks add up to the task's timer, the app calls
-- complete_task with every block in p_segments; blocks already logged are
-- only matched, so nothing is counted twice, and the task is marked done.
--
-- Example: a 75-minute task, 50 minutes on Monday, 25 on Wednesday: Monday
-- counts 50 minutes and Wednesday 25, whenever the app reaches the server.
--
-- activity_log rows after this migration:
--   kind = 'session': an ad-hoc session (inserted by the client, task_id
--     NULL), or a task completed by an old client with five arguments (one
--     row, id = its client id, as before).
--   kind = 'block': one block of a task, id = the block's client id. Kept
--     whatever happens to the task later (dropped, missed, never finished;
--     a deleted task leaves task_id NULL through the existing FK).
--
-- log_task_block(p_block_id, p_task_id, p_started_at, p_seconds,
-- p_completed_on):
--   * Idempotent on p_block_id, and on (task, start): the same block sent
--     again, under any id, returns 'already_logged' and writes nothing.
--   * Accepted whatever the task's status: the time was studied.
--   * The same checks as one interval of complete_task: auth (28000), owner
--     (42501), length 1..86400 (22003), not ending in the future (5 min of
--     skew), started at most 7 days ago, no overlap with another session or
--     block, all TK005; p_completed_on within a day of the block's UTC end
--     date (TK005).
--   * Credited up to twice the task's timer across all its blocks, in start
--     order; a block past that cap is accepted but counts nothing
--     ('not_counted').
--
-- complete_task (p_segments jsonb DEFAULT NULL; the old 5-argument function
-- is dropped, so there is no overload):
--   * Without p_segments: exactly as before, one 'session' row. Old clients
--     and completions they queued keep working.
--   * With p_segments ([{started_at, seconds, id?, day?}]): every block is
--     validated as before (well formed, not in the future, not overlapping
--     each other, sum = p_duration_seconds, p_started_at = first start, first
--     block at most 90 days old, latest at most 7 days). Blocks already logged
--     (by id, or by task and start) are attached as they are. Blocks not
--     logged yet (completions queued by an app that did not report blocks)
--     are checked for overlap and inserted as block rows; without "day" they
--     step back from p_completed_on by the UTC days between their end and the
--     last block's end. Then the task is marked done; no extra row.
--   * A retry after success returns 'already_completed'.
--   * A missed task can be completed when p_segments is given (TK002 still
--     without them).
--
-- Overlap: every activity_log row is one interval [started_at, started_at +
-- duration_seconds], at most a day long, so candidates are rows that started
-- less than a day before the first new block. A per-user advisory lock,
-- shared by both functions, serialises them.
--
-- Readers: get_activity_daily and student_semester_summary apply
-- focus_min_duration_seconds to ad-hoc sessions only (task timers are at
-- least that long already, and a short last block must count), and
-- get_activity_daily's `sessions` counts tasks studied that day (plus ad-hoc
-- sessions), not rows, so a task done in three blocks on one day is one.
-- The backend readers (activity facts, planner, placement forecast) sum
-- duration_seconds by completed_on and need no change.

-- ---------------------------------------------------------------------------
-- 1. activity_log.kind
-- ---------------------------------------------------------------------------
ALTER TABLE public.activity_log
    ADD COLUMN kind text NOT NULL DEFAULT 'session'
        CONSTRAINT activity_log_kind_check CHECK (kind IN ('session', 'block'));

COMMENT ON COLUMN public.activity_log.kind IS
    'session: an ad-hoc session or a task completed in one call. block: one '
    'timer block of a task, on the device-local day it ended (log_task_block, '
    'complete_task).';

-- A task still has at most one completion row; it may have many blocks.
DROP INDEX public.activity_log_task_id_unique;
CREATE UNIQUE INDEX activity_log_task_id_unique
    ON public.activity_log (task_id)
    WHERE task_id IS NOT NULL AND kind = 'session';

-- One block per task and start: what keeps a block from counting twice when
-- it reaches the server under two ids (the block report and a completion).
CREATE UNIQUE INDEX activity_log_task_block_start_uidx
    ON public.activity_log (task_id, started_at)
    WHERE kind = 'block' AND task_id IS NOT NULL;

-- For the overlap checks, which look a user's sessions up by start time.
CREATE INDEX activity_log_user_started_idx
    ON public.activity_log (user_id, started_at)
    INCLUDE (duration_seconds)
    WHERE started_at IS NOT NULL;

-- Clients still insert ad-hoc sessions only: no task, no block.
DROP POLICY IF EXISTS activity_log_insert ON public.activity_log;
CREATE POLICY activity_log_insert ON public.activity_log
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (select auth.uid())
        AND task_id IS NULL
        AND kind = 'session'
    );

-- ---------------------------------------------------------------------------
-- 2. Helpers (internal: no API role may call them)
-- ---------------------------------------------------------------------------

-- True when one of p_blocks ([{started_at, seconds}]) overlaps a session or
-- block of the user (strictly: back to back is fine).
CREATE FUNCTION public.activity_overlaps(p_user_id uuid, p_blocks jsonb)
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
    WITH mine AS (
        SELECT (e ->> 'started_at')::timestamptz AS s,
               (e ->> 'started_at')::timestamptz
                   + make_interval(secs => (e ->> 'seconds')::integer) AS f
        FROM jsonb_array_elements(p_blocks) e
    )
    SELECT EXISTS (
        SELECT 1
        FROM mine m
        JOIN public.activity_log al
          ON al.user_id = p_user_id
         AND al.started_at IS NOT NULL
         -- Every row lasts at most a day (activity_log_duration_check).
         AND al.started_at > (SELECT min(s) FROM mine) - interval '1 day'
         AND al.started_at < m.f
         AND al.started_at + make_interval(secs => al.duration_seconds) > m.s
    )
$$;

-- A device-local day is within one day of the UTC date (UTC-12 .. UTC+14).
CREATE FUNCTION public.activity_day_ok(p_day date, p_end timestamptz)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$
    SELECT p_day BETWEEN (p_end AT TIME ZONE 'UTC')::date - 1
                     AND (p_end AT TIME ZONE 'UTC')::date + 1
$$;

REVOKE ALL ON FUNCTION public.activity_overlaps(uuid, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.activity_day_ok(date, timestamptz) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. log_task_block
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.log_task_block(
    p_block_id uuid,
    p_task_id uuid,
    p_started_at timestamptz,
    p_seconds integer,
    p_completed_on date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id uuid;
    v_task_user_id uuid;
    v_timer_seconds integer;
    v_end timestamptz;
    v_logged bigint;
    v_credit integer;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    IF p_block_id IS NULL OR p_task_id IS NULL OR p_started_at IS NULL OR p_completed_on IS NULL THEN
        RAISE EXCEPTION 'p_block_id, p_task_id, p_started_at and p_completed_on are required' USING ERRCODE = '22004';
    END IF;

    IF p_seconds IS NULL OR p_seconds <= 0 OR p_seconds > 86400 THEN
        RAISE EXCEPTION 'Invalid block length: %', p_seconds USING ERRCODE = '22003';
    END IF;

    -- Task existence and ownership, locked so a completion of the same task
    -- waits for this block.
    SELECT user_id, timer_seconds
    INTO v_task_user_id, v_timer_seconds
    FROM public.tasks
    WHERE id = p_task_id
    FOR UPDATE;

    IF v_task_user_id IS NULL OR v_task_user_id <> v_user_id THEN
        RAISE EXCEPTION 'Task not found or unauthorized' USING ERRCODE = '42501';
    END IF;

    -- Idempotent: the same block id, or the same task and start, is already
    -- there (sent before, or attached by complete_task).
    IF EXISTS (
        SELECT 1 FROM public.activity_log
        WHERE user_id = v_user_id AND task_id = p_task_id AND kind = 'block'
          AND (id = p_block_id OR started_at = p_started_at)
    ) THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_logged');
    END IF;
    IF EXISTS (SELECT 1 FROM public.activity_log WHERE id = p_block_id) THEN
        RAISE EXCEPTION 'Block id % is already used', p_block_id USING ERRCODE = 'TK005';
    END IF;

    v_end := p_started_at + make_interval(secs => p_seconds);
    IF v_end > now() + interval '5 minutes' THEN
        RAISE EXCEPTION 'Block ends in the future' USING ERRCODE = 'TK005';
    END IF;
    IF p_started_at < now() - interval '7 days' THEN
        RAISE EXCEPTION 'Block start % is more than 7 days ago', p_started_at USING ERRCODE = 'TK005';
    END IF;
    IF NOT public.activity_day_ok(p_completed_on, v_end) THEN
        RAISE EXCEPTION 'Block day % does not match its end %', p_completed_on, v_end USING ERRCODE = 'TK005';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('complete_task:' || v_user_id::text, 0));

    IF public.activity_overlaps(v_user_id, jsonb_build_array(
           jsonb_build_object('started_at', p_started_at, 'seconds', p_seconds))) THEN
        RAISE EXCEPTION 'Block overlaps another session' USING ERRCODE = 'TK005';
    END IF;

    -- At most twice the task's timer counts, across all its rows.
    SELECT COALESCE(sum(duration_seconds), 0) INTO v_logged
    FROM public.activity_log
    WHERE task_id = p_task_id;
    v_credit := LEAST(p_seconds::bigint, v_timer_seconds::bigint * 2 - v_logged)::integer;
    IF v_credit <= 0 THEN
        RETURN jsonb_build_object('success', true, 'status', 'not_counted');
    END IF;

    INSERT INTO public.activity_log (id, user_id, completed_on, duration_seconds, task_id, started_at, kind)
    VALUES (p_block_id, v_user_id, p_completed_on, v_credit, p_task_id, p_started_at, 'block');

    RETURN jsonb_build_object('success', true, 'status', 'logged');
END;
$$;

REVOKE ALL ON FUNCTION public.log_task_block(uuid, uuid, timestamptz, integer, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_task_block(uuid, uuid, timestamptz, integer, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. complete_task gains p_segments. Dropped first so the 5-argument version
-- does not stay callable next to the new one.
-- ---------------------------------------------------------------------------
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
    -- The blocks of this call, normalised and sorted.
    v_segments jsonb;
    -- Those not logged yet: [{id, started_at, seconds, day}].
    v_new jsonb;
    v_first timestamptz;
    v_last timestamptz;
    v_last_end_d date;
    v_sum bigint;
    v_bad integer;
    v_logged bigint;
    r record;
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

    -- 1. Idempotent retry of a one-call completion: same client_id, user and
    -- task already recorded. Checked before every other rule.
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

    -- 3. Parse and validate the blocks (before the status, so a retry of a
    -- completion from blocks can be recognised).
    IF p_segments IS NOT NULL THEN
        IF jsonb_typeof(p_segments) <> 'array'
           OR jsonb_array_length(p_segments) = 0
           OR jsonb_array_length(p_segments) > 200 THEN
            RAISE EXCEPTION 'p_segments must be a non-empty array of at most 200 blocks' USING ERRCODE = 'TK005';
        END IF;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(p_segments) e
        WHERE jsonb_typeof(e) <> 'object'
           OR jsonb_typeof(e -> 'started_at') IS DISTINCT FROM 'string'
           OR jsonb_typeof(e -> 'seconds') IS DISTINCT FROM 'number'
           OR (e ? 'id' AND jsonb_typeof(e -> 'id') IS DISTINCT FROM 'string')
           OR (e ? 'day' AND jsonb_typeof(e -> 'day') IS DISTINCT FROM 'string');
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'Every block needs a started_at string and a seconds number' USING ERRCODE = 'TK005';
        END IF;

        -- Parse and sort. A start that is not a timestamp, seconds that are
        -- not a whole number, an id that is not a uuid or a day that is not a
        -- date raise a data exception (class 22): TK005 too.
        BEGIN
            SELECT jsonb_agg(
                       jsonb_build_object('started_at', s.started_at, 'seconds', s.seconds,
                                          'id', s.id, 'day', s.day)
                       ORDER BY s.started_at),
                   min(s.started_at), max(s.started_at), sum(s.seconds)
            INTO v_segments, v_first, v_last, v_sum
            FROM (
                SELECT (e ->> 'started_at')::timestamptz AS started_at,
                       (e ->> 'seconds')::integer AS seconds,
                       (e ->> 'id')::uuid AS id,
                       (e ->> 'day')::date AS day
                FROM jsonb_array_elements(p_segments) e
            ) s;
        EXCEPTION WHEN data_exception THEN
            RAISE EXCEPTION 'A block has an invalid started_at, seconds, id or day' USING ERRCODE = 'TK005';
        END;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_segments) e
        WHERE (e ->> 'seconds')::integer <= 0
           OR (e ->> 'seconds')::integer > 86400;
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block has an invalid length' USING ERRCODE = 'TK005';
        END IF;

        -- 4. Retry after success: the task is done and every block of this
        -- call is one of its logged blocks.
        IF v_status = 'done' AND NOT EXISTS (
            SELECT 1 FROM jsonb_array_elements(v_segments) e
            WHERE NOT EXISTS (
                SELECT 1 FROM public.activity_log al
                WHERE al.task_id = p_task_id AND al.user_id = v_user_id AND al.kind = 'block'
                  AND al.started_at = (e ->> 'started_at')::timestamptz)
        ) THEN
            RETURN jsonb_build_object('success', true, 'status', 'already_completed');
        END IF;
    END IF;

    -- 5. Status. A missed task can still be completed from saved blocks.
    IF v_status = 'done' THEN
        RAISE EXCEPTION 'Task % is already completed', p_task_id USING ERRCODE = 'TK001';
    ELSIF v_status = 'missed' AND p_segments IS NULL THEN
        RAISE EXCEPTION 'Task % was missed and can no longer be completed directly', p_task_id USING ERRCODE = 'TK002';
    ELSIF v_status = 'dropped' THEN
        RAISE EXCEPTION 'Task % was dropped and can no longer be completed', p_task_id USING ERRCODE = 'TK003';
    END IF;

    -- 6. Timing.
    IF p_segments IS NULL THEN
        -- One interval, exactly as before: the start is not more than 5
        -- minutes ahead and not more than 7 days old.
        IF p_started_at > now() + interval '5 minutes' THEN
            RAISE EXCEPTION 'Start time % is in the future', p_started_at USING ERRCODE = 'TK005';
        END IF;
        IF p_started_at < now() - interval '7 days' THEN
            RAISE EXCEPTION 'Start time % is more than 7 days ago', p_started_at USING ERRCODE = 'TK005';
        END IF;
    ELSE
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

        -- A block's own day must fit its end, as in log_task_block.
        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_segments) e
        WHERE e ->> 'day' IS NOT NULL
          AND NOT public.activity_day_ok((e ->> 'day')::date,
                    (e ->> 'started_at')::timestamptz + make_interval(secs => (e ->> 'seconds')::integer));
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block''s day does not match its end' USING ERRCODE = 'TK005';
        END IF;
    END IF;

    -- 7. The reported duration must cover the task's own timer.
    IF p_duration_seconds < v_timer_seconds THEN
        RAISE EXCEPTION 'Duration % is shorter than task timer %', p_duration_seconds, v_timer_seconds USING ERRCODE = 'TK005';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('complete_task:' || v_user_id::text, 0));

    -- Seconds this task already counts (its logged blocks).
    SELECT COALESCE(sum(duration_seconds), 0) INTO v_logged
    FROM public.activity_log
    WHERE task_id = p_task_id;

    IF p_segments IS NULL THEN
        -- 8a. One interval, one 'session' row, capped at twice the timer.
        v_duration := LEAST(p_duration_seconds::bigint, v_timer_seconds::bigint * 2 - v_logged)::integer;

        -- The interval checked is the session itself, as before (capped at
        -- twice the timer), whatever is left of the cap.
        IF public.activity_overlaps(v_user_id, jsonb_build_array(
               jsonb_build_object('started_at', p_started_at,
                                  'seconds', LEAST(p_duration_seconds, v_timer_seconds * 2)))) THEN
            RAISE EXCEPTION 'Session overlaps another completed session' USING ERRCODE = 'TK005';
        END IF;

        IF v_duration > 0 THEN
            INSERT INTO public.activity_log (id, user_id, completed_on, duration_seconds, task_id, started_at, kind)
            VALUES (p_client_id, v_user_id, p_completed_on, v_duration, p_task_id, p_started_at, 'session');
        END IF;
    ELSE
        -- 8b. Blocks not logged yet, with their day: their own, else stepped
        -- back from p_completed_on by the UTC days between their end and the
        -- last block's end.
        SELECT max(((e ->> 'started_at')::timestamptz
                    + make_interval(secs => (e ->> 'seconds')::integer)) AT TIME ZONE 'UTC')::date
        INTO v_last_end_d
        FROM jsonb_array_elements(v_segments) e;

        SELECT COALESCE(jsonb_agg(jsonb_build_object(
                   'id', COALESCE(e ->> 'id', gen_random_uuid()::text),
                   'started_at', e ->> 'started_at',
                   'seconds', (e ->> 'seconds')::integer,
                   'day', COALESCE((e ->> 'day')::date,
                                   p_completed_on - (v_last_end_d - (((e ->> 'started_at')::timestamptz
                                       + make_interval(secs => (e ->> 'seconds')::integer)) AT TIME ZONE 'UTC')::date)))
                   ORDER BY (e ->> 'started_at')::timestamptz), '[]'::jsonb)
        INTO v_new
        FROM jsonb_array_elements(v_segments) e
        WHERE NOT EXISTS (
            SELECT 1 FROM public.activity_log al
            WHERE al.task_id = p_task_id AND al.user_id = v_user_id AND al.kind = 'block'
              AND (al.id = (e ->> 'id')::uuid
                   OR al.started_at = (e ->> 'started_at')::timestamptz));

        IF jsonb_array_length(v_new) > 0 THEN
            IF public.activity_overlaps(v_user_id, v_new) THEN
                RAISE EXCEPTION 'Session overlaps another completed session' USING ERRCODE = 'TK005';
            END IF;
            IF EXISTS (
                SELECT 1 FROM jsonb_array_elements(v_new) e
                JOIN public.activity_log al ON al.id = (e ->> 'id')::uuid
            ) THEN
                RAISE EXCEPTION 'A block id is already used' USING ERRCODE = 'TK005';
            END IF;

            -- In start order, each credited up to what is left of twice the
            -- timer; a block past the cap is not stored.
            FOR r IN
                SELECT (e ->> 'id')::uuid AS id,
                       (e ->> 'started_at')::timestamptz AS started_at,
                       (e ->> 'seconds')::integer AS seconds,
                       (e ->> 'day')::date AS day
                FROM jsonb_array_elements(v_new) e
                ORDER BY (e ->> 'started_at')::timestamptz
            LOOP
                v_duration := LEAST(r.seconds::bigint, v_timer_seconds::bigint * 2 - v_logged)::integer;
                EXIT WHEN v_duration <= 0;
                INSERT INTO public.activity_log (id, user_id, completed_on, duration_seconds, task_id, started_at, kind)
                VALUES (r.id, v_user_id, r.day, v_duration, p_task_id, r.started_at, 'block');
                v_logged := v_logged + v_duration;
            END LOOP;
        END IF;
    END IF;

    UPDATE public.tasks
    SET status = 'done',
        completed_at = now()
    WHERE id = p_task_id;

    RETURN jsonb_build_object('success', true, 'status', 'done');
END;
$$;

REVOKE ALL ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. get_activity_daily: the threshold for ad-hoc sessions only, and
-- `sessions` = tasks studied that day plus ad-hoc sessions.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_activity_daily(p_from date, p_to date)
RETURNS TABLE (day date, sessions bigint, counted_focus_seconds bigint)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_min_seconds integer;
BEGIN
    SELECT CASE WHEN (value #>> '{}') ~ '^[0-9]{1,9}$'
                THEN (value #>> '{}')::integer END
    INTO v_min_seconds
    FROM public.nova_config
    WHERE key = 'focus_min_duration_seconds'
      AND (user_id = (select auth.uid()) OR user_id IS NULL)
    ORDER BY user_id DESC NULLS LAST   -- per-user override beats global
    LIMIT 1;

    v_min_seconds := COALESCE(v_min_seconds, 0);

    RETURN QUERY
    SELECT al.completed_on,
           -- A task counts once a day however many blocks it had; a row
           -- whose task was deleted counts on its own.
           COUNT(DISTINCT COALESCE(al.task_id, al.id))::bigint,
           COALESCE(SUM(al.duration_seconds), 0)::bigint
    FROM public.activity_log al
    WHERE al.user_id = (select auth.uid())
      AND al.completed_on >= p_from
      AND al.completed_on <= p_to
      -- The threshold is for ad-hoc sessions: a task's timer is at least
      -- that long already, and its short last block must count.
      AND (al.kind = 'block' OR al.task_id IS NOT NULL OR al.duration_seconds >= v_min_seconds)
    GROUP BY al.completed_on
    ORDER BY al.completed_on;
END;
$$;

REVOKE ALL ON FUNCTION public.get_activity_daily(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_activity_daily(date, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. student_semester_summary: the same threshold rule. Unchanged otherwise
-- (20261231090000_one_goal.sql). Summaries already saved stay as they are.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.student_semester_summary(p_semester_id uuid, p_to date) RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
WITH s AS (
    SELECT * FROM public.student_semesters WHERE id = p_semester_id
),
min_focus AS (
    SELECT COALESCE((
        SELECT CASE WHEN (c.value #>> '{}') ~ '^[0-9]{1,9}$' THEN (c.value #>> '{}')::integer END
          FROM public.nova_config c, s
         WHERE c.key = 'focus_min_duration_seconds' AND (c.user_id = s.user_id OR c.user_id IS NULL)
         ORDER BY c.user_id NULLS LAST
         LIMIT 1), 0) AS seconds
),
-- Counted sessions and blocks in the window, with their task.
sessions AS (
    SELECT al.duration_seconds AS seconds, t.user_subject_id, t.origin, t.study_topic_id, t.title
      FROM s
      JOIN public.activity_log al
        ON al.user_id = s.user_id AND al.completed_on BETWEEN s.starts_on AND p_to
      CROSS JOIN min_focus m
      LEFT JOIN public.tasks t ON t.id = al.task_id AND t.user_id = s.user_id
     WHERE al.kind = 'block' OR al.task_id IS NOT NULL OR al.duration_seconds >= m.seconds
),
subjects AS (
    SELECT COALESCE(sub.name, cs.name) AS name,
           jsonb_build_object(
               'user_subject_id', us.id,
               'name', COALESCE(sub.name, cs.name),
               'short_name', COALESCE(sub.short_name, cs.course_code),
               'credits', COALESCE(sub.credits, cs.credits),
               'exams', COALESCE((
                   SELECT jsonb_agg(jsonb_build_object('type', e.exam_type, 'date', e.exam_date)
                                    ORDER BY e.exam_date, e.exam_type)
                     FROM public.user_subject_exams e
                    WHERE e.user_subject_id = us.id), '[]'::jsonb),
               'focused_minutes', COALESCE((
                   SELECT sum(ss.seconds) / 60 FROM sessions ss WHERE ss.user_subject_id = us.id), 0),
               'topics_done', (
                   SELECT count(DISTINCT ev.study_topic_id)
                     FROM public.study_progress_events ev
                     JOIN public.study_topics st ON st.id = ev.study_topic_id
                     JOIN public.study_progress sp
                       ON sp.user_id = s.user_id AND sp.study_topic_id = ev.study_topic_id
                    WHERE ev.user_id = s.user_id
                      AND ev.new_status = 'done'
                      AND sp.status = 'done'
                      AND (ev.created_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN s.starts_on AND p_to
                      AND ((us.subject_id IS NOT NULL AND st.subject_id = us.subject_id)
                        OR (us.custom_subject_id IS NOT NULL AND st.custom_subject_id = us.custom_subject_id)))
           ) AS subject
      FROM s
      JOIN public.user_subjects us ON us.user_id = s.user_id AND us.semester = s.label
      LEFT JOIN public.subjects sub ON sub.id = us.subject_id
      LEFT JOIN public.custom_subjects cs ON cs.id = us.custom_subject_id
),
goals AS (
    SELECT g.created_at, btrim(g.name) AS title,
           jsonb_build_object(
               'title', btrim(g.name),
               'weekly_minutes', g.weekly_minutes,
               'focused_minutes', COALESCE((
                   SELECT sum(ss.seconds) / 60
                     FROM sessions ss
                    WHERE ss.origin = 'nova' AND ss.study_topic_id IS NULL
                      AND lower(btrim(ss.title)) = lower(btrim(g.name))), 0)
           ) AS goal
      FROM s JOIN public.career_units g
        ON g.user_id = s.user_id AND g.weekly_minutes IS NOT NULL
),
gates AS (
    SELECT g.* FROM s JOIN public.student_gates g
        ON g.user_id = s.user_id AND g.due_date BETWEEN s.starts_on AND p_to
)
SELECT jsonb_build_object(
    'label', s.label,
    'year_of_study', s.year_of_study,
    'semester', s.semester,
    'starts_on', s.starts_on,
    'ends_on', s.ends_on,
    'counted_from', s.starts_on,
    'counted_to', p_to,
    'credits', s.credits,
    'subjects', COALESCE((SELECT jsonb_agg(subject ORDER BY name) FROM subjects), '[]'::jsonb),
    'total_focused_minutes', COALESCE((SELECT sum(seconds) / 60 FROM sessions), 0),
    'tasks_done', (
        SELECT count(*) FROM public.tasks t
         WHERE t.user_id = s.user_id AND t.status = 'done'
           AND (t.completed_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN s.starts_on AND p_to),
    'goals', COALESCE((SELECT jsonb_agg(goal ORDER BY created_at, title) FROM goals), '[]'::jsonb),
    'deadlines', jsonb_build_object(
        'done', COALESCE((SELECT jsonb_agg(jsonb_build_object('title', title, 'due_date', due_date)
                                           ORDER BY due_date, title)
                            FROM gates WHERE done_at IS NOT NULL), '[]'::jsonb),
        'missed', COALESCE((SELECT jsonb_agg(jsonb_build_object('title', title, 'due_date', due_date)
                                             ORDER BY due_date, title)
                              FROM gates WHERE done_at IS NULL), '[]'::jsonb)),
    'cgpa', (SELECT jsonb_build_object('current_cgpa', c.current_cgpa,
                                       'credits_completed', c.credits_completed,
                                       'target_cgpa', c.target_cgpa)
               FROM public.student_cgpa c WHERE c.user_id = s.user_id)
)
FROM s
$$;

REVOKE ALL ON FUNCTION public.student_semester_summary(uuid, date) FROM PUBLIC, anon, authenticated, service_role;
