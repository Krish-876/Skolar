-- Nova chat history: every question and answer, so follow-ups survive a restart.
-- Additive: no existing table, column, policy or function changes.
--
-- One chat turn = two rows with the same turn_id, written together in one INSERT
-- (position 0 = the student's question, position 1 = Nova's answer). A plan from
-- POST /reasoning/{user_id}/run is saved the same way. When a turn proposed facts,
-- its turn_id is also the nova_unconfirmed_proposals.turn_id of those proposals.
--
--   content        what the student sees (question text, or Nova's message)
--   response_type  chat | quiz | plan | flashcard | practice_problem (answers only;
--                  questions are 'chat')
--   data           the structured payload (quiz, plan, ...) or NULL
--   model_text     the short plain-text version Nova sees in later turns, e.g.
--                  "Priority 1: DBMS - revise normalization". Capped in code.
--
-- Order: created_at (both rows of a turn share it), then position within the turn.
--
-- Client access: a student may SELECT their own rows only; anon gets nothing.
-- Only the backend (service role) inserts or deletes.

CREATE TABLE public.nova_chat_messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
    turn_id uuid NOT NULL,
    position smallint NOT NULL CHECK (position IN (0, 1)),
    role text NOT NULL CHECK (role IN ('user', 'assistant')),
    content text NOT NULL,
    response_type text NOT NULL DEFAULT 'chat'
        CHECK (response_type IN ('chat', 'quiz', 'plan', 'flashcard', 'practice_problem')),
    data jsonb,
    model_text text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT nova_chat_messages_turn_position_key UNIQUE (user_id, turn_id, position),
    -- The question is always position 0 and the answer position 1.
    CONSTRAINT nova_chat_messages_role_position_chk CHECK (
        (position = 0 AND role = 'user') OR (position = 1 AND role = 'assistant')
    )
);

COMMENT ON TABLE public.nova_chat_messages IS
    'Nova chat history. Two rows per turn (question, answer). model_text is what the model sees in later turns. Written and deleted only by the backend.';

-- "Latest messages of one user", newest first.
CREATE INDEX idx_nova_chat_messages_user_latest
    ON public.nova_chat_messages (user_id, created_at DESC, position DESC);

ALTER TABLE public.nova_chat_messages ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.nova_chat_messages FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.nova_chat_messages TO authenticated;

CREATE POLICY nova_chat_messages_select_own ON public.nova_chat_messages
    FOR SELECT TO authenticated
    USING (user_id = (select auth.uid()));
