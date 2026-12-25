-- The programming and DSA placement tracks: a map of topics for a complete beginner, from which
-- Nova chooses each student's route. 15 `programming` topics and 34 `dsa` topics (base scope), their
-- prerequisites and their links. Generated from docs/curriculum/programming-and-dsa.md, the
-- single source of truth; backend/tests/test_programming_dsa_curriculum.py fails if the two differ.
--
-- 1. New columns (additive; existing rows keep NULL, or 0 for sort_order):
--      study_topics.move_on_check   "you can move on when...", at most 300 characters
--      study_topics.why_it_matters  why the topic matters for placements, at most 200 characters
--      study_topics.how_deep        how deep to go, at most 200 characters
--      study_topics.what_to_skip    what to skip, at most 200 characters
--      study_resources.sort_order   order of a topic's links, default 0
--      study_resources.language     NULL = any language; 'cpp' = C++ only (lowercase id)
--    Text columns may be NULL but not blank. ADD COLUMN IF NOT EXISTS skips a column (and its
--    CHECK) that is already there.
-- 2. study_resources.kind also allows 'practice' (a linked problem). A CHECK cannot be widened in
--    place, so study_resources_kind_check is replaced by a wider one, only while it does not
--    allow 'practice' yet. Every existing row ('primary' or 'backup') passes the new CHECK; no
--    row changes. The app reads only primary and backup links, so it ignores practice rows.
-- 3. Seed rows. Fixed ids, and every INSERT is ON CONFLICT DO NOTHING: running this again
--    changes nothing, and a row that already exists (even one changed since) is never
--    overwritten. Only study_topics, study_topic_prereqs and study_resources are written. No
--    student_tracks, student_knowledge, study_progress or tasks row is created, changed or
--    deleted, so no track is started for anyone. The weekly planner plans a track topic only
--    for a student with an active student_tracks row for its track, so students who have not
--    started `programming` or `dsa` see no change in their plans.
--
-- est_minutes are estimates, worked out in the document; target_week is NULL (the pace will come
-- from the student's internship or placement date, a separate change). is_optional marks extra
-- topics; counter_total is the number of linked problems. Some `dsa` topics have `programming`
-- prerequisites; the planner counts a prerequisite in a track the student has not started as met.

-- 1. New columns
ALTER TABLE public.study_topics
    ADD COLUMN IF NOT EXISTS move_on_check text
        CONSTRAINT study_topics_move_on_check_check
        CHECK (btrim(move_on_check) <> '' AND char_length(move_on_check) <= 300),
    ADD COLUMN IF NOT EXISTS why_it_matters text
        CONSTRAINT study_topics_why_it_matters_check
        CHECK (btrim(why_it_matters) <> '' AND char_length(why_it_matters) <= 200),
    ADD COLUMN IF NOT EXISTS how_deep text
        CONSTRAINT study_topics_how_deep_check
        CHECK (btrim(how_deep) <> '' AND char_length(how_deep) <= 200),
    ADD COLUMN IF NOT EXISTS what_to_skip text
        CONSTRAINT study_topics_what_to_skip_check
        CHECK (btrim(what_to_skip) <> '' AND char_length(what_to_skip) <= 200);

ALTER TABLE public.study_resources
    ADD COLUMN IF NOT EXISTS sort_order integer NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS language text
        CONSTRAINT study_resources_language_check
        CHECK (language ~ '^[a-z]{1,20}$');

COMMENT ON COLUMN public.study_topics.move_on_check IS
    'The student''s own check before moving on, naming the topic''s linked problems. At most 300 characters.';
COMMENT ON COLUMN public.study_topics.why_it_matters IS
    'Why the topic matters for placements. At most 200 characters.';
COMMENT ON COLUMN public.study_topics.how_deep IS
    'How deep to go. At most 200 characters.';
COMMENT ON COLUMN public.study_topics.what_to_skip IS
    'What to skip. At most 200 characters.';
COMMENT ON COLUMN public.study_resources.sort_order IS
    'Order of a topic''s links, lowest first.';
COMMENT ON COLUMN public.study_resources.language IS
    'NULL = works in any language; otherwise the only language it is for, e.g. cpp.';

-- 2. The 'practice' link kind
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'public.study_resources'::regclass
          AND conname = 'study_resources_kind_check'
          AND pg_get_constraintdef(oid) LIKE '%practice%'
    ) THEN
        ALTER TABLE public.study_resources DROP CONSTRAINT IF EXISTS study_resources_kind_check;
        ALTER TABLE public.study_resources ADD CONSTRAINT study_resources_kind_check
            CHECK (kind IN ('primary', 'backup', 'practice'));
    END IF;
END
$$;

-- 3. Seed rows
INSERT INTO public.study_topics (id, scope, track, name, stage, est_minutes, sort_order, target_week,
    is_optional, counter_total, move_on_check, why_it_matters, how_deep, what_to_skip)
SELECT v.id::uuid, 'base', v.track, v.name, v.stage, v.est_minutes, v.sort_order, NULL,
    v.is_optional, v.counter_total, v.move_on_check, v.why_it_matters, v.how_deep, v.what_to_skip
FROM (VALUES
    ('b0a00000-0000-4000-8000-000000001001', 'programming', 'Your first program', 'foundation', 55, 10, false, 1, 'Your Hello World is accepted, and you changed the message and ran it again yourself.', 'Every online assessment starts with reading a problem and submitting code you wrote.', 'Write, run and submit a program that prints text; recognise a compile error.', 'Installing an IDE can wait: an online judge or online compiler is enough to start.'),
    ('b0a00000-0000-4000-8000-000000001002', 'programming', 'Input, output and variables', 'foundation', 85, 20, false, 3, 'All three accepted.', 'Assessments give input in a fixed format; reading it wrongly is the most common beginner failure.', 'Read numbers and words into variables and print results in exactly the format asked.', 'Formatted-output tricks and reading from files.'),
    ('b0a00000-0000-4000-8000-000000001003', 'programming', 'Arithmetic, number types and overflow', 'foundation', 100, 30, false, 3, 'All three accepted, and you can say why the answer to 1A can be too big for a 32-bit integer.', 'Many easy problems are arithmetic, and an answer too big for its type is a classic wrong answer.', 'Integer and decimal division, remainder, rounding up without decimals, when to use 64-bit integers.', 'How floating-point numbers are stored, and bit-level representation.'),
    ('b0a00000-0000-4000-8000-000000001004', 'programming', 'Conditions (if and else)', 'foundation', 80, 40, false, 3, 'All three accepted.', 'Almost every solution branches on a condition.', 'if, else if and else; combining conditions with and, or and not.', 'Switch statements, and writing conditional expressions in one line.'),
    ('b0a00000-0000-4000-8000-000000001005', 'programming', 'Loops', 'foundation', 115, 50, false, 4, 'All four accepted.', 'Loops are in nearly every solution.', 'while and for loops; counting, summing and stopping early.', 'do-while loops and loop labels.'),
    ('b0a00000-0000-4000-8000-000000001006', 'programming', 'Nested loops and grids', 'foundation', 100, 60, false, 3, 'All three accepted, and you can trace the loops of 263A by hand for a 2 by 2 grid.', 'Grids and pairs of items appear in many assessment questions.', 'A loop inside a loop; walking a grid by row and column.', 'More than two levels of nesting.'),
    ('b0a00000-0000-4000-8000-000000001007', 'programming', 'Functions', 'foundation', 95, 70, false, 3, 'All three accepted, each using at least one function of your own that the rest of the program calls.', 'LeetCode and interview solutions are written as functions, and small functions are easier to debug.', 'Parameters, return values, and one function calling another.', 'Default arguments, overloading and passing functions around.'),
    ('b0a00000-0000-4000-8000-000000001008', 'programming', 'Arrays and lists', 'foundation', 95, 80, false, 3, 'All three accepted, using an array that can grow.', 'Arrays are the most common input in coding rounds.', 'Create, read, change and loop over an array; its size; adding at the end.', 'Fixed-size low-level arrays where a resizable one works, and more than two dimensions.'),
    ('b0a00000-0000-4000-8000-000000001009', 'programming', 'Strings', 'foundation', 145, 90, false, 5, 'All five accepted.', 'String questions are among the most common in assessments.', 'Index characters, compare strings, change case, build a new string, count characters.', 'Regular expressions and Unicode details.'),
    ('b0a00000-0000-4000-8000-000000001010', 'programming', 'Sorting with the built-in sort', 'foundation', 100, 100, false, 3, 'All three accepted using your language''s built-in sort.', 'Sorting first is the start of many solutions.', 'Sort ascending and descending with the built-in sort; sort pairs.', 'Writing your own sort (that is D6) and custom comparison rules beyond one example.'),
    ('b0a00000-0000-4000-8000-000000001011', 'programming', 'References and pointers', 'foundation', 85, 110, false, 1, 'Accepted, and on paper you can show what a swap function changes when it takes values, references and pointers.', 'C++ only. In C++, linked lists and trees use pointers, and passing by reference avoids slow copies.', 'What a pointer and a reference hold, nullptr, passing by reference.', 'Pointer arithmetic, smart pointers, and manual new and delete beyond one example.'),
    ('b0a00000-0000-4000-8000-000000001012', 'programming', 'Finding your own bugs', 'foundation', 60, 120, false, 1, 'You found the bug in one of your wrong submissions by printing values or using a debugger, and got it accepted.', 'In an assessment nobody tells you where the bug is.', 'Read an error message, print values to find where output first goes wrong, check a small case by hand.', 'Advanced debugger features.'),
    ('b0a00000-0000-4000-8000-000000001013', 'programming', 'Basic complexity (Big-O)', 'foundation', 120, 130, false, 2, 'Both accepted, and for each you can give the Big-O of a slow and a fast solution and say which would pass for n = 100000.', 'Interviewers always ask for the time complexity, and assessments fail slow code with time limit exceeded.', 'O(1), O(log n), O(n), O(n log n), O(n²); roughly 10^8 simple steps a second; space used.', 'Formal proofs, Θ and Ω notation, amortised analysis.'),
    ('b0a00000-0000-4000-8000-000000002001', 'programming', 'Grouping data: structs and classes', 'foundation', 65, 140, true, 2, 'Both accepted.', 'Some interviews ask you to model data with classes, and the OOP track builds on this.', 'Group fields into one type and add a method.', 'Inheritance and operator overloading (left to the OOP track).'),
    ('b0a00000-0000-4000-8000-000000002002', 'programming', 'Ten more easy problems', 'foundation', 200, 150, true, 10, 'Ten more accepted.', 'More easy problems make reading and writing code faster.', 'Any ten, aiming for 20 minutes each.', 'Problems rated above 800 for now.'),
    ('b0d5a000-0000-4000-8000-000000001001', 'dsa', 'Your first LeetCode problems', 'foundation', 50, 10, false, 3, 'All three accepted.', 'Writing one function for a given signature is the format of most interview and many assessment questions.', 'Read the function signature, test with Run and your own cases, then Submit.', 'The discussion and solution tabs, until you have tried on your own.'),
    ('b0d5a000-0000-4000-8000-000000001002', 'dsa', 'Arrays: walking through and changing in place', 'foundation', 150, 20, false, 4, 'All four accepted, each in O(n).', 'Array questions are the most frequent in coding rounds.', 'One pass with an index, changing in place, keeping a running best.', 'Rare tricks such as rotating by reversing, for now.'),
    ('b0d5a000-0000-4000-8000-000000001003', 'dsa', 'Strings: common techniques', 'foundation', 120, 30, false, 3, 'All three accepted.', 'Strings are the second most common topic after arrays.', 'Checking from both ends; counting characters with an array of 26.', 'String-matching algorithms (KMP, Z, rolling hash).'),
    ('b0d5a000-0000-4000-8000-000000001004', 'dsa', 'Hashing: sets and maps', 'foundation', 180, 40, false, 4, 'All four accepted, and you can say why Two Sum with a map is O(n).', 'Hash maps turn many O(n²) solutions into O(n); they are the most used tool in interviews.', 'Set and map operations, counting frequencies, average O(1) lookup.', 'How hash functions are built and how collisions are handled.'),
    ('b0d5a000-0000-4000-8000-000000001005', 'dsa', 'Recursion', 'foundation', 165, 50, false, 3, 'All three accepted with recursion, and you can draw the calls for fib(4).', 'Trees, backtracking and dynamic programming all build on recursion.', 'Base case, recursive case, drawing the call tree.', 'Tail calls and functions that call each other.'),
    ('b0d5a000-0000-4000-8000-000000001006', 'dsa', 'Sorting algorithms (merge sort, quick sort)', 'foundation', 150, 60, false, 2, 'Both accepted without the built-in sort (Sort an Array with your own merge sort).', 'Merge and quick sort teach divide and conquer, and interviewers sometimes ask for one.', 'Write merge sort; explain quick sort''s partition; both O(n log n) on average.', 'Heap, radix and counting sort, and proofs of stability.'),
    ('b0d5a000-0000-4000-8000-000000001007', 'dsa', 'Binary search', 'foundation', 165, 70, false, 4, 'All four accepted, and you can say what the low and high ends mean at every step.', 'Binary search comes up very often and is easy to get wrong by one.', 'Search a sorted array; first and last position; what stays true each step.', 'Ternary search and binary search on real numbers.'),
    ('b0d5a000-0000-4000-8000-000000001008', 'dsa', 'Linked lists', 'foundation', 180, 80, false, 4, 'All four accepted.', 'A favourite interview topic for testing careful handling of links between nodes.', 'Walk, reverse and merge lists; fast and slow pointers.', 'Doubly linked lists beyond reading about them, XOR lists, skip lists.'),
    ('b0d5a000-0000-4000-8000-000000001009', 'dsa', 'Stacks and queues', 'foundation', 195, 90, false, 4, 'All four accepted.', 'Stacks are behind bracket matching and monotonic stacks; queues behind BFS.', 'Push and pop, a queue''s front and back, using the built-in ones.', 'Writing a circular buffer, and priority queues (D12).'),
    ('b0d5a000-0000-4000-8000-000000001010', 'dsa', 'Binary trees and traversal', 'foundation', 195, 100, false, 4, 'All four accepted.', 'Tree questions appear in most interview loops.', 'Preorder, inorder and postorder by recursion; level order with a queue; height.', 'Morris traversal and trees with many children.'),
    ('b0d5a000-0000-4000-8000-000000001011', 'dsa', 'Binary search trees', 'foundation', 165, 110, false, 3, 'All three accepted.', 'BST questions test whether you use the order in a tree.', 'Search, insert, validate; inorder gives sorted order.', 'Balancing (AVL, red-black trees) and deletion beyond understanding it.'),
    ('b0d5a000-0000-4000-8000-000000001012', 'dsa', 'Heaps and priority queues', 'foundation', 165, 120, false, 3, 'All three accepted using a priority queue.', 'Top-k and merging questions use heaps.', 'The built-in priority queue, min versus max heap, O(log n) push and pop.', 'Writing a heap from scratch and exotic heaps.'),
    ('b0d5a000-0000-4000-8000-000000001013', 'dsa', 'Graphs: storing them, BFS and DFS', 'foundation', 210, 130, false, 4, 'All four accepted; at least one with BFS and one with DFS.', 'Graph traversal appears in grid and dependency questions.', 'Adjacency lists, BFS, DFS, a visited set, grids as graphs.', 'Adjacency-matrix tricks and Euler paths.'),
    ('b0d5a000-0000-4000-8000-000000002001', 'dsa', 'Bit manipulation basics', 'foundation', 120, 140, true, 3, 'All three accepted.', 'A few assessment questions use bits.', 'And, or, xor, shifts, checking one bit.', 'Bitmask dynamic programming.'),
    ('b0d5a000-0000-4000-8000-000000001014', 'dsa', 'Two pointers', 'foundation', 165, 150, false, 3, 'All three accepted in better than O(n²) (O(n²) for 3Sum).', 'A common pattern for sorted arrays and pairs.', 'Pointers moving in from both ends, and pointers moving the same way.', 'Variants with more than three pointers.'),
    ('b0d5a000-0000-4000-8000-000000001015', 'dsa', 'Sliding window', 'foundation', 210, 160, false, 4, 'All four accepted, each in O(n).', 'Substring and subarray questions often use a sliding window.', 'Fixed and variable windows, with a map of counts.', 'Windows kept in a double-ended queue (D26 has one).'),
    ('b0d5a000-0000-4000-8000-000000001016', 'dsa', 'Prefix sums', 'foundation', 150, 170, false, 3, 'All three accepted.', 'Range sums and counting subarrays come up often.', 'Build a prefix array; prefix sums together with a map.', '2D prefix sums and difference arrays.'),
    ('b0d5a000-0000-4000-8000-000000001017', 'dsa', 'Binary search, harder uses', 'foundation', 180, 180, false, 3, 'All three accepted in O(log n) or O(n log m).', 'Binary search on the answer solves many medium problems.', 'Search over possible answers with a yes-or-no check; rotated arrays.', 'Parallel binary search.'),
    ('b0d5a000-0000-4000-8000-000000001018', 'dsa', 'Monotonic stack', 'foundation', 165, 190, false, 3, 'All three accepted in O(n).', 'Next greater and next smaller element questions.', 'Keep a stack in increasing or decreasing order.', 'Monotonic double-ended queues (D26 has one).'),
    ('b0d5a000-0000-4000-8000-000000001019', 'dsa', 'Intervals and sorting by a key', 'foundation', 165, 200, false, 3, 'All three accepted.', 'Scheduling and meeting questions are interval problems.', 'Sort by start or by end, merge, count overlaps.', 'Interval trees and segment trees.'),
    ('b0d5a000-0000-4000-8000-000000001020', 'dsa', 'Greedy', 'foundation', 165, 210, false, 3, 'All three accepted, and you can say in one sentence why the greedy choice is safe.', 'Many medium problems are greedy.', 'Pick the locally best choice, often after sorting, and say why it is safe.', 'Formal exchange-argument proofs.'),
    ('b0d5a000-0000-4000-8000-000000001021', 'dsa', 'Trees: harder recursion', 'foundation', 180, 220, false, 4, 'All four accepted.', 'Harder tree questions need more than one value back from each recursive call.', 'Compute height and the answer together; build a tree from traversals.', 'Segment trees and Fenwick trees.'),
    ('b0d5a000-0000-4000-8000-000000001022', 'dsa', 'Backtracking', 'foundation', 240, 230, false, 4, 'All four accepted.', 'Subsets, permutations and combinations are classic interview questions.', 'Choose, explore, undo the choice; cutting off branches early.', 'Dancing links and heavy optimisation of N-Queens.'),
    ('b0d5a000-0000-4000-8000-000000001023', 'dsa', 'Dynamic programming 1: one dimension', 'foundation', 225, 240, false, 4, 'All four accepted, and for one of them you wrote both a memoised and a table version.', 'Dynamic programming is in most product-company interviews.', 'State, transition and base case; memoisation and tables.', 'DP speed-ups such as convex hull trick.'),
    ('b0d5a000-0000-4000-8000-000000001024', 'dsa', 'Dynamic programming 2: grids and two strings', 'foundation', 240, 250, false, 4, 'All four accepted.', 'Grid paths, two-string and knapsack questions are the most common medium DP.', '2D tables and the 0/1 knapsack idea.', 'Bitmask, digit and tree DP.'),
    ('b0d5a000-0000-4000-8000-000000001025', 'dsa', 'Graphs 2: topological sort and union-find', 'foundation', 240, 260, false, 4, 'All four accepted; Redundant Connection with union-find.', 'Ordering with dependencies and finding connected groups come up in assessments.', 'Topological sort (Kahn''s or DFS) and union-find with path compression.', 'Strongly connected components and bridges.'),
    ('b0d5a000-0000-4000-8000-000000002002', 'dsa', 'Shortest paths (Dijkstra)', 'foundation', 195, 270, true, 3, 'All three accepted.', 'Weighted shortest-path questions appear at some companies.', 'Dijkstra with a priority queue.', 'Bellman-Ford, Floyd-Warshall and A*.'),
    ('b0d5a000-0000-4000-8000-000000002003', 'dsa', 'Tries', 'foundation', 135, 280, true, 2, 'Both accepted.', 'Prefix-search questions use tries.', 'Insert and search in a trie.', 'Suffix tries and suffix arrays.'),
    ('b0d5a000-0000-4000-8000-000000001026', 'dsa', 'Hard problems: arrays and strings', 'interview', 300, 290, false, 4, 'Three of four accepted without a solution; the fourth accepted after reading one, then rewritten from memory the next day.', 'Product companies often ask at least one hard question.', 'Reach a working solution first, then improve it and explain the trade-off.', 'Problems that need advanced structures such as segment trees.'),
    ('b0d5a000-0000-4000-8000-000000001027', 'dsa', 'Hard problems: lists, trees, heaps and graphs', 'interview', 300, 300, false, 4, 'Three of four accepted without a solution; the fourth accepted after reading one, then rewritten from memory the next day.', 'Hard questions at product companies often mix a data structure with a search.', 'Combine two tools you know (a heap with lists, BFS with a set).', 'Problems that need advanced graph algorithms such as flows.'),
    ('b0d5a000-0000-4000-8000-000000001028', 'dsa', 'Timed contests', 'interview', 240, 310, false, 2, 'In each of two virtual contests in a row, at least 2 of 4 solved within the 90 minutes.', 'Online assessments are timed; speed and choosing what to solve first matter.', 'Read every problem first, solve the easiest first, keep an eye on the clock.', 'Chasing a contest rating.'),
    ('b0d5a000-0000-4000-8000-000000001029', 'dsa', 'Mock interviews: solving aloud', 'interview', 180, 320, false, 3, 'Three times, an unseen medium solved within 45 minutes while explaining aloud, including its Big-O.', 'Interviews judge how you explain, not only the code.', 'Ask clarifying questions, state the approach and its complexity before coding, test aloud.', 'Memorised scripts.'),
    ('b0d5a000-0000-4000-8000-000000002004', 'dsa', 'Hard problems: dynamic programming', 'interview', 300, 330, true, 4, 'Three of four accepted without a solution; the fourth accepted after reading one, then rewritten from memory the next day.', 'Some top companies ask hard DP.', 'Interval DP and memoised search on grids.', 'Very advanced DP techniques.'),
    ('b0d5a000-0000-4000-8000-000000002005', 'dsa', 'More timed contests', 'interview', 300, 340, true, 2, 'In each, at least 3 problems solved within the time.', 'Codeforces rounds build speed further.', 'Div. 3 or Div. 4 rounds.', 'Div. 1 and Div. 2 rounds for now.')
) AS v(id, track, name, stage, est_minutes, sort_order, is_optional, counter_total, move_on_check,
       why_it_matters, how_deep, what_to_skip)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.study_topic_prereqs (topic_id, prereq_id)
SELECT v.topic_id::uuid, v.prereq_id::uuid
FROM (VALUES
    ('b0a00000-0000-4000-8000-000000001002', 'b0a00000-0000-4000-8000-000000001001'),
    ('b0a00000-0000-4000-8000-000000001003', 'b0a00000-0000-4000-8000-000000001002'),
    ('b0a00000-0000-4000-8000-000000001004', 'b0a00000-0000-4000-8000-000000001003'),
    ('b0a00000-0000-4000-8000-000000001005', 'b0a00000-0000-4000-8000-000000001004'),
    ('b0a00000-0000-4000-8000-000000001006', 'b0a00000-0000-4000-8000-000000001005'),
    ('b0a00000-0000-4000-8000-000000001007', 'b0a00000-0000-4000-8000-000000001005'),
    ('b0a00000-0000-4000-8000-000000001008', 'b0a00000-0000-4000-8000-000000001006'),
    ('b0a00000-0000-4000-8000-000000001009', 'b0a00000-0000-4000-8000-000000001008'),
    ('b0a00000-0000-4000-8000-000000001010', 'b0a00000-0000-4000-8000-000000001008'),
    ('b0a00000-0000-4000-8000-000000001011', 'b0a00000-0000-4000-8000-000000001007'),
    ('b0a00000-0000-4000-8000-000000001011', 'b0a00000-0000-4000-8000-000000001008'),
    ('b0a00000-0000-4000-8000-000000001012', 'b0a00000-0000-4000-8000-000000001009'),
    ('b0a00000-0000-4000-8000-000000001013', 'b0a00000-0000-4000-8000-000000001010'),
    ('b0a00000-0000-4000-8000-000000002001', 'b0a00000-0000-4000-8000-000000001007'),
    ('b0a00000-0000-4000-8000-000000002002', 'b0a00000-0000-4000-8000-000000001009'),
    ('b0d5a000-0000-4000-8000-000000001001', 'b0a00000-0000-4000-8000-000000001007'),
    ('b0d5a000-0000-4000-8000-000000001001', 'b0a00000-0000-4000-8000-000000001008'),
    ('b0d5a000-0000-4000-8000-000000001002', 'b0d5a000-0000-4000-8000-000000001001'),
    ('b0d5a000-0000-4000-8000-000000001002', 'b0a00000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000001003', 'b0d5a000-0000-4000-8000-000000001001'),
    ('b0d5a000-0000-4000-8000-000000001003', 'b0a00000-0000-4000-8000-000000001009'),
    ('b0d5a000-0000-4000-8000-000000001004', 'b0d5a000-0000-4000-8000-000000001002'),
    ('b0d5a000-0000-4000-8000-000000001005', 'b0d5a000-0000-4000-8000-000000001001'),
    ('b0d5a000-0000-4000-8000-000000001006', 'b0d5a000-0000-4000-8000-000000001005'),
    ('b0d5a000-0000-4000-8000-000000001006', 'b0a00000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000001007', 'b0d5a000-0000-4000-8000-000000001002'),
    ('b0d5a000-0000-4000-8000-000000001007', 'b0a00000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000001008', 'b0d5a000-0000-4000-8000-000000001005'),
    ('b0d5a000-0000-4000-8000-000000001008', 'b0a00000-0000-4000-8000-000000001011'),
    ('b0d5a000-0000-4000-8000-000000001009', 'b0d5a000-0000-4000-8000-000000001002'),
    ('b0d5a000-0000-4000-8000-000000001010', 'b0d5a000-0000-4000-8000-000000001005'),
    ('b0d5a000-0000-4000-8000-000000001010', 'b0d5a000-0000-4000-8000-000000001009'),
    ('b0d5a000-0000-4000-8000-000000001011', 'b0d5a000-0000-4000-8000-000000001010'),
    ('b0d5a000-0000-4000-8000-000000001011', 'b0d5a000-0000-4000-8000-000000001007'),
    ('b0d5a000-0000-4000-8000-000000001012', 'b0d5a000-0000-4000-8000-000000001010'),
    ('b0d5a000-0000-4000-8000-000000001013', 'b0d5a000-0000-4000-8000-000000001004'),
    ('b0d5a000-0000-4000-8000-000000001013', 'b0d5a000-0000-4000-8000-000000001009'),
    ('b0d5a000-0000-4000-8000-000000001013', 'b0d5a000-0000-4000-8000-000000001010'),
    ('b0d5a000-0000-4000-8000-000000002001', 'b0d5a000-0000-4000-8000-000000001001'),
    ('b0d5a000-0000-4000-8000-000000001014', 'b0d5a000-0000-4000-8000-000000001002'),
    ('b0d5a000-0000-4000-8000-000000001014', 'b0d5a000-0000-4000-8000-000000001006'),
    ('b0d5a000-0000-4000-8000-000000001015', 'b0d5a000-0000-4000-8000-000000001014'),
    ('b0d5a000-0000-4000-8000-000000001015', 'b0d5a000-0000-4000-8000-000000001004'),
    ('b0d5a000-0000-4000-8000-000000001016', 'b0d5a000-0000-4000-8000-000000001002'),
    ('b0d5a000-0000-4000-8000-000000001016', 'b0d5a000-0000-4000-8000-000000001004'),
    ('b0d5a000-0000-4000-8000-000000001017', 'b0d5a000-0000-4000-8000-000000001007'),
    ('b0d5a000-0000-4000-8000-000000001018', 'b0d5a000-0000-4000-8000-000000001009'),
    ('b0d5a000-0000-4000-8000-000000001018', 'b0a00000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000001019', 'b0d5a000-0000-4000-8000-000000001006'),
    ('b0d5a000-0000-4000-8000-000000001020', 'b0d5a000-0000-4000-8000-000000001006'),
    ('b0d5a000-0000-4000-8000-000000001021', 'b0d5a000-0000-4000-8000-000000001010'),
    ('b0d5a000-0000-4000-8000-000000001022', 'b0d5a000-0000-4000-8000-000000001005'),
    ('b0d5a000-0000-4000-8000-000000001023', 'b0d5a000-0000-4000-8000-000000001005'),
    ('b0d5a000-0000-4000-8000-000000001023', 'b0d5a000-0000-4000-8000-000000001004'),
    ('b0d5a000-0000-4000-8000-000000001024', 'b0d5a000-0000-4000-8000-000000001023'),
    ('b0d5a000-0000-4000-8000-000000001025', 'b0d5a000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000002002', 'b0d5a000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000002002', 'b0d5a000-0000-4000-8000-000000001012'),
    ('b0d5a000-0000-4000-8000-000000002003', 'b0d5a000-0000-4000-8000-000000001010'),
    ('b0d5a000-0000-4000-8000-000000001026', 'b0d5a000-0000-4000-8000-000000001014'),
    ('b0d5a000-0000-4000-8000-000000001026', 'b0d5a000-0000-4000-8000-000000001015'),
    ('b0d5a000-0000-4000-8000-000000001026', 'b0d5a000-0000-4000-8000-000000001016'),
    ('b0d5a000-0000-4000-8000-000000001026', 'b0d5a000-0000-4000-8000-000000001018'),
    ('b0d5a000-0000-4000-8000-000000001027', 'b0d5a000-0000-4000-8000-000000001008'),
    ('b0d5a000-0000-4000-8000-000000001027', 'b0d5a000-0000-4000-8000-000000001012'),
    ('b0d5a000-0000-4000-8000-000000001027', 'b0d5a000-0000-4000-8000-000000001013'),
    ('b0d5a000-0000-4000-8000-000000001027', 'b0d5a000-0000-4000-8000-000000001021'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001003'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001011'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001017'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001019'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001020'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001022'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001024'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001025'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001026'),
    ('b0d5a000-0000-4000-8000-000000001028', 'b0d5a000-0000-4000-8000-000000001027'),
    ('b0d5a000-0000-4000-8000-000000001029', 'b0d5a000-0000-4000-8000-000000001028'),
    ('b0d5a000-0000-4000-8000-000000002004', 'b0d5a000-0000-4000-8000-000000001024'),
    ('b0d5a000-0000-4000-8000-000000002005', 'b0d5a000-0000-4000-8000-000000001028')
) AS v(topic_id, prereq_id)
ON CONFLICT DO NOTHING;

INSERT INTO public.study_resources (id, study_topic_id, title, url, kind, source, language, sort_order, checked_at)
SELECT v.id::uuid, v.study_topic_id::uuid, v.title, v.url, v.kind, v.source, v.language, v.sort_order,
    '2026-12-25 00:00:00+00'::timestamptz
FROM (VALUES
    ('b0a00000-0000-4000-8000-000010010001', 'b0a00000-0000-4000-8000-000000001001', '1.1 Statements and the structure of a program', 'https://www.learncpp.com/cpp-tutorial/statements-and-the-structure-of-a-program/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010010002', 'b0a00000-0000-4000-8000-000000001001', 'Say "Hello, World!" With C++', 'https://www.hackerrank.com/challenges/cpp-hello-world/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010020001', 'b0a00000-0000-4000-8000-000000001002', '1.5 Introduction to iostream', 'https://www.learncpp.com/cpp-tutorial/introduction-to-iostream-cout-cin-and-endl/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010020002', 'b0a00000-0000-4000-8000-000000001002', 'Input and Output', 'https://www.hackerrank.com/challenges/cpp-input-and-output/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010020003', 'b0a00000-0000-4000-8000-000000001002', 'Basic Data Types', 'https://www.hackerrank.com/challenges/c-tutorial-basic-data-types/problem', 'practice', 'HackerRank', 'cpp', 3),
    ('b0a00000-0000-4000-8000-000010020004', 'b0a00000-0000-4000-8000-000000001002', '50A Domino piling', 'https://codeforces.com/problemset/problem/50/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010030001', 'b0a00000-0000-4000-8000-000000001003', '6.2 Arithmetic operators', 'https://www.learncpp.com/cpp-tutorial/arithmetic-operators/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010030002', 'b0a00000-0000-4000-8000-000000001003', '1A Theatre Square', 'https://codeforces.com/problemset/problem/1/A', 'practice', 'Codeforces', NULL, 2),
    ('b0a00000-0000-4000-8000-000010030003', 'b0a00000-0000-4000-8000-000000001003', '617A Elephant', 'https://codeforces.com/problemset/problem/617/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010030004', 'b0a00000-0000-4000-8000-000000001003', '546A Soldier and Bananas', 'https://codeforces.com/problemset/problem/546/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010040001', 'b0a00000-0000-4000-8000-000000001004', '4.10 Introduction to if statements', 'https://www.learncpp.com/cpp-tutorial/introduction-to-if-statements/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010040002', 'b0a00000-0000-4000-8000-000000001004', 'Conditional Statements', 'https://www.hackerrank.com/challenges/c-tutorial-conditional-if-else/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010040003', 'b0a00000-0000-4000-8000-000000001004', '4A Watermelon', 'https://codeforces.com/problemset/problem/4/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010040004', 'b0a00000-0000-4000-8000-000000001004', '1328A Divisibility Problem', 'https://codeforces.com/problemset/problem/1328/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010050001', 'b0a00000-0000-4000-8000-000000001005', '8.8 Loops and while statements', 'https://www.learncpp.com/cpp-tutorial/introduction-to-loops-and-while-statements/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010050002', 'b0a00000-0000-4000-8000-000000001005', 'For Loop', 'https://www.hackerrank.com/challenges/c-tutorial-for-loop/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010050003', 'b0a00000-0000-4000-8000-000000001005', '791A Bear and Big Brother', 'https://codeforces.com/problemset/problem/791/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010050004', 'b0a00000-0000-4000-8000-000000001005', '977A Wrong Subtraction', 'https://codeforces.com/problemset/problem/977/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010050005', 'b0a00000-0000-4000-8000-000000001005', '271A Beautiful Year', 'https://codeforces.com/problemset/problem/271/A', 'practice', 'Codeforces', NULL, 5),
    ('b0a00000-0000-4000-8000-000010060001', 'b0a00000-0000-4000-8000-000000001006', '8.10 For statements', 'https://www.learncpp.com/cpp-tutorial/for-statements/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010060002', 'b0a00000-0000-4000-8000-000000001006', '263A Beautiful Matrix', 'https://codeforces.com/problemset/problem/263/A', 'practice', 'Codeforces', NULL, 2),
    ('b0a00000-0000-4000-8000-000010060003', 'b0a00000-0000-4000-8000-000000001006', '69A Young Physicist', 'https://codeforces.com/problemset/problem/69/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010060004', 'b0a00000-0000-4000-8000-000000001006', '231A Team', 'https://codeforces.com/problemset/problem/231/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010070001', 'b0a00000-0000-4000-8000-000000001007', '2.1 Introduction to functions', 'https://www.learncpp.com/cpp-tutorial/introduction-to-functions/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010070002', 'b0a00000-0000-4000-8000-000000001007', 'Functions', 'https://www.hackerrank.com/challenges/c-tutorial-functions/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010070003', 'b0a00000-0000-4000-8000-000000001007', '110A Nearly Lucky Number', 'https://codeforces.com/problemset/problem/110/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010070004', 'b0a00000-0000-4000-8000-000000001007', '116A Tram', 'https://codeforces.com/problemset/problem/116/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010080001', 'b0a00000-0000-4000-8000-000000001008', '16.2 Introduction to std::vector', 'https://www.learncpp.com/cpp-tutorial/introduction-to-stdvector-and-list-constructors/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010080002', 'b0a00000-0000-4000-8000-000000001008', 'Arrays Introduction', 'https://www.hackerrank.com/challenges/arrays-introduction/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010080003', 'b0a00000-0000-4000-8000-000000001008', '158A Next Round', 'https://codeforces.com/problemset/problem/158/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010080004', 'b0a00000-0000-4000-8000-000000001008', '200B Drinks', 'https://codeforces.com/problemset/problem/200/B', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010090001', 'b0a00000-0000-4000-8000-000000001009', '5.7 Introduction to std::string', 'https://www.learncpp.com/cpp-tutorial/introduction-to-stdstring/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010090002', 'b0a00000-0000-4000-8000-000000001009', 'Strings', 'https://www.hackerrank.com/challenges/c-tutorial-strings/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010090003', 'b0a00000-0000-4000-8000-000000001009', '71A Way Too Long Words', 'https://codeforces.com/problemset/problem/71/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010090004', 'b0a00000-0000-4000-8000-000000001009', '112A Petya and Strings', 'https://codeforces.com/problemset/problem/112/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010090005', 'b0a00000-0000-4000-8000-000000001009', '118A String Task', 'https://codeforces.com/problemset/problem/118/A', 'practice', 'Codeforces', NULL, 5),
    ('b0a00000-0000-4000-8000-000010090006', 'b0a00000-0000-4000-8000-000000001009', '59A Word', 'https://codeforces.com/problemset/problem/59/A', 'practice', 'Codeforces', NULL, 6),
    ('b0a00000-0000-4000-8000-000010100001', 'b0a00000-0000-4000-8000-000000001010', 'Introduction to Sorting', 'https://usaco.guide/bronze/intro-sorting', 'primary', 'USACO Guide', NULL, 1),
    ('b0a00000-0000-4000-8000-000010100002', 'b0a00000-0000-4000-8000-000000001010', 'std::sort', 'https://en.cppreference.com/cpp/algorithm/sort', 'backup', 'cppreference', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010100003', 'b0a00000-0000-4000-8000-000000001010', '160A Twins', 'https://codeforces.com/problemset/problem/160/A', 'practice', 'Codeforces', NULL, 3),
    ('b0a00000-0000-4000-8000-000010100004', 'b0a00000-0000-4000-8000-000000001010', '339A Helpful Maths', 'https://codeforces.com/problemset/problem/339/A', 'practice', 'Codeforces', NULL, 4),
    ('b0a00000-0000-4000-8000-000010100005', 'b0a00000-0000-4000-8000-000000001010', '141A Amusing Joke', 'https://codeforces.com/problemset/problem/141/A', 'practice', 'Codeforces', NULL, 5),
    ('b0a00000-0000-4000-8000-000010110001', 'b0a00000-0000-4000-8000-000000001011', '12.7 Introduction to pointers', 'https://www.learncpp.com/cpp-tutorial/introduction-to-pointers/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010110002', 'b0a00000-0000-4000-8000-000000001011', 'Pointer', 'https://www.hackerrank.com/challenges/c-tutorial-pointer/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000010120001', 'b0a00000-0000-4000-8000-000000001012', '3.4 Basic debugging tactics', 'https://www.learncpp.com/cpp-tutorial/basic-debugging-tactics/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000010130001', 'b0a00000-0000-4000-8000-000000001013', 'Time Complexity', 'https://usaco.guide/bronze/time-comp', 'primary', 'USACO Guide', NULL, 1),
    ('b0a00000-0000-4000-8000-000010130002', 'b0a00000-0000-4000-8000-000000001013', 'Contains Duplicate', 'https://leetcode.com/problems/contains-duplicate/', 'practice', 'LeetCode', NULL, 2),
    ('b0a00000-0000-4000-8000-000010130003', 'b0a00000-0000-4000-8000-000000001013', 'Missing Number', 'https://leetcode.com/problems/missing-number/', 'practice', 'LeetCode', NULL, 3),
    ('b0a00000-0000-4000-8000-000020010001', 'b0a00000-0000-4000-8000-000000002001', '13.7 Introduction to structs', 'https://www.learncpp.com/cpp-tutorial/introduction-to-structs-members-and-member-selection/', 'primary', 'Learn C++', 'cpp', 1),
    ('b0a00000-0000-4000-8000-000020010002', 'b0a00000-0000-4000-8000-000000002001', 'Structs', 'https://www.hackerrank.com/challenges/c-tutorial-struct/problem', 'practice', 'HackerRank', 'cpp', 2),
    ('b0a00000-0000-4000-8000-000020010003', 'b0a00000-0000-4000-8000-000000002001', 'Class', 'https://www.hackerrank.com/challenges/c-tutorial-class/problem', 'practice', 'HackerRank', 'cpp', 3),
    ('b0a00000-0000-4000-8000-000020020001', 'b0a00000-0000-4000-8000-000000002002', 'Codeforces problems rated 800', 'https://codeforces.com/problemset?tags=800-800', 'primary', 'Codeforces', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010010001', 'b0d5a000-0000-4000-8000-000000001001', 'Running Sum of 1d Array (the problem page and its hints)', 'https://leetcode.com/problems/running-sum-of-1d-array/', 'primary', 'LeetCode', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010010002', 'b0d5a000-0000-4000-8000-000000001001', 'Running Sum of 1d Array', 'https://leetcode.com/problems/running-sum-of-1d-array/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010010003', 'b0d5a000-0000-4000-8000-000000001001', 'Richest Customer Wealth', 'https://leetcode.com/problems/richest-customer-wealth/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010010004', 'b0d5a000-0000-4000-8000-000000001001', 'Fizz Buzz', 'https://leetcode.com/problems/fizz-buzz/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010020001', 'b0d5a000-0000-4000-8000-000000001002', 'Introduction to Data Structures', 'https://usaco.guide/bronze/intro-ds', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010020002', 'b0d5a000-0000-4000-8000-000000001002', 'Move Zeroes', 'https://leetcode.com/problems/move-zeroes/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010020003', 'b0d5a000-0000-4000-8000-000000001002', 'Remove Duplicates from Sorted Array', 'https://leetcode.com/problems/remove-duplicates-from-sorted-array/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010020004', 'b0d5a000-0000-4000-8000-000000001002', 'Merge Sorted Array', 'https://leetcode.com/problems/merge-sorted-array/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010020005', 'b0d5a000-0000-4000-8000-000000001002', 'Best Time to Buy and Sell Stock', 'https://leetcode.com/problems/best-time-to-buy-and-sell-stock/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010030001', 'b0d5a000-0000-4000-8000-000000001003', 'String', 'https://www.techinterviewhandbook.org/algorithms/string/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010030002', 'b0d5a000-0000-4000-8000-000000001003', 'Reverse String', 'https://leetcode.com/problems/reverse-string/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010030003', 'b0d5a000-0000-4000-8000-000000001003', 'Valid Palindrome', 'https://leetcode.com/problems/valid-palindrome/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010030004', 'b0d5a000-0000-4000-8000-000000001003', 'Valid Anagram', 'https://leetcode.com/problems/valid-anagram/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010040001', 'b0d5a000-0000-4000-8000-000000001004', 'Introduction to Sets and Maps', 'https://usaco.guide/bronze/intro-sets', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010040002', 'b0d5a000-0000-4000-8000-000000001004', 'Hash Table', 'https://www.programiz.com/dsa/hash-table', 'backup', 'Programiz', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010040003', 'b0d5a000-0000-4000-8000-000000001004', 'Intersection of Two Arrays', 'https://leetcode.com/problems/intersection-of-two-arrays/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010040004', 'b0d5a000-0000-4000-8000-000000001004', 'Two Sum', 'https://leetcode.com/problems/two-sum/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010040005', 'b0d5a000-0000-4000-8000-000000001004', 'Majority Element', 'https://leetcode.com/problems/majority-element/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010040006', 'b0d5a000-0000-4000-8000-000000001004', 'Group Anagrams', 'https://leetcode.com/problems/group-anagrams/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010050001', 'b0d5a000-0000-4000-8000-000000001005', 'Introduction to Recursion', 'https://www.geeksforgeeks.org/dsa/introduction-to-recursion-2/', 'primary', 'GeeksforGeeks', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010050002', 'b0d5a000-0000-4000-8000-000000001005', 'Recursion', 'https://www.techinterviewhandbook.org/algorithms/recursion/', 'backup', 'Tech Interview Handbook', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010050003', 'b0d5a000-0000-4000-8000-000000001005', 'Fibonacci Number', 'https://leetcode.com/problems/fibonacci-number/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010050004', 'b0d5a000-0000-4000-8000-000000001005', 'Power of Two', 'https://leetcode.com/problems/power-of-two/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010050005', 'b0d5a000-0000-4000-8000-000000001005', 'Pow(x, n)', 'https://leetcode.com/problems/powx-n/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010060001', 'b0d5a000-0000-4000-8000-000000001006', 'Merge Sort', 'https://www.programiz.com/dsa/merge-sort', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010060002', 'b0d5a000-0000-4000-8000-000000001006', 'Quicksort', 'https://www.programiz.com/dsa/quick-sort', 'backup', 'Programiz', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010060003', 'b0d5a000-0000-4000-8000-000000001006', 'Sort an Array', 'https://leetcode.com/problems/sort-an-array/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010060004', 'b0d5a000-0000-4000-8000-000000001006', 'Sort Colors', 'https://leetcode.com/problems/sort-colors/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010070001', 'b0d5a000-0000-4000-8000-000000001007', 'Binary Search', 'https://www.programiz.com/dsa/binary-search', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010070002', 'b0d5a000-0000-4000-8000-000000001007', 'Binary Search', 'https://usaco.guide/silver/binary-search', 'backup', 'USACO Guide', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010070003', 'b0d5a000-0000-4000-8000-000000001007', 'Binary Search', 'https://leetcode.com/problems/binary-search/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010070004', 'b0d5a000-0000-4000-8000-000000001007', 'Search Insert Position', 'https://leetcode.com/problems/search-insert-position/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010070005', 'b0d5a000-0000-4000-8000-000000001007', 'First Bad Version', 'https://leetcode.com/problems/first-bad-version/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010070006', 'b0d5a000-0000-4000-8000-000000001007', 'Sqrt(x)', 'https://leetcode.com/problems/sqrtx/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010080001', 'b0d5a000-0000-4000-8000-000000001008', 'Linked List', 'https://www.programiz.com/dsa/linked-list', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010080002', 'b0d5a000-0000-4000-8000-000000001008', 'Linked List', 'https://www.techinterviewhandbook.org/algorithms/linked-list/', 'backup', 'Tech Interview Handbook', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010080003', 'b0d5a000-0000-4000-8000-000000001008', 'Reverse Linked List', 'https://leetcode.com/problems/reverse-linked-list/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010080004', 'b0d5a000-0000-4000-8000-000000001008', 'Middle of the Linked List', 'https://leetcode.com/problems/middle-of-the-linked-list/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010080005', 'b0d5a000-0000-4000-8000-000000001008', 'Merge Two Sorted Lists', 'https://leetcode.com/problems/merge-two-sorted-lists/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010080006', 'b0d5a000-0000-4000-8000-000000001008', 'Linked List Cycle', 'https://leetcode.com/problems/linked-list-cycle/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010090001', 'b0d5a000-0000-4000-8000-000000001009', 'Stack', 'https://www.programiz.com/dsa/stack', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010090002', 'b0d5a000-0000-4000-8000-000000001009', 'Queue', 'https://www.programiz.com/dsa/queue', 'backup', 'Programiz', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010090003', 'b0d5a000-0000-4000-8000-000000001009', 'Valid Parentheses', 'https://leetcode.com/problems/valid-parentheses/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010090004', 'b0d5a000-0000-4000-8000-000000001009', 'Implement Queue using Stacks', 'https://leetcode.com/problems/implement-queue-using-stacks/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010090005', 'b0d5a000-0000-4000-8000-000000001009', 'Min Stack', 'https://leetcode.com/problems/min-stack/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010090006', 'b0d5a000-0000-4000-8000-000000001009', 'Evaluate Reverse Polish Notation', 'https://leetcode.com/problems/evaluate-reverse-polish-notation/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010100001', 'b0d5a000-0000-4000-8000-000000001010', 'Tree Traversal Techniques', 'https://www.geeksforgeeks.org/dsa/tree-traversals-inorder-preorder-and-postorder/', 'primary', 'GeeksforGeeks', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010100002', 'b0d5a000-0000-4000-8000-000000001010', 'Binary Tree', 'https://www.programiz.com/dsa/binary-tree', 'backup', 'Programiz', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010100003', 'b0d5a000-0000-4000-8000-000000001010', 'Maximum Depth of Binary Tree', 'https://leetcode.com/problems/maximum-depth-of-binary-tree/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010100004', 'b0d5a000-0000-4000-8000-000000001010', 'Invert Binary Tree', 'https://leetcode.com/problems/invert-binary-tree/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010100005', 'b0d5a000-0000-4000-8000-000000001010', 'Same Tree', 'https://leetcode.com/problems/same-tree/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010100006', 'b0d5a000-0000-4000-8000-000000001010', 'Binary Tree Level Order Traversal', 'https://leetcode.com/problems/binary-tree-level-order-traversal/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010110001', 'b0d5a000-0000-4000-8000-000000001011', 'Binary Search Tree', 'https://www.programiz.com/dsa/binary-search-tree', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010110002', 'b0d5a000-0000-4000-8000-000000001011', 'Search in a Binary Search Tree', 'https://leetcode.com/problems/search-in-a-binary-search-tree/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010110003', 'b0d5a000-0000-4000-8000-000000001011', 'Validate Binary Search Tree', 'https://leetcode.com/problems/validate-binary-search-tree/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010110004', 'b0d5a000-0000-4000-8000-000000001011', 'Kth Smallest Element in a BST', 'https://leetcode.com/problems/kth-smallest-element-in-a-bst/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010120001', 'b0d5a000-0000-4000-8000-000000001012', 'Heap', 'https://www.programiz.com/dsa/heap-data-structure', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010120002', 'b0d5a000-0000-4000-8000-000000001012', 'Heap', 'https://www.techinterviewhandbook.org/algorithms/heap/', 'backup', 'Tech Interview Handbook', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010120003', 'b0d5a000-0000-4000-8000-000000001012', 'Last Stone Weight', 'https://leetcode.com/problems/last-stone-weight/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010120004', 'b0d5a000-0000-4000-8000-000000001012', 'Kth Largest Element in an Array', 'https://leetcode.com/problems/kth-largest-element-in-an-array/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010120005', 'b0d5a000-0000-4000-8000-000000001012', 'Top K Frequent Elements', 'https://leetcode.com/problems/top-k-frequent-elements/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010130001', 'b0d5a000-0000-4000-8000-000000001013', 'Introduction to Graphs', 'https://usaco.guide/bronze/intro-graphs', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010130002', 'b0d5a000-0000-4000-8000-000000001013', 'Graph Traversal', 'https://usaco.guide/silver/graph-traversal', 'backup', 'USACO Guide', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010130003', 'b0d5a000-0000-4000-8000-000000001013', 'Flood Fill', 'https://leetcode.com/problems/flood-fill/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010130004', 'b0d5a000-0000-4000-8000-000000001013', 'Find if Path Exists in Graph', 'https://leetcode.com/problems/find-if-path-exists-in-graph/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010130005', 'b0d5a000-0000-4000-8000-000000001013', 'Number of Islands', 'https://leetcode.com/problems/number-of-islands/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010130006', 'b0d5a000-0000-4000-8000-000000001013', 'Rotting Oranges', 'https://leetcode.com/problems/rotting-oranges/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000020010001', 'b0d5a000-0000-4000-8000-000000002001', 'Binary', 'https://www.techinterviewhandbook.org/algorithms/binary/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000020010002', 'b0d5a000-0000-4000-8000-000000002001', 'Bits manipulation', 'https://www.geeksforgeeks.org/dsa/bits-manipulation-important-tactics/', 'backup', 'GeeksforGeeks', NULL, 2),
    ('b0d5a000-0000-4000-8000-000020010003', 'b0d5a000-0000-4000-8000-000000002001', 'Single Number', 'https://leetcode.com/problems/single-number/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000020010004', 'b0d5a000-0000-4000-8000-000000002001', 'Number of 1 Bits', 'https://leetcode.com/problems/number-of-1-bits/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000020010005', 'b0d5a000-0000-4000-8000-000000002001', 'Counting Bits', 'https://leetcode.com/problems/counting-bits/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010140001', 'b0d5a000-0000-4000-8000-000000001014', 'Two Pointers', 'https://usaco.guide/silver/two-pointers', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010140002', 'b0d5a000-0000-4000-8000-000000001014', 'Two Sum II - Input Array Is Sorted', 'https://leetcode.com/problems/two-sum-ii-input-array-is-sorted/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010140003', 'b0d5a000-0000-4000-8000-000000001014', 'Container With Most Water', 'https://leetcode.com/problems/container-with-most-water/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010140004', 'b0d5a000-0000-4000-8000-000000001014', '3Sum', 'https://leetcode.com/problems/3sum/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010150001', 'b0d5a000-0000-4000-8000-000000001015', 'Sliding Window', 'https://usaco.guide/gold/sliding-window', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010150002', 'b0d5a000-0000-4000-8000-000000001015', 'Maximum Average Subarray I', 'https://leetcode.com/problems/maximum-average-subarray-i/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010150003', 'b0d5a000-0000-4000-8000-000000001015', 'Longest Substring Without Repeating Characters', 'https://leetcode.com/problems/longest-substring-without-repeating-characters/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010150004', 'b0d5a000-0000-4000-8000-000000001015', 'Minimum Size Subarray Sum', 'https://leetcode.com/problems/minimum-size-subarray-sum/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010150005', 'b0d5a000-0000-4000-8000-000000001015', 'Permutation in String', 'https://leetcode.com/problems/permutation-in-string/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010160001', 'b0d5a000-0000-4000-8000-000000001016', 'Introduction to Prefix Sums', 'https://usaco.guide/silver/prefix-sums', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010160002', 'b0d5a000-0000-4000-8000-000000001016', 'Range Sum Query - Immutable', 'https://leetcode.com/problems/range-sum-query-immutable/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010160003', 'b0d5a000-0000-4000-8000-000000001016', 'Product of Array Except Self', 'https://leetcode.com/problems/product-of-array-except-self/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010160004', 'b0d5a000-0000-4000-8000-000000001016', 'Subarray Sum Equals K', 'https://leetcode.com/problems/subarray-sum-equals-k/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010170001', 'b0d5a000-0000-4000-8000-000000001017', 'Binary Search', 'https://usaco.guide/silver/binary-search', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010170002', 'b0d5a000-0000-4000-8000-000000001017', 'Koko Eating Bananas', 'https://leetcode.com/problems/koko-eating-bananas/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010170003', 'b0d5a000-0000-4000-8000-000000001017', 'Find Minimum in Rotated Sorted Array', 'https://leetcode.com/problems/find-minimum-in-rotated-sorted-array/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010170004', 'b0d5a000-0000-4000-8000-000000001017', 'Search in Rotated Sorted Array', 'https://leetcode.com/problems/search-in-rotated-sorted-array/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010180001', 'b0d5a000-0000-4000-8000-000000001018', 'Introduction to Monotonic Stack', 'https://www.geeksforgeeks.org/dsa/introduction-to-monotonic-stack-2/', 'primary', 'GeeksforGeeks', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010180002', 'b0d5a000-0000-4000-8000-000000001018', 'Next Greater Element I', 'https://leetcode.com/problems/next-greater-element-i/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010180003', 'b0d5a000-0000-4000-8000-000000001018', 'Daily Temperatures', 'https://leetcode.com/problems/daily-temperatures/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010180004', 'b0d5a000-0000-4000-8000-000000001018', 'Online Stock Span', 'https://leetcode.com/problems/online-stock-span/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010190001', 'b0d5a000-0000-4000-8000-000000001019', 'Interval', 'https://www.techinterviewhandbook.org/algorithms/interval/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010190002', 'b0d5a000-0000-4000-8000-000000001019', 'Custom Comparators', 'https://usaco.guide/silver/sorting-custom', 'backup', 'USACO Guide', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010190003', 'b0d5a000-0000-4000-8000-000000001019', 'Merge Intervals', 'https://leetcode.com/problems/merge-intervals/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010190004', 'b0d5a000-0000-4000-8000-000000001019', 'Insert Interval', 'https://leetcode.com/problems/insert-interval/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010190005', 'b0d5a000-0000-4000-8000-000000001019', 'Non-overlapping Intervals', 'https://leetcode.com/problems/non-overlapping-intervals/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010200001', 'b0d5a000-0000-4000-8000-000000001020', 'Greedy Algorithms with Sorting', 'https://usaco.guide/silver/greedy-sorting', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010200002', 'b0d5a000-0000-4000-8000-000000001020', 'Assign Cookies', 'https://leetcode.com/problems/assign-cookies/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010200003', 'b0d5a000-0000-4000-8000-000000001020', 'Jump Game', 'https://leetcode.com/problems/jump-game/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010200004', 'b0d5a000-0000-4000-8000-000000001020', 'Gas Station', 'https://leetcode.com/problems/gas-station/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010210001', 'b0d5a000-0000-4000-8000-000000001021', 'Tree', 'https://www.techinterviewhandbook.org/algorithms/tree/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010210002', 'b0d5a000-0000-4000-8000-000000001021', 'Diameter of Binary Tree', 'https://leetcode.com/problems/diameter-of-binary-tree/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010210003', 'b0d5a000-0000-4000-8000-000000001021', 'Balanced Binary Tree', 'https://leetcode.com/problems/balanced-binary-tree/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010210004', 'b0d5a000-0000-4000-8000-000000001021', 'Binary Tree Right Side View', 'https://leetcode.com/problems/binary-tree-right-side-view/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010210005', 'b0d5a000-0000-4000-8000-000000001021', 'Construct Binary Tree from Preorder and Inorder Traversal', 'https://leetcode.com/problems/construct-binary-tree-from-preorder-and-inorder-traversal/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010220001', 'b0d5a000-0000-4000-8000-000000001022', 'Backtracking Algorithm', 'https://www.programiz.com/dsa/backtracking-algorithm', 'primary', 'Programiz', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010220002', 'b0d5a000-0000-4000-8000-000000001022', 'Backtracking Algorithm', 'https://www.geeksforgeeks.org/dsa/backtracking-algorithms/', 'backup', 'GeeksforGeeks', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010220003', 'b0d5a000-0000-4000-8000-000000001022', 'Subsets', 'https://leetcode.com/problems/subsets/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010220004', 'b0d5a000-0000-4000-8000-000000001022', 'Permutations', 'https://leetcode.com/problems/permutations/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010220005', 'b0d5a000-0000-4000-8000-000000001022', 'Combination Sum', 'https://leetcode.com/problems/combination-sum/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010220006', 'b0d5a000-0000-4000-8000-000000001022', 'Word Search', 'https://leetcode.com/problems/word-search/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010230001', 'b0d5a000-0000-4000-8000-000000001023', 'Introduction to DP', 'https://usaco.guide/gold/intro-dp', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010230002', 'b0d5a000-0000-4000-8000-000000001023', 'Dynamic programming', 'https://www.techinterviewhandbook.org/algorithms/dynamic-programming/', 'backup', 'Tech Interview Handbook', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010230003', 'b0d5a000-0000-4000-8000-000000001023', 'Climbing Stairs', 'https://leetcode.com/problems/climbing-stairs/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010230004', 'b0d5a000-0000-4000-8000-000000001023', 'House Robber', 'https://leetcode.com/problems/house-robber/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010230005', 'b0d5a000-0000-4000-8000-000000001023', 'Coin Change', 'https://leetcode.com/problems/coin-change/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010230006', 'b0d5a000-0000-4000-8000-000000001023', 'Longest Increasing Subsequence', 'https://leetcode.com/problems/longest-increasing-subsequence/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010240001', 'b0d5a000-0000-4000-8000-000000001024', 'Paths on Grids', 'https://usaco.guide/gold/paths-grids', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010240002', 'b0d5a000-0000-4000-8000-000000001024', 'Knapsack DP', 'https://usaco.guide/gold/knapsack', 'backup', 'USACO Guide', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010240003', 'b0d5a000-0000-4000-8000-000000001024', 'Unique Paths', 'https://leetcode.com/problems/unique-paths/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010240004', 'b0d5a000-0000-4000-8000-000000001024', 'Longest Common Subsequence', 'https://leetcode.com/problems/longest-common-subsequence/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010240005', 'b0d5a000-0000-4000-8000-000000001024', 'Partition Equal Subset Sum', 'https://leetcode.com/problems/partition-equal-subset-sum/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010240006', 'b0d5a000-0000-4000-8000-000000001024', 'Word Break', 'https://leetcode.com/problems/word-break/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000010250001', 'b0d5a000-0000-4000-8000-000000001025', 'Topological Sort', 'https://usaco.guide/gold/toposort', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010250002', 'b0d5a000-0000-4000-8000-000000001025', 'Disjoint Set Union', 'https://usaco.guide/gold/dsu', 'backup', 'USACO Guide', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010250003', 'b0d5a000-0000-4000-8000-000000001025', 'Course Schedule', 'https://leetcode.com/problems/course-schedule/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010250004', 'b0d5a000-0000-4000-8000-000000001025', 'Course Schedule II', 'https://leetcode.com/problems/course-schedule-ii/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010250005', 'b0d5a000-0000-4000-8000-000000001025', 'Number of Provinces', 'https://leetcode.com/problems/number-of-provinces/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010250006', 'b0d5a000-0000-4000-8000-000000001025', 'Redundant Connection', 'https://leetcode.com/problems/redundant-connection/', 'practice', 'LeetCode', NULL, 6),
    ('b0d5a000-0000-4000-8000-000020020001', 'b0d5a000-0000-4000-8000-000000002002', 'Shortest Paths', 'https://usaco.guide/gold/shortest-paths', 'primary', 'USACO Guide', NULL, 1),
    ('b0d5a000-0000-4000-8000-000020020002', 'b0d5a000-0000-4000-8000-000000002002', 'Network Delay Time', 'https://leetcode.com/problems/network-delay-time/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000020020003', 'b0d5a000-0000-4000-8000-000000002002', 'Path With Minimum Effort', 'https://leetcode.com/problems/path-with-minimum-effort/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000020020004', 'b0d5a000-0000-4000-8000-000000002002', 'Cheapest Flights Within K Stops', 'https://leetcode.com/problems/cheapest-flights-within-k-stops/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000020030001', 'b0d5a000-0000-4000-8000-000000002003', 'Trie', 'https://www.techinterviewhandbook.org/algorithms/trie/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000020030002', 'b0d5a000-0000-4000-8000-000000002003', 'Implement Trie (Prefix Tree)', 'https://leetcode.com/problems/implement-trie-prefix-tree/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000020030003', 'b0d5a000-0000-4000-8000-000000002003', 'Design Add and Search Words Data Structure', 'https://leetcode.com/problems/design-add-and-search-words-data-structure/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010260001', 'b0d5a000-0000-4000-8000-000000001026', 'Array', 'https://www.techinterviewhandbook.org/algorithms/array/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010260002', 'b0d5a000-0000-4000-8000-000000001026', 'Trapping Rain Water', 'https://leetcode.com/problems/trapping-rain-water/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010260003', 'b0d5a000-0000-4000-8000-000000001026', 'Minimum Window Substring', 'https://leetcode.com/problems/minimum-window-substring/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010260004', 'b0d5a000-0000-4000-8000-000000001026', 'Sliding Window Maximum', 'https://leetcode.com/problems/sliding-window-maximum/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010260005', 'b0d5a000-0000-4000-8000-000000001026', 'Largest Rectangle in Histogram', 'https://leetcode.com/problems/largest-rectangle-in-histogram/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010270001', 'b0d5a000-0000-4000-8000-000000001027', 'Graph', 'https://www.techinterviewhandbook.org/algorithms/graph/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010270002', 'b0d5a000-0000-4000-8000-000000001027', 'Merge k Sorted Lists', 'https://leetcode.com/problems/merge-k-sorted-lists/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000010270003', 'b0d5a000-0000-4000-8000-000000001027', 'Find Median from Data Stream', 'https://leetcode.com/problems/find-median-from-data-stream/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000010270004', 'b0d5a000-0000-4000-8000-000000001027', 'Binary Tree Maximum Path Sum', 'https://leetcode.com/problems/binary-tree-maximum-path-sum/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000010270005', 'b0d5a000-0000-4000-8000-000000001027', 'Word Ladder', 'https://leetcode.com/problems/word-ladder/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000010280001', 'b0d5a000-0000-4000-8000-000000001028', 'LeetCode contests', 'https://leetcode.com/contest/', 'primary', 'LeetCode', NULL, 1),
    ('b0d5a000-0000-4000-8000-000010290001', 'b0d5a000-0000-4000-8000-000000001029', 'Problem-solving techniques', 'https://www.techinterviewhandbook.org/coding-interview-techniques/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000020040001', 'b0d5a000-0000-4000-8000-000000002004', 'Dynamic programming', 'https://www.techinterviewhandbook.org/algorithms/dynamic-programming/', 'primary', 'Tech Interview Handbook', NULL, 1),
    ('b0d5a000-0000-4000-8000-000020040002', 'b0d5a000-0000-4000-8000-000000002004', 'Longest Increasing Path in a Matrix', 'https://leetcode.com/problems/longest-increasing-path-in-a-matrix/', 'practice', 'LeetCode', NULL, 2),
    ('b0d5a000-0000-4000-8000-000020040003', 'b0d5a000-0000-4000-8000-000000002004', 'Burst Balloons', 'https://leetcode.com/problems/burst-balloons/', 'practice', 'LeetCode', NULL, 3),
    ('b0d5a000-0000-4000-8000-000020040004', 'b0d5a000-0000-4000-8000-000000002004', 'Distinct Subsequences', 'https://leetcode.com/problems/distinct-subsequences/', 'practice', 'LeetCode', NULL, 4),
    ('b0d5a000-0000-4000-8000-000020040005', 'b0d5a000-0000-4000-8000-000000002004', 'Regular Expression Matching', 'https://leetcode.com/problems/regular-expression-matching/', 'practice', 'LeetCode', NULL, 5),
    ('b0d5a000-0000-4000-8000-000020050001', 'b0d5a000-0000-4000-8000-000000002005', 'Codeforces contests', 'https://codeforces.com/contests', 'primary', 'Codeforces', NULL, 1)
) AS v(id, study_topic_id, title, url, kind, source, language, sort_order)
ON CONFLICT (id) DO NOTHING;
