# Third-party mods in coop (fork)

What the coop mod needs from other mods, and the patches that make our mod set work together. Written before any of
it could be built or played: everything marked **untested** needs an in-game check (list at the end).

## How coop battles stay in sync, in one paragraph

Every PC runs the whole battle. The player who owns a hero picks the action and sends it; every other PC replays it.
QTE, dodge and parry results are sent by their owner and replayed. Gameplay random draws made through the game's
math library come from a seed shared by the battle. At each turn start the host hashes its state (HP, AP, shields,
break, buffs, gradient gauge and every int/bool field of each hero's `*Mechanic*` component). The clients compare and,
if needed, copy the host's values. The host is never corrected.

A mod is coop-safe when:
- all its state lives in those game fields;
- it draws randomness only through the game;
- it reacts to events that happen on every PC.

A mod that keeps its own state, rolls its own dice, or acts on a timer or on UI that only one PC has, drifts.

## The Lua bridge (`native/hooks/lua_bridge.*`)

When each UE4SS Lua mod starts, the coop mod puts a global table `E33Coop` into its Lua state:

| Function | What it does |
|---|---|
| `E33Coop.version` | `1` |
| `E33Coop.role()` | `"solo"`, `"host"` or `"client"` |
| `E33Coop.roll(stream)` | Uniform number in [0,1) from the battle seed, the turn and the stream name. Identical on every PC and logged as `coop_draw` like the game's draws. `nil` outside a coop battle: keep your own `math.random` then. |
| `E33Coop.register_state(heroClass, get, set)` | `get()` returns `{ name = integer or boolean }`. That table is added to the hero's mechanic fields as `lua:<mod>.<name>` (at most 32), so it is hashed and repaired like the game's own fields. On a client that differs, `set(t)` receives the host's values for the fields that differ (booleans as 0/1). Call it again each battle; the last registration for a class wins. |

How it works:

- **Lua API.** UE4SS compiles Lua 5.4 as a static library and does not export its C API. The coop mod links the same
  `LuaRaw` target from the same RE-UE4SS checkout, with the same flags, and works on UE4SS's states with its own copy
  of the Lua code. This is safe in 5.4: no static data is compared by address, and the allocator travels with the state.
- **Getting the state.** `LuaMadeSimple::Lua::get_lua_state()` is not exported either, so the coop mod reads the
  `lua_State*` that is the first member of that class (it has no vtable). **Re-check this when the RE-UE4SS submodule
  moves.**
- **Calling Lua.** Every call into Lua is `lua_pcall` on a dedicated Lua thread anchored in the registry, on the game
  thread. UE4SS's own hook callbacks run on the game thread too, and UE4SS runs `ExecuteWithDelay`/`LoopAsync`
  callbacks on its async thread without any lock; that race already exists in UE4SS. Mods using the bridge should do
  their state changes on the game thread (`ExecuteInGameThread`).

## Gustave Reimagined (Overcharge Reimagined 4.1, GPLv3)

`tools/switcher/patches/OverchargeReimagined.ps1` edits `main.lua` at build time with exact text replacements. If the
mod changes, the build fails instead of patching blindly. It also adds `Scripts/e33coop_bridge.lua`. Without the coop
mod, every change falls back to the original behaviour.

| Problem in coop | Fix |
|---|---|
| The real charge counter (0–100, `virtualCurrentCharges`) is a Lua local. Coop synced only the game's 0–10 `ChargeCount` and wrote it raw, so Lua and the game disagreed after any correction. | 12 locals registered through the bridge: charges, max charges, Ascending Assault counter, consumed charges, the battle-long consumed total, dynamic element, and the per-battle flags. The setter rewrites the game's counter the same way the mod does (`SetChargeCountInternal(0)` + `ChangeCharge`) and refreshes both charge widgets. |
| Marking Shot stun and Virtuose freeze use `math.random`, so each PC got a different result. | `CoopBridge.roll100(stream)`: the battle seed in coop, `math.random` otherwise. |
| `ModifyMaxChargeCap` (cap luminas, Seeram growth) returned early when the charge widgets didn't exist yet, so the cap changed on some PCs only. | It now needs only the charge component; widgets are updated if present. |
| Starting charges and cap luminas were applied 3 s after battle start (wall clock), from UE4SS's async thread. | Only the host runs that block, on the game thread. Clients get the result in the next turn-start sync. If the first turn starts within 3 s, it is corrected one turn later. |
| `SetOvercharge` (the orange highlight, which some skill scripts read, e.g. Light Holder's hidden bonus) is set from the `GetSkillCost` hook. | **Untested assumption:** the game calls `GetSkillCost` on every PC when it replays the skill and spends AP, so no patch. If a friend's Gustave loses overcharge bonuses, sync `UBP_SkillState_C.IsOvercharged` in `ActionCommand` (protocol change). |

Config must be identical on every PC. The switcher always installs the bundled `config.lua`, and Detailed Descriptions
replaces `skills.lua`, which holds only text.

## PartyMax (4 heroes in battle)

PartyMax adds a 4th battle spot and replaces `AC_jRPG_BattleManager`, `AC_jRPG_CharactersManager`,
`BP_jRPG_Character_Battle_Base`, `BP_jRPG_Character_World`, `BP_BattleMap`, `FL_jRPG_CustomFunctionLibrary`, the team
buff skill scripts and the team overview page.

- **Names:** every function and property name the coop mod calls on those classes is still present in PartyMax's
  assets. Signatures can't be checked without the game.
- **Spot count:** the coop code doesn't assume 3 heroes. Battle start, state sync and target rewriting all handle
  variable counts (state sync caps at 16 units).
- **Ownership change:** heroes now go to players round-robin. Hero 4 goes to the host with 3 players (unchanged) and
  to the 2nd player with 2 players.
- **Conflict risk:** PartyMax replaces `BP_Battle_SkillScript_Gustave_Powerful`, which Gustave Reimagined hooks by
  path (`OnExecuteSkill`, `OnActionEffect`). If PartyMax renamed those functions, Reimagined's Powerful rework silently
  stops on every PC. It stops identically everywhere, so it doesn't desync.
- **Reserve:** reserve and backup spot handling is the same as without PartyMax.

## Full Team, Enhanced/Detailed Descriptions, More Upgrade Materials, Enemy Weakness Display, ClairObscurFix

Full Team is a menu scene and the descriptions mods are text. More Upgrade Materials changes loot tables, identically
on every PC. Enemy Weakness Display is UI only, with its keys moved to F1–F4. ClairObscurFix is display only. No coop
patch is needed for any of them.

## Requiem Difficulty (1.13) and the compat check

**Which pak wins.** UE 5.4 (`IPlatformFilePak.cpp`, `IoDispatcherFileBackend.cpp`) mounts paks in *descending* name
order, and when two containers carry the same package the one mounted last wins. So the alphabetically **first**
pak wins (the opposite of the usual modding advice). All our paks are `_P` paks in `~mods`, so they share a priority.

**Overlaps.** Compared by package id across every pak in the bundle (`compat-collect.ps1` in the session scratchpad),
only two packages are carried by two mods:

| Package | Mods | Resolution |
|---|---|---|
| `DT_LootTable_UpgradeItems_Alpha` | More Upgrade Materials, Requiem | MUM's pak is renamed `0000_UpgradeMats_P` by the switcher, so MUM's table wins (more materials, as wanted). |
| `BP_jRPG_Character_Battle_Base` | PartyMax, Requiem | PartyMax's copy wins by name. `patches/0000_Party_Max_P.ps1` writes Requiem's 4 edits into it (two constants 0.40→0.22 and 0.65→0.40, and two local-variable references). The copies are byte-identical apart from those and PartyMax's 4th-hero code, and the patch checks that exactly. |

Which mod made which edit in the blueprint is inferred: PartyMax is a party-size mod and its extra bytes are spot
indices. The game's own copy is Oodle-compressed and was not extracted to confirm it.

**Hooks against replaced assets.** Every UE4SS hook in Gustave Reimagined and Enemy Weakness Display that targets an
asset a pak replaces (BattleManager, Character_World, Character_Battle_Base, Gustave_Powerful) still finds its function
in the replacing copy. Every `BM.*` member in `GAME-INTERNALS.md` is still in PartyMax's BattleManager.

**Requiem's other changes** (consumables, all merchants, encounters, ~120 enemy blueprints, enemy/level tables, enemy
skill balancing, difficulty settings) are data that no other mod touches. They are identical on every PC, so coop
needs nothing for them. Recoats (`Consumable_Respec`) are still in the game and 17 Requiem merchants sell them.

**Difficulty names.** `patches/000_RequiemDifficulty_P.ps1` puts Story / Expeditioner / Expert back in
`ST_GameUserSettings` (Requiem says Cheater / Coward / Requiem), in place and at the same size.

**Coop difficulty.** `GameDifficultyData` on the game instance is a world-state part (`kWorldParts`, "difficulty"):
a joiner whose value differs gets the host's written in (`apply_difficulty`, `reflect::write_scalars`). This assumes the
game reads it from the game instance, the field the save stores. If a joiner's battles still feel different, check the
`difficulty` repair line in the log.

## In-game test list

1. Coop log (`ue4ss/Mods/E33Coop/...json`) at load: one `lua_mod_attached` line per Lua mod, then
   `lua_state_registered` for OverchargeReimagined at the first battle with Gustave. No crash at start: this is the
   first check of the `lua_State*` read.
2. A battle with Gustave owned by a client: the charge counter shows the same number on all 3 PCs after each turn
   start. The coop log shows no `lua_state_*_error`. A `lua_state_repaired` line is fine now and then, but not on
   every turn.
3. Marking Shot at full charges, a few times: the stun happens on every PC or on none. Look for the
   `Lua:OverchargeReimagined:MarkingShotStun` lines in the `coop_draw` log.
4. A cap lumina (Perfection_StartRankA): max charges are 200 on every PC.
5. Light Holder and Overcharge used by a friend's Gustave: same damage and AP on every PC (the `GetSkillCost`
   assumption above).
6. PartyMax: a battle with 4 heroes. All 4 act, the 4th is controlled by the expected player, and there is no desync
   at turn start.
7. Requiem: the settings menu shows Story / Expeditioner / Expert. A joiner set to another difficulty switches to
   the host's on joining (log line `difficulty`).
8. Requiem + PartyMax: a 4-hero battle at Expert plays normally (the merged Character_Battle_Base).
9. Upgrade materials still drop at More Upgrade Materials' rate.
