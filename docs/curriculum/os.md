# Operating Systems placement track (`os`)

The first placement track. Skolar does not teach this material: every topic links
out to a free page, and nothing from those pages is copied here or into the app.
The table below is the single source of truth. It is seeded by
`supabase/migrations/20261225100000_os_track_seed.sql`, and
`backend/tests/test_os_curriculum.py` fails if the two ever differ.

## How the minutes were worked out

`minutes = ceil(primary page words / 150) + practice allowance`

* **Reading** uses the primary page only, at 150 words a minute. The word counts were
  estimated from the fetched page text (main body only, navigation and comments left
  out), about ±15 to 20%. They are estimates, not exact counts.
* **Practice allowance** is our own planning number, not a measurement: 30 minutes for
  a topic that is mostly reading, 45 for one with numericals or algorithms to work
  through by hand, and 60 for an interview topic (answering questions without notes).
* **needs review** marks an estimate that is weaker than that: the page is mostly a list
  of links to other pages, the word count range is wide, or the link fits the topic
  only loosely. A reviewer should time these properly before relying on them.
* Backup pages are not counted. They are for when the primary does not work for the
  student. The OSTEP chapters are much longer (word counts from `pdftotext`, including
  code and homework, are given in the notes below).

Total: 939 minutes, about 16 hours. This is an estimate.

## Topics

Keys F1 to F12 are foundation topics and I1 to I6 interview topics. Prerequisites name
keys of this table. The order of the table is the order in the app.

**Week** is a soft target, counted from the day the student starts the track (their
`student_tracks.started_on` is the first day of week 1): week 1 is F1 to F5, week 2 F6 to F9,
week 3 F10 to F12, week 4 I1 to I3 and week 5 I4 to I6. It is not a deadline. Missing it never
blocks anything; the planner only reports the plan as at risk and keeps the order. No topic is
in an earlier week than any of its prerequisites.

| Key | ID | Topic | Stage | Week | Prerequisites | Minutes | How the minutes were worked out | Primary link | Backup link | Checked |
|---|---|---|---|---|---|---|---|---|---|---|
| F1 | b05e0000-0000-4000-8000-000000001001 | What an OS does, kernel mode and system calls | foundation | 1 | - | 35 | ≈650 words: 5 min reading + 30 min practice | https://www.geeksforgeeks.org/operating-systems/introduction-of-operating-system-set-1/ | https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-mechanisms.pdf | 2026-12-24 |
| F2 | b05e0000-0000-4000-8000-000000001002 | Processes | foundation | 1 | F1 | 33 | ≈450 words: 3 min reading + 30 min practice | https://www.geeksforgeeks.org/operating-systems/introduction-of-process-management/ | https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-intro.pdf | 2026-12-24 |
| F3 | b05e0000-0000-4000-8000-000000001003 | Threads | foundation | 1 | F2 | 34 | ≈550 words: 4 min reading + 30 min practice | https://www.geeksforgeeks.org/operating-systems/thread-in-operating-system/ | https://pages.cs.wisc.edu/~remzi/OSTEP/threads-intro.pdf | 2026-12-24 |
| F4 | b05e0000-0000-4000-8000-000000001004 | CPU scheduling | foundation | 1 | F2 | 52 | ≈950 words: 7 min reading + 45 min practice | https://www.geeksforgeeks.org/operating-systems/cpu-scheduling-in-operating-systems/ | https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-sched.pdf | 2026-12-24 |
| F5 | b05e0000-0000-4000-8000-000000001005 | Inter-process communication | foundation | 1 | F2 | 33 | ≈430 words: 3 min reading + 30 min practice | https://www.geeksforgeeks.org/operating-systems/inter-process-communication-ipc/ | https://en.wikipedia.org/wiki/Inter-process_communication | 2026-12-24 |
| F6 | b05e0000-0000-4000-8000-000000001006 | Synchronization | foundation | 2 | F3 | 48 | ≈350 words: 3 min reading + 45 min practice; needs review (the page is mostly links to other pages) | https://www.geeksforgeeks.org/operating-systems/introduction-of-process-synchronization/ | https://pages.cs.wisc.edu/~remzi/OSTEP/threads-locks.pdf | 2026-12-24 |
| F7 | b05e0000-0000-4000-8000-000000001007 | Classic synchronization problems | foundation | 2 | F6 | 48 | ≈450 words: 3 min reading + 45 min practice; needs review (the solutions are on linked pages) | https://www.geeksforgeeks.org/operating-systems/classical-problems-of-synchronization-with-semaphore-solution/ | https://pages.cs.wisc.edu/~remzi/OSTEP/threads-sema.pdf | 2026-12-24 |
| F8 | b05e0000-0000-4000-8000-000000001008 | Deadlocks | foundation | 2 | F6 | 47 | ≈275 words: 2 min reading + 45 min practice; needs review (the page is mostly links to other pages) | https://www.geeksforgeeks.org/operating-systems/introduction-of-deadlock-in-operating-system/ | https://en.wikipedia.org/wiki/Deadlock_(computer_science) | 2026-12-24 |
| F9 | b05e0000-0000-4000-8000-000000001009 | Memory management and paging | foundation | 2 | F1 | 50 | ≈750 words: 5 min reading + 45 min practice | https://www.geeksforgeeks.org/operating-systems/paging-in-operating-system/ | https://en.wikipedia.org/wiki/Memory_paging | 2026-12-24 |
| F10 | b05e0000-0000-4000-8000-000000001010 | Virtual memory and page replacement | foundation | 3 | F9 | 51 | ≈800 words: 6 min reading + 45 min practice | https://www.geeksforgeeks.org/operating-systems/virtual-memory-in-operating-system/ | https://en.wikipedia.org/wiki/Page_replacement_algorithm | 2026-12-24 |
| F11 | b05e0000-0000-4000-8000-000000001011 | File systems | foundation | 3 | F1 | 33 | ≈400 words: 3 min reading + 30 min practice | https://www.geeksforgeeks.org/operating-systems/file-systems-in-operating-system/ | https://pages.cs.wisc.edu/~remzi/OSTEP/file-implementation.pdf | 2026-12-24 |
| F12 | b05e0000-0000-4000-8000-000000001012 | Disk scheduling and I/O | foundation | 3 | F11 | 52 | ≈1000 words: 7 min reading + 45 min practice | https://www.geeksforgeeks.org/operating-systems/disk-scheduling-algorithms/ | https://en.wikipedia.org/wiki/I/O_scheduling | 2026-12-24 |
| I1 | b05e0000-0000-4000-8000-000000002001 | Interview: processes and threads | interview | 4 | F2, F3 | 63 | ≈400 words: 3 min reading + 60 min practice | https://www.geeksforgeeks.org/operating-systems/difference-between-process-and-thread/ | https://pages.cs.wisc.edu/~remzi/OSTEP/threads-intro.pdf | 2026-12-24 |
| I2 | b05e0000-0000-4000-8000-000000002002 | Interview: scheduling problems | interview | 4 | F2, F4 | 66 | ≈800 words: 6 min reading + 60 min practice | https://www.geeksforgeeks.org/operating-systems/round-robin-scheduling-in-operating-system/ | https://en.wikipedia.org/wiki/Scheduling_(computing) | 2026-12-24 |
| I3 | b05e0000-0000-4000-8000-000000002003 | Interview: synchronization and deadlock | interview | 4 | F6, F7, F8 | 66 | ≈850 words of text (code not counted): 6 min reading + 60 min practice | https://www.geeksforgeeks.org/operating-systems/bankers-algorithm-in-operating-system-2/ | https://en.wikipedia.org/wiki/Dining_philosophers_problem | 2026-12-24 |
| I4 | b05e0000-0000-4000-8000-000000002004 | Interview: memory | interview | 5 | F9, F10 | 66 | ≈800 words: 6 min reading + 60 min practice | https://www.geeksforgeeks.org/operating-systems/translation-lookaside-buffer-tlb-in-paging/ | https://en.wikipedia.org/wiki/Memory_paging | 2026-12-24 |
| I5 | b05e0000-0000-4000-8000-000000002005 | Interview: mixed OS questions | interview | 5 | F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12, I1, I2, I3, I4 | 82 | at least 3200 words (only part of the page was read; it may be 5000 or more): 22 min reading + 60 min practice; needs review (wide word count range) | https://www.geeksforgeeks.org/operating-systems/operating-systems-interview-questions/ | https://pages.cs.wisc.edu/~remzi/OSTEP/ | 2026-12-24 |
| I6 | b05e0000-0000-4000-8000-000000002006 | Interview: explaining OS answers aloud | interview | 5 | F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12, I5 | 80 | ≈3000 words (range 2500 to 3500): 20 min reading + 60 min practice; needs review (a revision sheet used for practice out loud; no page teaches answering aloud) | https://www.geeksforgeeks.org/operating-systems/last-minute-notes-operating-systems/ | https://pages.cs.wisc.edu/~remzi/OSTEP/ | 2026-12-24 |

## Notes on the links (checked 2026-12-24)

* Every link above was opened on 2026-12-24. It loaded over https, was free to read
  without signing in, and matched its topic. OSTEP (Operating Systems: Three Easy
  Pieces, University of Wisconsin) chapters are free PDFs. Their `pdftotext` word counts
  are cpu-mechanisms 6530, cpu-intro 4240, threads-intro 5740, cpu-sched 4647,
  threads-locks 9196, threads-sema 7266 and file-implementation 7937.
* The GfG page-replacement article was not used. Its LRU worked example does not match
  the reference string it states. The virtual memory article is the primary for F10.
* Tried and left out because they did not load or could not be checked:
  * GfG `program-for-fcfs-cpu-scheduling-set-1`: refused by the fetch tool
  * GfG quizzes `cpu-scheduling-gq`, `memory-management-gq` and `deadlock-gq`: refused
  * GfG `program-for-page-replacement-algorithms-set-2-fifo`: 404
  * GfG `belady-s-anomaly-in-page-replacement-algorithms`: 404
  * OSTEP `threads-bugs.pdf`, `vm-paging.pdf`, `vm-beyondphys-policy.pdf`, `file-intro.pdf`,
    `file-disks.pdf` and `cpu-api.pdf`: refused by the fetch tool
  * InterviewBit operating system interview questions: 403
* GfG `commonly-asked-operating-systems-interview-questions` serves the same page as
  `operating-systems-interview-questions`, so only the second is used.
