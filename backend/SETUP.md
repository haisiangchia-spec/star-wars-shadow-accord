# Live campaign setup (v0.3 preview)

1. Create a Supabase project. Run backend/schema.sql in SQL Editor once on a new project. If already installed, do not rerun.
2. In Authentication, disable public signup and manually create four email/password users (GM + three players). Keep passwords private. Copy their user UUIDs from the dashboard.
3. Run the following in SQL Editor, replacing placeholders with actual UUIDs. The example campaign UUID is only an identifier, not a password.

```sql
insert into public.campaigns(id,title) values ('d7aa256d-fac3-49fb-b64f-f7c3d81f8c11','The Last Directive');
insert into public.memberships(campaign_id,user_id,role) values
('d7aa256d-fac3-49fb-b64f-f7c3d81f8c11','GM_UUID','gm'),
('d7aa256d-fac3-49fb-b64f-f7c3d81f8c11','PLAYER_1_UUID','player'),
('d7aa256d-fac3-49fb-b64f-f7c3d81f8c11','PLAYER_2_UUID','player'),
('d7aa256d-fac3-49fb-b64f-f7c3d81f8c11','PLAYER_3_UUID','player');
```

4. Enable GitHub Pages (main / root). Open cloud.html. Enter project URL and **publishable** (or legacy anon) key, then email/password. Never use secret/service-role keys.
5. GM selects campaign and imports private GM JSON pack. Assign character sheets using the player UUIDs. Players sign in separately. Reveals and sheets refresh every four seconds. GM changes to private notes and clocks are saved via database requests; public clocks are explicitly published snapshots.
6. This is a preview: only one GM editor at a time; no concurrent write protection, full dice engine, validated player mutations, private media storage or offline-to-cloud state migration yet. Do not use for production play before testing.

## Acceptance tests (not yet executed against a live project)
- Anonymous users cannot read any campaign tables.
- Player A cannot read GM records or player B's sheets or private messages.
- A player cannot modify membership, sheets, reveals or GM records.
- A GM can upload pack, reveal and hide a scene, save notes and assign sheets.
- An unrelated account cannot read another campaign.
- Signing out clears private screen; password is never persisted by app.
- Reveal changes appear on player view within polling interval.
- Keep all backups and unrevealed media outside the public repository.

## NPC relationships and PC reservations
After the player onboarding, character revision and personal story SQL modules are installed, apply `backend/npc-card-relationships.sql`. It preserves the existing relationship records and service-only character confirmation function, adds authenticated PC-slot reservation, and exposes only the owning player's numeric relationship ratings for published NPCs. Never expose the private schema in the API settings.

After the existing downtime and strategy/clock cascade modules, apply `backend/campaign-clock-downtime.sql` to replace Lay Low's system pressure operation with a campaign-clock reduction. Legacy pressure records are retained for history, but the app no longer uses them.

Apply `backend/personal-quest-trackers.sql` after strategy trackers and character onboarding. Assign each prepared `personalClocks` entry a fixed `sheet` (PC01/PC02/PC03), a player-safe description and completion. The migration seeds unpublished configurations, restricts personal reveals to confirmed current sheet owners, and synchronizes personal clock progress with tracker thresholds. Do not enable publication until it is installed.

Apply `backend/campaign-clock-consequence-links.sql` after clock-cascade and strategy trackers. Campaign completion rules can activate or shift other campaign clocks; automation is transactional and each source-rule-target effect is applied once. Private prepared campaign entries may define `gm`, `playerCompletion` and `rules` (including linked effects). Keep campaign-specific GM advice and unreached player consequence text in the private GM pack. Players see only reached, shareable consequences of published clocks. Confirming the clock adjustment is sufficient; no additional reveal confirmation is required.

Apply `backend/personal-quest-consequence-links.sql` after campaign-clock-consequence-links and NPC relationships. Personal quest consequences may link to the owner's NPC relationship, an owned personal quest, or a campaign clock. FC09 retains its strategic storage ID for compatibility with existing episode/faction references, but its only player reveal is `tracker:personal:FC09`, restricted to the current Survivor owner. Prepared personal quest guidance and rules remain in the private pack.

Apply `backend/adventure-clock-cascade-guards.sql` after personal-quest-consequence-links. Scene-to-episode and episode-to-campaign linked reductions do not activate dormant targets; links marked unfinished-only cannot change completed targets. Existing strategic departure and return prerequisites remain hard gates. Prepared Adventure clocks can include private `gm`, `playerCompletion` and `rules` fields; only reached shareable consequences from published clocks are revealed.

Apply `backend/confirmed-clock-shift-history.sql` after Adventure clock cascade guards. It records actual shifts and activation events with scene/session reference and reason in GM-only tracker-shifts records. Player reveals contain only confirmed, safe history, with private or unpublished linked-source details redacted. GM clock coverage counts unused, distinct prepared positive shifts, not repeated appearances of one scene rule, negative shifts or activation-only effects. Manual shifts use a signed dropdown and player-visible reference/reason; preserve confirmation and private audience controls.

Apply `backend/unified-character-xp.sql` after `backend/shared-downtime-and-player-xp.sql`. It combines previous character XP counters into unallocated XP, permits direct action (6 XP) and special ability (8 XP) advancement, and updates desperate action and training awards. Crew XP remains separate. The migration keeps old XP histories and protects against stale imports.
