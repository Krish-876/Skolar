-- ============================================================
-- RLS own-rows test for the initplan rewrite
-- (20261221090000_rls_initplan_and_hnsw_index.sql).
--
-- HOW TO RUN (against a local/dev DB, never prod):
--   psql "$env:SUPABASE_DB_URL" -f scripts/test_rls_own_rows.sql
--
-- Creates two throwaway auth users + data inside a transaction and ROLLS
-- BACK. Fails (ON_ERROR_STOP) if any assertion does not hold.
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

-- Fixtures (as the connecting superuser/owner role)
INSERT INTO auth.users (id, instance_id, aud, role, email)
VALUES
  ('aaaaaaaa-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rls-a@example.test'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rls-b@example.test');

INSERT INTO public.users (id, email)
VALUES
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'rls-a@example.test'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', 'rls-b@example.test');

INSERT INTO public.career_units (user_id, name)
VALUES
  ('aaaaaaaa-0000-0000-0000-00000000000a', 'rls-unit-a'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', 'rls-unit-b');

-- 1. No policy may still call auth.uid()/auth.role() bare (per-row).
--    Deparsed wrapped form is "( SELECT auth.uid() AS uid)"; the schema prefix
--    is dropped when auth is on search_path, so match on uid()/role() only.
DO $$
DECLARE bad text;
BEGIN
  SELECT string_agg(tablename || '.' || policyname, ', ') INTO bad
  FROM pg_policies
  WHERE schemaname = 'public'
    AND (
      (SELECT count(*) FROM regexp_matches(coalesce(qual,'') || ' ' || coalesce(with_check,''), '(uid|role)\(\)', 'g'))
      <>
      (SELECT count(*) FROM regexp_matches(coalesce(qual,'') || ' ' || coalesce(with_check,''), 'SELECT (auth\.)?(uid|role)\(\)', 'g'))
    );
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'policies still evaluate auth.* per row: %', bad;
  END IF;
END $$;

-- 2. As user A: sees only own rows, cannot touch B's.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-00000000000a","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-00000000000a', true);  -- older/newer auth.uid() read one or the other

DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM public.users;
  IF n <> 1 THEN RAISE EXCEPTION 'A sees % users rows, expected 1', n; END IF;

  SELECT count(*) INTO n FROM public.career_units;
  IF n <> 1 THEN RAISE EXCEPTION 'A sees % career_units rows, expected 1', n; END IF;

  SELECT count(*) INTO n FROM public.career_units WHERE name = 'rls-unit-b';
  IF n <> 0 THEN RAISE EXCEPTION 'A can read B career unit'; END IF;

  UPDATE public.career_units SET name = 'hijack' WHERE name = 'rls-unit-b';
  GET DIAGNOSTICS n = ROW_COUNT;
  IF n <> 0 THEN RAISE EXCEPTION 'A updated B career unit'; END IF;

  BEGIN
    INSERT INTO public.career_units (user_id, name)
    VALUES ('bbbbbbbb-0000-0000-0000-00000000000b', 'forged');
    RAISE EXCEPTION 'A inserted a row for B';
  EXCEPTION WHEN insufficient_privilege THEN NULL;  -- WITH CHECK rejected (RLS)
  END;
END $$;

-- 3. Switch identity to B: symmetric check (proves the claim is re-read).
SELECT set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-00000000000b","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-00000000000b', true);  -- older/newer auth.uid() read one or the other

DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM public.career_units WHERE name = 'rls-unit-b';
  IF n <> 1 THEN RAISE EXCEPTION 'B cannot see own career unit'; END IF;
  SELECT count(*) INTO n FROM public.career_units WHERE name = 'rls-unit-a';
  IF n <> 0 THEN RAISE EXCEPTION 'B can read A career unit'; END IF;
  SELECT count(*) INTO n FROM public.users;
  IF n <> 1 THEN RAISE EXCEPTION 'B sees % users rows, expected 1', n; END IF;
END $$;

-- 4. No identity (anon-like): sees nothing.
SELECT set_config('request.jwt.claims', '{}', true),
       set_config('request.jwt.claim.sub', '', true);
DO $$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM public.career_units;
  IF n <> 0 THEN RAISE EXCEPTION 'unauthenticated sees % career_units', n; END IF;
END $$;

RESET ROLE;
SELECT 'rls own-rows: OK' AS result;
ROLLBACK;
