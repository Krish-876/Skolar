-- RLS performance pass: auth_rls_initplan + HNSW index for questions.embedding.
--
-- 1. Wrap auth.uid() / auth.role() in (select ...) so Postgres evaluates them
--    once per statement (InitPlan) instead of once per row. Semantics are
--    unchanged. ALTER POLICY is used so name, command and roles are preserved
--    exactly and there is no window with the policy missing. Only the
--    USING / WITH CHECK expressions are replaced; where the original had no
--    WITH CHECK clause none is added.
--
--    Already wrapped in earlier migrations (not touched): activity_log_select,
--    activity_log_insert, tasks_select.
--
--    NOT touched on purpose (reported separately in the PR):
--      * "multiple permissive policies" overlaps (users, published_tests,
--        questions). Every policy involved is rewritten below for initplan
--        only; none is dropped or merged.
--      * "dev read all questions" / "dev read all published_tests"
--        (USING (true), no auth call, so not an initplan finding).
--
-- 2. HNSW index for cosine search on public.questions.embedding. The
--    existing ivfflat index idx_questions_embedding is kept for now.
--
-- Policies changed (table: policy):
--   users:            "Users can insert own row", "Users can read own row",
--                     "Users can update own row", "users read own profile",
--                     "users update own profile", users_insert_own,
--                     users_select_own, users_update_own
--   ai_evaluations:   ai_evaluations_own
--   nova_capacity_log:own_capacity_only
--   career_units:     own_career_units_only
--   user_subject_exams: own_exam_dates_only
--   nova_history:     own_history_only
--   situation_flags:  own_situation_flags_only
--   staleness_tracker:own_staleness_only
--   standing_flags:   own_standing_flags_only
--   uploaded_pdfs:    pdfs_insert_own, pdfs_read_all (auth.role())
--   question_results: question_results_own
--   questions:        questions_read_all (auth.role()), questions_write_admin
--   published_tests:  "students insert own published tests",
--                     "students read own campus published tests",
--                     tests_insert_own, tests_read_all (auth.role())
--   test_attempts:    test_attempts_own
--   user_topic_weights: topic_weights_own
--   user_subjects:    user_subjects_own
--   post_votes:       "users can delete own votes", "users can insert own votes",
--                     "users can read own votes", "users can update own votes"
--   study_plans:      "users manage own plans"
--   nova_why_log:     "users read own why-log"
--   nova_config:      nova_config_select, nova_config_insert, nova_config_update
--   subject_match_log:"users read own subject match log"
--   nova_unconfirmed_proposals: "users read own proposals"

-- ---- users ----------------------------------------------------------------
ALTER POLICY "Users can insert own row" ON public.users
  WITH CHECK (((select auth.uid()) = id));
ALTER POLICY "Users can read own row" ON public.users
  USING (((select auth.uid()) = id));
ALTER POLICY "Users can update own row" ON public.users
  USING (((select auth.uid()) = id));
ALTER POLICY "users read own profile" ON public.users
  USING ((id = (select auth.uid())));
ALTER POLICY "users update own profile" ON public.users
  USING ((id = (select auth.uid())));
ALTER POLICY users_insert_own ON public.users
  WITH CHECK (((select auth.uid()) = id));
ALTER POLICY users_select_own ON public.users
  USING (((select auth.uid()) = id));
ALTER POLICY users_update_own ON public.users
  USING (((select auth.uid()) = id));

-- ---- simple owner policies (FOR ALL, USING only) ---------------------------
ALTER POLICY ai_evaluations_own ON public.ai_evaluations
  USING (((select auth.uid()) = user_id));
ALTER POLICY own_capacity_only ON public.nova_capacity_log
  USING ((user_id = (select auth.uid())));
ALTER POLICY own_career_units_only ON public.career_units
  USING ((user_id = (select auth.uid())));
ALTER POLICY own_history_only ON public.nova_history
  USING ((user_id = (select auth.uid())));
ALTER POLICY own_situation_flags_only ON public.situation_flags
  USING ((user_id = (select auth.uid())));
ALTER POLICY own_staleness_only ON public.staleness_tracker
  USING ((user_id = (select auth.uid())));
ALTER POLICY own_standing_flags_only ON public.standing_flags
  USING ((user_id = (select auth.uid())));
ALTER POLICY test_attempts_own ON public.test_attempts
  USING (((select auth.uid()) = user_id));
ALTER POLICY topic_weights_own ON public.user_topic_weights
  USING (((select auth.uid()) = user_id));
ALTER POLICY user_subjects_own ON public.user_subjects
  USING (((select auth.uid()) = user_id));

-- study_plans: FOR ALL with explicit USING and WITH CHECK
ALTER POLICY "users manage own plans" ON public.study_plans
  USING ((user_id = (select auth.uid())))
  WITH CHECK ((user_id = (select auth.uid())));

-- ---- subquery-based policies ----------------------------------------------
ALTER POLICY own_exam_dates_only ON public.user_subject_exams
  USING ((user_subject_id IN (
    SELECT user_subjects.id
      FROM public.user_subjects
     WHERE (user_subjects.user_id = (select auth.uid())))));

ALTER POLICY question_results_own ON public.question_results
  USING (((select auth.uid()) = (
    SELECT test_attempts.user_id
      FROM public.test_attempts
     WHERE (test_attempts.id = question_results.attempt_id))));

ALTER POLICY questions_write_admin ON public.questions
  USING (((select auth.uid()) IN (
    SELECT users.id
      FROM public.users
     WHERE (users.role = ANY (ARRAY['admin'::text, 'super_admin'::text])))));

-- ---- published_tests / uploaded_pdfs / questions --------------------------
ALTER POLICY "students insert own published tests" ON public.published_tests
  WITH CHECK ((published_by = (select auth.uid())));
ALTER POLICY "students read own campus published tests" ON public.published_tests
  USING ((college = (
    SELECT u.college
      FROM public.users u
     WHERE (u.id = (select auth.uid())))));
ALTER POLICY tests_insert_own ON public.published_tests
  WITH CHECK (((select auth.uid()) = published_by));
ALTER POLICY tests_read_all ON public.published_tests
  USING (((select auth.role()) = 'authenticated'::text));

ALTER POLICY pdfs_insert_own ON public.uploaded_pdfs
  WITH CHECK (((select auth.uid()) = uploaded_by));
ALTER POLICY pdfs_read_all ON public.uploaded_pdfs
  USING (((select auth.role()) = 'authenticated'::text));

ALTER POLICY questions_read_all ON public.questions
  USING (((select auth.role()) = 'authenticated'::text));

-- ---- post_votes ------------------------------------------------------------
ALTER POLICY "users can delete own votes" ON public.post_votes
  USING ((user_id = (select auth.uid())));
ALTER POLICY "users can insert own votes" ON public.post_votes
  WITH CHECK ((user_id = (select auth.uid())));
ALTER POLICY "users can read own votes" ON public.post_votes
  USING ((user_id = (select auth.uid())));
ALTER POLICY "users can update own votes" ON public.post_votes
  USING ((user_id = (select auth.uid())));

-- ---- Nova tables -----------------------------------------------------------
ALTER POLICY "users read own why-log" ON public.nova_why_log
  USING (user_id = (select auth.uid()));
ALTER POLICY nova_config_select ON public.nova_config
  USING (user_id = (select auth.uid()) OR user_id IS NULL);
ALTER POLICY nova_config_insert ON public.nova_config
  WITH CHECK (user_id = (select auth.uid()));
ALTER POLICY nova_config_update ON public.nova_config
  USING (user_id = (select auth.uid()))
  WITH CHECK (user_id = (select auth.uid()));
ALTER POLICY "users read own subject match log" ON public.subject_match_log
  USING (user_id = (select auth.uid()));
ALTER POLICY "users read own proposals" ON public.nova_unconfirmed_proposals
  USING (user_id = (select auth.uid()));

-- ---- HNSW index ------------------------------------------------------------
-- Plain CREATE INDEX: migrations run in a transaction, so CONCURRENTLY is not
-- available. This takes a SHARE lock on public.questions (blocks writes, not
-- reads) while it builds. Defaults (m=16, ef_construction=64) are used.
CREATE INDEX IF NOT EXISTS idx_questions_embedding_hnsw
  ON public.questions
  USING hnsw (embedding public.vector_cosine_ops);
-- idx_questions_embedding (ivfflat) is intentionally kept; drop in a later PR.
