-- Stop signed-in users from writing to subjects / overwriting custom_subjects.
-- Custom subjects are now created through a SECURITY DEFINER RPC that only
-- inserts (never updates) and validates its inputs.

CREATE OR REPLACE FUNCTION public.get_or_create_custom_subject(
  p_institution_id uuid,
  p_course_code text,
  p_name text,
  p_credits smallint DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_code text := btrim(coalesce(p_course_code, ''));
  v_name text := btrim(coalesce(p_name, ''));
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
  END IF;

  IF v_code = '' OR v_name = '' THEN
    RAISE EXCEPTION 'Course code and name are required' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_code) > 32 THEN
    RAISE EXCEPTION 'Course code too long (max 32)' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_name) > 200 THEN
    RAISE EXCEPTION 'Name too long (max 200)' USING ERRCODE = '22023';
  END IF;
  IF p_credits IS NOT NULL AND (p_credits < 0 OR p_credits > 30) THEN
    RAISE EXCEPTION 'Credits must be between 0 and 30' USING ERRCODE = '22023';
  END IF;
  IF p_institution_id IS NULL
     OR NOT EXISTS (SELECT 1 FROM public.institutions WHERE id = p_institution_id) THEN
    RAISE EXCEPTION 'Institution does not exist' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.custom_subjects (institution_id, course_code, name, credits)
  VALUES (p_institution_id, v_code, v_name, p_credits)
  ON CONFLICT (institution_id, course_code) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    SELECT id INTO v_id
    FROM public.custom_subjects
    WHERE institution_id = p_institution_id AND course_code = v_code;
  END IF;

  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION public.get_or_create_custom_subject(uuid, text, text, smallint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_or_create_custom_subject(uuid, text, text, smallint) TO authenticated;

DROP POLICY IF EXISTS subjects_insert_auth ON public.subjects;
DROP POLICY IF EXISTS custom_subjects_insert_auth ON public.custom_subjects;
DROP POLICY IF EXISTS custom_subjects_update_auth ON public.custom_subjects;
