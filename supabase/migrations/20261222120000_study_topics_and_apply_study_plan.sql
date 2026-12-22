-- Study topics, their prerequisites / resources / per-student progress, two new
-- columns on `tasks`, and apply_study_plan: the backend's atomic way to write a
-- generated plan into `tasks`. No curriculum data is inserted here.
--
-- Client access (anon gets nothing anywhere):
--   study_topics         SELECT: active base topics, active own-campus college
--                        topics, own student topics. INSERT/UPDATE/DELETE: own
--                        student topics only.
--   study_topic_prereqs  SELECT when topic_id is readable. No writes.
--   study_resources      SELECT active rows of readable topics. No writes.
--   study_progress       SELECT/INSERT/UPDATE/DELETE: own rows, readable topics.
--   study_progress_events  SELECT: own rows. No writes by anyone: rows come
--                        only from the trigger on study_progress.
--   student_tracks       SELECT/INSERT/UPDATE/DELETE: own rows.
--
-- tasks.origin defaults to 'student', so a task nobody labelled is never
-- touched by apply_study_plan. Writers of Nova tasks must set origin = 'nova'.
-- Tasks that exist before this migration all stay 'student', whatever their
-- why_log_id: that column shows who last changed a task, not who created it.
--
-- Weeks of a track: a topic's target_week counts from the student's
-- student_tracks.started_on for that topic's track. Week 1 is started_on to
-- started_on + 6, and week n starts on started_on + 7 * (n - 1). paused_at does
-- not shift the numbering. A topic without a track has no started_on, so its
-- target_week has no date.
--
-- Error codes raised by the triggers below:
--   SP001  study_progress.counter_done above the topic's counter_total, or
--          above 0 when the topic has no counter (also raised when a topic's
--          counter_total is changed below a student's counter_done)
--   SP002  an UPDATE or DELETE on study_progress_events
--   54000  a student would have more than 500 student topics
-- The SP001 (study_progress side) and 54000 checks are AFTER row triggers, so
-- RLS WITH CHECK rejects a forbidden write (42501) before they can reveal a
-- counter_total or another student's topic count. Their messages carry no
-- numbers.
--
-- Size limits (CHECK, 23514): topic name 120 characters, est_minutes 6000,
-- proof_note 1000 characters, proof_url 2000 characters and https only.

-- 1. study_topics
CREATE TABLE public.study_topics (
    id uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
    scope text NOT NULL CHECK (scope IN ('base', 'college', 'student')),
    campus_id uuid REFERENCES public.campuses(id) ON DELETE CASCADE,
    user_id uuid REFERENCES public.users(id) ON DELETE CASCADE,
    subject_id uuid REFERENCES public.subjects(id) ON DELETE CASCADE,
    custom_subject_id uuid REFERENCES public.custom_subjects(id) ON DELETE CASCADE,
    -- Groups topics that sit outside a college subject.
    track text CHECK (btrim(track) <> ''),
    name text NOT NULL CHECK (btrim(name) <> '' AND char_length(name) <= 120),
    est_minutes integer NOT NULL CHECK (est_minutes > 0 AND est_minutes <= 6000),
    sort_order integer NOT NULL DEFAULT 0,
    -- Counted from student_tracks.started_on; see the header.
    target_week integer CHECK (target_week > 0),
    exam_type text CHECK (exam_type IN ('quiz1', 'midsem', 'quiz2', 'compre')),
    counter_total integer CHECK (counter_total > 0),
    is_optional boolean NOT NULL DEFAULT false,
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT study_topics_scope_owner_check CHECK (
        (scope = 'base' AND campus_id IS NULL AND user_id IS NULL) OR
        (scope = 'college' AND campus_id IS NOT NULL AND user_id IS NULL) OR
        (scope = 'student' AND campus_id IS NULL AND user_id IS NOT NULL)
    ),
    CONSTRAINT study_topics_one_subject_check CHECK (subject_id IS NULL OR custom_subject_id IS NULL),
    CONSTRAINT study_topics_grouping_check CHECK (
        subject_id IS NOT NULL OR custom_subject_id IS NOT NULL OR track IS NOT NULL
    )
);

CREATE INDEX idx_study_topics_campus ON public.study_topics (campus_id);
CREATE INDEX idx_study_topics_user ON public.study_topics (user_id);
CREATE INDEX idx_study_topics_subject ON public.study_topics (subject_id);
CREATE INDEX idx_study_topics_custom_subject ON public.study_topics (custom_subject_id);
CREATE INDEX idx_study_topics_active_base ON public.study_topics (sort_order)
    WHERE scope = 'base' AND is_active;

CREATE TRIGGER study_topics_set_updated_at
    BEFORE UPDATE ON public.study_topics
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

COMMENT ON COLUMN public.study_topics.target_week IS
    'Week of the track, counted from student_tracks.started_on: week 1 starts on started_on, week n on started_on + 7 * (n - 1).';

-- At most 500 student topics per user. An AFTER row trigger, so RLS WITH CHECK
-- has already accepted the row and a student cannot probe another student's
-- count. The row itself, and every row of the same INSERT, is already in the
-- table when this runs, so the count includes them and the limit is "more than
-- 500". The per-user advisory lock makes concurrent inserts for one user take
-- turns, and the count runs after the lock is held, so it sees every row a
-- previous holder committed. This relies on READ COMMITTED (the PostgREST
-- default), where each statement takes a fresh snapshot. SECURITY DEFINER so
-- the count is not narrowed by the caller's RLS.
CREATE OR REPLACE FUNCTION public.study_topics_enforce_student_limit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF NEW.scope <> 'student' THEN
        RETURN NULL;
    END IF;
    IF TG_OP = 'UPDATE' AND OLD.scope = 'student' AND OLD.user_id IS NOT DISTINCT FROM NEW.user_id THEN
        RETURN NULL;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('study_topics_student:' || NEW.user_id::text, 0));

    IF (SELECT count(*) FROM public.study_topics
        WHERE scope = 'student' AND user_id = NEW.user_id) > 500 THEN
        RAISE EXCEPTION 'Too many own study topics for this student' USING ERRCODE = '54000';
    END IF;

    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.study_topics_enforce_student_limit() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER study_topics_student_limit
    AFTER INSERT OR UPDATE OF scope, user_id ON public.study_topics
    FOR EACH ROW EXECUTE FUNCTION public.study_topics_enforce_student_limit();

ALTER TABLE public.study_topics ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.study_topics FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.study_topics TO authenticated;

CREATE POLICY study_topics_select ON public.study_topics
    FOR SELECT TO authenticated
    USING (
        (scope = 'base' AND is_active)
        OR (scope = 'college' AND is_active AND campus_id = (
            SELECT u.campus_id FROM public.users u WHERE u.id = (select auth.uid())
        ))
        OR (scope = 'student' AND user_id = (select auth.uid()))
    );

CREATE POLICY study_topics_insert ON public.study_topics
    FOR INSERT TO authenticated
    WITH CHECK (scope = 'student' AND user_id = (select auth.uid()));

CREATE POLICY study_topics_update ON public.study_topics
    FOR UPDATE TO authenticated
    USING (scope = 'student' AND user_id = (select auth.uid()))
    WITH CHECK (scope = 'student' AND user_id = (select auth.uid()));

CREATE POLICY study_topics_delete ON public.study_topics
    FOR DELETE TO authenticated
    USING (scope = 'student' AND user_id = (select auth.uid()));

-- 2. study_topic_prereqs. The EXISTS below runs under the caller's own
-- study_topics policy, so "readable" has a single definition. The same is true
-- for study_resources and study_progress.
CREATE TABLE public.study_topic_prereqs (
    topic_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    prereq_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    PRIMARY KEY (topic_id, prereq_id),
    CONSTRAINT study_topic_prereqs_no_self_check CHECK (topic_id <> prereq_id)
);

CREATE INDEX idx_study_topic_prereqs_prereq ON public.study_topic_prereqs (prereq_id);

ALTER TABLE public.study_topic_prereqs ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.study_topic_prereqs FROM anon, authenticated;
GRANT SELECT ON TABLE public.study_topic_prereqs TO authenticated;

CREATE POLICY study_topic_prereqs_select ON public.study_topic_prereqs
    FOR SELECT TO authenticated
    USING (EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = topic_id));

-- 3. study_resources
CREATE TABLE public.study_resources (
    id uuid DEFAULT gen_random_uuid() NOT NULL PRIMARY KEY,
    study_topic_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    title text NOT NULL CHECK (btrim(title) <> ''),
    url text NOT NULL CHECK (url ~ '^https://[^[:space:]]+$'),
    kind text NOT NULL CHECK (kind IN ('primary', 'backup')),
    source text,
    checked_at timestamptz,
    is_active boolean NOT NULL DEFAULT true
);

CREATE INDEX idx_study_resources_topic ON public.study_resources (study_topic_id);

ALTER TABLE public.study_resources ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.study_resources FROM anon, authenticated;
GRANT SELECT ON TABLE public.study_resources TO authenticated;

CREATE POLICY study_resources_select ON public.study_resources
    FOR SELECT TO authenticated
    USING (is_active AND EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id));

-- 4. study_progress
CREATE TABLE public.study_progress (
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    study_topic_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    status text NOT NULL DEFAULT 'todo' CHECK (status IN ('todo', 'in_progress', 'done', 'skipped')),
    -- At most the topic's counter_total (0 without one): see the SP001 triggers.
    counter_done integer NOT NULL DEFAULT 0 CHECK (counter_done >= 0),
    target_date date,
    proof_url text CHECK (proof_url ~ '^https://[^[:space:]]+$' AND char_length(proof_url) <= 2000),
    proof_note text CHECK (char_length(proof_note) <= 1000),
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    PRIMARY KEY (user_id, study_topic_id)
);

-- user_id is covered by the primary key.
CREATE INDEX idx_study_progress_topic ON public.study_progress (study_topic_id);

CREATE TRIGGER study_progress_set_updated_at
    BEFORE UPDATE ON public.study_progress
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.study_progress ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.study_progress FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.study_progress TO authenticated;

CREATE POLICY study_progress_select ON public.study_progress
    FOR SELECT TO authenticated
    USING (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id)
    );

CREATE POLICY study_progress_insert ON public.study_progress
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id)
    );

CREATE POLICY study_progress_update ON public.study_progress
    FOR UPDATE TO authenticated
    USING (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id)
    )
    WITH CHECK (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id)
    );

CREATE POLICY study_progress_delete ON public.study_progress
    FOR DELETE TO authenticated
    USING (
        user_id = (select auth.uid())
        AND EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id)
    );

-- counter_done never exceeds the topic's counter_total (0 when it has none).
-- An AFTER row trigger, so RLS WITH CHECK rejects progress on an unreadable
-- topic before this can say anything about its counter_total. The topic row
-- is locked FOR SHARE, which waits for, and blocks, a concurrent change of
-- counter_total, so the two checks below cannot both pass against stale
-- values. It must stay SECURITY DEFINER: as the invoker, FOR SHARE would also
-- apply the study_topics UPDATE policy, base and college topics would not be
-- found, and the rule would be skipped for them.
CREATE OR REPLACE FUNCTION public.study_progress_check_counter()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_total integer;
BEGIN
    SELECT counter_total INTO v_total
    FROM public.study_topics WHERE id = NEW.study_topic_id
    FOR SHARE;

    -- A missing topic is left to the foreign key.
    IF FOUND AND NEW.counter_done > COALESCE(v_total, 0) THEN
        RAISE EXCEPTION 'counter_done is above the topic''s counter_total' USING ERRCODE = 'SP001';
    END IF;

    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.study_progress_check_counter() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER study_progress_check_counter
    AFTER INSERT OR UPDATE OF counter_done, study_topic_id ON public.study_progress
    FOR EACH ROW EXECUTE FUNCTION public.study_progress_check_counter();

-- The same rule from the topic side: counter_total cannot drop below any
-- student's counter_done.
CREATE OR REPLACE FUNCTION public.study_topics_check_counter()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM public.study_progress
               WHERE study_topic_id = NEW.id AND counter_done > COALESCE(NEW.counter_total, 0)) THEN
        RAISE EXCEPTION 'counter_total % is below a student''s counter_done', COALESCE(NEW.counter_total, 0)
            USING ERRCODE = 'SP001';
    END IF;

    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.study_topics_check_counter() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER study_topics_check_counter
    BEFORE UPDATE OF counter_total ON public.study_topics
    FOR EACH ROW
    WHEN (COALESCE(NEW.counter_total, 0) < COALESCE(OLD.counter_total, 0))
    EXECUTE FUNCTION public.study_topics_check_counter();

-- 4b. study_progress_events: append-only history of study_progress.
--
-- One row per INSERT of a study_progress row (old_status NULL, counter_delta =
-- counter_done), and per UPDATE that changes status or counter_done. An UPDATE
-- that moves a row to another topic or user is recorded like an INSERT for the
-- new key. Deleting a study_progress row writes nothing. Rows are removed
-- only with their user or topic (ON DELETE CASCADE).
--
-- No API role may INSERT, UPDATE or DELETE here, service_role included; the
-- trigger function below is the only writer. A trigger also refuses UPDATE
-- and DELETE outside a cascade for every role (SP002).
CREATE TABLE public.study_progress_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    study_topic_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    old_status text,
    new_status text NOT NULL,
    counter_delta integer NOT NULL,
    created_at timestamptz DEFAULT now() NOT NULL
);

-- user_id is covered by the first index.
CREATE INDEX idx_study_progress_events_user_created ON public.study_progress_events (user_id, created_at);
CREATE INDEX idx_study_progress_events_topic ON public.study_progress_events (study_topic_id);

ALTER TABLE public.study_progress_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.study_progress_events FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.study_progress_events TO authenticated, service_role;

CREATE POLICY study_progress_events_select ON public.study_progress_events
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE OR REPLACE FUNCTION public.study_progress_log_event()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_new_key boolean := TG_OP = 'INSERT'
        OR OLD.user_id IS DISTINCT FROM NEW.user_id
        OR OLD.study_topic_id IS DISTINCT FROM NEW.study_topic_id;
BEGIN
    IF NOT v_new_key
       AND OLD.status IS NOT DISTINCT FROM NEW.status
       AND OLD.counter_done IS NOT DISTINCT FROM NEW.counter_done THEN
        RETURN NULL;
    END IF;

    INSERT INTO public.study_progress_events (user_id, study_topic_id, old_status, new_status, counter_delta)
    VALUES (
        NEW.user_id,
        NEW.study_topic_id,
        CASE WHEN v_new_key THEN NULL ELSE OLD.status END,
        NEW.status,
        NEW.counter_done - CASE WHEN v_new_key THEN 0 ELSE OLD.counter_done END
    );

    RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.study_progress_log_event() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER study_progress_log_event
    AFTER INSERT OR UPDATE ON public.study_progress
    FOR EACH ROW EXECUTE FUNCTION public.study_progress_log_event();

-- Foreign-key cascades run inside the RI trigger, so pg_trigger_depth() is
-- above 1 for them and exactly 1 for a statement run directly.
CREATE OR REPLACE FUNCTION public.study_progress_events_append_only()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
    IF TG_OP = 'DELETE' AND pg_trigger_depth() > 1 THEN
        RETURN OLD;
    END IF;
    RAISE EXCEPTION 'study_progress_events is append-only' USING ERRCODE = 'SP002';
END;
$$;

REVOKE ALL ON FUNCTION public.study_progress_events_append_only() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER study_progress_events_append_only
    BEFORE UPDATE OR DELETE ON public.study_progress_events
    FOR EACH ROW EXECUTE FUNCTION public.study_progress_events_append_only();

-- 4c. student_tracks: when a student started (or paused) a track. target_week
-- on that track's topics counts from started_on; see the header.
CREATE TABLE public.student_tracks (
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    track text NOT NULL CHECK (btrim(track) <> ''),
    started_on date NOT NULL,
    paused_at timestamptz,
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    PRIMARY KEY (user_id, track)
);

COMMENT ON COLUMN public.student_tracks.started_on IS
    'First day of week 1 of this track for this student; study_topics.target_week counts from here.';

CREATE TRIGGER student_tracks_set_updated_at
    BEFORE UPDATE ON public.student_tracks
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_tracks ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_tracks FROM anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_tracks TO authenticated;

CREATE POLICY student_tracks_select ON public.student_tracks
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY student_tracks_insert ON public.student_tracks
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_tracks_update ON public.student_tracks
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));

CREATE POLICY student_tracks_delete ON public.student_tracks
    FOR DELETE TO authenticated
    USING (user_id = (select auth.uid()));

-- 5. tasks
ALTER TABLE public.tasks
    ADD COLUMN study_topic_id uuid REFERENCES public.study_topics(id) ON DELETE SET NULL,
    ADD COLUMN origin text NOT NULL DEFAULT 'student' CHECK (origin IN ('student', 'nova'));

CREATE INDEX idx_tasks_study_topic ON public.tasks (study_topic_id);

-- No backfill: every task that exists before this migration stays 'student'.
-- why_log_id records who last changed a task, not who created it, so it cannot
-- tell a Nova task from a student task that Nova later touched.

-- 6. apply_study_plan RPC (service_role only; the backend passes p_user_id
-- after verifying the caller).
--
-- p_tasks is a JSON array of objects:
--   id (uuid), planned_for (date within p_today..p_until), title, topic,
--   timer_seconds, and optionally priority (default 1), reason,
--   user_subject_id, study_topic_id.
-- It is the whole plan for tomorrow..p_until: pending nova tasks in that span
-- that are not listed are dropped. An empty array would drop all of them, so it
-- is refused unless p_allow_empty is true.
--
-- Per listed id:
--   not in tasks                    inserted with origin 'nova'
--   pending nova, planned today     left exactly as it is
--   pending nova, overdue           moved to the new date, reschedule_count + 1
--   pending nova, future            updated if any plan field differs
--   done nova (the user's own)      left as it is, reported under "skipped"
--   student / other user / missed / dropped   error, nothing is applied
--
-- Unlisted overdue pending nova tasks stay pending until more than 7 days old
-- (complete_task accepts a start time up to 7 days back), then become missed.
--
-- Error codes:
--   22004  a required argument or task field is null / empty
--   22003  timer_seconds / priority out of range; timer_seconds below the
--          focus floor GREATEST(60, nova_config.focus_min_duration_seconds)
--   22023  p_today more than 1 day from the server date; range over 14 days or
--          reversed; p_tasks not an array, or empty without p_allow_empty;
--          planned_for outside the range; duplicate task id
--   54000  more than 100 tasks
--   42501  unknown user; why_log / subject / study topic not the user's; task id
--          belongs to another user or to a student task
--   TK002 / TK003  task id is already missed / dropped
CREATE OR REPLACE FUNCTION public.apply_study_plan(
    p_user_id uuid,
    p_today date,
    p_until date,
    p_tasks jsonb,
    p_why_log_id uuid,
    p_allow_empty boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_campus_id uuid;
    v_start_day integer;
    v_min_seconds integer;
    v_item jsonb;
    v_id uuid;
    v_planned_for date;
    v_title text;
    v_topic text;
    v_reason text;
    v_timer_seconds integer;
    v_priority integer;
    v_user_subject_id uuid;
    v_study_topic_id uuid;
    v_week_start date;
    v_task public.tasks;
    v_exists boolean;
    v_ids uuid[] := '{}';
    v_added uuid[] := '{}';
    v_updated uuid[] := '{}';
    v_dropped uuid[] := '{}';
    v_missed uuid[] := '{}';
    v_skipped uuid[] := '{}';
BEGIN
    IF p_user_id IS NULL OR p_today IS NULL OR p_until IS NULL
       OR p_tasks IS NULL OR p_why_log_id IS NULL THEN
        RAISE EXCEPTION 'All arguments are required' USING ERRCODE = '22004';
    END IF;

    -- p_today is device-local, so it can be a day either side of the server.
    IF p_today < CURRENT_DATE - 1 OR p_today > CURRENT_DATE + 1 THEN
        RAISE EXCEPTION 'p_today % is more than 1 day from the server date', p_today
            USING ERRCODE = '22023';
    END IF;

    -- Both ends are included: at most 14 calendar days.
    IF p_until < p_today OR p_until - p_today > 13 THEN
        RAISE EXCEPTION 'Invalid plan range % to %', p_today, p_until USING ERRCODE = '22023';
    END IF;

    IF jsonb_typeof(p_tasks) <> 'array' THEN
        RAISE EXCEPTION 'p_tasks must be an array' USING ERRCODE = '22023';
    END IF;

    IF jsonb_array_length(p_tasks) > 100 THEN
        RAISE EXCEPTION 'Too many tasks: %', jsonb_array_length(p_tasks) USING ERRCODE = '54000';
    END IF;

    -- Guards against a failed generation being read as "plan nothing".
    IF jsonb_array_length(p_tasks) = 0 AND p_allow_empty IS NOT TRUE THEN
        RAISE EXCEPTION 'p_tasks is empty and p_allow_empty is not set' USING ERRCODE = '22023';
    END IF;

    -- One plan application per user at a time.
    PERFORM pg_advisory_xact_lock(hashtextextended('apply_study_plan:' || p_user_id::text, 0));

    SELECT campus_id INTO v_campus_id FROM public.users WHERE id = p_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'User not found' USING ERRCODE = '42501';
    END IF;

    PERFORM 1 FROM public.nova_why_log WHERE id = p_why_log_id AND user_id = p_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'why_log not found or unauthorized' USING ERRCODE = '42501';
    END IF;

    -- Focus floor and week start day: same lookups as add_task (see
    -- 20261221100000_add_task_rpc.sql for the rules).
    SELECT CASE WHEN (value #>> '{}') ~ '^[0-9]{1,9}$'
                THEN (value #>> '{}')::integer END
    INTO v_min_seconds
    FROM public.nova_config
    WHERE key = 'focus_min_duration_seconds'
      AND (user_id = p_user_id OR user_id IS NULL)
    ORDER BY user_id DESC NULLS LAST
    LIMIT 1;

    v_min_seconds := GREATEST(60, COALESCE(v_min_seconds, 0));

    SELECT CASE
             WHEN jsonb_typeof(value) = 'number' AND (value #>> '{}') ~ '^[1-7]$'
               THEN (value #>> '{}')::integer
             WHEN jsonb_typeof(value) = 'string' AND (value #>> '{}') ~ '^\+?0*[1-7]$'
               THEN (value #>> '{}')::integer
           END
    INTO v_start_day
    FROM public.nova_config
    WHERE key = 'week_start_day'
      AND (user_id = p_user_id OR user_id IS NULL)
    ORDER BY user_id DESC NULLS LAST
    LIMIT 1;

    v_start_day := COALESCE(v_start_day, 7);

    FOR v_item IN SELECT value FROM jsonb_array_elements(p_tasks)
    LOOP
        v_id := (v_item ->> 'id')::uuid;
        v_planned_for := (v_item ->> 'planned_for')::date;
        v_title := btrim(v_item ->> 'title');
        v_topic := btrim(v_item ->> 'topic');
        v_reason := COALESCE(NULLIF(btrim(v_item ->> 'reason'), ''), 'Planned by Nova');
        v_timer_seconds := (v_item ->> 'timer_seconds')::integer;
        v_priority := COALESCE((v_item ->> 'priority')::integer, 1);
        v_user_subject_id := (v_item ->> 'user_subject_id')::uuid;
        v_study_topic_id := (v_item ->> 'study_topic_id')::uuid;

        IF v_id IS NULL OR v_planned_for IS NULL OR v_timer_seconds IS NULL
           OR v_title IS NULL OR v_title = '' OR v_topic IS NULL OR v_topic = '' THEN
            RAISE EXCEPTION 'Task is missing id, planned_for, title, topic or timer_seconds'
                USING ERRCODE = '22004';
        END IF;

        IF v_planned_for < p_today OR v_planned_for > p_until THEN
            RAISE EXCEPTION 'planned_for % is outside the plan range', v_planned_for
                USING ERRCODE = '22023';
        END IF;

        IF v_id = ANY (v_ids) THEN
            RAISE EXCEPTION 'Duplicate task id %', v_id USING ERRCODE = '22023';
        END IF;
        v_ids := v_ids || v_id;

        -- Locked so a concurrent complete_task cannot finish the row between
        -- the status check and the update.
        SELECT * INTO v_task FROM public.tasks WHERE id = v_id FOR UPDATE;
        v_exists := FOUND;

        IF v_exists THEN
            IF v_task.user_id <> p_user_id OR v_task.origin <> 'nova' THEN
                RAISE EXCEPTION 'Task id % is already in use', v_id USING ERRCODE = '42501';
            END IF;

            -- The student may finish a task while the plan is being built;
            -- that must not fail the rest of it.
            IF v_task.status = 'done' THEN
                v_skipped := v_skipped || v_id;
                CONTINUE;
            END IF;

            IF v_task.status = 'missed' THEN
                RAISE EXCEPTION 'Task % was missed', v_id USING ERRCODE = 'TK002';
            ELSIF v_task.status = 'dropped' THEN
                RAISE EXCEPTION 'Task % was dropped', v_id USING ERRCODE = 'TK003';
            END IF;

            -- Today's plan is frozen.
            CONTINUE WHEN v_task.planned_for = p_today;

            CONTINUE WHEN (v_task.planned_for, v_task.title, v_task.topic, v_task.timer_seconds,
                           v_task.priority, v_task.reason, v_task.user_subject_id, v_task.study_topic_id)
                IS NOT DISTINCT FROM
                          (v_planned_for, v_title, v_topic, v_timer_seconds,
                           v_priority, v_reason, v_user_subject_id, v_study_topic_id);
        END IF;

        -- Everything from here on writes the row.
        IF v_timer_seconds < v_min_seconds OR v_timer_seconds > 86400 THEN
            RAISE EXCEPTION 'Invalid timer_seconds: % (minimum %)', v_timer_seconds, v_min_seconds
                USING ERRCODE = '22003';
        END IF;

        IF v_priority < 1 THEN
            RAISE EXCEPTION 'Invalid priority: %', v_priority USING ERRCODE = '22003';
        END IF;

        IF v_user_subject_id IS NOT NULL THEN
            PERFORM 1 FROM public.user_subjects
            WHERE id = v_user_subject_id AND user_id = p_user_id;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Subject not found or unauthorized' USING ERRCODE = '42501';
            END IF;
        END IF;

        -- RLS does not apply to this function's owner, so this repeats the
        -- study_topics_select rule for p_user_id.
        IF v_study_topic_id IS NOT NULL THEN
            PERFORM 1 FROM public.study_topics
            WHERE id = v_study_topic_id
              AND ((scope = 'base' AND is_active)
                   OR (scope = 'college' AND is_active AND campus_id = v_campus_id)
                   OR (scope = 'student' AND user_id = p_user_id));

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Study topic not found or unauthorized' USING ERRCODE = '42501';
            END IF;
        END IF;

        v_week_start := v_planned_for
            - (((EXTRACT(ISODOW FROM v_planned_for)::integer - v_start_day) % 7 + 7) % 7);

        IF v_exists THEN
            UPDATE public.tasks
            SET week_start = v_week_start,
                planned_for = v_planned_for,
                title = v_title,
                topic = v_topic,
                timer_seconds = v_timer_seconds,
                priority = v_priority,
                reason = v_reason,
                user_subject_id = v_user_subject_id,
                study_topic_id = v_study_topic_id,
                why_log_id = p_why_log_id,
                reschedule_count = reschedule_count
                    + CASE WHEN v_task.planned_for < p_today THEN 1 ELSE 0 END
            WHERE id = v_id;

            v_updated := v_updated || v_id;
        ELSE
            INSERT INTO public.tasks (
                id, user_id, week_start, planned_for, user_subject_id, study_topic_id,
                topic, title, timer_seconds, priority, reason, why_log_id, origin
            ) VALUES (
                v_id, p_user_id, v_week_start, v_planned_for, v_user_subject_id, v_study_topic_id,
                v_topic, v_title, v_timer_seconds, v_priority, v_reason, p_why_log_id, 'nova'
            )
            ON CONFLICT (id) DO NOTHING;

            -- Someone else took the id after the SELECT above.
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Task id % is already in use', v_id USING ERRCODE = '42501';
            END IF;

            v_added := v_added || v_id;
        END IF;
    END LOOP;

    -- Drop what the new plan no longer contains, from tomorrow on.
    WITH changed AS (
        UPDATE public.tasks
        SET status = 'dropped', why_log_id = p_why_log_id
        WHERE user_id = p_user_id
          AND origin = 'nova'
          AND status = 'pending'
          AND planned_for > p_today
          AND planned_for <= p_until
          AND id <> ALL (v_ids)
        RETURNING id
    )
    SELECT COALESCE(array_agg(id), '{}') INTO v_dropped FROM changed;

    -- Age is measured from the earlier of the device and server dates, so a
    -- device that is a day ahead cannot mark a task missed early.
    WITH changed AS (
        UPDATE public.tasks
        SET status = 'missed', why_log_id = p_why_log_id
        WHERE user_id = p_user_id
          AND origin = 'nova'
          AND status = 'pending'
          AND planned_for < LEAST(p_today, CURRENT_DATE) - 7
          AND id <> ALL (v_ids)
        RETURNING id
    )
    SELECT COALESCE(array_agg(id), '{}') INTO v_missed FROM changed;

    RETURN jsonb_build_object(
        'added', cardinality(v_added), 'added_ids', to_jsonb(v_added),
        'updated', cardinality(v_updated), 'updated_ids', to_jsonb(v_updated),
        'dropped', cardinality(v_dropped), 'dropped_ids', to_jsonb(v_dropped),
        'missed', cardinality(v_missed), 'missed_ids', to_jsonb(v_missed),
        'skipped', cardinality(v_skipped), 'skipped_ids', to_jsonb(v_skipped)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.apply_study_plan(uuid, date, date, jsonb, uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.apply_study_plan(uuid, date, date, jsonb, uuid, boolean) TO service_role;
