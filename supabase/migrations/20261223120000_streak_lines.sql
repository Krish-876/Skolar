-- Extra lines for the streak screen, shown under "day streak".
--
-- The app ships its own 300+ lines; this table is only for new lines and
-- topical ones (a live event or meme), added without an app release. The app
-- reads the rows live today, falls back to its own lines if this is slow or
-- unreachable, and ignores rows whose situation it doesn't know.
--
-- Rows are added by the team (dashboard or service role). The app can only
-- read them.

CREATE TABLE public.streak_lines (
    -- Stable and never reused: the app remembers which ids a student has seen.
    -- Use a prefix the bundled lines don't (they use ms*, cb_, ex_, tp_, ln_,
    -- em_, mo_, fr_, we_, gen_), e.g. db_2026_ipl_final.
    id text PRIMARY KEY CHECK (id ~ '^[a-z0-9_]{1,64}$'),
    -- Up to 80 characters. May use {days}, {next} and {name}.
    text text NOT NULL CHECK (char_length(text) BETWEEN 1 AND 80),
    situation text NOT NULL CHECK (situation IN (
        'milestone_1', 'milestone_3', 'milestone_7', 'milestone_14',
        'milestone_30', 'milestone_50', 'milestone_100', 'milestone_365',
        'comeback', 'exam', 'topical',
        'late_night', 'early_morning', 'monday', 'friday', 'weekend',
        'general'
    )),
    -- Live from starts_on to ends_on, both included; either may be open.
    -- A topical line needs at least one of them, or it never shows.
    starts_on date,
    ends_on date,
    CHECK (starts_on IS NULL OR ends_on IS NULL OR ends_on >= starts_on),
    CHECK (situation <> 'topical' OR starts_on IS NOT NULL OR ends_on IS NOT NULL)
);

ALTER TABLE public.streak_lines ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.streak_lines FROM anon, authenticated;
GRANT SELECT ON TABLE public.streak_lines TO authenticated;

-- Any signed-in student may read every line. There is no insert, update or
-- delete policy (and no grant), so nobody can write from the app.
CREATE POLICY streak_lines_select ON public.streak_lines
    FOR SELECT TO authenticated
    USING (true);
