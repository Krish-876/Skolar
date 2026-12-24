-- The Operating Systems placement track: 18 base topics (12 foundation, 6 interview), their
-- prerequisites and their links. Generated from docs/curriculum/os.md, the single source of truth;
-- backend/tests/test_os_curriculum.py fails if the two differ.
--
-- Additive and safe to run twice:
--   * Fixed ids, and every INSERT is ON CONFLICT DO NOTHING: running it again changes nothing,
--     and a row that already exists (even one changed since) is never overwritten.
--   * Only study_topics, study_topic_prereqs and study_resources are written. No student_tracks,
--     student_knowledge, study_progress or tasks row is created, changed or deleted.
--   * scope 'base', track 'os': the weekly planner plans a track topic only for a student with an
--     active student_tracks row for 'os' (see backend/nova/services/study_planner_service.py), so a
--     student who has not started the track sees no change in their plan. Nothing here starts a
--     track for anyone, and no track is chosen from a student's year, branch or subjects.
--
-- est_minutes are estimates; how each was worked out is in docs/curriculum/os.md.
-- target_week is a soft week (1 to 5) counted from the student's student_tracks.started_on. It is
-- not a deadline: missing it only marks a plan at risk. No topic's week is earlier than any of its
-- prerequisites' weeks.

INSERT INTO public.study_topics (id, scope, track, name, stage, est_minutes, sort_order, target_week)
SELECT v.id::uuid, 'base', 'os', v.name, v.stage, v.est_minutes, v.sort_order, v.target_week
FROM (VALUES
    ('b05e0000-0000-4000-8000-000000001001', 'What an OS does, kernel mode and system calls', 'foundation', 35, 10, 1),
    ('b05e0000-0000-4000-8000-000000001002', 'Processes', 'foundation', 33, 20, 1),
    ('b05e0000-0000-4000-8000-000000001003', 'Threads', 'foundation', 34, 30, 1),
    ('b05e0000-0000-4000-8000-000000001004', 'CPU scheduling', 'foundation', 52, 40, 1),
    ('b05e0000-0000-4000-8000-000000001005', 'Inter-process communication', 'foundation', 33, 50, 1),
    ('b05e0000-0000-4000-8000-000000001006', 'Synchronization', 'foundation', 48, 60, 2),
    ('b05e0000-0000-4000-8000-000000001007', 'Classic synchronization problems', 'foundation', 48, 70, 2),
    ('b05e0000-0000-4000-8000-000000001008', 'Deadlocks', 'foundation', 47, 80, 2),
    ('b05e0000-0000-4000-8000-000000001009', 'Memory management and paging', 'foundation', 50, 90, 2),
    ('b05e0000-0000-4000-8000-000000001010', 'Virtual memory and page replacement', 'foundation', 51, 100, 3),
    ('b05e0000-0000-4000-8000-000000001011', 'File systems', 'foundation', 33, 110, 3),
    ('b05e0000-0000-4000-8000-000000001012', 'Disk scheduling and I/O', 'foundation', 52, 120, 3),
    ('b05e0000-0000-4000-8000-000000002001', 'Interview: processes and threads', 'interview', 63, 130, 4),
    ('b05e0000-0000-4000-8000-000000002002', 'Interview: scheduling problems', 'interview', 66, 140, 4),
    ('b05e0000-0000-4000-8000-000000002003', 'Interview: synchronization and deadlock', 'interview', 66, 150, 4),
    ('b05e0000-0000-4000-8000-000000002004', 'Interview: memory', 'interview', 66, 160, 5),
    ('b05e0000-0000-4000-8000-000000002005', 'Interview: mixed OS questions', 'interview', 82, 170, 5),
    ('b05e0000-0000-4000-8000-000000002006', 'Interview: explaining OS answers aloud', 'interview', 80, 180, 5)
) AS v(id, name, stage, est_minutes, sort_order, target_week)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.study_topic_prereqs (topic_id, prereq_id)
SELECT v.topic_id::uuid, v.prereq_id::uuid
FROM (VALUES
    ('b05e0000-0000-4000-8000-000000001002', 'b05e0000-0000-4000-8000-000000001001'),
    ('b05e0000-0000-4000-8000-000000001003', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000001004', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000001005', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000001006', 'b05e0000-0000-4000-8000-000000001003'),
    ('b05e0000-0000-4000-8000-000000001007', 'b05e0000-0000-4000-8000-000000001006'),
    ('b05e0000-0000-4000-8000-000000001008', 'b05e0000-0000-4000-8000-000000001006'),
    ('b05e0000-0000-4000-8000-000000001009', 'b05e0000-0000-4000-8000-000000001001'),
    ('b05e0000-0000-4000-8000-000000001010', 'b05e0000-0000-4000-8000-000000001009'),
    ('b05e0000-0000-4000-8000-000000001011', 'b05e0000-0000-4000-8000-000000001001'),
    ('b05e0000-0000-4000-8000-000000001012', 'b05e0000-0000-4000-8000-000000001011'),
    ('b05e0000-0000-4000-8000-000000002001', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000002001', 'b05e0000-0000-4000-8000-000000001003'),
    ('b05e0000-0000-4000-8000-000000002002', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000002002', 'b05e0000-0000-4000-8000-000000001004'),
    ('b05e0000-0000-4000-8000-000000002003', 'b05e0000-0000-4000-8000-000000001006'),
    ('b05e0000-0000-4000-8000-000000002003', 'b05e0000-0000-4000-8000-000000001007'),
    ('b05e0000-0000-4000-8000-000000002003', 'b05e0000-0000-4000-8000-000000001008'),
    ('b05e0000-0000-4000-8000-000000002004', 'b05e0000-0000-4000-8000-000000001009'),
    ('b05e0000-0000-4000-8000-000000002004', 'b05e0000-0000-4000-8000-000000001010'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001001'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001003'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001004'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001005'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001006'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001007'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001008'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001009'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001010'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001011'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000001012'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000002001'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000002002'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000002003'),
    ('b05e0000-0000-4000-8000-000000002005', 'b05e0000-0000-4000-8000-000000002004'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001001'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001002'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001003'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001004'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001005'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001006'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001007'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001008'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001009'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001010'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001011'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000001012'),
    ('b05e0000-0000-4000-8000-000000002006', 'b05e0000-0000-4000-8000-000000002005')
) AS v(topic_id, prereq_id)
ON CONFLICT (topic_id, prereq_id) DO NOTHING;

INSERT INTO public.study_resources (id, study_topic_id, title, url, kind, source, checked_at)
SELECT v.id::uuid, v.study_topic_id::uuid, v.title, v.url, v.kind, v.source, v.checked_at::timestamptz
FROM (VALUES
    ('b05e0000-0000-4000-8000-000000003001', 'b05e0000-0000-4000-8000-000000001001', 'Introduction to Operating System', 'https://www.geeksforgeeks.org/operating-systems/introduction-of-operating-system-set-1/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004001', 'b05e0000-0000-4000-8000-000000001001', 'Mechanism: Limited Direct Execution', 'https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-mechanisms.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003002', 'b05e0000-0000-4000-8000-000000001002', 'Introduction of Process Management', 'https://www.geeksforgeeks.org/operating-systems/introduction-of-process-management/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004002', 'b05e0000-0000-4000-8000-000000001002', 'The Abstraction: The Process', 'https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-intro.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003003', 'b05e0000-0000-4000-8000-000000001003', 'Thread in Operating System', 'https://www.geeksforgeeks.org/operating-systems/thread-in-operating-system/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004003', 'b05e0000-0000-4000-8000-000000001003', 'Concurrency: An Introduction', 'https://pages.cs.wisc.edu/~remzi/OSTEP/threads-intro.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003004', 'b05e0000-0000-4000-8000-000000001004', 'CPU Scheduling in Operating Systems', 'https://www.geeksforgeeks.org/operating-systems/cpu-scheduling-in-operating-systems/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004004', 'b05e0000-0000-4000-8000-000000001004', 'Scheduling: Introduction', 'https://pages.cs.wisc.edu/~remzi/OSTEP/cpu-sched.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003005', 'b05e0000-0000-4000-8000-000000001005', 'Inter Process Communication (IPC)', 'https://www.geeksforgeeks.org/operating-systems/inter-process-communication-ipc/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004005', 'b05e0000-0000-4000-8000-000000001005', 'Inter-process communication', 'https://en.wikipedia.org/wiki/Inter-process_communication', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003006', 'b05e0000-0000-4000-8000-000000001006', 'Process Synchronization in Operating System', 'https://www.geeksforgeeks.org/operating-systems/introduction-of-process-synchronization/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004006', 'b05e0000-0000-4000-8000-000000001006', 'Locks', 'https://pages.cs.wisc.edu/~remzi/OSTEP/threads-locks.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003007', 'b05e0000-0000-4000-8000-000000001007', 'Classical Problems of Synchronization with Semaphore Solution', 'https://www.geeksforgeeks.org/operating-systems/classical-problems-of-synchronization-with-semaphore-solution/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004007', 'b05e0000-0000-4000-8000-000000001007', 'Semaphores', 'https://pages.cs.wisc.edu/~remzi/OSTEP/threads-sema.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003008', 'b05e0000-0000-4000-8000-000000001008', 'Deadlock in Operating System', 'https://www.geeksforgeeks.org/operating-systems/introduction-of-deadlock-in-operating-system/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004008', 'b05e0000-0000-4000-8000-000000001008', 'Deadlock (computer science)', 'https://en.wikipedia.org/wiki/Deadlock_(computer_science)', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003009', 'b05e0000-0000-4000-8000-000000001009', 'Paging', 'https://www.geeksforgeeks.org/operating-systems/paging-in-operating-system/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004009', 'b05e0000-0000-4000-8000-000000001009', 'Memory paging', 'https://en.wikipedia.org/wiki/Memory_paging', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003010', 'b05e0000-0000-4000-8000-000000001010', 'Virtual Memory in Operating System', 'https://www.geeksforgeeks.org/operating-systems/virtual-memory-in-operating-system/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004010', 'b05e0000-0000-4000-8000-000000001010', 'Page replacement algorithm', 'https://en.wikipedia.org/wiki/Page_replacement_algorithm', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003011', 'b05e0000-0000-4000-8000-000000001011', 'File Systems in Operating System', 'https://www.geeksforgeeks.org/operating-systems/file-systems-in-operating-system/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004011', 'b05e0000-0000-4000-8000-000000001011', 'File System Implementation', 'https://pages.cs.wisc.edu/~remzi/OSTEP/file-implementation.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000003012', 'b05e0000-0000-4000-8000-000000001012', 'Disk Scheduling Algorithms', 'https://www.geeksforgeeks.org/operating-systems/disk-scheduling-algorithms/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000004012', 'b05e0000-0000-4000-8000-000000001012', 'I/O scheduling', 'https://en.wikipedia.org/wiki/I/O_scheduling', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000005001', 'b05e0000-0000-4000-8000-000000002001', 'Process vs Thread', 'https://www.geeksforgeeks.org/operating-systems/difference-between-process-and-thread/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000006001', 'b05e0000-0000-4000-8000-000000002001', 'Concurrency: An Introduction', 'https://pages.cs.wisc.edu/~remzi/OSTEP/threads-intro.pdf', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000005002', 'b05e0000-0000-4000-8000-000000002002', 'Round Robin Scheduling in Operating System', 'https://www.geeksforgeeks.org/operating-systems/round-robin-scheduling-in-operating-system/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000006002', 'b05e0000-0000-4000-8000-000000002002', 'Scheduling (computing)', 'https://en.wikipedia.org/wiki/Scheduling_(computing)', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000005003', 'b05e0000-0000-4000-8000-000000002003', 'Banker''s Algorithm', 'https://www.geeksforgeeks.org/operating-systems/bankers-algorithm-in-operating-system-2/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000006003', 'b05e0000-0000-4000-8000-000000002003', 'Dining philosophers problem', 'https://en.wikipedia.org/wiki/Dining_philosophers_problem', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000005004', 'b05e0000-0000-4000-8000-000000002004', 'Translation Lookaside Buffer (TLB) in Paging', 'https://www.geeksforgeeks.org/operating-systems/translation-lookaside-buffer-tlb-in-paging/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000006004', 'b05e0000-0000-4000-8000-000000002004', 'Memory paging', 'https://en.wikipedia.org/wiki/Memory_paging', 'backup', 'Wikipedia', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000005005', 'b05e0000-0000-4000-8000-000000002005', 'Operating System Interview Questions', 'https://www.geeksforgeeks.org/operating-systems/operating-systems-interview-questions/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000006005', 'b05e0000-0000-4000-8000-000000002005', 'Operating Systems: Three Easy Pieces', 'https://pages.cs.wisc.edu/~remzi/OSTEP/', 'backup', 'OSTEP', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000005006', 'b05e0000-0000-4000-8000-000000002006', 'Last Minute Notes: Operating Systems', 'https://www.geeksforgeeks.org/operating-systems/last-minute-notes-operating-systems/', 'primary', 'GeeksforGeeks', '2026-12-24 00:00:00+00'),
    ('b05e0000-0000-4000-8000-000000006006', 'b05e0000-0000-4000-8000-000000002006', 'Operating Systems: Three Easy Pieces', 'https://pages.cs.wisc.edu/~remzi/OSTEP/', 'backup', 'OSTEP', '2026-12-24 00:00:00+00')
) AS v(id, study_topic_id, title, url, kind, source, checked_at)
ON CONFLICT (id) DO NOTHING;
