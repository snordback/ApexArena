-- ==========================================================================
-- APEX ARENA - COMPLETE SUPABASE SETUP FROM SCRATCH
--
-- Creates everything the game needs in a NEW, empty Supabase project:
-- tables, security rules, functions, the ghost storage bucket and all tracks.
-- See supabase/README.md for the dashboard steps that SQL cannot do
-- (anonymous sign-ins, CAPTCHA, API keys).
--
-- Paste into Supabase: SQL Editor -> New query -> Run.
-- Safe to run again: it creates what is missing and updates rules and
-- functions to this version. It never deletes tables, rows or files.
--
-- Supabase will warn about "destructive operations": that is the
-- DROP POLICY IF EXISTS lines, which replace each security rule with the
-- version below. No data is removed.
-- ==========================================================================


-- --------------------------------------------------------------------------
-- 1. TABLES
-- --------------------------------------------------------------------------

-- One row per player; the id is the player's (anonymous) login id
CREATE TABLE IF NOT EXISTS public.players (
    id         UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    nickname   TEXT NOT NULL UNIQUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT nickname_length CHECK (char_length(nickname) BETWEEN 3 AND 20)
);

-- Tracks; track_code = 'track_<id in the game>'. A reshaped layout gets a new code.
CREATE TABLE IF NOT EXISTS public.tracks (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name          TEXT NOT NULL UNIQUE,
    track_version INTEGER NOT NULL DEFAULT 1,
    is_active     BOOLEAN NOT NULL DEFAULT TRUE,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    track_code    TEXT,
    min_lap_ms    INTEGER     -- faster laps are rejected (about 85 % of the gold medal time)
);
ALTER TABLE public.tracks ADD COLUMN IF NOT EXISTS track_code TEXT;
ALTER TABLE public.tracks ADD COLUMN IF NOT EXISTS min_lap_ms INTEGER;

-- Ghost replay files (the file itself is in Storage; this is its metadata)
CREATE TABLE IF NOT EXISTS public.ghosts (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    player_id       UUID NOT NULL REFERENCES public.players(id) ON DELETE CASCADE,
    track_id        UUID NOT NULL REFERENCES public.tracks(id),
    storage_path    TEXT NOT NULL UNIQUE,
    file_size_bytes INTEGER,
    track_version   INTEGER NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Each player's best lap per track
CREATE TABLE IF NOT EXISTS public.lap_records (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    player_id   UUID NOT NULL REFERENCES public.players(id) ON DELETE CASCADE,
    track_id    UUID NOT NULL REFERENCES public.tracks(id),
    ghost_id    UUID REFERENCES public.ghosts(id) ON DELETE SET NULL,
    lap_time_ms INTEGER NOT NULL,
    achieved_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT valid_lap_time CHECK (lap_time_ms > 0),
    CONSTRAINT one_best_per_player_per_track UNIQUE (player_id, track_id)
);

-- Ghosts a player has saved to race against (for a future ghost library)
CREATE TABLE IF NOT EXISTS public.saved_ghosts (
    player_id  UUID NOT NULL REFERENCES public.players(id) ON DELETE CASCADE,
    ghost_id   UUID NOT NULL REFERENCES public.ghosts(id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (player_id, ghost_id)
);


-- --------------------------------------------------------------------------
-- 2. INDEXES
-- --------------------------------------------------------------------------

CREATE UNIQUE INDEX IF NOT EXISTS players_nickname_case_unique ON public.players (lower(nickname));
CREATE UNIQUE INDEX IF NOT EXISTS tracks_track_code_unique ON public.tracks (track_code) WHERE track_code IS NOT NULL;
CREATE INDEX IF NOT EXISTS leaderboard_index ON public.lap_records (track_id, lap_time_ms ASC);
CREATE INDEX IF NOT EXISTS player_records_index ON public.lap_records (player_id, track_id);
CREATE INDEX IF NOT EXISTS ghosts_track_index ON public.ghosts (track_id);


-- --------------------------------------------------------------------------
-- 3. SECURITY: row level security, table permissions and read rules
-- --------------------------------------------------------------------------
-- The game can only READ these tables. All writes go through the functions in
-- section 4, which check who is calling and what they send.

ALTER TABLE public.players      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tracks       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ghosts       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.lap_records  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.saved_ghosts ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT ON public.tracks, public.players, public.lap_records, public.ghosts TO anon, authenticated;
GRANT SELECT, INSERT, DELETE ON public.saved_ghosts TO authenticated;

DROP POLICY IF EXISTS "Anyone can view players" ON public.players;
CREATE POLICY "Anyone can view players" ON public.players
FOR SELECT TO anon, authenticated USING (true);

DROP POLICY IF EXISTS "Anyone can view active tracks" ON public.tracks;
CREATE POLICY "Anyone can view active tracks" ON public.tracks
FOR SELECT TO anon, authenticated USING (is_active = true);

DROP POLICY IF EXISTS "Anyone can view lap records" ON public.lap_records;
CREATE POLICY "Anyone can view lap records" ON public.lap_records
FOR SELECT TO anon, authenticated USING (true);

DROP POLICY IF EXISTS "Anyone can view ghosts" ON public.ghosts;
CREATE POLICY "Anyone can view ghosts" ON public.ghosts
FOR SELECT TO anon, authenticated USING (true);

DROP POLICY IF EXISTS "Players can view their saved ghosts" ON public.saved_ghosts;
CREATE POLICY "Players can view their saved ghosts" ON public.saved_ghosts
FOR SELECT TO authenticated USING (auth.uid() = player_id);

DROP POLICY IF EXISTS "Players can save ghosts" ON public.saved_ghosts;
CREATE POLICY "Players can save ghosts" ON public.saved_ghosts
FOR INSERT TO authenticated
WITH CHECK (auth.uid() = player_id AND EXISTS (SELECT 1 FROM public.ghosts WHERE ghosts.id = ghost_id));

DROP POLICY IF EXISTS "Players can remove saved ghosts" ON public.saved_ghosts;
CREATE POLICY "Players can remove saved ghosts" ON public.saved_ghosts
FOR DELETE TO authenticated USING (auth.uid() = player_id);


-- --------------------------------------------------------------------------
-- 4. FUNCTIONS THE GAME CALLS
-- --------------------------------------------------------------------------

-- 4a. Choose a nickname (once per account; nicknames are unique ignoring case)
CREATE OR REPLACE FUNCTION public.register_player(p_nickname TEXT)
RETURNS public.players
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_player   public.players;
    v_nickname TEXT;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'You must be logged in';
    END IF;

    v_nickname := btrim(p_nickname);

    IF length(v_nickname) < 3 OR length(v_nickname) > 20 THEN
        RAISE EXCEPTION 'Nickname must be 3-20 characters';
    END IF;

    IF v_nickname !~ '^[A-Za-z0-9_ -]+$' THEN
        RAISE EXCEPTION 'Nickname contains invalid characters';
    END IF;

    SELECT * INTO v_player FROM public.players WHERE id = auth.uid();
    IF FOUND THEN
        RETURN v_player;
    END IF;

    INSERT INTO public.players (id, nickname)
    VALUES (auth.uid(), v_nickname)
    RETURNING * INTO v_player;

    RETURN v_player;
EXCEPTION
    WHEN unique_violation THEN
        RAISE EXCEPTION 'This nickname is already taken';
END;
$$;

REVOKE ALL ON FUNCTION public.register_player(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.register_player(TEXT) TO authenticated;


-- 4b. Leaderboard: top N plus the caller's own row, wherever they are ranked
CREATE OR REPLACE FUNCTION public.get_track_leaderboard(
    p_track_id UUID,
    p_limit    INTEGER DEFAULT 10
)
RETURNS TABLE (
    place       BIGINT,
    player_id   UUID,
    nickname    TEXT,
    lap_time_ms INTEGER,
    achieved_at TIMESTAMPTZ,
    ghost_id    UUID
)
LANGUAGE SQL
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
    WITH ranked_players AS (
        SELECT
            ROW_NUMBER() OVER (ORDER BY lr.lap_time_ms ASC, lr.achieved_at ASC, lr.player_id ASC) AS place,
            lr.player_id,
            p.nickname,
            lr.lap_time_ms,
            lr.achieved_at,
            lr.ghost_id
        FROM public.lap_records lr
        JOIN public.players p ON p.id = lr.player_id
        WHERE lr.track_id = p_track_id
    )
    SELECT r.place, r.player_id, r.nickname, r.lap_time_ms, r.achieved_at, r.ghost_id
    FROM ranked_players r
    WHERE r.place <= LEAST(GREATEST(COALESCE(p_limit, 10), 1), 100)
       OR r.player_id = (SELECT auth.uid())
    ORDER BY r.place;
$$;

REVOKE ALL ON FUNCTION public.get_track_leaderboard(UUID, INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_track_leaderboard(UUID, INTEGER) TO anon, authenticated;


-- 4c. Submit a lap: kept only if it beats the player's own best; returns their place
CREATE OR REPLACE FUNCTION public.submit_lap(
    p_track_code  TEXT,
    p_lap_time_ms INTEGER
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid      UUID := auth.uid();
    v_track    public.tracks;
    v_prev     INTEGER;
    v_improved BOOLEAN := false;
    v_best     INTEGER;
    v_achieved TIMESTAMPTZ;
    v_place    BIGINT;
    v_total    BIGINT;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'You must be logged in';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.players WHERE id = v_uid) THEN
        RAISE EXCEPTION 'Choose a nickname first';
    END IF;

    SELECT * INTO v_track
    FROM public.tracks
    WHERE track_code = p_track_code AND is_active;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown track';
    END IF;

    -- Basic plausibility check (not full anti-cheat)
    IF p_lap_time_ms IS NULL
       OR p_lap_time_ms < COALESCE(v_track.min_lap_ms, 1)
       OR p_lap_time_ms > 600000 THEN
        RAISE EXCEPTION 'Lap time rejected';
    END IF;

    SELECT lap_time_ms INTO v_prev
    FROM public.lap_records
    WHERE player_id = v_uid AND track_id = v_track.id;

    -- Keep only the player's fastest lap per track
    IF v_prev IS NULL OR p_lap_time_ms < v_prev THEN
        INSERT INTO public.lap_records (player_id, track_id, lap_time_ms, achieved_at, ghost_id)
        VALUES (v_uid, v_track.id, p_lap_time_ms, NOW(), NULL)
        ON CONFLICT (player_id, track_id) DO UPDATE
            SET lap_time_ms = EXCLUDED.lap_time_ms,
                achieved_at = EXCLUDED.achieved_at,
                ghost_id    = NULL
            WHERE public.lap_records.lap_time_ms > EXCLUDED.lap_time_ms;
        v_improved := FOUND;
    END IF;

    SELECT lap_time_ms, achieved_at INTO v_best, v_achieved
    FROM public.lap_records
    WHERE player_id = v_uid AND track_id = v_track.id;

    -- Same ordering as get_track_leaderboard: time, then who set it first
    SELECT COUNT(*) + 1 INTO v_place
    FROM public.lap_records
    WHERE track_id = v_track.id
      AND (lap_time_ms < v_best
           OR (lap_time_ms = v_best AND (achieved_at < v_achieved
               OR (achieved_at = v_achieved AND player_id < v_uid))));

    SELECT COUNT(*) INTO v_total
    FROM public.lap_records
    WHERE track_id = v_track.id;

    RETURN json_build_object(
        'improved',    v_improved,
        'previous_ms', v_prev,
        'best_ms',     v_best,
        'place',       v_place,
        'total',       v_total
    );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_lap(TEXT, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_lap(TEXT, INTEGER) TO authenticated;


-- 4d. Link an uploaded ghost file to the player's best lap
CREATE OR REPLACE FUNCTION public.attach_ghost(
    p_track_code      TEXT,
    p_lap_time_ms     INTEGER,
    p_file_size_bytes INTEGER
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid   UUID := auth.uid();
    v_track public.tracks;
    v_path  TEXT;
    v_ghost UUID;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'You must be logged in';
    END IF;

    SELECT * INTO v_track
    FROM public.tracks
    WHERE track_code = p_track_code AND is_active;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown track';
    END IF;

    v_path := v_uid::text || '/' || v_track.track_code || '.json';

    -- The ghost must belong to the lap that is currently the player's best
    IF NOT EXISTS (
        SELECT 1 FROM public.lap_records
        WHERE player_id = v_uid AND track_id = v_track.id AND lap_time_ms = p_lap_time_ms
    ) THEN
        RAISE EXCEPTION 'Ghost does not match your best lap';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM storage.objects
        WHERE bucket_id = 'karting-ghosts' AND name = v_path
    ) THEN
        RAISE EXCEPTION 'Ghost file not uploaded';
    END IF;

    INSERT INTO public.ghosts (player_id, track_id, storage_path, file_size_bytes, track_version)
    VALUES (v_uid, v_track.id, v_path, p_file_size_bytes, v_track.track_version)
    ON CONFLICT (storage_path) DO UPDATE
        SET file_size_bytes = EXCLUDED.file_size_bytes,
            track_version   = EXCLUDED.track_version,
            created_at      = NOW()
    RETURNING id INTO v_ghost;

    UPDATE public.lap_records
    SET ghost_id = v_ghost
    WHERE player_id = v_uid AND track_id = v_track.id;

    RETURN v_ghost;
END;
$$;

REVOKE ALL ON FUNCTION public.attach_ghost(TEXT, INTEGER, INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.attach_ghost(TEXT, INTEGER, INTEGER) TO authenticated;


-- --------------------------------------------------------------------------
-- 5. GHOST STORAGE
-- --------------------------------------------------------------------------
-- Private bucket. A player can only write <their id>/<active track_code>.json
-- (one ghost per track), JSON only, max 256 KB. Signed-in players can read all
-- ghosts to race against them.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('karting-ghosts', 'karting-ghosts', false, 262144, ARRAY['application/json'])
ON CONFLICT (id) DO UPDATE SET
    public             = false,
    file_size_limit    = 262144,
    allowed_mime_types = ARRAY['application/json'];

DROP POLICY IF EXISTS "Players upload own ghosts" ON storage.objects;
CREATE POLICY "Players upload own ghosts" ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
    bucket_id = 'karting-ghosts'
    AND EXISTS (
        SELECT 1 FROM public.tracks t
        WHERE t.is_active
          AND objects.name = (SELECT auth.uid())::text || '/' || t.track_code || '.json'  -- objects.name = the file (tracks has its own name column)
    )
);

DROP POLICY IF EXISTS "Players read ghosts" ON storage.objects;
CREATE POLICY "Players read ghosts" ON storage.objects
FOR SELECT TO authenticated
USING (bucket_id = 'karting-ghosts');

DROP POLICY IF EXISTS "Players update own ghosts" ON storage.objects;
CREATE POLICY "Players update own ghosts" ON storage.objects
FOR UPDATE TO authenticated
USING (
    bucket_id = 'karting-ghosts'
    AND (storage.foldername(objects.name))[1] = (SELECT auth.uid())::text
)
WITH CHECK (
    bucket_id = 'karting-ghosts'
    AND EXISTS (
        SELECT 1 FROM public.tracks t
        WHERE t.is_active
          AND objects.name = (SELECT auth.uid())::text || '/' || t.track_code || '.json'  -- objects.name = the file (tracks has its own name column)
    )
);

DROP POLICY IF EXISTS "Players delete own ghosts" ON storage.objects;
CREATE POLICY "Players delete own ghosts" ON storage.objects
FOR DELETE TO authenticated
USING (
    bucket_id = 'karting-ghosts'
    AND (storage.foldername(objects.name))[1] = (SELECT auth.uid())::text
);


-- --------------------------------------------------------------------------
-- 6. TRACKS (generated from index.html by tools/tracks_sql.py)
-- --------------------------------------------------------------------------

INSERT INTO public.tracks (track_code, name, track_version, is_active, min_lap_ms)
VALUES
  ('track_4', 'Training Oval', 1, true, 4887),
  ('track_14', 'Speedway Bowl', 1, true, 4122),
  ('track_0', 'Starter Oval', 1, true, 4845),
  ('track_16', 'Diamond', 1, true, 3400),
  ('track_15', 'Hourglass', 1, true, 4760),
  ('track_7', 'Wave Runner', 1, true, 4632),
  ('track_19', 'Speed Ring', 1, true, 11985),
  ('track_6', 'Delta Ring', 1, true, 4802),
  ('track_20', 'Coastal Sprint', 1, true, 13727),
  ('track_21', 'Snake River', 1, true, 13642),
  ('track_22', 'Dumbbell', 1, true, 13472),
  ('track_17', 'T-Junction', 1, true, 4845),
  ('track_11', 'Technical S', 1, true, 5610),
  ('track_23', 'Long Strip', 1, true, 14450),
  ('track_24', 'Horseshoe', 1, true, 14110),
  ('track_8', 'Corner Block', 1, true, 5397),
  ('track_26', 'Esses Canyon', 1, true, 13430),
  ('track_27', 'Sawblade', 1, true, 13897),
  ('track_28', 'Stairway', 1, true, 11772),
  ('track_9', 'Keyhole', 1, true, 5907),
  ('track_18', 'The Comb', 1, true, 5737),
  ('track_25', 'Peninsula', 1, true, 18700),
  ('track_13', 'Grand Loop', 1, true, 14152),
  ('track_29', 'Citadel', 1, true, 17382),
  ('track_33', 'Endurance Ring', 1, true, 19550),
  ('track_30', 'Hairpin Valley', 1, true, 16575),
  ('track_10', 'Needle''s Eye', 1, true, 6290),
  ('track_31', 'Trident', 1, true, 19932),
  ('track_32', 'Switchback', 1, true, 21887),
  ('track_12', 'Championship Circuit', 1, true, 7437)
ON CONFLICT (track_code) WHERE track_code IS NOT NULL
DO UPDATE SET
  name       = EXCLUDED.name,
  is_active  = true,
  min_lap_ms = EXCLUDED.min_lap_ms;


-- --------------------------------------------------------------------------
-- 7. CHECK: expect 30 active tracks, 5 tables, 4 functions and a private bucket
-- --------------------------------------------------------------------------

SELECT
    (SELECT COUNT(*) FROM public.tracks WHERE is_active)                       AS active_tracks,
    (SELECT COUNT(*) FROM information_schema.tables
      WHERE table_schema = 'public'
        AND table_name IN ('players','tracks','ghosts','lap_records','saved_ghosts')) AS tables,
    (SELECT COUNT(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('register_player','get_track_leaderboard','submit_lap','attach_ghost')) AS functions,
    (SELECT public FROM storage.buckets WHERE id = 'karting-ghosts')            AS bucket_is_public;
