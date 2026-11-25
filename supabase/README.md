# Apex Arena: Supabase backend

The game works offline on its own. Supabase adds online play: anonymous player accounts,
nicknames, per-track leaderboards and shared ghost laps.

## Files

| File | What it is |
|---|---|
| `00_full_setup.sql` | **Everything in one file, for a new, empty Supabase project.** Tables, security rules, functions, the ghost storage bucket and all tracks. |
| `../tools/tracks_sql.py` | Prints the SQL that registers the game's current tracks (see *Adding or changing tracks*). |

## Setting up from scratch

1. **Create a project** at [supabase.com](https://supabase.com): *New project*, free plan, a region near your players (e.g. Frankfurt). Save the database password somewhere safe; the game never needs it.
2. **Allow anonymous accounts**: *Authentication → Sign In / Providers*:
   - *Allow new users to sign up*: **on**
   - *Allow anonymous sign-ins*: **on**
   - *Confirm email*: can stay off (players don't use email)

   Save.
3. **Create the database**: *SQL Editor → New query*, paste all of `00_full_setup.sql`, *Run*.
   - Supabase warns about "destructive operations". That is the `DROP POLICY IF EXISTS` lines, which replace security rules with the versions in the file. No data is deleted.
   - The last result row should show `active_tracks` = 30, `tables` = 5, `functions` = 4 and `bucket_is_public` = false.
4. **Connect the game**: *Project Settings → API (API Keys)*. Copy the **Project URL** and the **publishable key** (starts with `sb_publishable_`) into `ONLINE_CONFIG` in `index.html`:

   ```js
   const ONLINE_CONFIG = {
       url: 'https://<your-project>.supabase.co',
       publishableKey: 'sb_publishable_...',
       turnstileSiteKey: ''
   };
   ```

   **Never put the secret / service-role key in the game.** The publishable key is meant to be public; the security rules in the SQL decide what players can do with it.
5. **Check it**: open the game. The 🌐 button on the track select screen should say *Choose nickname*, and the leaderboard panel *No laps yet*. Pick a nickname, drive a lap, and your time appears on the leaderboard.

### Optional: CAPTCHA against automated sign-ups (recommended before going public)

The order matters, otherwise new players can't sign up:

1. In Cloudflare: *Turnstile → Add site*, enter the address where the game is hosted. You get a **site key** (public) and a **secret key** (private).
2. Put the **site key** in `turnstileSiteKey` in `index.html` and publish that version of the game.
3. Only then, in Supabase: *Authentication → Attack Protection → Enable CAPTCHA protection*, choose Turnstile and paste the **secret key**.

## Adding or changing tracks

Tracks are identified by `track_code = 'track_<id>'`, where `<id>` is the track's `id` in `TRACKS` in `index.html`.

- **New track**: give it a new, never-used `id`.
- **Changed layout**: give it a new `id` too, so old times from the previous layout aren't compared with new ones.
- **Renamed only**: keep the `id`.

After changing tracks in the game, register them online:

```bash
python3 tools/tracks_sql.py
```

Paste the printed SQL into the SQL Editor and run it. It adds new tracks, updates names and minimum lap times, and switches off tracks that are no longer in the game (their records are kept). Until a track is registered, the game keeps its laps local and shows "not registered online yet".

## What is in the database

| Table | Contents |
|---|---|
| `players` | One row per player: login id and nickname (unique, ignoring case) |
| `tracks` | Track code, name, minimum lap time, active or not |
| `lap_records` | Each player's best lap per track, and its ghost |
| `ghosts` | Where each ghost file is stored (`karting-ghosts/<player id>/<track_code>.json`) |
| `saved_ghosts` | Reserved for a future "saved rival ghosts" feature |

Players can only **read** these tables. Laps and ghosts are saved through the functions `submit_lap` and `attach_ghost`, nicknames through `register_player`; the leaderboard comes from `get_track_leaderboard`.

## Notes

- **Moving to a new project does not move players or times.** The setup creates an empty backend; existing players would start again.
- **Free plan**: a project pauses after a week without activity. Restore it from the dashboard if that happens.
- **Fake times**: the server rejects laps faster than about 85 % of the gold time, but a determined player could still submit a made-up time. Suspicious rows can be deleted in the *Table Editor* (`lap_records`).
