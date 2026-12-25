-- ============================================================
-- The programming and DSA tracks (20270101090000_programming_dsa_tracks.sql): new columns, the
-- 'practice' link kind and the seed.
--
-- HOW TO RUN (against a local/dev DB, never prod). The migration is run from inside this script,
-- twice, so pass its path. It works whether or not the migration was applied before:
--   psql "$SUPABASE_DB_URL" -v seed=supabase/migrations/20270101090000_programming_dsa_tracks.sql \
--        -f scripts/test_programming_dsa_tracks.sql
--
-- Everything runs inside one transaction that is ROLLED BACK, so the database is left as it was.
-- Fails (ON_ERROR_STOP) if any assertion does not hold.
-- ============================================================
\set ON_ERROR_STOP on

BEGIN;

CREATE FUNCTION pg_temp.expect_error(p_sql text, p_code text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE <> p_code THEN
            RAISE EXCEPTION 'expected %, got % (%) from: %', p_code, SQLSTATE, SQLERRM, p_sql;
        END IF;
        RETURN;
    END;
    RAISE EXCEPTION 'expected %, but succeeded: %', p_code, p_sql;
END $$;

CREATE FUNCTION pg_temp.ok(p_cond boolean, p_what text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF p_cond IS NOT TRUE THEN RAISE EXCEPTION 'assertion failed: %', p_what; END IF;
END $$;

-- Rows that are not this migration's, in the columns that existed before it, and every
-- student table the planner reads or the migration must not touch.
CREATE FUNCTION pg_temp.others() RETURNS text
LANGUAGE sql AS $$
    SELECT md5(concat_ws('#',
        (SELECT string_agg(concat_ws(',', t.id, t.scope, t.campus_id, t.user_id, t.subject_id,
            t.custom_subject_id, t.track, t.name, t.est_minutes, t.sort_order, t.target_week, t.exam_type,
            t.counter_total, t.is_optional, t.is_active, t.stage, t.updated_at), '|' ORDER BY t.id)
         FROM public.study_topics t WHERE t.track IS DISTINCT FROM 'programming' AND t.track IS DISTINCT FROM 'dsa'),
        (SELECT string_agg(concat_ws(',', r.id, r.study_topic_id, r.title, r.url, r.kind, r.source,
            r.checked_at, r.is_active), '|' ORDER BY r.id)
         FROM public.study_resources r
         WHERE r.study_topic_id NOT IN (SELECT id FROM public.study_topics WHERE track IN ('programming', 'dsa'))),
        (SELECT string_agg(p::text, '|' ORDER BY p.topic_id, p.prereq_id) FROM public.study_topic_prereqs p
         WHERE p.topic_id NOT IN (SELECT id FROM public.study_topics WHERE track IN ('programming', 'dsa'))),
        (SELECT string_agg(s::text, '|' ORDER BY s.user_id, s.track) FROM public.student_tracks s),
        (SELECT string_agg(k::text, '|' ORDER BY k.user_id, k.track) FROM public.student_knowledge k),
        (SELECT string_agg(g::text, '|' ORDER BY g.user_id, g.study_topic_id) FROM public.study_progress g),
        (SELECT string_agg(x::text, '|' ORDER BY x.id) FROM public.tasks x)
    ))
$$;

CREATE TEMP TABLE before_seed AS SELECT pg_temp.others() AS h;

-- ---- run the migration twice ---------------------------------------------------
\i :seed

CREATE FUNCTION pg_temp.ours() RETURNS text
LANGUAGE sql AS $$
    SELECT md5(concat_ws('#',
        (SELECT string_agg(t::text, '|' ORDER BY t.id) FROM public.study_topics t WHERE t.track IN ('programming', 'dsa')),
        (SELECT string_agg(p::text, '|' ORDER BY p.topic_id, p.prereq_id) FROM public.study_topic_prereqs p
         WHERE p.topic_id IN (SELECT id FROM public.study_topics WHERE track IN ('programming', 'dsa'))),
        (SELECT string_agg(r::text, '|' ORDER BY r.id) FROM public.study_resources r
         WHERE r.study_topic_id IN (SELECT id FROM public.study_topics WHERE track IN ('programming', 'dsa')))
    ))
$$;
CREATE TEMP TABLE after_first AS SELECT pg_temp.ours() AS h;

\i :seed

SELECT pg_temp.ok((SELECT h FROM after_first) = pg_temp.ours(), 'running the migration twice changes nothing');
SELECT pg_temp.ok((SELECT h FROM before_seed) = pg_temp.others(),
    'no other topic, link or prerequisite, and no student row, is changed');

-- ---- the schema ------------------------------------------------------------------
SELECT pg_temp.ok((SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'study_topics' AND column_name IN ('move_on_check', 'why_it_matters', 'how_deep', 'what_to_skip')
    AND is_nullable = 'YES' AND data_type = 'text') = 4, 'four nullable text columns on study_topics');
SELECT pg_temp.ok((SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public'
    AND table_name = 'study_resources' AND ((column_name = 'sort_order' AND is_nullable = 'NO' AND column_default = '0')
        OR (column_name = 'language' AND is_nullable = 'YES'))) = 2, 'sort_order and language on study_resources');
SELECT pg_temp.ok((SELECT count(*) FROM pg_constraint WHERE conrelid = 'public.study_resources'::regclass
    AND conname = 'study_resources_kind_check') = 1, 'one kind check');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_resources WHERE kind NOT IN ('primary', 'backup', 'practice')),
    'every link has a known kind');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_resources r JOIN public.study_topics t ON t.id = r.study_topic_id
    WHERE t.track IS DISTINCT FROM 'programming' AND t.track IS DISTINCT FROM 'dsa'
      AND (r.sort_order <> 0 OR r.language IS NOT NULL OR r.kind = 'practice')),
    'existing links keep sort_order 0, no language, and their kind');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_topics WHERE track IS DISTINCT FROM 'programming'
    AND track IS DISTINCT FROM 'dsa' AND (move_on_check IS NOT NULL OR why_it_matters IS NOT NULL
    OR how_deep IS NOT NULL OR what_to_skip IS NOT NULL)), 'existing topics keep the new columns empty');

-- ---- the seed ------------------------------------------------------------------
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track = 'programming') = 15, '15 programming topics');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track = 'dsa') = 34, '34 dsa topics');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track IN ('programming', 'dsa')
    AND scope = 'base' AND is_active AND campus_id IS NULL AND user_id IS NULL AND target_week IS NULL
    AND move_on_check IS NOT NULL AND why_it_matters IS NOT NULL AND how_deep IS NOT NULL
    AND what_to_skip IS NOT NULL AND counter_total > 0) = 49,
    'all base, active, without a week, with a check, three notes and a counter');
SELECT pg_temp.ok((SELECT count(*) FILTER (WHERE NOT is_optional) FROM public.study_topics WHERE track = 'programming') = 13
    AND (SELECT count(*) FILTER (WHERE NOT is_optional) FROM public.study_topics WHERE track = 'dsa') = 29,
    '13 and 29 must-have topics');
SELECT pg_temp.ok((SELECT sum(est_minutes) FILTER (WHERE NOT is_optional) FROM public.study_topics
    WHERE track IN ('programming', 'dsa')) = 6670, 'must-have total 6670 minutes');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track = 'dsa' AND stage = 'interview') = 6
    AND NOT EXISTS (SELECT 1 FROM public.study_topics WHERE track = 'programming' AND stage <> 'foundation'),
    'six dsa interview topics, programming all foundation');
SELECT pg_temp.ok((SELECT why_it_matters FROM public.study_topics WHERE id = 'b0a00000-0000-4000-8000-000000001011')
    LIKE 'C++ only.%', 'P11 is marked C++ only in its note');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topic_prereqs p JOIN public.study_topics t ON t.id = p.topic_id
    WHERE t.track IN ('programming', 'dsa')) = 80, '80 prerequisites');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_topic_prereqs p
    JOIN public.study_topics t ON t.id = p.topic_id JOIN public.study_topics f ON f.id = p.prereq_id
    WHERE t.track IN ('programming', 'dsa') AND (f.track NOT IN ('programming', 'dsa')
        OR (t.track = 'programming' AND f.track = 'dsa') OR (NOT t.is_optional AND f.is_optional))),
    'prerequisites stay in these tracks, programming never needs dsa, must-have never needs extra');
SELECT pg_temp.ok(NOT EXISTS (
    WITH RECURSIVE walk(start_id, at_id, depth) AS (
        SELECT p.topic_id, p.prereq_id, 1 FROM public.study_topic_prereqs p
        JOIN public.study_topics t ON t.id = p.topic_id WHERE t.track IN ('programming', 'dsa')
        UNION ALL
        SELECT w.start_id, p.prereq_id, w.depth + 1 FROM walk w
        JOIN public.study_topic_prereqs p ON p.topic_id = w.at_id WHERE w.depth < 60
    ) SELECT 1 FROM walk WHERE at_id = start_id OR depth >= 60), 'no prerequisite cycle');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_resources r JOIN public.study_topics t ON t.id = r.study_topic_id
    WHERE t.track IN ('programming', 'dsa')) = 208, '208 links');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics t WHERE t.track IN ('programming', 'dsa')
    AND (SELECT count(*) FROM public.study_resources r WHERE r.study_topic_id = t.id AND r.kind = 'primary') = 1) = 49,
    'exactly one primary link per topic');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_resources r JOIN public.study_topics t ON t.id = r.study_topic_id
    WHERE t.track IN ('programming', 'dsa') AND r.kind = 'practice'
    AND (SELECT count(*) FROM public.study_resources x WHERE x.study_topic_id = t.id AND x.kind = 'practice') > t.counter_total),
    'no topic has more practice links than its counter');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.study_resources r JOIN public.study_topics t ON t.id = r.study_topic_id
    WHERE t.track IN ('programming', 'dsa') AND (r.language IS DISTINCT FROM 'cpp') = (
        r.url LIKE 'https://www.learncpp.com/%' OR r.url LIKE 'https://en.cppreference.com/%'
        OR r.url LIKE 'https://www.hackerrank.com/%')),
    'exactly the C++-specific links have language cpp');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_tracks WHERE track IN ('programming', 'dsa'))
    AND NOT EXISTS (SELECT 1 FROM public.student_knowledge WHERE track = 'programming'),
    'the migration starts no track and sets no level');

-- A seeded row that was changed later is not overwritten by running the migration again.
UPDATE public.study_topics SET name = 'Renamed by hand' WHERE id = 'b0d5a000-0000-4000-8000-000000001001';
UPDATE public.study_resources SET title = 'Retitled by hand' WHERE id = 'b0d5a000-0000-4000-8000-000010010001';
\i :seed
SELECT pg_temp.ok((SELECT name FROM public.study_topics WHERE id = 'b0d5a000-0000-4000-8000-000000001001') = 'Renamed by hand'
    AND (SELECT title FROM public.study_resources WHERE id = 'b0d5a000-0000-4000-8000-000010010001') = 'Retitled by hand',
    'running again never overwrites a changed row');

-- ---- the new checks ----------------------------------------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.study_resources (study_topic_id, title, url, kind)
    VALUES ('b0d5a000-0000-4000-8000-000000001001', 'x', 'https://example.org/', 'other')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.study_resources (study_topic_id, title, url, kind, language)
    VALUES ('b0d5a000-0000-4000-8000-000000001001', 'x', 'https://example.org/', 'practice', 'C++')$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_topics SET move_on_check = '  '
    WHERE id = 'b0d5a000-0000-4000-8000-000000001001'$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_topics SET move_on_check = repeat('x', 301)
    WHERE id = 'b0d5a000-0000-4000-8000-000000001001'$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_topics SET why_it_matters = repeat('x', 201)
    WHERE id = 'b0d5a000-0000-4000-8000-000000001001'$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_topics SET how_deep = ''
    WHERE id = 'b0d5a000-0000-4000-8000-000000001001'$$, '23514');
SELECT pg_temp.expect_error($$UPDATE public.study_topics SET what_to_skip = repeat('x', 201)
    WHERE id = 'b0d5a000-0000-4000-8000-000000001001'$$, '23514');
-- The old kinds still work.
INSERT INTO public.study_resources (study_topic_id, title, url, kind)
    VALUES ('b0d5a000-0000-4000-8000-000000001001', 'x', 'https://example.org/', 'backup');

-- ---- what a signed-in student can read -----------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000d5aaa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'pd-a@example.test');
INSERT INTO public.users (id, email) VALUES ('aaaaaaaa-0000-0000-0000-0000000d5aaa', 'pd-a@example.test');
-- The study_topics policy reads public.users. A local database built from the baseline dump has
-- no grants on it for authenticated (production has them); grant it inside this transaction,
-- which is rolled back. Harmless where the grant already exists.
GRANT SELECT ON public.users TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000d5aaa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000d5aaa', true);
SELECT pg_temp.ok((SELECT count(*) FROM public.study_topics WHERE track IN ('programming', 'dsa')) = 49,
    'a student can read every seeded topic');
SELECT pg_temp.ok((SELECT count(*) FROM public.study_resources r JOIN public.study_topics t ON t.id = r.study_topic_id
    WHERE t.track IN ('programming', 'dsa') AND r.kind = 'practice') > 0, 'and its practice links');
-- RLS lets a student change only their own topics: this update matches no row.
UPDATE public.study_topics SET move_on_check = 'Changed by a student' WHERE id = 'b0d5a000-0000-4000-8000-000000001002';
RESET ROLE;
SELECT pg_temp.ok((SELECT move_on_check FROM public.study_topics WHERE id = 'b0d5a000-0000-4000-8000-000000001002')
    <> 'Changed by a student', 'a student cannot change a seeded topic');

ROLLBACK;
\echo 'test_programming_dsa_tracks: all checks passed'
