-- Daily DSA tasks from a student's own problem list.
--
-- Each study day plan_today() gives the student 2 new problems (45 min each)
-- and 1 revision (20 min) from their private list, as ordinary student tasks
-- (origin 'student'), so the weekly planner keeps them fixed and plans around
-- them. A finished problem task asks "Solved alone" or "Needed help"
-- (record_problem_result). Only "Needed help" puts a problem on the revision
-- ladder. "I know this topic" (start_topic_check) tests the student on 2 of the
-- topic's problems, and skips the rest of the topic if both are solved alone.
--
-- dsa_problems (one row per problem; written by the student, own rows only)
--   position        order in the student's list; new problems are taken in
--                   this order (then created_at, id).
--   topic, title    free text; the topic groups problems for the topic check.
--   url             the problem's page, http(s). url_key is its normalised
--                   form (dsa_url_key), unique per student, so the same
--                   problem cannot be listed twice.
--   kind            'new': not solved yet, fills the new-problem slots.
--                   'revision': solved before the list was imported; fills
--                   the revision slot only on a day when no ladder revision
--                   is due.
--   status          'todo'       not planned yet
--                   'scheduled'  has a task: open, or done and waiting for the
--                                answer. Never picked again while scheduled.
--                   'reviewing'  on the revision ladder, due on next_review_on
--                   'done'       finished (solved alone, or the ladder ended)
--                   'skipped'    its task was removed, or a passed topic check
--                                skipped it
--   review_stage    0 off the ladder. 1, 2, 3: the next review on the ladder,
--                   due 1, 7 and 30 days after the last completion.
--   next_review_on  when the ladder revision is due (status 'reviewing'; kept
--                   while that revision is scheduled).
--   solved_on       the first day the student completed it in the app.
--   The student may add, edit and delete rows (list columns only); status and
--   the review columns are written only by the functions below.
--
-- tasks.problem_id, tasks.problem_slot: the problem a task works on, and which
--   slot it fills ('new' or 'revision'). problem_slot stays when the problem is
--   deleted (problem_id becomes null), so the task still counts for its day.
--
-- dsa_problem_answers (one row per answered task; no client writes)
--   outcome ('solved_alone' | 'needed_help') and completed_on, the student's
--   day the task was completed (student_day(tasks.completed_at)). Final: a
--   different answer for the same task is refused.
--
-- dsa_topic_checks (no client writes)
--   status  'queued'     waiting for a study day with room (see plan_today)
--           'scheduled'  its 2 tasks exist (planned_for, problem_1/2)
--           'passed'     both solved alone; the topic's todo problems skipped
--           'failed'     one needed help; the topic goes on as usual
--           'cancelled'  a check task was removed, one of its problems was
--                        deleted, or the topic had fewer than 2 new problems
--                        left when its day came
--   At most one queued or scheduled check per student and topic.
--
-- plan_today(p_local_date): see section 6. A day plans nothing at all (no
-- moves, no new tasks) when it is a rest day (the student's
-- capacity_hour_mapping says 0 minutes for that weekday; with no map every day
-- is a study day) or a holiday without prep (student_holidays.keep_prep false;
-- "keep prepping" holidays plan as usual, DSA being placement prep).
--
-- unanswered_problem_tasks(): done problem tasks from any day still waiting
-- for their answer, so the app can ask again however long ago they were done.
--
-- A removed problem task (status -> 'dropped', e.g. through remove_task) marks
-- its problem skipped and cancels a scheduled topic check it belongs to
-- (trigger tasks_dsa_task_dropped).
--
-- Concurrency: plan_today, record_problem_result and start_topic_check take a
-- per-student advisory lock, so two calls for one student take turns. The drop
-- trigger takes no advisory lock (it runs while remove_task holds the task row,
-- and plan_today takes the lock before touching task rows; taking it there too
-- could deadlock). It only touches the dropped task's own problem, which
-- plan_today never picks, being 'scheduled'.
--
-- Error codes:
--   28000  not authenticated
--   22004  a required argument is null or blank
--   22023  an argument is out of range: p_local_date more than 1 day from
--          student_today(), an unknown outcome
--   42501  no such task for this student
--   DS001  the task is not a DSA problem task
--   DS002  the task is not completed yet
--   DS003  the task already has a different answer
--   DS004  the topic has fewer than 2 new problems left to check with

-- ---------------------------------------------------------------------------
-- 1. Normalised url
-- ---------------------------------------------------------------------------
-- LeetCode problem pages become https://leetcode.com/problems/<slug> (any
-- scheme, www or not, anything after the slug dropped). Other urls lose only
-- their fragment, their utm_* query parameters and trailing slashes: the rest
-- of the query can identify the page. backend/scripts/dsa_problems_to_sql.py
-- url_key() is the same rule; scripts/test_dsa_daily_tasks.sql and
-- backend/tests/test_dsa_problems_to_sql.py check the same cases.
CREATE FUNCTION public.dsa_url_key(p_url text) RETURNS text
LANGUAGE plpgsql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = public, pg_temp
AS $$
DECLARE
    v text := split_part(btrim(p_url), '#', 1);
    v_slug text[];
    v_base text;
    v_query text;
    v_kept text;
BEGIN
    v_slug := regexp_match(v, '^https?://(?:www\.)?leetcode\.com/problems/([^/?#]+)', 'i');
    IF v_slug IS NOT NULL THEN
        RETURN 'https://leetcode.com/problems/' || lower(v_slug[1]);
    END IF;

    v_base := split_part(v, '?', 1);
    v_query := CASE WHEN strpos(v, '?') > 0 THEN substr(v, strpos(v, '?') + 1) ELSE '' END;
    SELECT string_agg(p, '&' ORDER BY n) INTO v_kept
      FROM unnest(string_to_array(v_query, '&')) WITH ORDINALITY AS q(p, n)
     WHERE p <> '' AND lower(split_part(p, '=', 1)) NOT LIKE 'utm\_%';

    RETURN regexp_replace(v_base, '/+$', '') || COALESCE('?' || v_kept, '');
END
$$;

GRANT EXECUTE ON FUNCTION public.dsa_url_key(text) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Tables
-- ---------------------------------------------------------------------------
CREATE TABLE public.dsa_problems (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    position integer NOT NULL CHECK (position > 0),
    -- Stored trimmed, so start_topic_check's btrim(p_topic) finds it.
    topic text NOT NULL CHECK (topic = btrim(topic) AND topic <> '' AND char_length(topic) <= 120),
    title text NOT NULL CHECK (btrim(title) <> '' AND char_length(title) <= 200),
    url text NOT NULL CHECK (url ~* '^https?://[^/?#[:space:]]+' AND char_length(url) <= 2000),
    url_key text GENERATED ALWAYS AS (public.dsa_url_key(url)) STORED,
    kind text NOT NULL CHECK (kind IN ('new', 'revision')),
    status text NOT NULL DEFAULT 'todo'
        CHECK (status IN ('todo', 'scheduled', 'reviewing', 'done', 'skipped')),
    review_stage smallint NOT NULL DEFAULT 0 CHECK (review_stage BETWEEN 0 AND 3),
    next_review_on date,
    solved_on date,
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT dsa_problems_reviewing_check CHECK (
        status <> 'reviewing' OR (review_stage BETWEEN 1 AND 3 AND next_review_on IS NOT NULL)
    )
);

COMMENT ON TABLE public.dsa_problems IS
    'A student''s own DSA problem list, planned into daily tasks by plan_today. Status and review columns are written only by the dsa functions.';

CREATE UNIQUE INDEX dsa_problems_user_url_key_idx ON public.dsa_problems (user_id, url_key);
CREATE INDEX dsa_problems_user_status_idx ON public.dsa_problems (user_id, status, position);
CREATE INDEX dsa_problems_user_topic_idx ON public.dsa_problems (user_id, topic);

CREATE TRIGGER dsa_problems_set_updated_at
    BEFORE UPDATE ON public.dsa_problems
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.dsa_problems ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.dsa_problems FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, DELETE ON TABLE public.dsa_problems TO authenticated;
GRANT INSERT (user_id, position, topic, title, url, kind) ON TABLE public.dsa_problems TO authenticated;
GRANT UPDATE (position, topic, title, url, kind) ON TABLE public.dsa_problems TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.dsa_problems TO service_role;

CREATE POLICY dsa_problems_select ON public.dsa_problems
    FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
CREATE POLICY dsa_problems_insert ON public.dsa_problems
    FOR INSERT TO authenticated WITH CHECK (user_id = (select auth.uid()));
CREATE POLICY dsa_problems_update ON public.dsa_problems
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid())) WITH CHECK (user_id = (select auth.uid()));
CREATE POLICY dsa_problems_delete ON public.dsa_problems
    FOR DELETE TO authenticated USING (user_id = (select auth.uid()));

ALTER TABLE public.tasks
    ADD COLUMN problem_id uuid REFERENCES public.dsa_problems(id) ON DELETE SET NULL,
    ADD COLUMN problem_slot text CHECK (problem_slot IN ('new', 'revision')),
    ADD CONSTRAINT tasks_problem_link_check CHECK (problem_id IS NULL OR problem_slot IS NOT NULL);

CREATE INDEX idx_tasks_problem ON public.tasks (problem_id);
CREATE INDEX idx_tasks_user_problem_day ON public.tasks (user_id, planned_for)
    WHERE problem_slot IS NOT NULL;

CREATE TABLE public.dsa_problem_answers (
    task_id uuid PRIMARY KEY REFERENCES public.tasks(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    problem_id uuid REFERENCES public.dsa_problems(id) ON DELETE SET NULL,
    outcome text NOT NULL CHECK (outcome IN ('solved_alone', 'needed_help')),
    completed_on date NOT NULL,
    created_at timestamptz DEFAULT now() NOT NULL
);

COMMENT ON TABLE public.dsa_problem_answers IS
    '"Solved alone" / "Needed help" for a completed problem task. Written only by record_problem_result.';

CREATE INDEX dsa_problem_answers_user_idx ON public.dsa_problem_answers (user_id);
CREATE INDEX dsa_problem_answers_problem_idx ON public.dsa_problem_answers (problem_id);

CREATE TABLE public.dsa_topic_checks (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    topic text NOT NULL,
    status text NOT NULL DEFAULT 'queued'
        CHECK (status IN ('queued', 'scheduled', 'passed', 'failed', 'cancelled')),
    queued_on date NOT NULL,
    planned_for date,
    problem_1 uuid REFERENCES public.dsa_problems(id) ON DELETE SET NULL,
    problem_2 uuid REFERENCES public.dsa_problems(id) ON DELETE SET NULL,
    decided_on date,
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL
);

COMMENT ON TABLE public.dsa_topic_checks IS
    '"I know this topic" checks. Written only by start_topic_check, plan_today, record_problem_result and the task drop trigger.';

CREATE UNIQUE INDEX dsa_topic_checks_one_active_idx
    ON public.dsa_topic_checks (user_id, topic) WHERE status IN ('queued', 'scheduled');
CREATE INDEX dsa_topic_checks_problem_1_idx ON public.dsa_topic_checks (problem_1);
CREATE INDEX dsa_topic_checks_problem_2_idx ON public.dsa_topic_checks (problem_2);

CREATE TRIGGER dsa_topic_checks_set_updated_at
    BEFORE UPDATE ON public.dsa_topic_checks
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.dsa_problem_answers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dsa_topic_checks ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.dsa_problem_answers FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.dsa_topic_checks FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.dsa_problem_answers TO authenticated, service_role;
GRANT SELECT ON TABLE public.dsa_topic_checks TO authenticated, service_role;

CREATE POLICY dsa_problem_answers_select ON public.dsa_problem_answers
    FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
CREATE POLICY dsa_topic_checks_select ON public.dsa_topic_checks
    FOR SELECT TO authenticated USING (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- 3. Helpers (internal)
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.dsa_lock(p_user_id uuid) RETURNS void
LANGUAGE sql
SET search_path = public, pg_temp
AS $$ SELECT pg_advisory_xact_lock(hashtextextended('dsa_plan:' || p_user_id::text, 0)) $$;

-- add_task's week_start rule (20261221100000_add_task_rpc.sql, step 4): the
-- student's own week_start_day row, else the global one, chosen before its
-- value is checked; an invalid or missing value means 7 (Sunday).
CREATE FUNCTION public.dsa_week_start(p_user_id uuid, p_day date) RETURNS date
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
    v_start_day integer;
BEGIN
    SELECT CASE
             WHEN jsonb_typeof(value) = 'number' AND (value #>> '{}') ~ '^[1-7]$'
               THEN (value #>> '{}')::integer
             WHEN jsonb_typeof(value) = 'string' AND (value #>> '{}') ~ '^\+?0*[1-7]$'
               THEN (value #>> '{}')::integer
           END
      INTO v_start_day
      FROM public.nova_config
     WHERE key = 'week_start_day' AND (user_id = p_user_id OR user_id IS NULL)
     ORDER BY user_id DESC NULLS LAST
     LIMIT 1;
    v_start_day := COALESCE(v_start_day, 7);
    RETURN p_day - (((EXTRACT(ISODOW FROM p_day)::integer - v_start_day) % 7 + 7) % 7);
END
$$;

-- 'holiday', 'rest' or 'study'. Study minutes follow the weekly planner
-- (study_planner_service._capacity / weekday_minutes): the student's own
-- capacity_hour_mapping row with a minutes_by_weekday map, else the global
-- one; keys "1" (Monday) .. "7" (Sunday); a missing or unreadable day in a map
-- is 0. No map at all: every day is a study day.
CREATE FUNCTION public.dsa_day_kind(p_user_id uuid, p_day date) RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
    v_map jsonb;
    v_raw text;
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.student_holidays
         WHERE user_id = p_user_id AND NOT keep_prep
           AND started_on <= p_day AND (ended_on IS NULL OR ended_on > p_day)
    ) THEN
        RETURN 'holiday';
    END IF;

    SELECT value -> 'minutes_by_weekday' INTO v_map
      FROM public.nova_config
     WHERE key = 'capacity_hour_mapping'
       AND (user_id = p_user_id OR user_id IS NULL)
       AND jsonb_typeof(value -> 'minutes_by_weekday') = 'object'
       AND value -> 'minutes_by_weekday' <> '{}'::jsonb
     ORDER BY user_id DESC NULLS LAST
     LIMIT 1;
    IF v_map IS NULL THEN
        RETURN 'study';
    END IF;

    v_raw := v_map ->> EXTRACT(ISODOW FROM p_day)::integer::text;
    IF v_raw ~ '^\s*\d+(\.0+)?\s*$' AND btrim(v_raw)::numeric > 0 THEN
        RETURN 'study';
    END IF;
    RETURN 'rest';
END
$$;

-- One task for problem p_problem_id on p_day; the problem becomes 'scheduled'.
CREATE FUNCTION public.dsa_add_problem_task(
    p_user_id uuid, p_problem_id uuid, p_day date, p_week_start date, p_slot text, p_reason text
) RETURNS uuid
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v_id uuid;
BEGIN
    INSERT INTO public.tasks (
        user_id, week_start, planned_for, topic, title, timer_seconds, priority, reason,
        origin, problem_id, problem_slot)
    SELECT p_user_id, p_week_start, p_day, p.topic, p.title,
           CASE p_slot WHEN 'new' THEN 2700 ELSE 1200 END, 1, p_reason,
           'student', p.id, p_slot
      FROM public.dsa_problems p
     WHERE p.id = p_problem_id
    RETURNING id INTO v_id;

    UPDATE public.dsa_problems SET status = 'scheduled' WHERE id = p_problem_id;
    RETURN v_id;
END
$$;

-- ---------------------------------------------------------------------------
-- 4. Planning one day (internal; the caller holds dsa_lock)
-- ---------------------------------------------------------------------------
-- On a study day, in this order:
--   1. every pending problem task planned before p_day moves to p_day
--      (planned_for, week_start, reschedule_count + 1). No other task moves.
--   2. a queued topic check is scheduled: on a later day than the one it was
--      queued on, or on that day when it has no new-slot task yet. Its 2 new
--      problems are the topic's first 2 todo 'new' ones; with fewer left the
--      check is cancelled and the next queued one is tried. One check per
--      day: none is scheduled on a day that already has one (planned_for =
--      p_day, whatever its status now); others wait.
--   3. new-slot tasks are topped up to 2, counting the day's pending and done
--      ones (moved and check tasks included; removed ones do not count), from
--      'todo' 'new' problems in list order, skipping topics with a queued
--      check.
--   4. with no revision-slot task that day yet: the ladder problem due
--      longest ago (next_review_on <= p_day, then list order), else the first
--      todo 'revision' problem of the list.
-- Nothing is ever dropped to make room, so a day can hold more than 2 new
-- tasks (moved ones plus a check).
CREATE FUNCTION public.dsa_plan_day(p_user_id uuid, p_day date) RETURNS jsonb
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
    v_kind text := public.dsa_day_kind(p_user_id, p_day);
    v_week_start date;
    v_moved integer;
    v_created integer := 0;
    v_new integer;
    v_rev integer;
    v_check public.dsa_topic_checks%ROWTYPE;
    v_pick uuid[];
    v_problem uuid;
BEGIN
    IF v_kind <> 'study' THEN
        RETURN jsonb_build_object('status', v_kind, 'date', p_day, 'moved', 0, 'created', 0);
    END IF;
    v_week_start := public.dsa_week_start(p_user_id, p_day);

    -- 1. move
    UPDATE public.tasks
       SET planned_for = p_day, week_start = v_week_start, reschedule_count = reschedule_count + 1
     WHERE user_id = p_user_id AND problem_slot IS NOT NULL
       AND status = 'pending' AND planned_for < p_day;
    GET DIAGNOSTICS v_moved = ROW_COUNT;

    SELECT count(*) FILTER (WHERE problem_slot = 'new'),
           count(*) FILTER (WHERE problem_slot = 'revision')
      INTO v_new, v_rev
      FROM public.tasks
     WHERE user_id = p_user_id AND problem_slot IS NOT NULL
       AND planned_for = p_day AND status IN ('pending', 'done');

    -- 2. a queued topic check, if the day has none yet
    WHILE NOT EXISTS (SELECT 1 FROM public.dsa_topic_checks
                       WHERE user_id = p_user_id AND planned_for = p_day) LOOP
        SELECT * INTO v_check FROM public.dsa_topic_checks
         WHERE user_id = p_user_id AND status = 'queued'
         ORDER BY created_at, id
         LIMIT 1
         FOR UPDATE;
        EXIT WHEN NOT FOUND OR NOT (v_check.queued_on < p_day OR v_new = 0);
        SELECT array_agg(id ORDER BY position, created_at, id) INTO v_pick
          FROM (SELECT id, position, created_at FROM public.dsa_problems
                 WHERE user_id = p_user_id AND topic = v_check.topic
                   AND status = 'todo' AND kind = 'new'
                 ORDER BY position, created_at, id
                 LIMIT 2) s;
        IF coalesce(array_length(v_pick, 1), 0) = 2 THEN
            PERFORM public.dsa_add_problem_task(p_user_id, v_pick[1], p_day, v_week_start, 'new',
                                                'Topic check: ' || v_check.topic);
            PERFORM public.dsa_add_problem_task(p_user_id, v_pick[2], p_day, v_week_start, 'new',
                                                'Topic check: ' || v_check.topic);
            UPDATE public.dsa_topic_checks
               SET status = 'scheduled', planned_for = p_day,
                   problem_1 = v_pick[1], problem_2 = v_pick[2]
             WHERE id = v_check.id;
            v_new := v_new + 2;
            v_created := v_created + 2;
        ELSE
            -- Too few problems left: cancelled without taking the day.
            UPDATE public.dsa_topic_checks SET status = 'cancelled', decided_on = p_day
             WHERE id = v_check.id;
        END IF;
    END LOOP;

    -- 3. new problems
    FOR v_problem IN
        SELECT p.id FROM public.dsa_problems p
         WHERE p.user_id = p_user_id AND p.status = 'todo' AND p.kind = 'new'
           AND NOT EXISTS (SELECT 1 FROM public.dsa_topic_checks c
                            WHERE c.user_id = p_user_id AND c.status = 'queued' AND c.topic = p.topic)
         ORDER BY p.position, p.created_at, p.id
         LIMIT greatest(0, 2 - v_new)
    LOOP
        PERFORM public.dsa_add_problem_task(p_user_id, v_problem, p_day, v_week_start, 'new',
                                            'New problem from your DSA list');
        v_created := v_created + 1;
    END LOOP;

    -- 4. one revision
    IF v_rev = 0 THEN
        SELECT id INTO v_problem FROM public.dsa_problems
         WHERE user_id = p_user_id AND status = 'reviewing' AND next_review_on <= p_day
         ORDER BY next_review_on, position, created_at, id
         LIMIT 1;
        IF FOUND THEN
            PERFORM public.dsa_add_problem_task(p_user_id, v_problem, p_day, v_week_start, 'revision',
                                                'Revision: you needed help with this one');
            v_created := v_created + 1;
        ELSE
            SELECT id INTO v_problem FROM public.dsa_problems
             WHERE user_id = p_user_id AND status = 'todo' AND kind = 'revision'
             ORDER BY position, created_at, id
             LIMIT 1;
            IF FOUND THEN
                PERFORM public.dsa_add_problem_task(p_user_id, v_problem, p_day, v_week_start, 'revision',
                                                    'Revision from your DSA list');
                v_created := v_created + 1;
            END IF;
        END IF;
    END IF;

    RETURN jsonb_build_object('status', 'planned', 'date', p_day, 'moved', v_moved, 'created', v_created);
END
$$;

-- The student's day must be within 1 day of the server's student_today(): the
-- device date may run ahead or behind around midnight, but no further.
CREATE FUNCTION public.dsa_check_day(p_local_date date) RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
BEGIN
    IF p_local_date IS NULL THEN
        RAISE EXCEPTION 'p_local_date is required' USING ERRCODE = '22004';
    END IF;
    IF abs(p_local_date - public.student_today()) > 1 THEN
        RAISE EXCEPTION 'p_local_date is more than 1 day from today' USING ERRCODE = '22023';
    END IF;
END
$$;

REVOKE ALL ON FUNCTION public.dsa_lock(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.dsa_week_start(uuid, date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.dsa_day_kind(uuid, date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.dsa_add_problem_task(uuid, uuid, date, date, text, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.dsa_plan_day(uuid, date) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.dsa_check_day(date) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. plan_today
-- ---------------------------------------------------------------------------
-- The app calls it each time the dashboard loads. Idempotent: a second call on
-- the same day moves nothing and creates nothing. Returns
-- {"status": "planned" | "rest" | "holiday", "date", "moved", "created"}.
CREATE FUNCTION public.plan_today(p_local_date date) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    PERFORM public.dsa_check_day(p_local_date);
    PERFORM public.dsa_lock(v_uid);
    RETURN public.dsa_plan_day(v_uid, p_local_date);
END
$$;

REVOKE ALL ON FUNCTION public.plan_today(date) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.plan_today(date) TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. record_problem_result
-- ---------------------------------------------------------------------------
-- "Solved alone" / "Needed help" for a completed problem task, counted from
-- the day it was completed (student_day(tasks.completed_at)):
--   needed_help                  ladder from the start: stage 1, due +1 day
--   solved_alone, ladder stage s the next review: stage 2 due +7 days, stage 3
--                                due +30 days; after stage 3, done
--   solved_alone, off the ladder done (a new problem, or an imported revision)
-- Applied only while the problem is 'scheduled' (its current task); otherwise
-- the answer is only stored. A repeat of the same answer is harmless
-- ("already_recorded"); a different one is DS003.
-- A topic check is decided here: failed on the first "needed help", passed
-- when both its problems are solved alone, which skips the topic's todo
-- problems. Returns {"status": "recorded" | "already_recorded",
-- "problem_status", "next_review_on", "topic_check": null | "passed" | "failed"}.
CREATE FUNCTION public.record_problem_result(p_task_id uuid, p_outcome text) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_task public.tasks%ROWTYPE;
    v_problem public.dsa_problems%ROWTYPE;
    v_previous text;
    v_day date;
    v_check public.dsa_topic_checks%ROWTYPE;
    v_check_result text;
    v_alone integer;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    IF p_task_id IS NULL OR p_outcome IS NULL THEN
        RAISE EXCEPTION 'p_task_id and p_outcome are required' USING ERRCODE = '22004';
    END IF;
    IF p_outcome NOT IN ('solved_alone', 'needed_help') THEN
        RAISE EXCEPTION 'p_outcome must be solved_alone or needed_help' USING ERRCODE = '22023';
    END IF;

    PERFORM public.dsa_lock(v_uid);

    SELECT * INTO v_task FROM public.tasks WHERE id = p_task_id FOR UPDATE;
    IF NOT FOUND OR v_task.user_id <> v_uid THEN
        RAISE EXCEPTION 'Task not found or unauthorized' USING ERRCODE = '42501';
    END IF;
    IF v_task.problem_slot IS NULL THEN
        RAISE EXCEPTION 'Task is not a DSA problem task' USING ERRCODE = 'DS001';
    END IF;

    SELECT outcome INTO v_previous FROM public.dsa_problem_answers WHERE task_id = p_task_id;
    IF FOUND THEN
        IF v_previous <> p_outcome THEN
            RAISE EXCEPTION 'This task already has a different answer' USING ERRCODE = 'DS003';
        END IF;
        SELECT * INTO v_problem FROM public.dsa_problems WHERE id = v_task.problem_id;
        RETURN jsonb_build_object('status', 'already_recorded', 'problem_status', v_problem.status,
                                  'next_review_on', v_problem.next_review_on, 'topic_check', NULL);
    END IF;

    IF v_task.status <> 'done' THEN
        RAISE EXCEPTION 'Task is not completed yet' USING ERRCODE = 'DS002';
    END IF;

    v_day := public.student_day(v_task.completed_at);
    INSERT INTO public.dsa_problem_answers (task_id, user_id, problem_id, outcome, completed_on)
    VALUES (p_task_id, v_uid, v_task.problem_id, p_outcome, v_day);

    SELECT * INTO v_problem FROM public.dsa_problems WHERE id = v_task.problem_id FOR UPDATE;
    IF NOT FOUND THEN
        RETURN jsonb_build_object('status', 'recorded', 'problem_status', NULL,
                                  'next_review_on', NULL, 'topic_check', NULL);
    END IF;

    IF v_problem.status = 'scheduled' THEN
        IF p_outcome = 'needed_help' THEN
            UPDATE public.dsa_problems
               SET status = 'reviewing', review_stage = 1, next_review_on = v_day + 1,
                   solved_on = COALESCE(solved_on, v_day)
             WHERE id = v_problem.id
            RETURNING * INTO v_problem;
        ELSIF v_task.problem_slot = 'revision' AND v_problem.review_stage BETWEEN 1 AND 2 THEN
            UPDATE public.dsa_problems
               SET status = 'reviewing', review_stage = review_stage + 1,
                   next_review_on = v_day + CASE review_stage + 1 WHEN 2 THEN 7 ELSE 30 END,
                   solved_on = COALESCE(solved_on, v_day)
             WHERE id = v_problem.id
            RETURNING * INTO v_problem;
        ELSE
            UPDATE public.dsa_problems
               SET status = 'done', next_review_on = NULL, solved_on = COALESCE(solved_on, v_day)
             WHERE id = v_problem.id
            RETURNING * INTO v_problem;
        END IF;
    END IF;

    -- A scheduled topic check this problem belongs to (through a new-slot task).
    IF v_task.problem_slot = 'new' THEN
        SELECT * INTO v_check FROM public.dsa_topic_checks
         WHERE user_id = v_uid AND status = 'scheduled'
           AND v_problem.id IN (problem_1, problem_2)
         FOR UPDATE;
        IF FOUND THEN
            IF p_outcome = 'needed_help' THEN
                UPDATE public.dsa_topic_checks SET status = 'failed', decided_on = v_day
                 WHERE id = v_check.id;
                v_check_result := 'failed';
            ELSE
                SELECT count(DISTINCT a.problem_id) INTO v_alone
                  FROM public.dsa_problem_answers a
                  JOIN public.tasks t ON t.id = a.task_id
                 WHERE a.user_id = v_uid AND a.outcome = 'solved_alone' AND t.problem_slot = 'new'
                   AND a.problem_id IN (v_check.problem_1, v_check.problem_2);
                IF v_alone = 2 THEN
                    UPDATE public.dsa_topic_checks SET status = 'passed', decided_on = v_day
                     WHERE id = v_check.id;
                    UPDATE public.dsa_problems SET status = 'skipped'
                     WHERE user_id = v_uid AND topic = v_check.topic AND status = 'todo';
                    v_check_result := 'passed';
                END IF;
            END IF;
        END IF;
    END IF;

    RETURN jsonb_build_object('status', 'recorded', 'problem_status', v_problem.status,
                              'next_review_on', v_problem.next_review_on,
                              'topic_check', v_check_result);
END
$$;

REVOKE ALL ON FUNCTION public.record_problem_result(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.record_problem_result(uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- 7. start_topic_check
-- ---------------------------------------------------------------------------
-- "I know this topic": queues a check of 2 of the topic's new problems, then
-- plans p_local_date. On a study day with no new-slot task yet the check's
-- tasks are created right away; otherwise they come on the next study day
-- (see dsa_plan_day). No task is dropped to make room. Needs at least 2 todo
-- 'new' problems in the topic (DS004). A topic with a check already queued or
-- scheduled returns that check. Returns {"status": "queued" | "scheduled" |
-- "already_queued" | "already_scheduled", "planned_for": date | null}.
CREATE FUNCTION public.start_topic_check(p_topic text, p_local_date date) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_topic text := btrim(p_topic);
    v_check public.dsa_topic_checks%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    IF v_topic IS NULL OR v_topic = '' THEN
        RAISE EXCEPTION 'p_topic is required' USING ERRCODE = '22004';
    END IF;
    PERFORM public.dsa_check_day(p_local_date);
    PERFORM public.dsa_lock(v_uid);

    SELECT * INTO v_check FROM public.dsa_topic_checks
     WHERE user_id = v_uid AND topic = v_topic AND status IN ('queued', 'scheduled');
    IF FOUND THEN
        RETURN jsonb_build_object('status', 'already_' || v_check.status, 'planned_for', v_check.planned_for);
    END IF;

    IF (SELECT count(*) FROM public.dsa_problems
         WHERE user_id = v_uid AND topic = v_topic AND status = 'todo' AND kind = 'new') < 2 THEN
        RAISE EXCEPTION 'This topic has fewer than 2 new problems left' USING ERRCODE = 'DS004';
    END IF;

    INSERT INTO public.dsa_topic_checks (user_id, topic, queued_on)
    VALUES (v_uid, v_topic, p_local_date)
    RETURNING * INTO v_check;

    PERFORM public.dsa_plan_day(v_uid, p_local_date);

    SELECT * INTO v_check FROM public.dsa_topic_checks WHERE id = v_check.id;
    RETURN jsonb_build_object('status', v_check.status, 'planned_for', v_check.planned_for);
END
$$;

REVOKE ALL ON FUNCTION public.start_topic_check(text, date) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.start_topic_check(text, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- 8. A removed problem task skips its problem; a deleted problem cancels
--    its check
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.dsa_task_dropped() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.dsa_problems SET status = 'skipped'
     WHERE id = NEW.problem_id AND status = 'scheduled';
    UPDATE public.dsa_topic_checks
       SET status = 'cancelled', decided_on = public.student_today()
     WHERE user_id = NEW.user_id AND status = 'scheduled'
       AND NEW.problem_id IN (problem_1, problem_2);
    RETURN NULL;
END
$$;

REVOKE ALL ON FUNCTION public.dsa_task_dropped() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER tasks_dsa_task_dropped
    AFTER UPDATE OF status ON public.tasks
    FOR EACH ROW
    WHEN (NEW.status = 'dropped' AND OLD.status <> 'dropped' AND NEW.problem_id IS NOT NULL)
    EXECUTE FUNCTION public.dsa_task_dropped();

-- A deleted problem cancels the scheduled topic check it belongs to: the
-- foreign keys would set problem_1/2 to NULL, leaving a check that can never
-- reach 2 answers and that blocks the topic. BEFORE DELETE, while the check
-- still names the problem (the SET NULL runs after the row is gone). The
-- check's tasks stay as they are.
CREATE FUNCTION public.dsa_problem_deleted() RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE public.dsa_topic_checks
       SET status = 'cancelled', decided_on = public.student_today()
     WHERE user_id = OLD.user_id AND status = 'scheduled'
       AND OLD.id IN (problem_1, problem_2);
    RETURN OLD;
END
$$;

REVOKE ALL ON FUNCTION public.dsa_problem_deleted() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER dsa_problems_cancel_check
    BEFORE DELETE ON public.dsa_problems
    FOR EACH ROW EXECUTE FUNCTION public.dsa_problem_deleted();

-- ---------------------------------------------------------------------------
-- 9. Problem tasks still waiting for their answer
-- ---------------------------------------------------------------------------
-- Done problem tasks of the signed-in student, from any day, whose problem is
-- still 'scheduled' because "Solved alone" / "Needed help" was never given.
-- Such a problem is never planned again until it is answered, so the
-- dashboard asks about every one of them, not only today's. Oldest
-- completion first. SECURITY INVOKER: RLS limits it to the caller's rows.
CREATE FUNCTION public.unanswered_problem_tasks()
RETURNS TABLE (id uuid, title text, topic text, timer_seconds integer,
               planned_for date, problem_slot text, url text)
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
    SELECT t.id, t.title, t.topic, t.timer_seconds, t.planned_for, t.problem_slot, p.url
      FROM public.tasks t
      JOIN public.dsa_problems p ON p.id = t.problem_id
     WHERE t.user_id = (select auth.uid()) AND t.status = 'done' AND p.status = 'scheduled'
       AND NOT EXISTS (SELECT 1 FROM public.dsa_problem_answers a WHERE a.task_id = t.id)
     ORDER BY t.completed_at, t.id
$$;

REVOKE ALL ON FUNCTION public.unanswered_problem_tasks() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unanswered_problem_tasks() TO authenticated;
