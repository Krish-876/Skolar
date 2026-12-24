-- ============================================================
-- Nova memory: nova_chat_messages RLS and checks, and knowledge_level proposals with
-- nova_confirm_knowledge_level
-- (20261224110000_nova_chat_messages.sql, 20261224120000_knowledge_level_proposals.sql).
--
-- HOW TO RUN (against a TEMPORARY LOCAL stack with the migrations applied, never prod):
--   psql "postgresql://postgres:postgres@127.0.0.1:<db port>/postgres" -f scripts/test_nova_memory.sql
--
-- Creates two users and their rows inside a transaction and ROLLS BACK.
-- Fails (ON_ERROR_STOP) if any assertion does not hold.
-- now() is fixed inside one transaction, so "older" and "newer" rows use explicit timestamps.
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

CREATE FUNCTION pg_temp.affected(p_sql text) RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE n integer;
BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;

-- True when p_sql is refused (42501) or changes no row: the two ways RLS can say no,
-- depending on the table privileges of the stack.
CREATE FUNCTION pg_temp.no_effect(p_sql text) RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE n integer;
BEGIN
    EXECUTE p_sql;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n = 0;
EXCEPTION WHEN insufficient_privilege THEN
    RETURN true;
END $$;

-- ---- fixtures -----------------------------------------------------------
INSERT INTO auth.users (id, instance_id, aud, role, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mem-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mem-b@example.test');
INSERT INTO public.users (id, email) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'mem-a@example.test'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', 'mem-b@example.test');

INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '11111111-0000-0000-0000-000000000001', 0, 'user', 'a question', 'a question'),
    ('aaaaaaaa-0000-0000-0000-0000000000aa', '11111111-0000-0000-0000-000000000001', 1, 'assistant', 'an answer', 'an answer'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '22222222-0000-0000-0000-000000000002', 0, 'user', 'b question', 'b question'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '22222222-0000-0000-0000-000000000002', 1, 'assistant', 'b answer', 'b answer');

-- ---- nova_chat_messages checks (as the table owner) -------------------------
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', '11111111-0000-0000-0000-000000000001', 0, 'user', 'dup', 'dup')$$, '23505');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 0, 'assistant', 'x', 'x')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 2, 'user', 'x', 'x')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text, response_type)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 1, 'assistant', 'x', 'x', 'video')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 0, 'user', 'x')$$, '23502');
SELECT pg_temp.ok(EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'public'
    AND indexname = 'idx_nova_chat_messages_user_latest'), 'latest-messages index exists');

-- ---- knowledge_level proposal checks (as the table owner) ------------------
-- Other kinds keep their old rules: confirmed still needs resulting_row_id.
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals
    (user_id, turn_id, proposal_type, payload, proposed_summary, status, resolved_at)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'standing_flag',
            '{"instruction_text":"x"}', 'x', 'confirmed', now())$$, '23514');
SELECT pg_temp.ok(pg_temp.affected($$INSERT INTO public.nova_unconfirmed_proposals
    (user_id, turn_id, proposal_type, payload, proposed_summary, status, resolved_at, resulting_row_id)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'standing_flag',
            '{"instruction_text":"x"}', 'x', 'confirmed', now(), gen_random_uuid())$$) = 1,
    'a confirmed standing_flag with resulting_row_id is still fine');
-- knowledge_level: never a resulting_row_id, a well-formed payload, no subject or unit.
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals
    (user_id, turn_id, proposal_type, payload, proposed_summary, status, resolved_at, resulting_row_id)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
            '{"track":"os","level":"learning"}', 'x', 'confirmed', now(), gen_random_uuid())$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals
    (user_id, turn_id, proposal_type, payload, proposed_summary)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
            '{"track":"os","level":"expert"}', 'x')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals
    (user_id, turn_id, proposal_type, payload, proposed_summary)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
            '{"track":" ","level":"learning"}', 'x')$$, '23514');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_unconfirmed_proposals
    (user_id, turn_id, proposal_type, payload, proposed_summary)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'unknown_kind', '{}', 'x')$$, '23514');

-- Proposals used below (owner inserts; the backend does this with the service role).
INSERT INTO public.nova_unconfirmed_proposals (id, user_id, turn_id, proposal_type, payload, proposed_summary, created_at) VALUES
    -- p1: fresh, A, os never learnt
    ('00000000-0000-0000-0001-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"os","level":"not_started"}', 'Operating Systems: never learnt', now()),
    -- p2: made an hour ago, A, dbms learning (a newer dbms level is saved below)
    ('00000000-0000-0000-0001-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"dbms","level":"learning"}', 'Database Management Systems: still learning', now() - interval '1 hour'),
    -- p3: B's proposal
    ('00000000-0000-0000-0001-000000000003', 'bbbbbbbb-0000-0000-0000-0000000000bb', gen_random_uuid(), 'knowledge_level',
     '{"track":"cn","level":"comfortable"}', 'Computer Networks: comfortable', now()),
    -- p4: A, rejected path
    ('00000000-0000-0000-0001-000000000004', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"oop","level":"learning"}', 'Object-Oriented Programming: still learning', now());
-- Two statements about one track, the first ("never learnt") made before the second ("still
-- learning"). q1/q2: confirmed in order. q3/q4: the later one confirmed first. q5/q6: the student
-- changes the level another way between the two confirms.
INSERT INTO public.nova_unconfirmed_proposals (id, user_id, turn_id, proposal_type, payload, proposed_summary, created_at) VALUES
    ('00000000-0000-0000-0002-000000000001', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"aptitude","level":"not_started"}', 'x', now() - interval '2 hours'),
    ('00000000-0000-0000-0002-000000000002', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"aptitude","level":"learning"}', 'x', now() - interval '1 hour'),
    ('00000000-0000-0000-0002-000000000003', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"system_design","level":"not_started"}', 'x', now() - interval '2 hours'),
    ('00000000-0000-0000-0002-000000000004', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"system_design","level":"learning"}', 'x', now() - interval '1 hour'),
    ('00000000-0000-0000-0002-000000000005', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"dsa","level":"not_started"}', 'x', now() - interval '2 hours'),
    ('00000000-0000-0000-0002-000000000006', 'aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 'knowledge_level',
     '{"track":"dsa","level":"learning"}', 'x', now() - interval '1 hour');
INSERT INTO public.student_knowledge (user_id, track, level, updated_at) VALUES
    ('aaaaaaaa-0000-0000-0000-0000000000aa', 'dbms', 'comfortable', now());  -- newer than p2

-- ---- confirm function: callers --------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
SELECT pg_temp.expect_error($$SELECT public.nova_confirm_knowledge_level(
    'aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0001-000000000001')$$, '42501');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT pg_temp.expect_error($$SELECT public.nova_confirm_knowledge_level(
    'aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0001-000000000001')$$, '42501');
RESET ROLE;

SET LOCAL ROLE service_role;
-- Fresh proposal: saved.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level(
    'aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0001-000000000001') = 'confirmed', 'p1 confirmed');
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'os') = 'not_started', 'p1 saved os level');
SELECT pg_temp.ok((SELECT status = 'confirmed' AND resolved_at IS NOT NULL AND resulting_row_id IS NULL
    FROM public.nova_unconfirmed_proposals WHERE id = '00000000-0000-0000-0001-000000000001'), 'p1 resolved as confirmed');
-- Repeated confirm: nothing to do.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level(
    'aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0001-000000000001') = 'not_found', 'p1 repeat is not_found');
-- Stale proposal: the newer level is kept, the proposal is resolved as rejected.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level(
    'aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0001-000000000002') = 'superseded', 'p2 superseded');
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'dbms') = 'comfortable', 'newer dbms level kept');
SELECT pg_temp.ok((SELECT status FROM public.nova_unconfirmed_proposals
    WHERE id = '00000000-0000-0000-0001-000000000002') = 'rejected', 'p2 resolved as rejected');
-- Another student's proposal: not found, nothing written.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level(
    'aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0001-000000000003') = 'not_found', 'B''s proposal is not A''s');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_knowledge WHERE track = 'cn'), 'no cn level written');
SELECT pg_temp.ok((SELECT status FROM public.nova_unconfirmed_proposals
    WHERE id = '00000000-0000-0000-0001-000000000003') = 'pending', 'B''s proposal still pending');
-- A non-knowledge_level proposal is never confirmed by this function.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa',
    (SELECT id FROM public.nova_unconfirmed_proposals WHERE proposal_type = 'standing_flag' LIMIT 1)) = 'not_found',
    'other kinds are not_found');
-- Reject (the backend's claiming UPDATE) changes no level.
SELECT pg_temp.ok(pg_temp.affected($$UPDATE public.nova_unconfirmed_proposals
    SET status = 'rejected', resolved_at = now(), resulting_row_id = NULL
    WHERE id = '00000000-0000-0000-0001-000000000004' AND user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'
      AND status = 'pending'$$) = 1, 'p4 rejected');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.student_knowledge WHERE track = 'oop'), 'reject wrote no level');
-- Earlier statement confirmed first, then the later one: the later one is saved, even though the
-- first confirm (now()) is after the second statement was made.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0002-000000000001') = 'confirmed', 'q1 confirmed');
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0002-000000000002') = 'confirmed',
    'q2, stated after q1, is saved after q1''s confirm');
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'aptitude') = 'learning',
    'aptitude holds the later statement');
-- Later statement confirmed first, then the earlier one: the later one is kept.
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0002-000000000004') = 'confirmed', 'q4 confirmed');
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0002-000000000003') = 'superseded',
    'q3, stated before q4, is superseded');
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'system_design') = 'learning',
    'system_design keeps the later statement');
SELECT pg_temp.ok((SELECT status FROM public.nova_unconfirmed_proposals
    WHERE id = '00000000-0000-0000-0002-000000000003') = 'rejected', 'q3 resolved as rejected');
-- Earlier statement confirmed, then the level changed another way, then the later statement:
-- the other change wins. now() is fixed in this transaction, so the edit is dated after q5's
-- confirm by moving q5's resolved_at back a minute (as a confirm and a later edit would be).
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0002-000000000005') = 'confirmed', 'q5 confirmed');
UPDATE public.nova_unconfirmed_proposals SET resolved_at = now() - interval '1 minute'
    WHERE id = '00000000-0000-0000-0002-000000000005';
UPDATE public.student_knowledge SET level = 'comfortable' WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'dsa';
SELECT pg_temp.ok(public.nova_confirm_knowledge_level('aaaaaaaa-0000-0000-0000-0000000000aa', '00000000-0000-0000-0002-000000000006') = 'superseded',
    'q6 does not overwrite a level changed another way after it was stated');
SELECT pg_temp.ok((SELECT level FROM public.student_knowledge WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa' AND track = 'dsa') = 'comfortable',
    'dsa keeps the other change');
-- The backend can delete a student's chat history.
SELECT pg_temp.ok(pg_temp.affected($$DELETE FROM public.nova_chat_messages
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'$$) = 2, 'service role deletes B''s history');
RESET ROLE;
-- Put B's rows back for the RLS checks.
INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text) VALUES
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '22222222-0000-0000-0000-000000000002', 0, 'user', 'b question', 'b question'),
    ('bbbbbbbb-0000-0000-0000-0000000000bb', '22222222-0000-0000-0000-000000000002', 1, 'assistant', 'b answer', 'b answer');

-- A stack built from migrations alone has no table grants on the baseline tables; a hosted
-- project gives authenticated its default grants. Give them here (rolled back) so the checks
-- below test the RLS policy, not a missing grant. nova_chat_messages sets its own grants.
GRANT SELECT, INSERT, UPDATE, DELETE ON public.nova_unconfirmed_proposals TO authenticated;

-- ---- student A: chat history RLS ------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-0000000000aa","role":"authenticated"}', true),
       set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-0000000000aa', true);
SELECT pg_temp.ok((SELECT count(*) FROM public.nova_chat_messages) = 2, 'A sees only own messages');
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.nova_chat_messages
    WHERE user_id = 'bbbbbbbb-0000-0000-0000-0000000000bb'), 'A cannot read B''s messages');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 0, 'user', 'x', 'x')$$, '42501');
SELECT pg_temp.expect_error($$UPDATE public.nova_chat_messages SET content = 'edited'
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$, '42501');
SELECT pg_temp.expect_error($$DELETE FROM public.nova_chat_messages
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$, '42501');
-- Proposals stay read-only for students, knowledge_level included.
SELECT pg_temp.ok((SELECT count(*) FROM public.nova_unconfirmed_proposals
    WHERE proposal_type = 'knowledge_level') = 9, 'A sees own knowledge_level proposals only');
SELECT pg_temp.ok(pg_temp.no_effect($$UPDATE public.nova_unconfirmed_proposals SET status = 'pending', resolved_at = NULL
    WHERE id = '00000000-0000-0000-0001-000000000004'$$), 'A cannot update proposals');
SELECT pg_temp.ok(pg_temp.no_effect($$DELETE FROM public.nova_unconfirmed_proposals
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'$$), 'A cannot delete proposals');
RESET ROLE;

-- ---- anon -----------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true),
       set_config('request.jwt.claim.sub', '', true);
SELECT pg_temp.expect_error($$SELECT count(*) FROM public.nova_chat_messages$$, '42501');
SELECT pg_temp.expect_error($$INSERT INTO public.nova_chat_messages (user_id, turn_id, position, role, content, model_text)
    VALUES ('aaaaaaaa-0000-0000-0000-0000000000aa', gen_random_uuid(), 0, 'user', 'x', 'x')$$, '42501');
RESET ROLE;

-- ---- cascade --------------------------------------------------------------
DELETE FROM public.users WHERE id = 'aaaaaaaa-0000-0000-0000-0000000000aa';
SELECT pg_temp.ok(NOT EXISTS (SELECT 1 FROM public.nova_chat_messages
    WHERE user_id = 'aaaaaaaa-0000-0000-0000-0000000000aa'), 'deleting a user deletes their messages');

SELECT 'nova memory: OK' AS result;
ROLLBACK;
