# ENTITY BSS v0.3.4 — Atlas Layout / Low PC

## First-stage update
- Rebuilt navigation as a left sidebar similar to Atlas: Home, Farming, Combat, Quests, Events, Planters, Toys, RBC, Webhook, Stats, Config, Debug and Info.
- Kept the main AUTO FARM controller separate from goal switches on each page.
- Kept the prior walking / quest / event / toy / conversion / planter code paths unchanged except for GUI integration.
- Moved Discord Webhook controls to their own page; Stats focuses on live values and the pollen graph.
- Added separate Combat and RBC pages that explicitly show **NOT IMPLEMENTED** rather than fake toggles.
- Moved diagnostics to Debug.
- Fixed a real initialization-order error in v0.3.3: `masterButtonWidth` and `stopButtonWidth` were read before being assigned.

## Files
- `Main.lua` — full updated script.
- `Loader.lua` — GitHub Raw loader template; repository URL remains `larsendars-maker/ENTITY-BSS`.
- `Diagnostics.lua` — separate read-only diagnostics script.
- `GUI_LAYOUT_PREVIEW.png` — static design preview, not a screenshot captured from Roblox.
- `TEST_REPORT.txt` — static verification report and limitations.

## Verification status
- Main, Loader and Diagnostics passed syntax parsing with Lua 5.3 (`texlua` loadfile parse).
- Required GUI sections and all tab/page mappings were statically checked.
- Master button initialization order was fixed and statically checked.
- No Humanoid WalkSpeed assignment, CFrame assignment, BodyVelocity or flight control was added.
- ZIP integrity was checked.
- Not tested inside a live Roblox/Bee Swarm client. Executor APIs, client hierarchy and server acceptance must still be verified in-game.

## Low PC defaults
- Low PC mode remains enabled by default.
- No WalkSpeed changes, flight or CFrame teleport movement are added by this GUI update.
- Graph updates use the existing throttled telemetry interval.
- Use only where permitted; third-party Executors can violate Roblox rules and risk account action.
