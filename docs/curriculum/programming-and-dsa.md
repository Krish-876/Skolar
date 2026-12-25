# Programming and DSA: a map for a complete beginner (`programming`, `dsa`)

**Status: approved.** Seeded by `supabase/migrations/20270101090000_programming_dsa_tracks.sql`;
`backend/tests/test_programming_dsa_curriculum.py` fails if this file and the migration
differ. Links checked on 2026-12-25 (see the end).

This file is a **map of topics**, not a fixed course. Nova chooses each student's route
through it, using the level check, the prerequisites, must-have or extra, and the
student's language. Skolar does not teach this material: every topic links to free pages
and free problems.

Two tracks:

1. **`programming`**: from a first program to functions, arrays and strings, and basic
   complexity. For someone who has never written code.
2. **`dsa`**: basics, then patterns, then hard and timed problems. Its first topics need
   `programming`, but a student who can already program starts `dsa` directly.

## Total must-have time

| | Must-have | Extra |
|---|---|---|
| `programming` (13 must + 2 extra topics) | 1235 min ≈ 21 h | 265 min ≈ 4 h |
| `dsa` (29 must + 5 extra topics) | 5435 min ≈ 91 h | 1050 min ≈ 18 h |
| **Both** | **6670 min ≈ 111 h** | 1315 min ≈ 22 h |

This is an estimate for a beginner going through every topic, not a measurement. **The
hours exclude revision**: going back over old topics and re-solving problems is not
counted. They also exclude the level check. At 1 hour a day the must-have topics take
about 16 weeks; at 2 hours a day about 8 weeks.
A student who passes part of the level check needs less.

### How the minutes were worked out

`minutes = learning allowance + sum of the time for each linked problem`

* **Learning allowance** (reading the linked page and trying its examples): 20 minutes for
  a first guided step, 30 for a small idea, 45 for a normal topic and 60 for a big new idea
  (complexity, recursion, sorting algorithms, linked lists, trees, graphs, backtracking,
  DP). The hard and timed topics have none: the problems are the work.
* **Time per problem**, at a beginner's pace, including getting stuck, reading the
  solution afterwards and fixing your own code:

  | Kind of problem | Minutes |
  |---|---|
  | guided: HackerRank C++ tutorial step, or one of the first three LeetCode problems (D1) | 10 |
  | CF 800: Codeforces problem rated 800 | 20 |
  | CF 900-1000: Codeforces problem rated 900 or 1000 | 30 |
  | LC easy | 30 |
  | LC medium | 45 |
  | LC hard | 75 |
  | session: a timed contest or mock interview | its length + review time, as written |

  Codeforces ratings and LeetCode difficulties were read from each site on 2026-12-25.
* **Other allowances**: P11 gets 30 minutes of written work (tracing code on paper), and
  P12 30 minutes to redo one of the student's own wrong answers.
* These are our own planning numbers, not measurements. Only the problems in a topic's
  check are counted; extra practice is not.
* Every total on this page is the sum of the Minutes column, and every Minutes value is
  computed from its working. The test checks both.

## Level check

The student can try a few problems for a part, **alone**: no hints, no solutions, no AI
help, within the time given. None of these problems is used by a topic, so a topic's own
problems stay a fresh test.

| Part | Problems | Time | What solving all of them alone suggests | Counts as known | Likely known, confirmed later |
|---|---|---|---|---|---|
| Programming | [236A Boy or Girl](https://codeforces.com/problemset/problem/236/A) (Codeforces), tests P9<br>[281A Word Capitalization](https://codeforces.com/problemset/problem/281/A) (Codeforces), tests P9<br>[266B Queue at the School](https://codeforces.com/problemset/problem/266/B) (Codeforces), tests P8 | 60 minutes for all three | The student can read input, loop, branch, and work with strings and arrays. | P9, P8 | P1, P2, P3, P4, P5, P6, P7, P10, P11, P12, P13 |
| DSA basics | [Isomorphic Strings](https://leetcode.com/problems/isomorphic-strings/) (LeetCode), tests D4<br>[Path Sum](https://leetcode.com/problems/path-sum/) (LeetCode), tests D10<br>[Search a 2D Matrix](https://leetcode.com/problems/search-a-2d-matrix/) (LeetCode), tests D7 | 75 minutes for all three | The student can use maps, recursion on trees and binary search. | D4, D10, D7 | D1, D2, D3, D5, D6, D8, D9, D11, D12, D13 |
| DSA patterns | [Longest Repeating Character Replacement](https://leetcode.com/problems/longest-repeating-character-replacement/) (LeetCode), tests D15<br>[Decode Ways](https://leetcode.com/problems/decode-ways/) (LeetCode), tests D23<br>[Letter Combinations of a Phone Number](https://leetcode.com/problems/letter-combinations-of-a-phone-number/) (LeetCode), tests D22 | 120 minutes for all three | The student can recognise and apply common patterns: sliding window, DP and backtracking. | D15, D23, D22 | D14, D16, D17, D18, D19, D20, D21, D24, D25 |
| DSA hard | [First Missing Positive](https://leetcode.com/problems/first-missing-positive/) (LeetCode), tests D26<br>[Reverse Nodes in k-Group](https://leetcode.com/problems/reverse-nodes-in-k-group/) (LeetCode), tests D27 | 90 minutes for both | The student can finish hard problems alone. | D26, D27 | - |

**Order.** The student chooses which part to start with. If they pass it (every problem
accepted alone within the time), offer the next part up. If they fail it, go down one part.
The check ends when the student stops, passes DSA hard, fails programming, or fails a part
when the part below it is already passed. It also ends when the student fails DSA basics
after solving at least one DSA level-check problem alone: programming is then already proved
(see below), so the programming part is not offered. A student who stops in the middle of a
part carries on with that part next time.

**Results.** For each problem the student taps one result: *solved alone* (accepted with no
hints, no solutions and no AI help, within the time shown for the part), *needed help* or
*couldn't solve*. A result can be corrected on the day it was recorded (the date in India).
After that it stays: a problem seen before is no longer a fresh test. The student can still
learn the topic normally.

**A topic the check tested.** A topic counts as known when every level-check problem that
tests it was solved alone, in a passed part or not. A topic with a problem that was not
solved alone is *failed*: it is never known or likely known, whatever any other rule below
says, and is learnt normally. The one exception is a programming topic proved by a DSA
problem solved alone (below).

**Passing a part means "likely known", not known.**

* The topics the check tested directly (the "Counts as known" column) count as known.
* Every other must-have topic in that part (the last column) is confirmed later with one
  problem from its own linked problems: the hardest one usable in the student's language
  (see [Problem kinds](#problem-kinds)). Only that problem confirms it: solved alone, the
  topic is known; needed help or couldn't solve, it is learnt normally. Nova may move on to
  later topics meanwhile, but must not count those topics as done until they are confirmed.
* A likely known topic with no linked problem usable in the student's language cannot be
  confirmed, so it is learnt normally.
* Extra topics in a passed part are not counted as known; they stay optional.
* P11 applies only to students working in C++.
* D28 and D29 are never "likely known": see below.

**Parts below the one the student passed, left untried.**

* An untried DSA part below a passed part counts as "likely known", as if it had been
  passed: every must-have topic in it, including the ones its level-check problems test,
  is confirmed later with one problem from its own linked problems.

**Solving a DSA problem alone proves programming.** Any DSA level-check problem solved alone
(in a passed part, a failed one, or one stopped in the middle) proves programming, even when
the programming part was tried and failed: P1 to P10 and P12 count as known, and P13 is likely
known, confirmed by its own hardest usable problem. It also makes D1 ("Your first LeetCode
problems") known: solving any LeetCode problem alone shows the student can already work on
LeetCode. P11 is not affected: it is still offered to students working in C++, and skipped for
the others.

**Failing a part.** In a failed part (or one the student stopped in the middle of), the
topics whose problems were all solved alone still count as known, and their must-have
prerequisites in the same part, directly or through other topics of that part, are likely
known. Every other topic of the part is learnt normally.

**The check and the self-stated level.** For `programming` and `dsa`, once the student has any
level-check result it decides, and the level they stated for those tracks is not used. A
student who only says they know DSA is offered the level check instead.

The level check does not show speed under contest conditions or explaining aloud, so D28
and D29 are offered to every student who reaches them. The level check and every result are
stored by `supabase/migrations/20270103090000_level_check.sql`; the rules are in
`backend/nova/services/level_check.py`.

## Problem kinds

The kind of each linked problem, in the order of the topic's Linked problems column, from
the kinds in [How the minutes were worked out](#how-the-minutes-were-worked-out). Entries
without a link are not listed. A problem's minutes are its kind's minutes
(`study_resources.est_minutes`). The hardest problem is the one with the most minutes; of
two with the same minutes, the later one.

* P1: guided
* P2: guided, guided, CF 800
* P3: CF 900-1000, CF 800, CF 800
* P4: guided, CF 800, CF 800
* P5: guided, CF 800, CF 800, CF 800
* P6: CF 800, CF 900-1000, CF 800
* P7: guided, CF 800, CF 800
* P8: guided, CF 800, CF 800
* P9: guided, CF 800, CF 800, CF 900-1000, CF 800
* P10: CF 900-1000, CF 800, CF 800
* P11: guided
* P13: LC easy, LC easy
* PX1: guided, guided
* D1: guided, guided, guided
* D2: LC easy, LC easy, LC easy, LC easy
* D3: LC easy, LC easy, LC easy
* D4: LC easy, LC easy, LC easy, LC medium
* D5: LC easy, LC easy, LC medium
* D6: LC medium, LC medium
* D7: LC easy, LC easy, LC easy, LC easy
* D8: LC easy, LC easy, LC easy, LC easy
* D9: LC easy, LC easy, LC medium, LC medium
* D10: LC easy, LC easy, LC easy, LC medium
* D11: LC easy, LC medium, LC medium
* D12: LC easy, LC medium, LC medium
* D13: LC easy, LC easy, LC medium, LC medium
* DX1: LC easy, LC easy, LC easy
* D14: LC medium, LC medium, LC medium
* D15: LC easy, LC medium, LC medium, LC medium
* D16: LC easy, LC medium, LC medium
* D17: LC medium, LC medium, LC medium
* D18: LC easy, LC medium, LC medium
* D19: LC medium, LC medium, LC medium
* D20: LC easy, LC medium, LC medium
* D21: LC easy, LC easy, LC medium, LC medium
* D22: LC medium, LC medium, LC medium, LC medium
* D23: LC easy, LC medium, LC medium, LC medium
* D24: LC medium, LC medium, LC medium, LC medium
* D25: LC medium, LC medium, LC medium, LC medium
* DX2: LC medium, LC medium, LC medium
* DX3: LC medium, LC medium
* D26: LC hard, LC hard, LC hard, LC hard
* D27: LC hard, LC hard, LC hard, LC hard
* DX4: LC hard, LC hard, LC hard, LC hard

## Must-have or extra (`is_optional`)

* **must** (`is_optional = false`): needed for a typical internship or placement coding
  round.
* **extra** (`is_optional = true`): useful, but a student short of time can leave it.
  Nothing must-have depends on an extra topic.

## "You can move on when..." and linked problems

Every topic has a short check (`move_on_check`) and the linked problems it names. The check
is the student's own: Skolar does not see their submissions. "Accepted" means accepted by
the judge without having looked at a solution for that problem. Submitting needs a free
account on the judge (HackerRank, Codeforces or LeetCode). No LeetCode Premium problem is
used.

Each linked problem with a link is a `'practice'` row in `study_resources`. The Counter
column is `counter_total`: the number of linked problems, so progress can show "2 of 4".
Entries without a link count too: P12 one, PX2 ten, and one for each contest or mock
interview in D28, D29 and DX5.

## Topic notes: why, how deep, what to skip

Every topic has three short lines, listed under its part below the tables: why it matters
for placements (`why_it_matters`), how deep to go (`how_deep`) and what to skip
(`what_to_skip`), each at most 200 characters.

## Language

* **Links are written for C++ first.** C++ continues from C, which BITS students meet in
  their first-year programming course, and is the most common language in Indian
  placement coding rounds. Links for other languages can be added later.
* **Topic names and checks are language-neutral**, so a topic stays the same when links in
  another language are added.
* **Each link has an optional language** (`study_resources.language`). "C++" in a link's
  brackets means it is C++-specific and is stored as `'cpp'` (Learn C++, cppreference, the
  HackerRank C++ tutorial problems). A link without it works in any language and has no
  language stored (Codeforces, LeetCode, USACO Guide, Programiz, GeeksforGeeks and Tech
  Interview Handbook show several languages or none).
* **C++-only topics** are marked "C++ only" in the Language column: only P11 (references
  and pointers). There is no topic-level language column: the mark lives in this document,
  and P11's "why it matters" note starts with "C++ only." so Nova can see it.
* **The student's language** is one saved setting (`student_coding_language`): C++, Java,
  Python or other. Skolar asks which one they know and never suggests switching, to C++ or to
  anything else. Chat, the weekly plan, the links and the forecast all read this one setting.
  With no language saved, everything is exactly as it was before the setting existed.
* **Saving it from chat.** When a student says which language they know or want to use, Nova
  asks to remember it. Code reads the language from the student's own words and leaves out any
  language they reject ("I know Java, not C++" saves Java; "I don't know Java" saves nothing).
  If two languages remain, or they only name C, nothing is saved and Nova asks which of C++,
  Java, Python or another language they want to use.
* **Students not working in C++** (Java, Python or other): P11 is skipped. A linked problem
  stored with language `'cpp'` (the HackerRank C++ tutorial steps) does not count for them:
  the topic's problem count leaves it out and its minutes come off the topic's minutes. Their
  move-on check is the one listed below, where the topic has one. In the programming track
  they are told plainly that the beginner steps are written in C++ for now; learning links in
  C++ are still shown, marked C++.

Move-on checks for students not working in C++ (`study_topics.move_on_check_not_cpp`), for
every topic with a linked problem stored as `'cpp'`, except P11:

* P1: You wrote and ran a program in your language that prints a message, then changed the message and ran it again yourself.
* P2: 50A accepted.
* P4: Both Codeforces problems accepted.
* P5: All three Codeforces problems accepted.
* P7: Both Codeforces problems accepted, each using at least one function of your own that the rest of the program calls.
* P8: Both Codeforces problems accepted, using an array that can grow.
* P9: All four Codeforces problems accepted.
* PX1: You grouped related values into a struct or class of your own and used it in a program that runs.

## Stages

`study_topics.stage` allows only `foundation` and `interview`. The parts are finer and are
not stored:

* `programming`: every topic is `foundation`.
* `dsa`: basics and patterns are `foundation`; hard and timed are `interview`, so the
  planner holds them back until their prerequisites are done (unless the student is
  `comfortable` in `dsa`).

## Prerequisites

* **Across tracks.** D1 needs P7 and P8; some DSA topics need P9, P11 or P13. Under the
  planner's rule, a prerequisite that is not planned (done, skipped, or in a track the
  student has not started) counts as met, so a student who can already program is not
  blocked.
* **Big-O.** Every topic whose check or notes use Big-O has P13 among its prerequisites,
  directly or through another topic: D2, D6, D7 and D18 list it, and the rest reach it
  through them. No programming topic before P13 uses Big-O. The test checks this.

## Pace

Every topic has `target_week` empty. The pace will come from the student's internship or
placement date; that is a separate change.

## Schema

`20270101090000_programming_dsa_tracks.sql` adds, before seeding:

* `study_topics.move_on_check` (at most 300 characters), `why_it_matters`, `how_deep` and
  `what_to_skip` (at most 200 characters each). All are nullable and not blank when set;
  existing topics keep them empty.
* `study_resources.kind` value `'practice'`, for linked problems.
* `study_resources.sort_order` (default 0; existing links keep 0) and
  `study_resources.language` (nullable; `'cpp'` here).

The app shows only `primary` and `backup` links
(`lib/features/placement/data/placement_datasource.dart`), so it ignores practice rows
until it is taught to show them.

`20270103090000_level_check.sql` adds, without changing any existing row a student owns:

* The level check, from the table above: `level_check_parts` (part, order, track, time),
  `level_check_problems` (each problem and the topic it tests) and `level_check_part_topics`
  (each part's must-have topics, what passing the part makes them, and what passing a DSA
  part above it makes them). Read-only for students.
* `study_resources.est_minutes` for every linked problem, from [Problem kinds](#problem-kinds),
  and `study_topics.move_on_check_not_cpp`.
* The student's own rows: `student_coding_language` (one row) and `student_problem_results`
  (one row per tap, on a level-check problem or a linked problem). A student reads and writes
  only their own rows.

## Track names

`programming` is listed in `backend/nova/services/knowledge_tracks.py` (`TRACKS`,
`SHORT_NAMES`, `ALIASES`: "programming basics", "basic programming", "coding basics",
"learn to code", "cpp"; "c++" is left out because after normalising it becomes "c") and in
`lib/features/placement/domain/placement.dart` (`placementTrackNames`), before `dsa`.

## Programming track (`programming`)

IDs: `b0a00000-0000-4000-8000-00000000xxxx`. Stage `foundation` for all. P1 and P2 are
deliberately tiny and guided.

| Key | ID | Topic | Must/extra | Language | Prerequisites | Minutes | How the minutes were worked out | Learn links | Linked problems | Counter | You can move on when... |
|---|---|---|---|---|---|---|---|---|---|---|---|
| P1 | b0a00000-0000-4000-8000-000000001001 | Your first program | must | any | - | 55 | learn 45 + 1 guided 10 | [1.1 Statements and the structure of a program](https://www.learncpp.com/cpp-tutorial/statements-and-the-structure-of-a-program/) (Learn C++, C++) | [Say "Hello, World!" With C++](https://www.hackerrank.com/challenges/cpp-hello-world/problem) (HackerRank, C++) | 1 | Your Hello World is accepted, and you changed the message and ran it again yourself. |
| P2 | b0a00000-0000-4000-8000-000000001002 | Input, output and variables | must | any | P1 | 85 | learn 45 + 2 × guided 10 + 1 CF 800 20 | [1.5 Introduction to iostream](https://www.learncpp.com/cpp-tutorial/introduction-to-iostream-cout-cin-and-endl/) (Learn C++, C++) | [Input and Output](https://www.hackerrank.com/challenges/cpp-input-and-output/problem) (HackerRank, C++)<br>[Basic Data Types](https://www.hackerrank.com/challenges/c-tutorial-basic-data-types/problem) (HackerRank, C++)<br>[50A Domino piling](https://codeforces.com/problemset/problem/50/A) (Codeforces) | 3 | All three accepted. |
| P3 | b0a00000-0000-4000-8000-000000001003 | Arithmetic, number types and overflow | must | any | P2 | 100 | learn 30 + 1 CF 900-1000 30 + 2 × CF 800 20 | [6.2 Arithmetic operators](https://www.learncpp.com/cpp-tutorial/arithmetic-operators/) (Learn C++, C++) | [1A Theatre Square](https://codeforces.com/problemset/problem/1/A) (Codeforces)<br>[617A Elephant](https://codeforces.com/problemset/problem/617/A) (Codeforces)<br>[546A Soldier and Bananas](https://codeforces.com/problemset/problem/546/A) (Codeforces) | 3 | All three accepted, and you can say why the answer to 1A can be too big for a 32-bit integer. |
| P4 | b0a00000-0000-4000-8000-000000001004 | Conditions (if and else) | must | any | P3 | 80 | learn 30 + 1 guided 10 + 2 × CF 800 20 | [4.10 Introduction to if statements](https://www.learncpp.com/cpp-tutorial/introduction-to-if-statements/) (Learn C++, C++) | [Conditional Statements](https://www.hackerrank.com/challenges/c-tutorial-conditional-if-else/problem) (HackerRank, C++)<br>[4A Watermelon](https://codeforces.com/problemset/problem/4/A) (Codeforces)<br>[1328A Divisibility Problem](https://codeforces.com/problemset/problem/1328/A) (Codeforces) | 3 | All three accepted. |
| P5 | b0a00000-0000-4000-8000-000000001005 | Loops | must | any | P4 | 115 | learn 45 + 1 guided 10 + 3 × CF 800 20 | [8.8 Loops and while statements](https://www.learncpp.com/cpp-tutorial/introduction-to-loops-and-while-statements/) (Learn C++, C++) | [For Loop](https://www.hackerrank.com/challenges/c-tutorial-for-loop/problem) (HackerRank, C++)<br>[791A Bear and Big Brother](https://codeforces.com/problemset/problem/791/A) (Codeforces)<br>[977A Wrong Subtraction](https://codeforces.com/problemset/problem/977/A) (Codeforces)<br>[271A Beautiful Year](https://codeforces.com/problemset/problem/271/A) (Codeforces) | 4 | All four accepted. |
| P6 | b0a00000-0000-4000-8000-000000001006 | Nested loops and grids | must | any | P5 | 100 | learn 30 + 2 × CF 800 20 + 1 CF 900-1000 30 | [8.10 For statements](https://www.learncpp.com/cpp-tutorial/for-statements/) (Learn C++, C++) | [263A Beautiful Matrix](https://codeforces.com/problemset/problem/263/A) (Codeforces)<br>[69A Young Physicist](https://codeforces.com/problemset/problem/69/A) (Codeforces)<br>[231A Team](https://codeforces.com/problemset/problem/231/A) (Codeforces) | 3 | All three accepted, and you can trace the loops of 263A by hand for a 2 by 2 grid. |
| P7 | b0a00000-0000-4000-8000-000000001007 | Functions | must | any | P5 | 95 | learn 45 + 1 guided 10 + 2 × CF 800 20 | [2.1 Introduction to functions](https://www.learncpp.com/cpp-tutorial/introduction-to-functions/) (Learn C++, C++) | [Functions](https://www.hackerrank.com/challenges/c-tutorial-functions/problem) (HackerRank, C++)<br>[110A Nearly Lucky Number](https://codeforces.com/problemset/problem/110/A) (Codeforces)<br>[116A Tram](https://codeforces.com/problemset/problem/116/A) (Codeforces) | 3 | All three accepted, each using at least one function of your own that the rest of the program calls. |
| P8 | b0a00000-0000-4000-8000-000000001008 | Arrays and lists | must | any | P6 | 95 | learn 45 + 1 guided 10 + 2 × CF 800 20 | [16.2 Introduction to std::vector](https://www.learncpp.com/cpp-tutorial/introduction-to-stdvector-and-list-constructors/) (Learn C++, C++) | [Arrays Introduction](https://www.hackerrank.com/challenges/arrays-introduction/problem) (HackerRank, C++)<br>[158A Next Round](https://codeforces.com/problemset/problem/158/A) (Codeforces)<br>[200B Drinks](https://codeforces.com/problemset/problem/200/B) (Codeforces) | 3 | All three accepted, using an array that can grow. |
| P9 | b0a00000-0000-4000-8000-000000001009 | Strings | must | any | P8 | 145 | learn 45 + 1 guided 10 + 3 × CF 800 20 + 1 CF 900-1000 30 | [5.7 Introduction to std::string](https://www.learncpp.com/cpp-tutorial/introduction-to-stdstring/) (Learn C++, C++) | [Strings](https://www.hackerrank.com/challenges/c-tutorial-strings/problem) (HackerRank, C++)<br>[71A Way Too Long Words](https://codeforces.com/problemset/problem/71/A) (Codeforces)<br>[112A Petya and Strings](https://codeforces.com/problemset/problem/112/A) (Codeforces)<br>[118A String Task](https://codeforces.com/problemset/problem/118/A) (Codeforces)<br>[59A Word](https://codeforces.com/problemset/problem/59/A) (Codeforces) | 5 | All five accepted. |
| P10 | b0a00000-0000-4000-8000-000000001010 | Sorting with the built-in sort | must | any | P8 | 100 | learn 30 + 1 CF 900-1000 30 + 2 × CF 800 20 | [Introduction to Sorting](https://usaco.guide/bronze/intro-sorting) (USACO Guide)<br>backup: [std::sort](https://en.cppreference.com/cpp/algorithm/sort) (cppreference, C++) | [160A Twins](https://codeforces.com/problemset/problem/160/A) (Codeforces)<br>[339A Helpful Maths](https://codeforces.com/problemset/problem/339/A) (Codeforces)<br>[141A Amusing Joke](https://codeforces.com/problemset/problem/141/A) (Codeforces) | 3 | All three accepted using your language's built-in sort. |
| P11 | b0a00000-0000-4000-8000-000000001011 | References and pointers | must | C++ only | P7, P8 | 85 | learn 45 + 1 guided 10 + written 30 | [12.7 Introduction to pointers](https://www.learncpp.com/cpp-tutorial/introduction-to-pointers/) (Learn C++, C++) | [Pointer](https://www.hackerrank.com/challenges/c-tutorial-pointer/problem) (HackerRank, C++) | 1 | Accepted, and on paper you can show what a swap function changes when it takes values, references and pointers. |
| P12 | b0a00000-0000-4000-8000-000000001012 | Finding your own bugs | must | any | P9 | 60 | learn 30 + redo one wrong answer 30 | [3.4 Basic debugging tactics](https://www.learncpp.com/cpp-tutorial/basic-debugging-tactics/) (Learn C++, C++) | Any one of your own wrong answers from P3 to P10 | 1 | You found the bug in one of your wrong submissions by printing values or using a debugger, and got it accepted. |
| P13 | b0a00000-0000-4000-8000-000000001013 | Basic complexity (Big-O) | must | any | P10 | 120 | learn 60 + 2 × LC easy 30 | [Time Complexity](https://usaco.guide/bronze/time-comp) (USACO Guide) | [Contains Duplicate](https://leetcode.com/problems/contains-duplicate/) (LeetCode)<br>[Missing Number](https://leetcode.com/problems/missing-number/) (LeetCode) | 2 | Both accepted, and for each you can give the Big-O of a slow and a fast solution and say which would pass for n = 100000. |
| PX1 | b0a00000-0000-4000-8000-000000002001 | Grouping data: structs and classes | extra | any | P7 | 65 | learn 45 + 2 × guided 10 | [13.7 Introduction to structs](https://www.learncpp.com/cpp-tutorial/introduction-to-structs-members-and-member-selection/) (Learn C++, C++) | [Structs](https://www.hackerrank.com/challenges/c-tutorial-struct/problem) (HackerRank, C++)<br>[Class](https://www.hackerrank.com/challenges/c-tutorial-class/problem) (HackerRank, C++) | 2 | Both accepted. |
| PX2 | b0a00000-0000-4000-8000-000000002002 | Ten more easy problems | extra | any | P9 | 200 | 10 × CF 800 | [Codeforces problems rated 800](https://codeforces.com/problemset?tags=800-800) (Codeforces) | Any 10 Codeforces problems rated 800 not listed above | 10 | Ten more accepted. |

## DSA track (`dsa`)

IDs: `b0d5a000-0000-4000-8000-00000000xxxx`. D1 is a tiny guided step: how LeetCode works
(you write one function, not a whole program; Run versus Submit).

### Basics (stage `foundation`)

| Key | ID | Topic | Must/extra | Language | Prerequisites | Minutes | How the minutes were worked out | Learn links | Linked problems | Counter | You can move on when... |
|---|---|---|---|---|---|---|---|---|---|---|---|
| D1 | b0d5a000-0000-4000-8000-000000001001 | Your first LeetCode problems | must | any | P7, P8 | 50 | learn 20 + 3 × guided 10 | [Running Sum of 1d Array (the problem page and its hints)](https://leetcode.com/problems/running-sum-of-1d-array/) (LeetCode) | [Running Sum of 1d Array](https://leetcode.com/problems/running-sum-of-1d-array/) (LeetCode)<br>[Richest Customer Wealth](https://leetcode.com/problems/richest-customer-wealth/) (LeetCode)<br>[Fizz Buzz](https://leetcode.com/problems/fizz-buzz/) (LeetCode) | 3 | All three accepted. |
| D2 | b0d5a000-0000-4000-8000-000000001002 | Arrays: walking through and changing in place | must | any | D1, P13 | 150 | learn 30 + 4 × LC easy 30 | [Introduction to Data Structures](https://usaco.guide/bronze/intro-ds) (USACO Guide) | [Move Zeroes](https://leetcode.com/problems/move-zeroes/) (LeetCode)<br>[Remove Duplicates from Sorted Array](https://leetcode.com/problems/remove-duplicates-from-sorted-array/) (LeetCode)<br>[Merge Sorted Array](https://leetcode.com/problems/merge-sorted-array/) (LeetCode)<br>[Best Time to Buy and Sell Stock](https://leetcode.com/problems/best-time-to-buy-and-sell-stock/) (LeetCode) | 4 | All four accepted, each in O(n). |
| D3 | b0d5a000-0000-4000-8000-000000001003 | Strings: common techniques | must | any | D1, P9 | 120 | learn 30 + 3 × LC easy 30 | [String](https://www.techinterviewhandbook.org/algorithms/string/) (Tech Interview Handbook) | [Reverse String](https://leetcode.com/problems/reverse-string/) (LeetCode)<br>[Valid Palindrome](https://leetcode.com/problems/valid-palindrome/) (LeetCode)<br>[Valid Anagram](https://leetcode.com/problems/valid-anagram/) (LeetCode) | 3 | All three accepted. |
| D4 | b0d5a000-0000-4000-8000-000000001004 | Hashing: sets and maps | must | any | D2 | 180 | learn 45 + 3 × LC easy 30 + 1 LC medium 45 | [Introduction to Sets and Maps](https://usaco.guide/bronze/intro-sets) (USACO Guide)<br>backup: [Hash Table](https://www.programiz.com/dsa/hash-table) (Programiz) | [Intersection of Two Arrays](https://leetcode.com/problems/intersection-of-two-arrays/) (LeetCode)<br>[Two Sum](https://leetcode.com/problems/two-sum/) (LeetCode)<br>[Majority Element](https://leetcode.com/problems/majority-element/) (LeetCode)<br>[Group Anagrams](https://leetcode.com/problems/group-anagrams/) (LeetCode) | 4 | All four accepted, and you can say why Two Sum with a map is O(n). |
| D5 | b0d5a000-0000-4000-8000-000000001005 | Recursion | must | any | D1 | 165 | learn 60 + 2 × LC easy 30 + 1 LC medium 45 | [Introduction to Recursion](https://www.geeksforgeeks.org/dsa/introduction-to-recursion-2/) (GeeksforGeeks)<br>backup: [Recursion](https://www.techinterviewhandbook.org/algorithms/recursion/) (Tech Interview Handbook) | [Fibonacci Number](https://leetcode.com/problems/fibonacci-number/) (LeetCode)<br>[Power of Two](https://leetcode.com/problems/power-of-two/) (LeetCode)<br>[Pow(x, n)](https://leetcode.com/problems/powx-n/) (LeetCode) | 3 | All three accepted with recursion, and you can draw the calls for fib(4). |
| D6 | b0d5a000-0000-4000-8000-000000001006 | Sorting algorithms (merge sort, quick sort) | must | any | D5, P13 | 150 | learn 60 + 2 × LC medium 45 | [Merge Sort](https://www.programiz.com/dsa/merge-sort) (Programiz)<br>backup: [Quicksort](https://www.programiz.com/dsa/quick-sort) (Programiz) | [Sort an Array](https://leetcode.com/problems/sort-an-array/) (LeetCode)<br>[Sort Colors](https://leetcode.com/problems/sort-colors/) (LeetCode) | 2 | Both accepted without the built-in sort (Sort an Array with your own merge sort). |
| D7 | b0d5a000-0000-4000-8000-000000001007 | Binary search | must | any | D2, P13 | 165 | learn 45 + 4 × LC easy 30 | [Binary Search](https://www.programiz.com/dsa/binary-search) (Programiz)<br>backup: [Binary Search](https://usaco.guide/silver/binary-search) (USACO Guide) | [Binary Search](https://leetcode.com/problems/binary-search/) (LeetCode)<br>[Search Insert Position](https://leetcode.com/problems/search-insert-position/) (LeetCode)<br>[First Bad Version](https://leetcode.com/problems/first-bad-version/) (LeetCode)<br>[Sqrt(x)](https://leetcode.com/problems/sqrtx/) (LeetCode) | 4 | All four accepted, and you can say what the low and high ends mean at every step. |
| D8 | b0d5a000-0000-4000-8000-000000001008 | Linked lists | must | any | D5, P11 | 180 | learn 60 + 4 × LC easy 30 | [Linked List](https://www.programiz.com/dsa/linked-list) (Programiz)<br>backup: [Linked List](https://www.techinterviewhandbook.org/algorithms/linked-list/) (Tech Interview Handbook) | [Reverse Linked List](https://leetcode.com/problems/reverse-linked-list/) (LeetCode)<br>[Middle of the Linked List](https://leetcode.com/problems/middle-of-the-linked-list/) (LeetCode)<br>[Merge Two Sorted Lists](https://leetcode.com/problems/merge-two-sorted-lists/) (LeetCode)<br>[Linked List Cycle](https://leetcode.com/problems/linked-list-cycle/) (LeetCode) | 4 | All four accepted. |
| D9 | b0d5a000-0000-4000-8000-000000001009 | Stacks and queues | must | any | D2 | 195 | learn 45 + 2 × LC easy 30 + 2 × LC medium 45 | [Stack](https://www.programiz.com/dsa/stack) (Programiz)<br>backup: [Queue](https://www.programiz.com/dsa/queue) (Programiz) | [Valid Parentheses](https://leetcode.com/problems/valid-parentheses/) (LeetCode)<br>[Implement Queue using Stacks](https://leetcode.com/problems/implement-queue-using-stacks/) (LeetCode)<br>[Min Stack](https://leetcode.com/problems/min-stack/) (LeetCode)<br>[Evaluate Reverse Polish Notation](https://leetcode.com/problems/evaluate-reverse-polish-notation/) (LeetCode) | 4 | All four accepted. |
| D10 | b0d5a000-0000-4000-8000-000000001010 | Binary trees and traversal | must | any | D5, D9 | 195 | learn 60 + 3 × LC easy 30 + 1 LC medium 45 | [Tree Traversal Techniques](https://www.geeksforgeeks.org/dsa/tree-traversals-inorder-preorder-and-postorder/) (GeeksforGeeks)<br>backup: [Binary Tree](https://www.programiz.com/dsa/binary-tree) (Programiz) | [Maximum Depth of Binary Tree](https://leetcode.com/problems/maximum-depth-of-binary-tree/) (LeetCode)<br>[Invert Binary Tree](https://leetcode.com/problems/invert-binary-tree/) (LeetCode)<br>[Same Tree](https://leetcode.com/problems/same-tree/) (LeetCode)<br>[Binary Tree Level Order Traversal](https://leetcode.com/problems/binary-tree-level-order-traversal/) (LeetCode) | 4 | All four accepted. |
| D11 | b0d5a000-0000-4000-8000-000000001011 | Binary search trees | must | any | D10, D7 | 165 | learn 45 + 1 LC easy 30 + 2 × LC medium 45 | [Binary Search Tree](https://www.programiz.com/dsa/binary-search-tree) (Programiz) | [Search in a Binary Search Tree](https://leetcode.com/problems/search-in-a-binary-search-tree/) (LeetCode)<br>[Validate Binary Search Tree](https://leetcode.com/problems/validate-binary-search-tree/) (LeetCode)<br>[Kth Smallest Element in a BST](https://leetcode.com/problems/kth-smallest-element-in-a-bst/) (LeetCode) | 3 | All three accepted. |
| D12 | b0d5a000-0000-4000-8000-000000001012 | Heaps and priority queues | must | any | D10 | 165 | learn 45 + 1 LC easy 30 + 2 × LC medium 45 | [Heap](https://www.programiz.com/dsa/heap-data-structure) (Programiz)<br>backup: [Heap](https://www.techinterviewhandbook.org/algorithms/heap/) (Tech Interview Handbook) | [Last Stone Weight](https://leetcode.com/problems/last-stone-weight/) (LeetCode)<br>[Kth Largest Element in an Array](https://leetcode.com/problems/kth-largest-element-in-an-array/) (LeetCode)<br>[Top K Frequent Elements](https://leetcode.com/problems/top-k-frequent-elements/) (LeetCode) | 3 | All three accepted using a priority queue. |
| D13 | b0d5a000-0000-4000-8000-000000001013 | Graphs: storing them, BFS and DFS | must | any | D4, D9, D10 | 210 | learn 60 + 2 × LC easy 30 + 2 × LC medium 45 | [Introduction to Graphs](https://usaco.guide/bronze/intro-graphs) (USACO Guide)<br>backup: [Graph Traversal](https://usaco.guide/silver/graph-traversal) (USACO Guide) | [Flood Fill](https://leetcode.com/problems/flood-fill/) (LeetCode)<br>[Find if Path Exists in Graph](https://leetcode.com/problems/find-if-path-exists-in-graph/) (LeetCode)<br>[Number of Islands](https://leetcode.com/problems/number-of-islands/) (LeetCode)<br>[Rotting Oranges](https://leetcode.com/problems/rotting-oranges/) (LeetCode) | 4 | All four accepted; at least one with BFS and one with DFS. |
| DX1 | b0d5a000-0000-4000-8000-000000002001 | Bit manipulation basics | extra | any | D1 | 120 | learn 30 + 3 × LC easy 30 | [Binary](https://www.techinterviewhandbook.org/algorithms/binary/) (Tech Interview Handbook)<br>backup: [Bits manipulation](https://www.geeksforgeeks.org/dsa/bits-manipulation-important-tactics/) (GeeksforGeeks) | [Single Number](https://leetcode.com/problems/single-number/) (LeetCode)<br>[Number of 1 Bits](https://leetcode.com/problems/number-of-1-bits/) (LeetCode)<br>[Counting Bits](https://leetcode.com/problems/counting-bits/) (LeetCode) | 3 | All three accepted. |

### Patterns (stage `foundation`)

| Key | ID | Topic | Must/extra | Language | Prerequisites | Minutes | How the minutes were worked out | Learn links | Linked problems | Counter | You can move on when... |
|---|---|---|---|---|---|---|---|---|---|---|---|
| D14 | b0d5a000-0000-4000-8000-000000001014 | Two pointers | must | any | D2, D6 | 165 | learn 30 + 3 × LC medium 45 | [Two Pointers](https://usaco.guide/silver/two-pointers) (USACO Guide) | [Two Sum II - Input Array Is Sorted](https://leetcode.com/problems/two-sum-ii-input-array-is-sorted/) (LeetCode)<br>[Container With Most Water](https://leetcode.com/problems/container-with-most-water/) (LeetCode)<br>[3Sum](https://leetcode.com/problems/3sum/) (LeetCode) | 3 | All three accepted in better than O(n²) (O(n²) for 3Sum). |
| D15 | b0d5a000-0000-4000-8000-000000001015 | Sliding window | must | any | D14, D4 | 210 | learn 45 + 1 LC easy 30 + 3 × LC medium 45 | [Sliding Window](https://usaco.guide/gold/sliding-window) (USACO Guide) | [Maximum Average Subarray I](https://leetcode.com/problems/maximum-average-subarray-i/) (LeetCode)<br>[Longest Substring Without Repeating Characters](https://leetcode.com/problems/longest-substring-without-repeating-characters/) (LeetCode)<br>[Minimum Size Subarray Sum](https://leetcode.com/problems/minimum-size-subarray-sum/) (LeetCode)<br>[Permutation in String](https://leetcode.com/problems/permutation-in-string/) (LeetCode) | 4 | All four accepted, each in O(n). |
| D16 | b0d5a000-0000-4000-8000-000000001016 | Prefix sums | must | any | D2, D4 | 150 | learn 30 + 1 LC easy 30 + 2 × LC medium 45 | [Introduction to Prefix Sums](https://usaco.guide/silver/prefix-sums) (USACO Guide) | [Range Sum Query - Immutable](https://leetcode.com/problems/range-sum-query-immutable/) (LeetCode)<br>[Product of Array Except Self](https://leetcode.com/problems/product-of-array-except-self/) (LeetCode)<br>[Subarray Sum Equals K](https://leetcode.com/problems/subarray-sum-equals-k/) (LeetCode) | 3 | All three accepted. |
| D17 | b0d5a000-0000-4000-8000-000000001017 | Binary search, harder uses | must | any | D7 | 180 | learn 45 + 3 × LC medium 45 | [Binary Search](https://usaco.guide/silver/binary-search) (USACO Guide) | [Koko Eating Bananas](https://leetcode.com/problems/koko-eating-bananas/) (LeetCode)<br>[Find Minimum in Rotated Sorted Array](https://leetcode.com/problems/find-minimum-in-rotated-sorted-array/) (LeetCode)<br>[Search in Rotated Sorted Array](https://leetcode.com/problems/search-in-rotated-sorted-array/) (LeetCode) | 3 | All three accepted in O(log n) or O(n log m). |
| D18 | b0d5a000-0000-4000-8000-000000001018 | Monotonic stack | must | any | D9, P13 | 165 | learn 45 + 1 LC easy 30 + 2 × LC medium 45 | [Introduction to Monotonic Stack](https://www.geeksforgeeks.org/dsa/introduction-to-monotonic-stack-2/) (GeeksforGeeks) | [Next Greater Element I](https://leetcode.com/problems/next-greater-element-i/) (LeetCode)<br>[Daily Temperatures](https://leetcode.com/problems/daily-temperatures/) (LeetCode)<br>[Online Stock Span](https://leetcode.com/problems/online-stock-span/) (LeetCode) | 3 | All three accepted in O(n). |
| D19 | b0d5a000-0000-4000-8000-000000001019 | Intervals and sorting by a key | must | any | D6 | 165 | learn 30 + 3 × LC medium 45 | [Interval](https://www.techinterviewhandbook.org/algorithms/interval/) (Tech Interview Handbook)<br>backup: [Custom Comparators](https://usaco.guide/silver/sorting-custom) (USACO Guide) | [Merge Intervals](https://leetcode.com/problems/merge-intervals/) (LeetCode)<br>[Insert Interval](https://leetcode.com/problems/insert-interval/) (LeetCode)<br>[Non-overlapping Intervals](https://leetcode.com/problems/non-overlapping-intervals/) (LeetCode) | 3 | All three accepted. |
| D20 | b0d5a000-0000-4000-8000-000000001020 | Greedy | must | any | D6 | 165 | learn 45 + 1 LC easy 30 + 2 × LC medium 45 | [Greedy Algorithms with Sorting](https://usaco.guide/silver/greedy-sorting) (USACO Guide) | [Assign Cookies](https://leetcode.com/problems/assign-cookies/) (LeetCode)<br>[Jump Game](https://leetcode.com/problems/jump-game/) (LeetCode)<br>[Gas Station](https://leetcode.com/problems/gas-station/) (LeetCode) | 3 | All three accepted, and you can say in one sentence why the greedy choice is safe. |
| D21 | b0d5a000-0000-4000-8000-000000001021 | Trees: harder recursion | must | any | D10 | 180 | learn 30 + 2 × LC easy 30 + 2 × LC medium 45 | [Tree](https://www.techinterviewhandbook.org/algorithms/tree/) (Tech Interview Handbook) | [Diameter of Binary Tree](https://leetcode.com/problems/diameter-of-binary-tree/) (LeetCode)<br>[Balanced Binary Tree](https://leetcode.com/problems/balanced-binary-tree/) (LeetCode)<br>[Binary Tree Right Side View](https://leetcode.com/problems/binary-tree-right-side-view/) (LeetCode)<br>[Construct Binary Tree from Preorder and Inorder Traversal](https://leetcode.com/problems/construct-binary-tree-from-preorder-and-inorder-traversal/) (LeetCode) | 4 | All four accepted. |
| D22 | b0d5a000-0000-4000-8000-000000001022 | Backtracking | must | any | D5 | 240 | learn 60 + 4 × LC medium 45 | [Backtracking Algorithm](https://www.programiz.com/dsa/backtracking-algorithm) (Programiz)<br>backup: [Backtracking Algorithm](https://www.geeksforgeeks.org/dsa/backtracking-algorithms/) (GeeksforGeeks) | [Subsets](https://leetcode.com/problems/subsets/) (LeetCode)<br>[Permutations](https://leetcode.com/problems/permutations/) (LeetCode)<br>[Combination Sum](https://leetcode.com/problems/combination-sum/) (LeetCode)<br>[Word Search](https://leetcode.com/problems/word-search/) (LeetCode) | 4 | All four accepted. |
| D23 | b0d5a000-0000-4000-8000-000000001023 | Dynamic programming 1: one dimension | must | any | D5, D4 | 225 | learn 60 + 1 LC easy 30 + 3 × LC medium 45 | [Introduction to DP](https://usaco.guide/gold/intro-dp) (USACO Guide)<br>backup: [Dynamic programming](https://www.techinterviewhandbook.org/algorithms/dynamic-programming/) (Tech Interview Handbook) | [Climbing Stairs](https://leetcode.com/problems/climbing-stairs/) (LeetCode)<br>[House Robber](https://leetcode.com/problems/house-robber/) (LeetCode)<br>[Coin Change](https://leetcode.com/problems/coin-change/) (LeetCode)<br>[Longest Increasing Subsequence](https://leetcode.com/problems/longest-increasing-subsequence/) (LeetCode) | 4 | All four accepted, and for one of them you wrote both a memoised and a table version. |
| D24 | b0d5a000-0000-4000-8000-000000001024 | Dynamic programming 2: grids and two strings | must | any | D23 | 240 | learn 60 + 4 × LC medium 45 | [Paths on Grids](https://usaco.guide/gold/paths-grids) (USACO Guide)<br>backup: [Knapsack DP](https://usaco.guide/gold/knapsack) (USACO Guide) | [Unique Paths](https://leetcode.com/problems/unique-paths/) (LeetCode)<br>[Longest Common Subsequence](https://leetcode.com/problems/longest-common-subsequence/) (LeetCode)<br>[Partition Equal Subset Sum](https://leetcode.com/problems/partition-equal-subset-sum/) (LeetCode)<br>[Word Break](https://leetcode.com/problems/word-break/) (LeetCode) | 4 | All four accepted. |
| D25 | b0d5a000-0000-4000-8000-000000001025 | Graphs 2: topological sort and union-find | must | any | D13 | 240 | learn 60 + 4 × LC medium 45 | [Topological Sort](https://usaco.guide/gold/toposort) (USACO Guide)<br>backup: [Disjoint Set Union](https://usaco.guide/gold/dsu) (USACO Guide) | [Course Schedule](https://leetcode.com/problems/course-schedule/) (LeetCode)<br>[Course Schedule II](https://leetcode.com/problems/course-schedule-ii/) (LeetCode)<br>[Number of Provinces](https://leetcode.com/problems/number-of-provinces/) (LeetCode)<br>[Redundant Connection](https://leetcode.com/problems/redundant-connection/) (LeetCode) | 4 | All four accepted; Redundant Connection with union-find. |
| DX2 | b0d5a000-0000-4000-8000-000000002002 | Shortest paths (Dijkstra) | extra | any | D13, D12 | 195 | learn 60 + 3 × LC medium 45 | [Shortest Paths](https://usaco.guide/gold/shortest-paths) (USACO Guide) | [Network Delay Time](https://leetcode.com/problems/network-delay-time/) (LeetCode)<br>[Path With Minimum Effort](https://leetcode.com/problems/path-with-minimum-effort/) (LeetCode)<br>[Cheapest Flights Within K Stops](https://leetcode.com/problems/cheapest-flights-within-k-stops/) (LeetCode) | 3 | All three accepted. |
| DX3 | b0d5a000-0000-4000-8000-000000002003 | Tries | extra | any | D10 | 135 | learn 45 + 2 × LC medium 45 | [Trie](https://www.techinterviewhandbook.org/algorithms/trie/) (Tech Interview Handbook) | [Implement Trie (Prefix Tree)](https://leetcode.com/problems/implement-trie-prefix-tree/) (LeetCode)<br>[Design Add and Search Words Data Structure](https://leetcode.com/problems/design-add-and-search-words-data-structure/) (LeetCode) | 2 | Both accepted. |

### Hard and timed (stage `interview`)

| Key | ID | Topic | Must/extra | Language | Prerequisites | Minutes | How the minutes were worked out | Learn links | Linked problems | Counter | You can move on when... |
|---|---|---|---|---|---|---|---|---|---|---|---|
| D26 | b0d5a000-0000-4000-8000-000000001026 | Hard problems: arrays and strings | must | any | D14, D15, D16, D18 | 300 | 4 × LC hard 75 | [Array](https://www.techinterviewhandbook.org/algorithms/array/) (Tech Interview Handbook) | [Trapping Rain Water](https://leetcode.com/problems/trapping-rain-water/) (LeetCode)<br>[Minimum Window Substring](https://leetcode.com/problems/minimum-window-substring/) (LeetCode)<br>[Sliding Window Maximum](https://leetcode.com/problems/sliding-window-maximum/) (LeetCode)<br>[Largest Rectangle in Histogram](https://leetcode.com/problems/largest-rectangle-in-histogram/) (LeetCode) | 4 | Three of four accepted without a solution; the fourth accepted after reading one, then rewritten from memory the next day. |
| D27 | b0d5a000-0000-4000-8000-000000001027 | Hard problems: lists, trees, heaps and graphs | must | any | D8, D12, D13, D21 | 300 | 4 × LC hard 75 | [Graph](https://www.techinterviewhandbook.org/algorithms/graph/) (Tech Interview Handbook) | [Merge k Sorted Lists](https://leetcode.com/problems/merge-k-sorted-lists/) (LeetCode)<br>[Find Median from Data Stream](https://leetcode.com/problems/find-median-from-data-stream/) (LeetCode)<br>[Binary Tree Maximum Path Sum](https://leetcode.com/problems/binary-tree-maximum-path-sum/) (LeetCode)<br>[Word Ladder](https://leetcode.com/problems/word-ladder/) (LeetCode) | 4 | Three of four accepted without a solution; the fourth accepted after reading one, then rewritten from memory the next day. |
| D28 | b0d5a000-0000-4000-8000-000000001028 | Timed contests | must | any | D3, D11, D17, D19, D20, D22, D24, D25, D26, D27 | 240 | 2 sessions × (90 + 30 review) | [LeetCode contests](https://leetcode.com/contest/) (LeetCode) | Past LeetCode weekly contest, as a virtual contest (1)<br>Past LeetCode weekly contest, as a virtual contest (2) | 2 | In each of two virtual contests in a row, at least 2 of 4 solved within the 90 minutes. |
| D29 | b0d5a000-0000-4000-8000-000000001029 | Mock interviews: solving aloud | must | any | D28 | 180 | 3 sessions × (45 + 15 review) | [Problem-solving techniques](https://www.techinterviewhandbook.org/coding-interview-techniques/) (Tech Interview Handbook) | Unseen medium problem from D14 to D25's topics (1)<br>Unseen medium problem from D14 to D25's topics (2)<br>Unseen medium problem from D14 to D25's topics (3) | 3 | Three times, an unseen medium solved within 45 minutes while explaining aloud, including its Big-O. |
| DX4 | b0d5a000-0000-4000-8000-000000002004 | Hard problems: dynamic programming | extra | any | D24 | 300 | 4 × LC hard 75 | [Dynamic programming](https://www.techinterviewhandbook.org/algorithms/dynamic-programming/) (Tech Interview Handbook) | [Longest Increasing Path in a Matrix](https://leetcode.com/problems/longest-increasing-path-in-a-matrix/) (LeetCode)<br>[Burst Balloons](https://leetcode.com/problems/burst-balloons/) (LeetCode)<br>[Distinct Subsequences](https://leetcode.com/problems/distinct-subsequences/) (LeetCode)<br>[Regular Expression Matching](https://leetcode.com/problems/regular-expression-matching/) (LeetCode) | 4 | Three of four accepted without a solution; the fourth accepted after reading one, then rewritten from memory the next day. |
| DX5 | b0d5a000-0000-4000-8000-000000002005 | More timed contests | extra | any | D28 | 300 | 2 sessions × (120 + 30 review) | [Codeforces contests](https://codeforces.com/contests) (Codeforces) | Past Codeforces Div. 3 round, as a virtual contest (1)<br>Past Codeforces Div. 3 round, as a virtual contest (2) | 2 | In each, at least 3 problems solved within the time. |

## Topic notes

### Programming

**P1 Your first program**

* Why it matters: Every online assessment starts with reading a problem and submitting code you wrote.
* How deep: Write, run and submit a program that prints text; recognise a compile error.
* Skip: Installing an IDE can wait: an online judge or online compiler is enough to start.

**P2 Input, output and variables**

* Why it matters: Assessments give input in a fixed format; reading it wrongly is the most common beginner failure.
* How deep: Read numbers and words into variables and print results in exactly the format asked.
* Skip: Formatted-output tricks and reading from files.

**P3 Arithmetic, number types and overflow**

* Why it matters: Many easy problems are arithmetic, and an answer too big for its type is a classic wrong answer.
* How deep: Integer and decimal division, remainder, rounding up without decimals, when to use 64-bit integers.
* Skip: How floating-point numbers are stored, and bit-level representation.

**P4 Conditions (if and else)**

* Why it matters: Almost every solution branches on a condition.
* How deep: if, else if and else; combining conditions with and, or and not.
* Skip: Switch statements, and writing conditional expressions in one line.

**P5 Loops**

* Why it matters: Loops are in nearly every solution.
* How deep: while and for loops; counting, summing and stopping early.
* Skip: do-while loops and loop labels.

**P6 Nested loops and grids**

* Why it matters: Grids and pairs of items appear in many assessment questions.
* How deep: A loop inside a loop; walking a grid by row and column.
* Skip: More than two levels of nesting.

**P7 Functions**

* Why it matters: LeetCode and interview solutions are written as functions, and small functions are easier to debug.
* How deep: Parameters, return values, and one function calling another.
* Skip: Default arguments, overloading and passing functions around.

**P8 Arrays and lists**

* Why it matters: Arrays are the most common input in coding rounds.
* How deep: Create, read, change and loop over an array; its size; adding at the end.
* Skip: Fixed-size low-level arrays where a resizable one works, and more than two dimensions.

**P9 Strings**

* Why it matters: String questions are among the most common in assessments.
* How deep: Index characters, compare strings, change case, build a new string, count characters.
* Skip: Regular expressions and Unicode details.

**P10 Sorting with the built-in sort**

* Why it matters: Sorting first is the start of many solutions.
* How deep: Sort ascending and descending with the built-in sort; sort pairs.
* Skip: Writing your own sort (that is D6) and custom comparison rules beyond one example.

**P11 References and pointers**

* Why it matters: C++ only. In C++, linked lists and trees use pointers, and passing by reference avoids slow copies.
* How deep: What a pointer and a reference hold, nullptr, passing by reference.
* Skip: Pointer arithmetic, smart pointers, and manual new and delete beyond one example.

**P12 Finding your own bugs**

* Why it matters: In an assessment nobody tells you where the bug is.
* How deep: Read an error message, print values to find where output first goes wrong, check a small case by hand.
* Skip: Advanced debugger features.

**P13 Basic complexity (Big-O)**

* Why it matters: Interviewers always ask for the time complexity, and assessments fail slow code with time limit exceeded.
* How deep: O(1), O(log n), O(n), O(n log n), O(n²); roughly 10^8 simple steps a second; space used.
* Skip: Formal proofs, Θ and Ω notation, amortised analysis.

**PX1 Grouping data: structs and classes**

* Why it matters: Some interviews ask you to model data with classes, and the OOP track builds on this.
* How deep: Group fields into one type and add a method.
* Skip: Inheritance and operator overloading (left to the OOP track).

**PX2 Ten more easy problems**

* Why it matters: More easy problems make reading and writing code faster.
* How deep: Any ten, aiming for 20 minutes each.
* Skip: Problems rated above 800 for now.

### DSA basics

**D1 Your first LeetCode problems**

* Why it matters: Writing one function for a given signature is the format of most interview and many assessment questions.
* How deep: Read the function signature, test with Run and your own cases, then Submit.
* Skip: The discussion and solution tabs, until you have tried on your own.

**D2 Arrays: walking through and changing in place**

* Why it matters: Array questions are the most frequent in coding rounds.
* How deep: One pass with an index, changing in place, keeping a running best.
* Skip: Rare tricks such as rotating by reversing, for now.

**D3 Strings: common techniques**

* Why it matters: Strings are the second most common topic after arrays.
* How deep: Checking from both ends; counting characters with an array of 26.
* Skip: String-matching algorithms (KMP, Z, rolling hash).

**D4 Hashing: sets and maps**

* Why it matters: Hash maps turn many O(n²) solutions into O(n); they are the most used tool in interviews.
* How deep: Set and map operations, counting frequencies, average O(1) lookup.
* Skip: How hash functions are built and how collisions are handled.

**D5 Recursion**

* Why it matters: Trees, backtracking and dynamic programming all build on recursion.
* How deep: Base case, recursive case, drawing the call tree.
* Skip: Tail calls and functions that call each other.

**D6 Sorting algorithms (merge sort, quick sort)**

* Why it matters: Merge and quick sort teach divide and conquer, and interviewers sometimes ask for one.
* How deep: Write merge sort; explain quick sort's partition; both O(n log n) on average.
* Skip: Heap, radix and counting sort, and proofs of stability.

**D7 Binary search**

* Why it matters: Binary search comes up very often and is easy to get wrong by one.
* How deep: Search a sorted array; first and last position; what stays true each step.
* Skip: Ternary search and binary search on real numbers.

**D8 Linked lists**

* Why it matters: A favourite interview topic for testing careful handling of links between nodes.
* How deep: Walk, reverse and merge lists; fast and slow pointers.
* Skip: Doubly linked lists beyond reading about them, XOR lists, skip lists.

**D9 Stacks and queues**

* Why it matters: Stacks are behind bracket matching and monotonic stacks; queues behind BFS.
* How deep: Push and pop, a queue's front and back, using the built-in ones.
* Skip: Writing a circular buffer, and priority queues (D12).

**D10 Binary trees and traversal**

* Why it matters: Tree questions appear in most interview loops.
* How deep: Preorder, inorder and postorder by recursion; level order with a queue; height.
* Skip: Morris traversal and trees with many children.

**D11 Binary search trees**

* Why it matters: BST questions test whether you use the order in a tree.
* How deep: Search, insert, validate; inorder gives sorted order.
* Skip: Balancing (AVL, red-black trees) and deletion beyond understanding it.

**D12 Heaps and priority queues**

* Why it matters: Top-k and merging questions use heaps.
* How deep: The built-in priority queue, min versus max heap, O(log n) push and pop.
* Skip: Writing a heap from scratch and exotic heaps.

**D13 Graphs: storing them, BFS and DFS**

* Why it matters: Graph traversal appears in grid and dependency questions.
* How deep: Adjacency lists, BFS, DFS, a visited set, grids as graphs.
* Skip: Adjacency-matrix tricks and Euler paths.

**DX1 Bit manipulation basics**

* Why it matters: A few assessment questions use bits.
* How deep: And, or, xor, shifts, checking one bit.
* Skip: Bitmask dynamic programming.

### DSA patterns

**D14 Two pointers**

* Why it matters: A common pattern for sorted arrays and pairs.
* How deep: Pointers moving in from both ends, and pointers moving the same way.
* Skip: Variants with more than three pointers.

**D15 Sliding window**

* Why it matters: Substring and subarray questions often use a sliding window.
* How deep: Fixed and variable windows, with a map of counts.
* Skip: Windows kept in a double-ended queue (D26 has one).

**D16 Prefix sums**

* Why it matters: Range sums and counting subarrays come up often.
* How deep: Build a prefix array; prefix sums together with a map.
* Skip: 2D prefix sums and difference arrays.

**D17 Binary search, harder uses**

* Why it matters: Binary search on the answer solves many medium problems.
* How deep: Search over possible answers with a yes-or-no check; rotated arrays.
* Skip: Parallel binary search.

**D18 Monotonic stack**

* Why it matters: Next greater and next smaller element questions.
* How deep: Keep a stack in increasing or decreasing order.
* Skip: Monotonic double-ended queues (D26 has one).

**D19 Intervals and sorting by a key**

* Why it matters: Scheduling and meeting questions are interval problems.
* How deep: Sort by start or by end, merge, count overlaps.
* Skip: Interval trees and segment trees.

**D20 Greedy**

* Why it matters: Many medium problems are greedy.
* How deep: Pick the locally best choice, often after sorting, and say why it is safe.
* Skip: Formal exchange-argument proofs.

**D21 Trees: harder recursion**

* Why it matters: Harder tree questions need more than one value back from each recursive call.
* How deep: Compute height and the answer together; build a tree from traversals.
* Skip: Segment trees and Fenwick trees.

**D22 Backtracking**

* Why it matters: Subsets, permutations and combinations are classic interview questions.
* How deep: Choose, explore, undo the choice; cutting off branches early.
* Skip: Dancing links and heavy optimisation of N-Queens.

**D23 Dynamic programming 1: one dimension**

* Why it matters: Dynamic programming is in most product-company interviews.
* How deep: State, transition and base case; memoisation and tables.
* Skip: DP speed-ups such as convex hull trick.

**D24 Dynamic programming 2: grids and two strings**

* Why it matters: Grid paths, two-string and knapsack questions are the most common medium DP.
* How deep: 2D tables and the 0/1 knapsack idea.
* Skip: Bitmask, digit and tree DP.

**D25 Graphs 2: topological sort and union-find**

* Why it matters: Ordering with dependencies and finding connected groups come up in assessments.
* How deep: Topological sort (Kahn's or DFS) and union-find with path compression.
* Skip: Strongly connected components and bridges.

**DX2 Shortest paths (Dijkstra)**

* Why it matters: Weighted shortest-path questions appear at some companies.
* How deep: Dijkstra with a priority queue.
* Skip: Bellman-Ford, Floyd-Warshall and A*.

**DX3 Tries**

* Why it matters: Prefix-search questions use tries.
* How deep: Insert and search in a trie.
* Skip: Suffix tries and suffix arrays.

### DSA hard and timed

**D26 Hard problems: arrays and strings**

* Why it matters: Product companies often ask at least one hard question.
* How deep: Reach a working solution first, then improve it and explain the trade-off.
* Skip: Problems that need advanced structures such as segment trees.

**D27 Hard problems: lists, trees, heaps and graphs**

* Why it matters: Hard questions at product companies often mix a data structure with a search.
* How deep: Combine two tools you know (a heap with lists, BFS with a set).
* Skip: Problems that need advanced graph algorithms such as flows.

**D28 Timed contests**

* Why it matters: Online assessments are timed; speed and choosing what to solve first matter.
* How deep: Read every problem first, solve the easiest first, keep an eye on the clock.
* Skip: Chasing a contest rating.

**D29 Mock interviews: solving aloud**

* Why it matters: Interviews judge how you explain, not only the code.
* How deep: Ask clarifying questions, state the approach and its complexity before coding, test aloud.
* Skip: Memorised scripts.

**DX4 Hard problems: dynamic programming**

* Why it matters: Some top companies ask hard DP.
* How deep: Interval DP and memoised search on grids.
* Skip: Very advanced DP techniques.

**DX5 More timed contests**

* Why it matters: Codeforces rounds build speed further.
* How deep: Div. 3 or Div. 4 rounds.
* Skip: Div. 1 and Div. 2 rounds for now.

## How the links were checked (2026-12-25)

All 63 learning pages and 154 problems (topic problems and level check) were
checked on 2026-12-25.

* **Learning pages**: each was fetched over https without signing in. It loaded, and its
  title and heading matched the topic (Learn C++, cppreference, USACO Guide, Programiz,
  GeeksforGeeks, Tech Interview Handbook and Codeforces). The two LeetCode pages (D1's
  problem page and the contest page) are the exception: see LeetCode below.
* **LeetCode**: leetcode.com refuses scripted page loads (403), so each problem was checked
  with LeetCode's own question API instead: it exists at that address, its title matches,
  its difficulty is the one the minutes use, and it is not Premium. The contest page
  (`https://leetcode.com/contest/`) also refuses scripts; the same API lists past weekly
  contests, the latest being Weekly Contest 533. The page itself was not loaded.
* **Codeforces**: each problem was checked against the Codeforces API problem list (name
  and rating), and a problem page loaded normally.
* **HackerRank**: each problem was checked with HackerRank's challenge API (name, C++
  track, Easy), and a problem page loaded normally.

Replaced, because they failed:

* GeeksforGeeks `string-data-structure`, `merge-sort`, `linked-list-data-structure`,
  `binary-search-tree-data-structure`, `window-sliding-technique` and
  `binary-tree-data-structure`: the site dropped the connection on every try, including
  slow retries. Other GeeksforGeeks pages loaded, so these may work in a browser, but they
  could not be checked. Replaced by Tech Interview Handbook (D3, D21), Programiz (D6, D8,
  D11) and USACO Guide (D15).
* GeeksforGeeks `introduction-to-trie-data-structure-and-algorithm-tutorials` (DX3): it
  loaded but now shows "Trie Interview Questions", not an introduction. Replaced by Tech
  Interview Handbook: Trie.
* USACO Guide `bronze/intro-ds` for D9: it loads but is about lists and vectors; it
  barely mentions stacks or queues. D9 now uses Programiz: Stack, with Programiz: Queue as
  backup. D2 keeps the USACO page.
* `https://leetcode.com/problemset/?difficulty=HARD` (D26, D27, DX4): a filter page, not a
  learning page, and it refuses scripts. Replaced by the matching Tech Interview Handbook
  page.
* `https://en.cppreference.com/w/cpp/algorithm/sort` now redirects to
  `https://en.cppreference.com/cpp/algorithm/sort`; the new address is used. It is the
  backup for P10; USACO Guide: Introduction to Sorting, which shows several languages, is
  the primary.
* GeeksforGeeks heap (D12) loaded but is short (about 500 words); Programiz: Heap is the
  primary, with Tech Interview Handbook: Heap as backup.

Codeforces 1A, 69A and 118A are rated 1000 and 160A is rated 900, above the 800 the first
draft assumed. They were kept, and counted at 30 minutes each. Backup links were checked
the same way as primaries.
