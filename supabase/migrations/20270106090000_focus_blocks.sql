-- Focus time on the day it was done.
--
-- Since task timers run in blocks (20270105090000_timer_blocks.sql), one task
-- can be worked on over several days, but its time counted only on the day
-- it was completed (activity_log.completed_on), and blocks of unfinished
-- tasks counted nowhere. This migration stores focus time as blocks, each
-- with the device-local day it was done, and credits every block to that day.
--
-- 1. focus_blocks: one row per block. Every activity_log row has its blocks
--    here (backfilled below); blocks of unfinished tasks have no
--    activity_log row yet (activity_id NULL).
-- 2. day: the device-local date the block ENDED, sent by the client with each
--    block. Accepted when within one day of the block end's UTC date (time
--    zones -12..+14). Older clients send none: the day is then derived from
--    completed_on (see complete_task).
-- 3. log_task_block (new): the client reports each block when it is saved,
--    so it counts at once, even if the task is never finished.
-- 4. complete_task: attaches the blocks already reported (same task and
--    start) instead of storing them again, and stores the others.
-- 5. Credit: per task, the blocks in start order count up to twice the
--    task's timer (credited_seconds), the same cap complete_task puts on the
--    logged duration. It holds for blocks of unfinished tasks too.
-- 6. activity_daily / get_activity_daily: focus seconds by block day.
--    `sessions` still counts finished sessions on completed_on.
--
-- No block is ever counted twice: (task_id, started_at) is unique, so a
-- block sent twice, or sent after its task was completed, finds itself
-- already stored. The time of a task that is dropped, missed or deleted
-- keeps counting: blocks are accepted whatever the task's status, and a
-- deleted task only clears task_id.
--
-- Error codes: TK005 for every timing problem, like complete_task; 42501 for
-- a task that does not exist or is not the caller's.

-- ---------------------------------------------------------------------------
-- 1. focus_blocks
-- ---------------------------------------------------------------------------
CREATE TABLE public.focus_blocks (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    task_id uuid,
    activity_id uuid,
    day date NOT NULL,
    -- NULL only for an ad-hoc session that recorded no start.
    started_at timestamptz,
    seconds integer NOT NULL,
    credited_seconds integer NOT NULL,
    created_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT focus_blocks_pkey PRIMARY KEY (id),
    CONSTRAINT focus_blocks_user_id_fkey FOREIGN KEY (user_id)
        REFERENCES public.users(id) ON DELETE CASCADE,
    CONSTRAINT focus_blocks_task_id_fkey FOREIGN KEY (task_id)
        REFERENCES public.tasks(id) ON DELETE SET NULL,
    CONSTRAINT focus_blocks_activity_id_fkey FOREIGN KEY (activity_id)
        REFERENCES public.activity_log(id) ON DELETE CASCADE,
    CONSTRAINT focus_blocks_seconds_check
        CHECK (seconds > 0 AND seconds <= 86400),
    CONSTRAINT focus_blocks_credited_check
        CHECK (credited_seconds >= 0 AND credited_seconds <= seconds)
);

COMMENT ON TABLE public.focus_blocks IS
    'Focus time as blocks, each on the device-local day it was done. '
    'activity_id NULL: a block of a task that is not finished yet.';
COMMENT ON COLUMN public.focus_blocks.day IS
    'Device-local date the block ended.';
COMMENT ON COLUMN public.focus_blocks.credited_seconds IS
    'Seconds that count toward totals: per task, blocks in start order up to '
    'twice the task''s timer.';

-- One block per task and start: what keeps a block from counting twice.
CREATE UNIQUE INDEX focus_blocks_task_start_uidx
    ON public.focus_blocks (task_id, started_at)
    WHERE task_id IS NOT NULL AND started_at IS NOT NULL;

CREATE INDEX focus_blocks_user_day_idx
    ON public.focus_blocks (user_id, day)
    INCLUDE (credited_seconds, activity_id);

-- For the overlap check, which looks blocks up by start time.
CREATE INDEX focus_blocks_user_started_idx
    ON public.focus_blocks (user_id, started_at)
    INCLUDE (seconds)
    WHERE started_at IS NOT NULL;

CREATE INDEX focus_blocks_activity_idx
    ON public.focus_blocks (activity_id)
    WHERE activity_id IS NOT NULL;

ALTER TABLE public.focus_blocks ENABLE ROW LEVEL SECURITY;

CREATE POLICY focus_blocks_select ON public.focus_blocks
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

-- Only the functions below write blocks.
REVOKE ALL ON TABLE public.focus_blocks FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.focus_blocks TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.focus_blocks TO service_role;

-- ---------------------------------------------------------------------------
-- 2. Helpers (internal: no API role may call them)
-- ---------------------------------------------------------------------------

-- A device-local day is within one day of the UTC date (UTC-12 .. UTC+14).
CREATE FUNCTION public.focus_block_day_ok(p_day date, p_end timestamptz)
RETURNS boolean
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$
    SELECT p_day BETWEEN (p_end AT TIME ZONE 'UTC')::date - 1
                     AND (p_end AT TIME ZONE 'UTC')::date + 1
$$;

-- Recomputes credited_seconds of every block of a task: in start order, up
-- to twice the task's timer. Earlier blocks are credited first. Blocks of a
-- task that no longer exists are not touched.
CREATE FUNCTION public.credit_task_blocks(p_task_id uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    WITH t AS (
        SELECT timer_seconds::bigint * 2 AS cap FROM public.tasks WHERE id = p_task_id
    ),
    b AS (
        SELECT fb.id,
               GREATEST(0, LEAST(fb.seconds::bigint,
                   t.cap - COALESCE(sum(fb.seconds) OVER (
                       ORDER BY fb.started_at, fb.id
                       ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0)))::integer AS credit
        FROM public.focus_blocks fb, t
        WHERE fb.task_id = p_task_id
    )
    UPDATE public.focus_blocks fb
       SET credited_seconds = b.credit
      FROM b
     WHERE fb.id = b.id
       AND fb.credited_seconds <> b.credit
$$;

-- True when one of p_blocks ([{started_at, seconds}]) overlaps a stored
-- block of the user (strictly: back to back is fine). A block of p_task_id
-- with the same start as one of p_blocks is the same block and is skipped;
-- with p_skip_task_pending, so is every unfinished block of p_task_id (a
-- completion replaces them).
--
-- Candidates are narrowed by started_at only: day comes from the client
-- (completed_on for a 5-argument completion and for backfilled rows) and is
-- not tied to when the block ran. A stored block lasts at most a day
-- (focus_blocks_seconds_check), so one that overlaps started less than a
-- day before the first of p_blocks. The (user_id, started_at) index serves
-- this.
CREATE FUNCTION public.focus_blocks_overlap(
    p_user_id uuid,
    p_task_id uuid,
    p_blocks jsonb,
    p_skip_task_pending boolean
)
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
        JOIN public.focus_blocks fb
          ON fb.user_id = p_user_id
         AND fb.started_at IS NOT NULL
         AND fb.started_at > (SELECT min(s) FROM mine) - interval '1 day'
         AND fb.started_at < m.f
         AND fb.started_at + make_interval(secs => fb.seconds) > m.s
        WHERE NOT (
            p_task_id IS NOT NULL
            AND fb.task_id IS NOT DISTINCT FROM p_task_id
            AND (fb.started_at IN (SELECT s FROM mine)
                 OR (p_skip_task_pending AND fb.activity_id IS NULL))
        )
    )
$$;

REVOKE ALL ON FUNCTION public.focus_block_day_ok(date, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.credit_task_blocks(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.focus_blocks_overlap(uuid, uuid, jsonb, boolean) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Backfill: every activity_log row gets its blocks
-- ---------------------------------------------------------------------------
-- Rows without segments: one block on completed_on, the logged duration.
INSERT INTO public.focus_blocks (user_id, task_id, activity_id, day, started_at, seconds, credited_seconds)
SELECT al.user_id, al.task_id, al.id, al.completed_on, al.started_at,
       al.duration_seconds, al.duration_seconds
FROM public.activity_log al
-- COALESCE: segments is NULL on most rows, and NOT (... NULL ...) is NULL.
WHERE NOT COALESCE(al.task_id IS NOT NULL
                   AND jsonb_typeof(al.segments) = 'array'
                   AND jsonb_array_length(al.segments) > 0, false);

-- Task rows with segments (written by complete_task, already normalised):
-- one block per segment. The day steps back from completed_on by the UTC
-- days between the block's end and the last block's end; the credit trims
-- the blocks, in order, to the logged (capped) duration.
INSERT INTO public.focus_blocks (user_id, task_id, activity_id, day, started_at, seconds, credited_seconds)
SELECT al.user_id, al.task_id, al.id,
       al.completed_on - (s.last_end_d - s.end_d),
       s.started_at, s.seconds,
       GREATEST(0, LEAST(s.seconds, al.duration_seconds - s.before))
FROM public.activity_log al
CROSS JOIN LATERAL (
    SELECT x.started_at, x.seconds,
           COALESCE(sum(x.seconds) OVER (ORDER BY x.started_at
               ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS before,
           x.end_d,
           max(x.end_d) OVER () AS last_end_d
    FROM (
        SELECT (e ->> 'started_at')::timestamptz AS started_at,
               (e ->> 'seconds')::integer AS seconds,
               (((e ->> 'started_at')::timestamptz
                 + make_interval(secs => (e ->> 'seconds')::integer)) AT TIME ZONE 'UTC')::date AS end_d
        FROM jsonb_array_elements(al.segments) e
    ) x
) s
WHERE al.task_id IS NOT NULL
  AND jsonb_typeof(al.segments) = 'array'
  AND jsonb_array_length(al.segments) > 0;

-- ---------------------------------------------------------------------------
-- 4. Ad-hoc sessions (inserted by the client, task_id NULL): one block
-- ---------------------------------------------------------------------------
-- Task rows get their blocks from complete_task itself.
CREATE FUNCTION public.focus_blocks_from_adhoc_session()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    INSERT INTO public.focus_blocks (user_id, task_id, activity_id, day, started_at, seconds, credited_seconds)
    VALUES (NEW.user_id, NULL, NEW.id, NEW.completed_on, NEW.started_at,
            NEW.duration_seconds, NEW.duration_seconds);
    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.focus_blocks_from_adhoc_session() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER activity_log_adhoc_focus_block
    AFTER INSERT ON public.activity_log
    FOR EACH ROW
    WHEN (NEW.task_id IS NULL)
    EXECUTE FUNCTION public.focus_blocks_from_adhoc_session();

-- ---------------------------------------------------------------------------
-- 5. log_task_block: one block of a task, when the device saves it
-- ---------------------------------------------------------------------------
-- p_block_id is the client's idempotency key for the block. Returns
-- {success, status: 'logged' | 'already_logged', credited_seconds}.
--
-- Accepted whatever the task's status (pending, missed, dropped, done): the
-- time was studied. Refused (TK005) when the block is not plausible: length
-- outside 1..86400, ending more than 5 minutes ahead or more than 7 days ago
-- (the same room for an offline queue as complete_task), a day more than one
-- day off its UTC date, or overlapping another block. A block refused for
-- age still reaches the server inside complete_task's p_segments.
CREATE FUNCTION public.log_task_block(
    p_block_id uuid,
    p_task_id uuid,
    p_started_at timestamptz,
    p_seconds integer,
    p_day date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user_id uuid;
    v_task_user_id uuid;
    v_end timestamptz;
    v_credited integer;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
    END IF;

    IF p_block_id IS NULL OR p_task_id IS NULL OR p_started_at IS NULL
       OR p_seconds IS NULL OR p_day IS NULL THEN
        RAISE EXCEPTION 'Every argument is required' USING ERRCODE = '22004';
    END IF;

    -- 1. Retry of a block already stored.
    SELECT credited_seconds INTO v_credited
    FROM public.focus_blocks
    WHERE id = p_block_id AND user_id = v_user_id;
    IF FOUND THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_logged',
                                  'credited_seconds', v_credited);
    END IF;

    -- 2. The task, locked like complete_task locks it.
    SELECT user_id INTO v_task_user_id
    FROM public.tasks
    WHERE id = p_task_id
    FOR UPDATE;

    IF v_task_user_id IS NULL OR v_task_user_id <> v_user_id THEN
        RAISE EXCEPTION 'Task not found or unauthorized' USING ERRCODE = '42501';
    END IF;

    -- Serialises with complete_task and other blocks of this user.
    PERFORM pg_advisory_xact_lock(hashtextextended('complete_task:' || v_user_id::text, 0));

    -- 3. The same block is already stored: the completion carried it first.
    SELECT credited_seconds INTO v_credited
    FROM public.focus_blocks
    WHERE task_id = p_task_id AND started_at = p_started_at;
    IF FOUND THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_logged',
                                  'credited_seconds', v_credited);
    END IF;

    -- 4. Timing.
    IF p_seconds <= 0 OR p_seconds > 86400 THEN
        RAISE EXCEPTION 'Invalid block length: %', p_seconds USING ERRCODE = 'TK005';
    END IF;

    v_end := p_started_at + make_interval(secs => p_seconds);

    IF v_end > now() + interval '5 minutes' THEN
        RAISE EXCEPTION 'Block ends in the future' USING ERRCODE = 'TK005';
    END IF;

    IF v_end < now() - interval '7 days' THEN
        RAISE EXCEPTION 'Block ended % is more than 7 days ago', v_end USING ERRCODE = 'TK005';
    END IF;

    IF NOT public.focus_block_day_ok(p_day, v_end) THEN
        RAISE EXCEPTION 'Block day % does not match its end %', p_day, v_end USING ERRCODE = 'TK005';
    END IF;

    -- 5. No overlap with any other block, unfinished ones of this task too.
    IF public.focus_blocks_overlap(
           v_user_id, p_task_id,
           jsonb_build_array(jsonb_build_object('started_at', p_started_at, 'seconds', p_seconds)),
           false) THEN
        RAISE EXCEPTION 'Block overlaps another session' USING ERRCODE = 'TK005';
    END IF;

    INSERT INTO public.focus_blocks (id, user_id, task_id, activity_id, day, started_at, seconds, credited_seconds)
    VALUES (p_block_id, v_user_id, p_task_id, NULL, p_day, p_started_at, p_seconds, 0);

    PERFORM public.credit_task_blocks(p_task_id);

    SELECT credited_seconds INTO v_credited FROM public.focus_blocks WHERE id = p_block_id;

    RETURN jsonb_build_object('success', true, 'status', 'logged', 'credited_seconds', v_credited);
END;
$$;

REVOKE ALL ON FUNCTION public.log_task_block(uuid, uuid, timestamptz, integer, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.log_task_block(uuid, uuid, timestamptz, integer, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. complete_task: blocks go to focus_blocks
-- ---------------------------------------------------------------------------
-- Same signature and checks as 20270105090000_timer_blocks.sql, except:
--   * a block in p_segments may carry "day" (device-local date it ended),
--     checked like log_task_block's; activity_log.segments still stores only
--     {started_at, seconds}.
--   * the overlap check reads focus_blocks: unfinished blocks of other tasks
--     count; the task's own unfinished blocks do not (they are this session).
--   * the blocks are written to focus_blocks: a block already reported with
--     the same start is attached (its row is reused, so it counts once); an
--     unfinished block of this task that overlaps one of the completion's
--     blocks without matching it is replaced by it; the others are stored.
--     Without "day", a block reported earlier keeps its day, and a new one
--     gets completed_on stepped back by the UTC days between its end and the
--     last block's end. The 5-argument call stores one block on completed_on.
--   * the task's blocks are credited up to twice its timer.
CREATE OR REPLACE FUNCTION public.complete_task(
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
    -- The blocks of this call, normalised and sorted ({started_at, seconds});
    -- with no p_segments, the one interval [p_started_at, + logged duration].
    v_segments jsonb;
    -- The same blocks with their day (null when the client sent none).
    v_blocks jsonb;
    v_first timestamptz;
    v_last timestamptz;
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
    SELECT id INTO v_existing_activity_id
    FROM public.activity_log
    WHERE id = p_client_id
      AND user_id = v_user_id
      AND task_id = p_task_id;

    IF v_existing_activity_id IS NOT NULL THEN
        RETURN jsonb_build_object('success', true, 'status', 'already_completed');
    END IF;

    -- 2. Task existence and ownership, locked.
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
           OR jsonb_typeof(e -> 'seconds') IS DISTINCT FROM 'number'
           OR (e ? 'day' AND jsonb_typeof(e -> 'day') NOT IN ('string', 'null'));
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'Every block needs a started_at string and a seconds number' USING ERRCODE = 'TK005';
        END IF;

        -- Parse and sort. A bad timestamp, number or day raises a data
        -- exception (class 22): TK005 too.
        BEGIN
            SELECT jsonb_agg(
                       jsonb_build_object('started_at', s.started_at, 'seconds', s.seconds)
                       ORDER BY s.started_at),
                   jsonb_agg(
                       jsonb_build_object('started_at', s.started_at, 'seconds', s.seconds, 'day', s.day)
                       ORDER BY s.started_at),
                   min(s.started_at), max(s.started_at), sum(s.seconds)
            INTO v_segments, v_blocks, v_first, v_last, v_sum
            FROM (
                SELECT (e ->> 'started_at')::timestamptz AS started_at,
                       (e ->> 'seconds')::integer AS seconds,
                       (e ->> 'day')::date AS day
                FROM jsonb_array_elements(p_segments) e
            ) s;
        EXCEPTION WHEN data_exception THEN
            RAISE EXCEPTION 'A block has an invalid started_at, seconds or day' USING ERRCODE = 'TK005';
        END;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_segments) e
        WHERE (e ->> 'seconds')::integer <= 0
           OR (e ->> 'seconds')::integer > 86400;
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block has an invalid length' USING ERRCODE = 'TK005';
        END IF;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_segments) e
        WHERE (e ->> 'started_at')::timestamptz
              + make_interval(secs => (e ->> 'seconds')::integer)
              > now() + interval '5 minutes';
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block ends in the future' USING ERRCODE = 'TK005';
        END IF;

        SELECT count(*) INTO v_bad
        FROM jsonb_array_elements(v_blocks) e
        WHERE e ->> 'day' IS NOT NULL
          AND NOT public.focus_block_day_ok(
                  (e ->> 'day')::date,
                  (e ->> 'started_at')::timestamptz
                      + make_interval(secs => (e ->> 'seconds')::integer));
        IF v_bad > 0 THEN
            RAISE EXCEPTION 'A block''s day does not match its end' USING ERRCODE = 'TK005';
        END IF;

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
        v_blocks := jsonb_build_array(
            jsonb_build_object('started_at', p_started_at, 'seconds', v_duration, 'day', p_completed_on));
    END IF;

    -- 6. No overlap with another block of this user (strict: back to back is
    -- fine). The task's own unfinished blocks are this session, not others.
    PERFORM pg_advisory_xact_lock(hashtextextended('complete_task:' || v_user_id::text, 0));

    IF public.focus_blocks_overlap(v_user_id, p_task_id, v_segments, true) THEN
        RAISE EXCEPTION 'Session overlaps another completed session' USING ERRCODE = 'TK005';
    END IF;

    -- 7. Atomic insert + task update + blocks.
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

    -- An unfinished block that overlaps one of these blocks without having
    -- its start is the same time recorded differently: the completion wins.
    DELETE FROM public.focus_blocks fb
    WHERE fb.task_id = p_task_id
      AND fb.activity_id IS NULL
      AND fb.started_at IS NOT NULL
      AND EXISTS (
          SELECT 1
          FROM jsonb_array_elements(v_segments) e
          WHERE fb.started_at < (e ->> 'started_at')::timestamptz
                                + make_interval(secs => (e ->> 'seconds')::integer)
            AND fb.started_at + make_interval(secs => fb.seconds) > (e ->> 'started_at')::timestamptz)
      AND fb.started_at NOT IN (
          SELECT (e ->> 'started_at')::timestamptz FROM jsonb_array_elements(v_segments) e);

    INSERT INTO public.focus_blocks (user_id, task_id, activity_id, day, started_at, seconds, credited_seconds)
    SELECT v_user_id, p_task_id, p_client_id,
           COALESCE(b.day, prior.day, p_completed_on - (max(b.end_d) OVER () - b.end_d)),
           b.started_at, b.seconds, 0
    FROM (
        SELECT (e ->> 'started_at')::timestamptz AS started_at,
               (e ->> 'seconds')::integer AS seconds,
               (e ->> 'day')::date AS day,
               (((e ->> 'started_at')::timestamptz
                 + make_interval(secs => (e ->> 'seconds')::integer)) AT TIME ZONE 'UTC')::date AS end_d
        FROM jsonb_array_elements(v_blocks) e
    ) b
    LEFT JOIN public.focus_blocks prior
           ON prior.task_id = p_task_id AND prior.started_at = b.started_at
    ON CONFLICT (task_id, started_at) WHERE task_id IS NOT NULL AND started_at IS NOT NULL
    DO UPDATE SET activity_id = EXCLUDED.activity_id,
                  seconds = EXCLUDED.seconds,
                  day = EXCLUDED.day;

    PERFORM public.credit_task_blocks(p_task_id);

    RETURN jsonb_build_object('success', true, 'status', 'done');
END;
$$;

REVOKE ALL ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_task(uuid, uuid, integer, date, timestamptz, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- 7. Daily totals by the day each block was done
-- ---------------------------------------------------------------------------
-- Per day in p_from..p_to, days with something only:
--   sessions              finished sessions (activity_log rows) on completed_on
--                         that reach focus_min_duration_seconds, as before;
--   counted_focus_seconds credited block seconds on the block's day. A block
--                         of a finished session counts when the session
--                         reaches the threshold (a short last block too); a
--                         block of an unfinished task when it reaches it alone.
-- For the backend (service role); the app calls get_activity_daily.
CREATE FUNCTION public.activity_daily(p_user_id uuid, p_from date, p_to date)
RETURNS TABLE (day date, sessions bigint, counted_focus_seconds bigint)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_min_seconds integer;
BEGIN
    SELECT CASE WHEN (c.value #>> '{}') ~ '^[0-9]{1,9}$'
                THEN (c.value #>> '{}')::integer END
    INTO v_min_seconds
    FROM public.nova_config c
    WHERE c.key = 'focus_min_duration_seconds'
      AND (c.user_id = p_user_id OR c.user_id IS NULL)
    ORDER BY c.user_id DESC NULLS LAST   -- per-user override beats global
    LIMIT 1;

    v_min_seconds := COALESCE(v_min_seconds, 0);

    RETURN QUERY
    WITH s AS (
        SELECT al.completed_on AS d, count(*) AS n
        FROM public.activity_log al
        WHERE al.user_id = p_user_id
          AND al.completed_on >= p_from
          AND al.completed_on <= p_to
          AND al.duration_seconds >= v_min_seconds
        GROUP BY al.completed_on
    ),
    f AS (
        SELECT fb.day AS d, sum(fb.credited_seconds) AS secs
        FROM public.focus_blocks fb
        LEFT JOIN public.activity_log al ON al.id = fb.activity_id
        WHERE fb.user_id = p_user_id
          AND fb.day >= p_from
          AND fb.day <= p_to
          AND fb.credited_seconds > 0
          AND CASE WHEN fb.activity_id IS NULL THEN fb.credited_seconds >= v_min_seconds
                   ELSE al.duration_seconds >= v_min_seconds END
        GROUP BY fb.day
    )
    SELECT COALESCE(s.d, f.d),
           COALESCE(s.n, 0)::bigint,
           COALESCE(f.secs, 0)::bigint
    FROM s
    FULL JOIN f ON f.d = s.d
    ORDER BY 1;
END;
$$;

REVOKE ALL ON FUNCTION public.activity_daily(uuid, date, date) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.activity_daily(uuid, date, date) TO service_role;

-- The app's call: the caller's own days. Same signature and columns as
-- before, so older app versions keep working (and get the new days).
CREATE OR REPLACE FUNCTION public.get_activity_daily(p_from date, p_to date)
RETURNS TABLE (day date, sessions bigint, counted_focus_seconds bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT a.day, a.sessions, a.counted_focus_seconds
    FROM public.activity_daily((select auth.uid()), p_from, p_to) a
    WHERE (select auth.uid()) IS NOT NULL
$$;

REVOKE ALL ON FUNCTION public.get_activity_daily(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_activity_daily(date, date) TO authenticated;
