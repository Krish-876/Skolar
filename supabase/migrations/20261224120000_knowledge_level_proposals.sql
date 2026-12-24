-- Knowledge-level proposals: Nova may propose a student's level in a track through the existing
-- propose -> confirm gate (nova_unconfirmed_proposals). Confirming upserts student_knowledge.
--
-- Additive for every other kind: the rules for standing_flag, situation_flag, nova_history and
-- career_unit are exactly what they were. Only knowledge_level gets its own rules:
--
--   * proposal_type may now also be 'knowledge_level'.
--   * A knowledge_level proposal never attaches to a subject or a career unit.
--   * Its payload is {"track": <track id>, "level": not_started | learning | comfortable}.
--   * student_knowledge has no id column (its key is (user_id, track)), so a knowledge_level
--     proposal never has a resulting_row_id, confirmed or not. Every other kind still needs one
--     when confirmed.
--
-- nova_confirm_knowledge_level(user, proposal) does the confirm in one transaction: it locks the
-- pending proposal, upserts the level unless the current level is newer than this statement, and
-- resolves the proposal: 'confirmed' when saved, 'rejected' when a newer level was kept (returns
-- 'superseded'), 'not_found' when there is no such pending proposal of this student.
-- "Newer" compares when the statements were made: a level that came from confirming an earlier
-- proposal (same student and track, its resolved_at equal to the row's updated_at) dates from that
-- proposal's created_at, not from its confirm. A level changed any other way dates from updated_at.
-- Only the backend (service role) may call it.

-- 1. proposal_type: add knowledge_level. The original CHECK was declared inline (default name
--    nova_unconfirmed_proposals_proposal_type_check); it is found by its definition so a database
--    where it got another name still migrates, and the migration stops if there is not exactly one.
DO $$
DECLARE
    v_names text[];
BEGIN
    SELECT array_agg(conname) INTO v_names
    FROM pg_constraint
    WHERE conrelid = 'public.nova_unconfirmed_proposals'::regclass
      AND contype = 'c'
      AND pg_get_constraintdef(oid) LIKE '%proposal_type = ANY%';
    IF coalesce(array_length(v_names, 1), 0) <> 1 THEN
        RAISE EXCEPTION 'expected one proposal_type CHECK on nova_unconfirmed_proposals, found %', v_names;
    END IF;
    EXECUTE format('ALTER TABLE public.nova_unconfirmed_proposals DROP CONSTRAINT %I', v_names[1]);
END
$$;
ALTER TABLE public.nova_unconfirmed_proposals
    ADD CONSTRAINT nova_unconfirmed_proposals_proposal_type_check CHECK (
        proposal_type = ANY (ARRAY[
            'standing_flag'::text, 'situation_flag'::text, 'nova_history'::text,
            'career_unit'::text, 'knowledge_level'::text
        ])
    );

-- 2. status consistency: unchanged for every other kind; knowledge_level never has a
--    resulting_row_id.
ALTER TABLE public.nova_unconfirmed_proposals
    DROP CONSTRAINT nova_unconfirmed_proposals_status_consistency_chk;
ALTER TABLE public.nova_unconfirmed_proposals
    ADD CONSTRAINT nova_unconfirmed_proposals_status_consistency_chk CHECK (
        (
            proposal_type <> 'knowledge_level'
            AND (
                (status = 'pending' AND resolved_at IS NULL AND resulting_row_id IS NULL)
                OR (status = 'rejected' AND resolved_at IS NOT NULL AND resulting_row_id IS NULL)
                OR (status = 'confirmed' AND resolved_at IS NOT NULL AND resulting_row_id IS NOT NULL)
            )
        )
        OR (
            proposal_type = 'knowledge_level'
            AND resulting_row_id IS NULL
            AND (
                (status = 'pending' AND resolved_at IS NULL)
                OR (status IN ('rejected', 'confirmed') AND resolved_at IS NOT NULL)
            )
        )
    );

-- 3. knowledge_level: no subject or career unit, and a well-formed payload.
ALTER TABLE public.nova_unconfirmed_proposals
    ADD CONSTRAINT nova_unconfirmed_proposals_knowledge_level_chk CHECK (
        proposal_type <> 'knowledge_level'
        OR (
            user_subject_id IS NULL
            AND career_unit_id IS NULL
            AND jsonb_typeof(payload) = 'object'
            AND btrim(coalesce(payload->>'track', '')) <> ''
            AND payload->>'level' IN ('not_started', 'learning', 'comfortable')
        )
    );

-- 4. Confirm one knowledge_level proposal, atomically.
CREATE FUNCTION public.nova_confirm_knowledge_level(p_user_id uuid, p_proposal_id uuid)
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
      AND proposal_type = 'knowledge_level'
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN 'not_found';
    END IF;

    -- Kept when the current level is newer than this statement: changed after this proposal was
    -- made, unless that change was confirming a proposal stated before this one. A confirm sets
    -- resolved_at and updated_at to now() in one transaction, so they are equal exactly when the
    -- row still holds that confirm's level.
    INSERT INTO public.student_knowledge AS sk (user_id, track, level)
    VALUES (p_user_id, v_proposal.payload->>'track', v_proposal.payload->>'level')
    ON CONFLICT (user_id, track) DO UPDATE
        SET level = EXCLUDED.level
        WHERE sk.updated_at <= v_proposal.created_at
           OR EXISTS (
                SELECT 1
                FROM public.nova_unconfirmed_proposals AS earlier
                WHERE earlier.user_id = p_user_id
                  AND earlier.proposal_type = 'knowledge_level'
                  AND earlier.status = 'confirmed'
                  AND earlier.payload->>'track' = v_proposal.payload->>'track'
                  AND earlier.resolved_at = sk.updated_at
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

COMMENT ON FUNCTION public.nova_confirm_knowledge_level(uuid, uuid) IS
    'Backend only. Confirms a pending knowledge_level proposal of p_user_id: upserts student_knowledge unless a newer level exists. Returns confirmed | superseded | not_found.';

REVOKE ALL ON FUNCTION public.nova_confirm_knowledge_level(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.nova_confirm_knowledge_level(uuid, uuid) TO service_role;
