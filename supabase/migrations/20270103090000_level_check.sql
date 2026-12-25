-- The level check, the student's coding language and problem results
-- (docs/curriculum/programming-and-dsa.md: "Level check", "Problem kinds", "Language").
--
-- Additive only. No existing row a student owns changes, so every existing student's plan and
-- forecast stay exactly what they were until they save a language or tap a result.
--
--   1. study_resources.est_minutes (minutes of one linked problem, from "Problem kinds") and
--      study_topics.move_on_check_not_cpp (the move-on check for students not working in C++).
--      Both new and nullable; filled here only where still NULL, so a later fix is never
--      overwritten.
--   2. The level check as content, read-only for students: level_check_parts,
--      level_check_problems, level_check_part_topics. Every insert is ON CONFLICT DO NOTHING.
--   3. student_coding_language: one row per student (cpp | java | python | other). No row = never
--      asked; there is no default.
--   4. student_problem_results: one row per tap, on a level-check problem or on a linked problem
--      ('practice' study_resources row), outcome alone | with_help | could_not. One row per
--      level-check problem per student. A student's own row can be changed or deleted only on
--      the day it was recorded (Asia/Kolkata, as backend/nova/services/local_date.py), raising
--      PR001 otherwise; recorded_on and created_at are set by the database, never by the app.
--      The backend (no auth.uid()) is not limited by the day rule.
--   5. nova_unconfirmed_proposals: a 'coding_language' proposal, confirmed by
--      nova_confirm_coding_language (service role only), which saves the same
--      student_coding_language row the app writes unless a newer one was saved after the
--      proposal was made. Every other kind's rules are unchanged.
--
-- Row-level security: a student reads and writes only their own student_coding_language and
-- student_problem_results rows (user_id = auth.uid()); the level-check content is select-only.
-- service_role (the backend) may read all of it and write only student_coding_language, through
-- nova_confirm_coding_language; it never writes results.
-- SQL checks: scripts/test_level_check.sql.

-- 1. New columns ---------------------------------------------------------------------------------
ALTER TABLE public.study_resources
    ADD COLUMN IF NOT EXISTS est_minutes integer CHECK (est_minutes > 0 AND est_minutes <= 600);
COMMENT ON COLUMN public.study_resources.est_minutes IS
    'Minutes for one linked problem (kind practice), from its kind: guided 10, CF 800 20, CF 900-1000 30, LC easy 30, LC medium 45, LC hard 75. NULL = not set.';

ALTER TABLE public.study_topics
    ADD COLUMN IF NOT EXISTS move_on_check_not_cpp text
        CHECK (btrim(move_on_check_not_cpp) <> '' AND char_length(move_on_check_not_cpp) <= 300);
COMMENT ON COLUMN public.study_topics.move_on_check_not_cpp IS
    'The move-on check for students not working in C++, when some linked problems are C++ only. NULL = move_on_check applies.';

UPDATE public.study_resources AS r
SET est_minutes = v.est_minutes
FROM (VALUES
    ('b0a00000-0000-4000-8000-000010010002', 10),
    ('b0a00000-0000-4000-8000-000010020002', 10),
    ('b0a00000-0000-4000-8000-000010020003', 10),
    ('b0a00000-0000-4000-8000-000010020004', 20),
    ('b0a00000-0000-4000-8000-000010030002', 30),
    ('b0a00000-0000-4000-8000-000010030003', 20),
    ('b0a00000-0000-4000-8000-000010030004', 20),
    ('b0a00000-0000-4000-8000-000010040002', 10),
    ('b0a00000-0000-4000-8000-000010040003', 20),
    ('b0a00000-0000-4000-8000-000010040004', 20),
    ('b0a00000-0000-4000-8000-000010050002', 10),
    ('b0a00000-0000-4000-8000-000010050003', 20),
    ('b0a00000-0000-4000-8000-000010050004', 20),
    ('b0a00000-0000-4000-8000-000010050005', 20),
    ('b0a00000-0000-4000-8000-000010060002', 20),
    ('b0a00000-0000-4000-8000-000010060003', 30),
    ('b0a00000-0000-4000-8000-000010060004', 20),
    ('b0a00000-0000-4000-8000-000010070002', 10),
    ('b0a00000-0000-4000-8000-000010070003', 20),
    ('b0a00000-0000-4000-8000-000010070004', 20),
    ('b0a00000-0000-4000-8000-000010080002', 10),
    ('b0a00000-0000-4000-8000-000010080003', 20),
    ('b0a00000-0000-4000-8000-000010080004', 20),
    ('b0a00000-0000-4000-8000-000010090002', 10),
    ('b0a00000-0000-4000-8000-000010090003', 20),
    ('b0a00000-0000-4000-8000-000010090004', 20),
    ('b0a00000-0000-4000-8000-000010090005', 30),
    ('b0a00000-0000-4000-8000-000010090006', 20),
    ('b0a00000-0000-4000-8000-000010100003', 30),
    ('b0a00000-0000-4000-8000-000010100004', 20),
    ('b0a00000-0000-4000-8000-000010100005', 20),
    ('b0a00000-0000-4000-8000-000010110002', 10),
    ('b0a00000-0000-4000-8000-000010130002', 30),
    ('b0a00000-0000-4000-8000-000010130003', 30),
    ('b0a00000-0000-4000-8000-000020010002', 10),
    ('b0a00000-0000-4000-8000-000020010003', 10),
    ('b0d5a000-0000-4000-8000-000010010002', 10),
    ('b0d5a000-0000-4000-8000-000010010003', 10),
    ('b0d5a000-0000-4000-8000-000010010004', 10),
    ('b0d5a000-0000-4000-8000-000010020002', 30),
    ('b0d5a000-0000-4000-8000-000010020003', 30),
    ('b0d5a000-0000-4000-8000-000010020004', 30),
    ('b0d5a000-0000-4000-8000-000010020005', 30),
    ('b0d5a000-0000-4000-8000-000010030002', 30),
    ('b0d5a000-0000-4000-8000-000010030003', 30),
    ('b0d5a000-0000-4000-8000-000010030004', 30),
    ('b0d5a000-0000-4000-8000-000010040003', 30),
    ('b0d5a000-0000-4000-8000-000010040004', 30),
    ('b0d5a000-0000-4000-8000-000010040005', 30),
    ('b0d5a000-0000-4000-8000-000010040006', 45),
    ('b0d5a000-0000-4000-8000-000010050003', 30),
    ('b0d5a000-0000-4000-8000-000010050004', 30),
    ('b0d5a000-0000-4000-8000-000010050005', 45),
    ('b0d5a000-0000-4000-8000-000010060003', 45),
    ('b0d5a000-0000-4000-8000-000010060004', 45),
    ('b0d5a000-0000-4000-8000-000010070003', 30),
    ('b0d5a000-0000-4000-8000-000010070004', 30),
    ('b0d5a000-0000-4000-8000-000010070005', 30),
    ('b0d5a000-0000-4000-8000-000010070006', 30),
    ('b0d5a000-0000-4000-8000-000010080003', 30),
    ('b0d5a000-0000-4000-8000-000010080004', 30),
    ('b0d5a000-0000-4000-8000-000010080005', 30),
    ('b0d5a000-0000-4000-8000-000010080006', 30),
    ('b0d5a000-0000-4000-8000-000010090003', 30),
    ('b0d5a000-0000-4000-8000-000010090004', 30),
    ('b0d5a000-0000-4000-8000-000010090005', 45),
    ('b0d5a000-0000-4000-8000-000010090006', 45),
    ('b0d5a000-0000-4000-8000-000010100003', 30),
    ('b0d5a000-0000-4000-8000-000010100004', 30),
    ('b0d5a000-0000-4000-8000-000010100005', 30),
    ('b0d5a000-0000-4000-8000-000010100006', 45),
    ('b0d5a000-0000-4000-8000-000010110002', 30),
    ('b0d5a000-0000-4000-8000-000010110003', 45),
    ('b0d5a000-0000-4000-8000-000010110004', 45),
    ('b0d5a000-0000-4000-8000-000010120003', 30),
    ('b0d5a000-0000-4000-8000-000010120004', 45),
    ('b0d5a000-0000-4000-8000-000010120005', 45),
    ('b0d5a000-0000-4000-8000-000010130003', 30),
    ('b0d5a000-0000-4000-8000-000010130004', 30),
    ('b0d5a000-0000-4000-8000-000010130005', 45),
    ('b0d5a000-0000-4000-8000-000010130006', 45),
    ('b0d5a000-0000-4000-8000-000020010003', 30),
    ('b0d5a000-0000-4000-8000-000020010004', 30),
    ('b0d5a000-0000-4000-8000-000020010005', 30),
    ('b0d5a000-0000-4000-8000-000010140002', 45),
    ('b0d5a000-0000-4000-8000-000010140003', 45),
    ('b0d5a000-0000-4000-8000-000010140004', 45),
    ('b0d5a000-0000-4000-8000-000010150002', 30),
    ('b0d5a000-0000-4000-8000-000010150003', 45),
    ('b0d5a000-0000-4000-8000-000010150004', 45),
    ('b0d5a000-0000-4000-8000-000010150005', 45),
    ('b0d5a000-0000-4000-8000-000010160002', 30),
    ('b0d5a000-0000-4000-8000-000010160003', 45),
    ('b0d5a000-0000-4000-8000-000010160004', 45),
    ('b0d5a000-0000-4000-8000-000010170002', 45),
    ('b0d5a000-0000-4000-8000-000010170003', 45),
    ('b0d5a000-0000-4000-8000-000010170004', 45),
    ('b0d5a000-0000-4000-8000-000010180002', 30),
    ('b0d5a000-0000-4000-8000-000010180003', 45),
    ('b0d5a000-0000-4000-8000-000010180004', 45),
    ('b0d5a000-0000-4000-8000-000010190003', 45),
    ('b0d5a000-0000-4000-8000-000010190004', 45),
    ('b0d5a000-0000-4000-8000-000010190005', 45),
    ('b0d5a000-0000-4000-8000-000010200002', 30),
    ('b0d5a000-0000-4000-8000-000010200003', 45),
    ('b0d5a000-0000-4000-8000-000010200004', 45),
    ('b0d5a000-0000-4000-8000-000010210002', 30),
    ('b0d5a000-0000-4000-8000-000010210003', 30),
    ('b0d5a000-0000-4000-8000-000010210004', 45),
    ('b0d5a000-0000-4000-8000-000010210005', 45),
    ('b0d5a000-0000-4000-8000-000010220003', 45),
    ('b0d5a000-0000-4000-8000-000010220004', 45),
    ('b0d5a000-0000-4000-8000-000010220005', 45),
    ('b0d5a000-0000-4000-8000-000010220006', 45),
    ('b0d5a000-0000-4000-8000-000010230003', 30),
    ('b0d5a000-0000-4000-8000-000010230004', 45),
    ('b0d5a000-0000-4000-8000-000010230005', 45),
    ('b0d5a000-0000-4000-8000-000010230006', 45),
    ('b0d5a000-0000-4000-8000-000010240003', 45),
    ('b0d5a000-0000-4000-8000-000010240004', 45),
    ('b0d5a000-0000-4000-8000-000010240005', 45),
    ('b0d5a000-0000-4000-8000-000010240006', 45),
    ('b0d5a000-0000-4000-8000-000010250003', 45),
    ('b0d5a000-0000-4000-8000-000010250004', 45),
    ('b0d5a000-0000-4000-8000-000010250005', 45),
    ('b0d5a000-0000-4000-8000-000010250006', 45),
    ('b0d5a000-0000-4000-8000-000020020002', 45),
    ('b0d5a000-0000-4000-8000-000020020003', 45),
    ('b0d5a000-0000-4000-8000-000020020004', 45),
    ('b0d5a000-0000-4000-8000-000020030002', 45),
    ('b0d5a000-0000-4000-8000-000020030003', 45),
    ('b0d5a000-0000-4000-8000-000010260002', 75),
    ('b0d5a000-0000-4000-8000-000010260003', 75),
    ('b0d5a000-0000-4000-8000-000010260004', 75),
    ('b0d5a000-0000-4000-8000-000010260005', 75),
    ('b0d5a000-0000-4000-8000-000010270002', 75),
    ('b0d5a000-0000-4000-8000-000010270003', 75),
    ('b0d5a000-0000-4000-8000-000010270004', 75),
    ('b0d5a000-0000-4000-8000-000010270005', 75),
    ('b0d5a000-0000-4000-8000-000020040002', 75),
    ('b0d5a000-0000-4000-8000-000020040003', 75),
    ('b0d5a000-0000-4000-8000-000020040004', 75),
    ('b0d5a000-0000-4000-8000-000020040005', 75)
) AS v(id, est_minutes)
WHERE r.id = v.id::uuid AND r.est_minutes IS NULL;

UPDATE public.study_topics AS t
SET move_on_check_not_cpp = v.check_text
FROM (VALUES
    ('b0a00000-0000-4000-8000-000000001001', 'You wrote and ran a program in your language that prints a message, then changed the message and ran it again yourself.'),
    ('b0a00000-0000-4000-8000-000000001002', '50A accepted.'),
    ('b0a00000-0000-4000-8000-000000001004', 'Both Codeforces problems accepted.'),
    ('b0a00000-0000-4000-8000-000000001005', 'All three Codeforces problems accepted.'),
    ('b0a00000-0000-4000-8000-000000001007', 'Both Codeforces problems accepted, each using at least one function of your own that the rest of the program calls.'),
    ('b0a00000-0000-4000-8000-000000001008', 'Both Codeforces problems accepted, using an array that can grow.'),
    ('b0a00000-0000-4000-8000-000000001009', 'All four Codeforces problems accepted.'),
    ('b0a00000-0000-4000-8000-000000002001', 'You grouped related values into a struct or class of your own and used it in a program that runs.')
) AS v(id, check_text)
WHERE t.id = v.id::uuid AND t.move_on_check_not_cpp IS NULL;

-- 2. The level check -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.level_check_parts (
    part text PRIMARY KEY CHECK (part IN ('programming', 'dsa_basics', 'dsa_patterns', 'dsa_hard')),
    position integer NOT NULL UNIQUE CHECK (position BETWEEN 1 AND 4),
    track text NOT NULL CHECK (track IN ('programming', 'dsa')),
    name text NOT NULL CHECK (btrim(name) <> ''),
    minutes integer NOT NULL CHECK (minutes > 0 AND minutes <= 600)
);
COMMENT ON TABLE public.level_check_parts IS
    'The parts of the level check, lowest first; minutes = the time for all of a part''s problems.';

CREATE TABLE IF NOT EXISTS public.level_check_problems (
    id uuid PRIMARY KEY,
    part text NOT NULL REFERENCES public.level_check_parts(part) ON DELETE CASCADE,
    position integer NOT NULL CHECK (position > 0),
    title text NOT NULL CHECK (btrim(title) <> ''),
    url text NOT NULL CHECK (url ~ '^https://[^[:space:]]+$'),
    source text NOT NULL CHECK (btrim(source) <> ''),
    tests_topic_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    is_active boolean NOT NULL DEFAULT true,
    UNIQUE (part, position)
);
CREATE INDEX IF NOT EXISTS idx_level_check_problems_topic ON public.level_check_problems (tests_topic_id);
COMMENT ON TABLE public.level_check_problems IS
    'Level-check problems; none is a linked problem of any topic. tests_topic_id = the topic it tests.';

CREATE TABLE IF NOT EXISTS public.level_check_part_topics (
    part text NOT NULL REFERENCES public.level_check_parts(part) ON DELETE CASCADE,
    study_topic_id uuid NOT NULL REFERENCES public.study_topics(id) ON DELETE CASCADE,
    when_passed text NOT NULL CHECK (when_passed IN ('known', 'likely_known')),
    when_below_passed text CHECK (when_below_passed IN ('known', 'likely_known')),
    PRIMARY KEY (part, study_topic_id)
);
CREATE INDEX IF NOT EXISTS idx_level_check_part_topics_topic ON public.level_check_part_topics (study_topic_id);
COMMENT ON TABLE public.level_check_part_topics IS
    'Each part''s must-have topics: what passing the part makes them, and what passing a DSA part above it (the part left untried) makes them; NULL = learnt normally.';

INSERT INTO public.level_check_parts (part, position, track, name, minutes)
SELECT v.part, v.position, v.track, v.name, v.minutes
FROM (VALUES
    ('programming', 1, 'programming', 'Programming', 60),
    ('dsa_basics', 2, 'dsa', 'DSA basics', 75),
    ('dsa_patterns', 3, 'dsa', 'DSA patterns', 120),
    ('dsa_hard', 4, 'dsa', 'DSA hard', 90)
) AS v(part, position, track, name, minutes)
ON CONFLICT DO NOTHING;

INSERT INTO public.level_check_problems (id, part, position, title, url, source, tests_topic_id)
SELECT v.id::uuid, v.part, v.position, v.title, v.url, v.source, v.tests_topic_id::uuid
FROM (VALUES
    ('b01c0000-0000-4000-8000-000000000101', 'programming', 1, '236A Boy or Girl', 'https://codeforces.com/problemset/problem/236/A', 'Codeforces', 'b0a00000-0000-4000-8000-000000001009'),
    ('b01c0000-0000-4000-8000-000000000102', 'programming', 2, '281A Word Capitalization', 'https://codeforces.com/problemset/problem/281/A', 'Codeforces', 'b0a00000-0000-4000-8000-000000001009'),
    ('b01c0000-0000-4000-8000-000000000103', 'programming', 3, '266B Queue at the School', 'https://codeforces.com/problemset/problem/266/B', 'Codeforces', 'b0a00000-0000-4000-8000-000000001008'),
    ('b01c0000-0000-4000-8000-000000000201', 'dsa_basics', 1, 'Isomorphic Strings', 'https://leetcode.com/problems/isomorphic-strings/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001004'),
    ('b01c0000-0000-4000-8000-000000000202', 'dsa_basics', 2, 'Path Sum', 'https://leetcode.com/problems/path-sum/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001010'),
    ('b01c0000-0000-4000-8000-000000000203', 'dsa_basics', 3, 'Search a 2D Matrix', 'https://leetcode.com/problems/search-a-2d-matrix/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001007'),
    ('b01c0000-0000-4000-8000-000000000301', 'dsa_patterns', 1, 'Longest Repeating Character Replacement', 'https://leetcode.com/problems/longest-repeating-character-replacement/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001015'),
    ('b01c0000-0000-4000-8000-000000000302', 'dsa_patterns', 2, 'Decode Ways', 'https://leetcode.com/problems/decode-ways/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001023'),
    ('b01c0000-0000-4000-8000-000000000303', 'dsa_patterns', 3, 'Letter Combinations of a Phone Number', 'https://leetcode.com/problems/letter-combinations-of-a-phone-number/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001022'),
    ('b01c0000-0000-4000-8000-000000000401', 'dsa_hard', 1, 'First Missing Positive', 'https://leetcode.com/problems/first-missing-positive/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001026'),
    ('b01c0000-0000-4000-8000-000000000402', 'dsa_hard', 2, 'Reverse Nodes in k-Group', 'https://leetcode.com/problems/reverse-nodes-in-k-group/', 'LeetCode', 'b0d5a000-0000-4000-8000-000000001027')
) AS v(id, part, position, title, url, source, tests_topic_id)
ON CONFLICT DO NOTHING;

INSERT INTO public.level_check_part_topics (part, study_topic_id, when_passed, when_below_passed)
SELECT v.part, v.study_topic_id::uuid, v.when_passed, v.when_below_passed
FROM (VALUES
    ('programming', 'b0a00000-0000-4000-8000-000000001009', 'known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001008', 'known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001001', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001002', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001003', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001004', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001005', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001006', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001007', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001010', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001011', 'likely_known', NULL),
    ('programming', 'b0a00000-0000-4000-8000-000000001012', 'likely_known', 'known'),
    ('programming', 'b0a00000-0000-4000-8000-000000001013', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001004', 'known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001010', 'known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001007', 'known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001001', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001002', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001003', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001005', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001006', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001008', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001009', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001011', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001012', 'likely_known', 'likely_known'),
    ('dsa_basics', 'b0d5a000-0000-4000-8000-000000001013', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001015', 'known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001023', 'known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001022', 'known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001014', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001016', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001017', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001018', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001019', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001020', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001021', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001024', 'likely_known', 'likely_known'),
    ('dsa_patterns', 'b0d5a000-0000-4000-8000-000000001025', 'likely_known', 'likely_known'),
    ('dsa_hard', 'b0d5a000-0000-4000-8000-000000001026', 'known', NULL),
    ('dsa_hard', 'b0d5a000-0000-4000-8000-000000001027', 'known', NULL)
) AS v(part, study_topic_id, when_passed, when_below_passed)
ON CONFLICT DO NOTHING;

ALTER TABLE public.level_check_parts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.level_check_problems ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.level_check_part_topics ENABLE ROW LEVEL SECURITY;
-- The backend (service_role) only reads them too.
REVOKE ALL ON TABLE public.level_check_parts FROM anon, authenticated, service_role;
REVOKE ALL ON TABLE public.level_check_problems FROM anon, authenticated, service_role;
REVOKE ALL ON TABLE public.level_check_part_topics FROM anon, authenticated, service_role;
GRANT SELECT ON TABLE public.level_check_parts TO authenticated, service_role;
GRANT SELECT ON TABLE public.level_check_problems TO authenticated, service_role;
GRANT SELECT ON TABLE public.level_check_part_topics TO authenticated, service_role;

DROP POLICY IF EXISTS level_check_parts_select ON public.level_check_parts;
CREATE POLICY level_check_parts_select ON public.level_check_parts
    FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS level_check_problems_select ON public.level_check_problems;
CREATE POLICY level_check_problems_select ON public.level_check_problems
    FOR SELECT TO authenticated USING (is_active);
DROP POLICY IF EXISTS level_check_part_topics_select ON public.level_check_part_topics;
CREATE POLICY level_check_part_topics_select ON public.level_check_part_topics
    FOR SELECT TO authenticated
    USING (EXISTS (SELECT 1 FROM public.study_topics t WHERE t.id = study_topic_id));

-- 3. The student's coding language ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.student_coding_language (
    user_id uuid PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
    language text NOT NULL CHECK (language IN ('cpp', 'java', 'python', 'other')),
    updated_at timestamptz DEFAULT now() NOT NULL
);
COMMENT ON TABLE public.student_coding_language IS
    'The one language the student codes in, as they said. No row = never asked; never inferred.';

DROP TRIGGER IF EXISTS student_coding_language_set_updated_at ON public.student_coding_language;
CREATE TRIGGER student_coding_language_set_updated_at
    BEFORE UPDATE ON public.student_coding_language
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.student_coding_language ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.student_coding_language FROM anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_coding_language TO authenticated;
-- The backend reads it, and nova_confirm_coding_language (run as service_role) upserts it.
GRANT SELECT, INSERT, UPDATE ON TABLE public.student_coding_language TO service_role;

DROP POLICY IF EXISTS student_coding_language_select ON public.student_coding_language;
CREATE POLICY student_coding_language_select ON public.student_coding_language
    FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
DROP POLICY IF EXISTS student_coding_language_insert ON public.student_coding_language;
CREATE POLICY student_coding_language_insert ON public.student_coding_language
    FOR INSERT TO authenticated WITH CHECK (user_id = (select auth.uid()));
DROP POLICY IF EXISTS student_coding_language_update ON public.student_coding_language;
CREATE POLICY student_coding_language_update ON public.student_coding_language
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));
DROP POLICY IF EXISTS student_coding_language_delete ON public.student_coding_language;
CREATE POLICY student_coding_language_delete ON public.student_coding_language
    FOR DELETE TO authenticated USING (user_id = (select auth.uid()));

-- 4. Problem results -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.student_problem_results (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    level_check_problem_id uuid REFERENCES public.level_check_problems(id) ON DELETE CASCADE,
    study_resource_id uuid REFERENCES public.study_resources(id) ON DELETE CASCADE,
    outcome text NOT NULL CHECK (outcome IN ('alone', 'with_help', 'could_not')),
    recorded_on date NOT NULL DEFAULT ((now() AT TIME ZONE 'Asia/Kolkata')::date),
    created_at timestamptz DEFAULT now() NOT NULL,
    updated_at timestamptz DEFAULT now() NOT NULL,
    CONSTRAINT student_problem_results_one_problem CHECK (num_nonnulls(level_check_problem_id, study_resource_id) = 1),
    -- NULLs are distinct, so this limits level-check rows only: one per problem per student.
    CONSTRAINT student_problem_results_one_level_check UNIQUE (user_id, level_check_problem_id)
);
CREATE INDEX IF NOT EXISTS idx_student_problem_results_resource
    ON public.student_problem_results (user_id, study_resource_id);
CREATE INDEX IF NOT EXISTS idx_student_problem_results_problem
    ON public.student_problem_results (level_check_problem_id);
CREATE INDEX IF NOT EXISTS idx_student_problem_results_study_resource
    ON public.student_problem_results (study_resource_id);
COMMENT ON TABLE public.student_problem_results IS
    'One tap per row: solved alone (within the time shown), needed help or could not solve. Changeable only on recorded_on (Asia/Kolkata).';

-- SECURITY DEFINER only so the check below sees public.users whatever the caller may read.
CREATE OR REPLACE FUNCTION public.student_problem_results_day_rule()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
    -- Deleting a student (auth.users -> public.users -> here, by ON DELETE CASCADE) always goes
    -- through, whoever is signed in: the cascade runs inside a trigger (depth > 1) after the
    -- users row is gone. A student's own DELETE runs at depth 1 and keeps the day rule.
    IF TG_OP = 'DELETE' AND pg_trigger_depth() > 1
       AND NOT EXISTS (SELECT 1 FROM public.users u WHERE u.id = OLD.user_id) THEN
        RETURN OLD;
    END IF;

    -- The backend and maintenance (no signed-in student) are not limited by the day rule.
    IF auth.uid() IS NULL THEN
        IF TG_OP = 'DELETE' THEN
            RETURN OLD;
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        NEW.recorded_on := v_today;
        NEW.created_at := now();
        NEW.updated_at := now();
        RETURN NEW;
    END IF;

    IF OLD.recorded_on <> v_today THEN
        RAISE EXCEPTION 'a result can only be changed on the day it was recorded' USING ERRCODE = 'PR001';
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;

    -- Only the outcome can change.
    NEW.id := OLD.id;
    NEW.user_id := OLD.user_id;
    NEW.level_check_problem_id := OLD.level_check_problem_id;
    NEW.study_resource_id := OLD.study_resource_id;
    NEW.recorded_on := OLD.recorded_on;
    NEW.created_at := OLD.created_at;
    NEW.updated_at := now();
    RETURN NEW;
END
$$;
REVOKE ALL ON FUNCTION public.student_problem_results_day_rule() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS student_problem_results_day_rule ON public.student_problem_results;
CREATE TRIGGER student_problem_results_day_rule
    BEFORE INSERT OR UPDATE OR DELETE ON public.student_problem_results
    FOR EACH ROW EXECUTE FUNCTION public.student_problem_results_day_rule();

ALTER TABLE public.student_problem_results ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.student_problem_results FROM anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.student_problem_results TO authenticated;
GRANT SELECT ON TABLE public.student_problem_results TO service_role;  -- the backend only reads results

DROP POLICY IF EXISTS student_problem_results_select ON public.student_problem_results;
CREATE POLICY student_problem_results_select ON public.student_problem_results
    FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
-- A result is for an active level-check problem or a linked problem the student can read (the
-- subqueries run under those tables' own row-level security).
DROP POLICY IF EXISTS student_problem_results_insert ON public.student_problem_results;
CREATE POLICY student_problem_results_insert ON public.student_problem_results
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (select auth.uid())
        AND (level_check_problem_id IS NULL
             OR EXISTS (SELECT 1 FROM public.level_check_problems p WHERE p.id = level_check_problem_id))
        AND (study_resource_id IS NULL
             OR EXISTS (SELECT 1 FROM public.study_resources r WHERE r.id = study_resource_id AND r.kind = 'practice'))
    );
DROP POLICY IF EXISTS student_problem_results_update ON public.student_problem_results;
CREATE POLICY student_problem_results_update ON public.student_problem_results
    FOR UPDATE TO authenticated
    USING (user_id = (select auth.uid()))
    WITH CHECK (user_id = (select auth.uid()));
DROP POLICY IF EXISTS student_problem_results_delete ON public.student_problem_results;
CREATE POLICY student_problem_results_delete ON public.student_problem_results
    FOR DELETE TO authenticated USING (user_id = (select auth.uid()));

-- 5. coding_language proposals -------------------------------------------------------------------
-- proposal_type: add coding_language. The CHECK is found by its definition, as 20261224120000
-- did, and replaced only while it lacks 'coding_language', so running this twice changes nothing.
DO $$
DECLARE
    v_names text[];
    v_defs text[];
BEGIN
    SELECT array_agg(conname), array_agg(pg_get_constraintdef(oid)) INTO v_names, v_defs
    FROM pg_constraint
    WHERE conrelid = 'public.nova_unconfirmed_proposals'::regclass
      AND contype = 'c'
      AND pg_get_constraintdef(oid) LIKE 'CHECK ((proposal_type = ANY%';
    IF coalesce(array_length(v_names, 1), 0) <> 1 THEN
        RAISE EXCEPTION 'expected one proposal_type CHECK on nova_unconfirmed_proposals, found %', v_names;
    END IF;
    IF v_defs[1] NOT LIKE '%coding_language%' THEN
        EXECUTE format('ALTER TABLE public.nova_unconfirmed_proposals DROP CONSTRAINT %I', v_names[1]);
        ALTER TABLE public.nova_unconfirmed_proposals
            ADD CONSTRAINT nova_unconfirmed_proposals_proposal_type_check CHECK (
                proposal_type = ANY (ARRAY[
                    'standing_flag'::text, 'situation_flag'::text, 'nova_history'::text,
                    'career_unit'::text, 'knowledge_level'::text, 'coding_language'::text
                ])
            );
    END IF;
END
$$;

-- Status consistency: unchanged for every other kind; coding_language, like knowledge_level,
-- saves to a table keyed by user_id, so it never has a resulting_row_id.
ALTER TABLE public.nova_unconfirmed_proposals
    DROP CONSTRAINT IF EXISTS nova_unconfirmed_proposals_status_consistency_chk;
ALTER TABLE public.nova_unconfirmed_proposals
    ADD CONSTRAINT nova_unconfirmed_proposals_status_consistency_chk CHECK (
        (
            proposal_type NOT IN ('knowledge_level', 'coding_language')
            AND (
                (status = 'pending' AND resolved_at IS NULL AND resulting_row_id IS NULL)
                OR (status = 'rejected' AND resolved_at IS NOT NULL AND resulting_row_id IS NULL)
                OR (status = 'confirmed' AND resolved_at IS NOT NULL AND resulting_row_id IS NOT NULL)
            )
        )
        OR (
            proposal_type IN ('knowledge_level', 'coding_language')
            AND resulting_row_id IS NULL
            AND (
                (status = 'pending' AND resolved_at IS NULL)
                OR (status IN ('rejected', 'confirmed') AND resolved_at IS NOT NULL)
            )
        )
    );

ALTER TABLE public.nova_unconfirmed_proposals
    DROP CONSTRAINT IF EXISTS nova_unconfirmed_proposals_coding_language_chk;
ALTER TABLE public.nova_unconfirmed_proposals
    ADD CONSTRAINT nova_unconfirmed_proposals_coding_language_chk CHECK (
        proposal_type <> 'coding_language'
        OR (
            user_subject_id IS NULL
            AND career_unit_id IS NULL
            AND jsonb_typeof(payload) = 'object'
            AND payload->>'language' IN ('cpp', 'java', 'python', 'other')
        )
    );

-- Confirm one coding_language proposal, atomically: the same rule as
-- nova_confirm_knowledge_level. A language saved after the proposal was made (in the app, say)
-- is kept, unless it came from confirming a proposal stated before this one.
CREATE OR REPLACE FUNCTION public.nova_confirm_coding_language(p_user_id uuid, p_proposal_id uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
    v_proposal public.nova_unconfirmed_proposals%ROWTYPE;
    v_saved boolean := false;
BEGIN
    SELECT * INTO v_proposal
    FROM public.nova_unconfirmed_proposals
    WHERE id = p_proposal_id
      AND user_id = p_user_id
      AND status = 'pending'
      AND proposal_type = 'coding_language'
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN 'not_found';
    END IF;

    INSERT INTO public.student_coding_language AS scl (user_id, language)
    VALUES (p_user_id, v_proposal.payload->>'language')
    ON CONFLICT (user_id) DO UPDATE
        SET language = EXCLUDED.language
        WHERE scl.updated_at <= v_proposal.created_at
           OR EXISTS (
                SELECT 1
                FROM public.nova_unconfirmed_proposals AS earlier
                WHERE earlier.user_id = p_user_id
                  AND earlier.proposal_type = 'coding_language'
                  AND earlier.status = 'confirmed'
                  AND earlier.resolved_at = scl.updated_at
                  AND earlier.created_at < v_proposal.created_at
           )
    RETURNING true INTO v_saved;

    UPDATE public.nova_unconfirmed_proposals
    SET status = CASE WHEN v_saved THEN 'confirmed' ELSE 'rejected' END,
        resolved_at = now()
    WHERE id = p_proposal_id AND user_id = p_user_id;

    RETURN CASE WHEN v_saved THEN 'confirmed' ELSE 'superseded' END;
END
$$;

COMMENT ON FUNCTION public.nova_confirm_coding_language(uuid, uuid) IS
    'Backend only. Confirms a pending coding_language proposal of p_user_id: upserts student_coding_language unless a newer language exists. Returns confirmed | superseded | not_found.';

REVOKE ALL ON FUNCTION public.nova_confirm_coding_language(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.nova_confirm_coding_language(uuid, uuid) TO service_role;
