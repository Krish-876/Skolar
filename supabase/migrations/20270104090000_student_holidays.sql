-- Holiday mode: a student pauses college study for a while, from the Profile
-- page. Kept apart from student_semesters: a holiday has nothing to do with
-- semester dates, and a semester break is still only "before starts_on".
--
-- student_holidays (one row per holiday; at most one open row per student)
--   started_on             the first holiday day (the student's date, see
--                          student_today()).
--   ended_on               null while the holiday is on. The day it was turned
--                          off: a normal day again, so the holiday covers
--                          started_on up to the day before ended_on. Always
--                          after started_on: a holiday turned off on the day it
--                          started is deleted, as if it never happened.
--   keep_prep              true: "Yes, keep prepping", only placement prep is
--                          planned; false: nothing is planned.
--   prep_minutes_per_week  the hours a week the student chose for prep, in
--                          minutes; set exactly when keep_prep is true.
--
-- student_holiday_exams (one row per exam the holiday affected when it started)
--   keep_prep              "Still prepare for this exam": true keeps the
--                          exam's prep planned during the holiday.
--   An exam with no row (added later) is the planner's choice; the app asks.
--
-- While a holiday is on, the planner plans no college subjects (except exams
-- kept above), pauses every non-placement weekly goal (all goals without
-- prep), and the streak neither grows nor breaks on holiday days. None of
-- that is stored here: goals and tasks are never changed, so everything
-- resumes as it was.
--
-- Writes go only through these SECURITY DEFINER functions, for the signed-in
-- student only, each using student_today() for the day:
--   start_holiday   turn holiday mode on, with the prep choice and the exam
--                   choices. A holiday turned off earlier today is reopened
--                   (with the new choices) instead of starting a second one.
--   end_holiday     turn it off today.
--
-- student_today() is split into student_day(timestamptz) so the day rule can
-- be tested at any instant. Its result does not change.
--
-- Error codes:
--   28000  not authenticated
--   22004  a required argument is null
--   22023  an argument is out of range
--   42501  an exam the student may not use, or no profile
--   HD001  holiday mode is already on
--   HD002  holiday mode is not on

-- ---------------------------------------------------------------------------
-- 1. The student's date at any instant
-- ---------------------------------------------------------------------------
-- Asia/Kolkata, as backend/nova/services/local_date.py: between 18:30 and
-- 24:00 UTC (midnight to 05:30 in India) this is already the next day.
CREATE FUNCTION public.student_day(p_at timestamptz) RETURNS date
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = public, pg_temp
AS $$ SELECT (p_at AT TIME ZONE 'Asia/Kolkata')::date $$;

GRANT EXECUTE ON FUNCTION public.student_day(timestamptz) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.student_today() RETURNS date
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$ SELECT public.student_day(now()) $$;

-- ---------------------------------------------------------------------------
-- 2. Tables
-- ---------------------------------------------------------------------------
CREATE TABLE public.student_holidays (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    started_on date NOT NULL,
    ended_on date,
    keep_prep boolean NOT NULL,
    prep_minutes_per_week integer,
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT student_holidays_dates_check
        CHECK (ended_on IS NULL OR ended_on > started_on),
    CONSTRAINT student_holidays_prep_check
        CHECK (CASE WHEN keep_prep
                    THEN prep_minutes_per_week IS NOT NULL
                         AND prep_minutes_per_week BETWEEN 30 AND 4200
                    ELSE prep_minutes_per_week IS NULL END)
);

COMMENT ON TABLE public.student_holidays IS
    'Holiday mode periods. The open row (ended_on null, at most one per student) is the current holiday; it covers started_on up to the day before ended_on. Written only through start_holiday and end_holiday.';

CREATE UNIQUE INDEX student_holidays_one_open_idx
    ON public.student_holidays (user_id) WHERE ended_on IS NULL;

CREATE INDEX student_holidays_user_started_idx
    ON public.student_holidays (user_id, started_on);

CREATE TRIGGER student_holidays_set_updated_at
    BEFORE UPDATE ON public.student_holidays
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.student_holiday_exams (
    holiday_id uuid NOT NULL REFERENCES public.student_holidays(id) ON DELETE CASCADE,
    exam_id uuid NOT NULL REFERENCES public.user_subject_exams(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    keep_prep boolean NOT NULL,
    PRIMARY KEY (holiday_id, exam_id)
);

COMMENT ON TABLE public.student_holiday_exams IS
    'Per holiday, the exams it affected and whether their prep stays planned ("Still prepare for this exam"). Written only through start_holiday.';

CREATE INDEX student_holiday_exams_exam_idx ON public.student_holiday_exams (exam_id);
CREATE INDEX student_holiday_exams_user_idx ON public.student_holiday_exams (user_id);

ALTER TABLE public.student_holidays ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.student_holiday_exams ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.student_holidays FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE public.student_holiday_exams FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.student_holidays TO authenticated, service_role;
GRANT SELECT ON TABLE public.student_holiday_exams TO authenticated, service_role;

CREATE POLICY student_holidays_select ON public.student_holidays
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

CREATE POLICY student_holiday_exams_select ON public.student_holiday_exams
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- 3. Helpers (internal)
-- ---------------------------------------------------------------------------
-- One writer at a time per student.
CREATE FUNCTION public.lock_student_holidays(p_user_id uuid) RETURNS void
LANGUAGE sql
SET search_path = public, pg_temp
AS $$ SELECT pg_advisory_xact_lock(hashtextextended('student_holidays:' || p_user_id::text, 0)) $$;

REVOKE ALL ON FUNCTION public.lock_student_holidays(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- A holiday as the functions return it, with its exam choices.
CREATE FUNCTION public.student_holiday_json(p_holiday_id uuid) RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
    SELECT jsonb_build_object(
        'id', h.id, 'started_on', h.started_on, 'ended_on', h.ended_on,
        'keep_prep', h.keep_prep, 'prep_minutes_per_week', h.prep_minutes_per_week,
        'exams', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('exam_id', e.exam_id, 'keep_prep', e.keep_prep)
                             ORDER BY e.exam_id)
              FROM public.student_holiday_exams e
             WHERE e.holiday_id = h.id), '[]'::jsonb))
      FROM public.student_holidays h
     WHERE h.id = p_holiday_id
$$;

REVOKE ALL ON FUNCTION public.student_holiday_json(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. start_holiday
-- ---------------------------------------------------------------------------
-- p_exams: a JSON array of {"exam_id": uuid, "keep_prep": boolean}, one per
-- affected exam (may be empty). Every exam must be one of the student's own,
-- listed once. Returns {"status": "started" | "reopened", "holiday": {...}}.
CREATE FUNCTION public.start_holiday(
    p_keep_prep boolean,
    p_prep_minutes_per_week integer DEFAULT NULL,
    p_exams jsonb DEFAULT '[]'::jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_today date := public.student_today();
    v_id uuid;
    v_status text;
    v_bad integer;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;
    IF p_keep_prep IS NULL OR p_exams IS NULL THEN
        RAISE EXCEPTION 'keep_prep and exams are required' USING ERRCODE = '22004';
    END IF;
    IF p_keep_prep AND p_prep_minutes_per_week IS NULL THEN
        RAISE EXCEPTION 'prep minutes are required when keeping prep' USING ERRCODE = '22004';
    END IF;
    IF p_keep_prep AND p_prep_minutes_per_week NOT BETWEEN 30 AND 4200 THEN
        RAISE EXCEPTION 'prep minutes must be 30 to 4200' USING ERRCODE = '22023';
    END IF;
    IF NOT p_keep_prep AND p_prep_minutes_per_week IS NOT NULL THEN
        RAISE EXCEPTION 'prep minutes are only for keeping prep' USING ERRCODE = '22023';
    END IF;
    IF jsonb_typeof(p_exams) <> 'array' THEN
        RAISE EXCEPTION 'exams must be an array' USING ERRCODE = '22023';
    END IF;
    IF EXISTS (
        SELECT 1 FROM jsonb_array_elements(p_exams) x
         WHERE jsonb_typeof(x) <> 'object'
            OR jsonb_typeof(x -> 'exam_id') IS DISTINCT FROM 'string'
            OR (x ->> 'exam_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
            OR jsonb_typeof(x -> 'keep_prep') IS DISTINCT FROM 'boolean'
    ) THEN
        RAISE EXCEPTION 'each exam needs an exam_id and keep_prep' USING ERRCODE = '22023';
    END IF;
    IF (SELECT count(*) <> count(DISTINCT (x ->> 'exam_id')::uuid)
          FROM jsonb_array_elements(p_exams) x) THEN
        RAISE EXCEPTION 'an exam is listed twice' USING ERRCODE = '22023';
    END IF;
    SELECT count(*) INTO v_bad
      FROM jsonb_array_elements(p_exams) x
     WHERE NOT EXISTS (
        SELECT 1 FROM public.user_subject_exams e
          JOIN public.user_subjects us ON us.id = e.user_subject_id
         WHERE e.id = (x ->> 'exam_id')::uuid AND us.user_id = v_uid);
    IF v_bad > 0 THEN
        RAISE EXCEPTION 'exam not found' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.users WHERE id = v_uid) THEN
        RAISE EXCEPTION 'Profile not found' USING ERRCODE = '42501';
    END IF;

    PERFORM public.lock_student_holidays(v_uid);

    IF EXISTS (SELECT 1 FROM public.student_holidays WHERE user_id = v_uid AND ended_on IS NULL) THEN
        RAISE EXCEPTION 'Holiday mode is already on' USING ERRCODE = 'HD001';
    END IF;

    -- Turned off earlier today: carry on with the same holiday.
    UPDATE public.student_holidays
       SET ended_on = NULL, keep_prep = p_keep_prep, prep_minutes_per_week = p_prep_minutes_per_week
     WHERE user_id = v_uid AND ended_on = v_today
    RETURNING id INTO v_id;

    IF v_id IS NOT NULL THEN
        v_status := 'reopened';
        DELETE FROM public.student_holiday_exams WHERE holiday_id = v_id;
    ELSE
        INSERT INTO public.student_holidays (user_id, started_on, keep_prep, prep_minutes_per_week)
        VALUES (v_uid, v_today, p_keep_prep, p_prep_minutes_per_week)
        RETURNING id INTO v_id;
        v_status := 'started';
    END IF;

    INSERT INTO public.student_holiday_exams (holiday_id, exam_id, user_id, keep_prep)
    SELECT v_id, (x ->> 'exam_id')::uuid, v_uid, (x ->> 'keep_prep')::boolean
      FROM jsonb_array_elements(p_exams) x;

    RETURN jsonb_build_object('status', v_status, 'holiday', public.student_holiday_json(v_id));
END
$$;

REVOKE ALL ON FUNCTION public.start_holiday(boolean, integer, jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.start_holiday(boolean, integer, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. end_holiday
-- ---------------------------------------------------------------------------
-- Today becomes a normal day. A holiday started today is deleted with its
-- exam choices. Returns {"status": "ended" | "removed", "holiday": {...} | null}.
CREATE FUNCTION public.end_holiday() RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_uid uuid := auth.uid();
    v_today date := public.student_today();
    v_open public.student_holidays%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
    END IF;

    PERFORM public.lock_student_holidays(v_uid);

    SELECT * INTO v_open FROM public.student_holidays
     WHERE user_id = v_uid AND ended_on IS NULL FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Holiday mode is not on' USING ERRCODE = 'HD002';
    END IF;

    IF v_open.started_on >= v_today THEN
        DELETE FROM public.student_holidays WHERE id = v_open.id;
        RETURN jsonb_build_object('status', 'removed', 'holiday', NULL);
    END IF;

    UPDATE public.student_holidays SET ended_on = v_today WHERE id = v_open.id;
    RETURN jsonb_build_object('status', 'ended', 'holiday', public.student_holiday_json(v_open.id));
END
$$;

REVOKE ALL ON FUNCTION public.end_holiday() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.end_holiday() TO authenticated;
