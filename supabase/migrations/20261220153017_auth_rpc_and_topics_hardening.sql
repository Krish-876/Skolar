-- Auth hardening: RPC identity, EXECUTE grants, topics RLS, search_path.
-- Supersedes supabase/migrations/20260901030000_secure_rpc_auth_verification.sql
-- from PR #91 (never applied, and older than the latest applied migration).
-- Apply only after the PR is merged: supabase db push
--
-- Compatible with the current Flutter app: it already passes the signed-in
-- user's own id to handle_vote, and nothing in lib/ calls get_nova_triggers
-- or writes to topics.

-- 1. handle_vote: identity comes from auth.uid(), never from the argument.
--    Signature is unchanged so existing callers keep working.
CREATE OR REPLACE FUNCTION public.handle_vote(
  p_post_id uuid,
  p_user_id uuid,
  p_vote smallint
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  existing_vote smallint;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  IF p_user_id IS NOT NULL AND p_user_id <> v_uid THEN
    RAISE EXCEPTION 'Cannot vote on behalf of another user' USING ERRCODE = '42501';
  END IF;

  IF p_vote NOT IN (-1, 1) THEN
    RAISE EXCEPTION 'Invalid vote value: must be 1 or -1' USING ERRCODE = '22023';
  END IF;

  SELECT vote INTO existing_vote
  FROM post_votes
  WHERE user_id = v_uid AND post_id = p_post_id
  FOR UPDATE;

  IF NOT FOUND THEN
    INSERT INTO post_votes (user_id, post_id, vote)
    VALUES (v_uid, p_post_id, p_vote);

    IF p_vote = 1 THEN
      UPDATE published_tests SET upvotes = upvotes + 1 WHERE id = p_post_id;
    ELSE
      UPDATE published_tests SET downvotes = downvotes + 1 WHERE id = p_post_id;
    END IF;

  ELSIF existing_vote = p_vote THEN
    DELETE FROM post_votes
    WHERE user_id = v_uid AND post_id = p_post_id;

    IF p_vote = 1 THEN
      UPDATE published_tests SET upvotes = GREATEST(upvotes - 1, 0) WHERE id = p_post_id;
    ELSE
      UPDATE published_tests SET downvotes = GREATEST(downvotes - 1, 0) WHERE id = p_post_id;
    END IF;

  ELSE
    UPDATE post_votes SET vote = p_vote
    WHERE user_id = v_uid AND post_id = p_post_id;

    IF p_vote = 1 THEN
      UPDATE published_tests
      SET upvotes = upvotes + 1,
          downvotes = GREATEST(downvotes - 1, 0)
      WHERE id = p_post_id;
    ELSE
      UPDATE published_tests
      SET downvotes = downvotes + 1,
          upvotes = GREATEST(upvotes - 1, 0)
      WHERE id = p_post_id;
    END IF;
  END IF;
END;
$$;

-- 2. EXECUTE grants: no anonymous callers.
REVOKE ALL ON FUNCTION public.handle_vote(uuid, uuid, smallint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.handle_vote(uuid, uuid, smallint) TO authenticated;

-- Both overloads already reject auth.uid() IS NULL; this also stops anon
-- from reaching them at all.
REVOKE ALL ON FUNCTION public.save_onboarding_seed_context(
  text, text, text, text, text[], jsonb
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_onboarding_seed_context(
  text, text, text, text, text[], jsonb
) TO authenticated;

REVOKE ALL ON FUNCTION public.save_onboarding_seed_context(
  text, text, text, text, text[], jsonb,
  text, text, text, text, text, text, smallint, smallint, text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_onboarding_seed_context(
  text, text, text, text, text[], jsonb,
  text, text, text, text, text, text, smallint, smallint, text
) TO authenticated;

-- get_nova_triggers takes a caller-supplied user id and is only called by the
-- backend, which uses the service-role key after verifying the user. Restrict
-- it to service_role; the body is unchanged.
REVOKE ALL ON FUNCTION public.get_nova_triggers(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_nova_triggers(uuid) TO service_role;

-- 3. Fixed search_path on functions flagged by the Supabase linter.
ALTER FUNCTION public.get_nova_triggers(uuid) SET search_path = public, pg_temp;
ALTER FUNCTION public.set_updated_at() SET search_path = public, pg_temp;
ALTER FUNCTION public.save_onboarding_seed_context(
  text, text, text, text, text[], jsonb
) SET search_path = public, pg_temp;

-- 4. topics: RLS was disabled, so anyone with the anon key could write to it.
--    Reads stay open as before; writes go through the backend (service role).
ALTER TABLE public.topics ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS topics_read_all ON public.topics;
CREATE POLICY topics_read_all ON public.topics
  FOR SELECT TO anon, authenticated USING (true);

REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON TABLE public.topics FROM anon, authenticated;
GRANT SELECT ON TABLE public.topics TO anon, authenticated;

-- Not changed here (needs app changes first, see PR description):
--   custom_subjects / subjects write policies (Flutter writes them directly)
--   "dev read all" policies on questions and published_tests
--   public 'handouts' storage bucket
--
-- Post-push verification (read-only):
--   select proname, proacl from pg_proc
--     where proname in ('handle_vote','get_nova_triggers','save_onboarding_seed_context');
--   select relrowsecurity from pg_class where oid = 'public.topics'::regclass;