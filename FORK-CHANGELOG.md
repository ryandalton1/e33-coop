# Fork changelog

Changes in our fork, on top of upstream [kipavy/e33-coop](https://github.com/kipavy/e33-coop).
Upstream's own history stays in `CHANGELOG.md`.

Based on upstream **0.6.35**. Newest entries first. One line per change, written for players.

## [Unreleased]

### Added
- Exploration: the controller's **L2 / LT** trigger now takes control (becomes the leader), same as **F8** on the
  keyboard. It only does this outside combat. The in-game hints and the pause-menu Coop panel show both.
- **E33 Coop Switcher.exe**: a single exe to send over Discord. It deletes Online Expedition, installs this fork with
  auto-updates off, and installs exactly our mod set: Enhanced Descriptions, More Upgrade Materials, Enemy Weakness
  Display and ClairObscurFix. Any other pak mod is deleted, so every PC that runs it can connect. Enemy Weakness
  Display's keys moved off the coop keys: **F1** icons, **F2** spoiler mode, **F3** text list, **F4** reload config.
  Build it with `tools/switcher/build.ps1 -PlayerZip <e33coop-player.zip>` (mods come from `preExistingMods\`).
- The switcher also installs **Gustave Reimagined** (with Detailed Descriptions), **Full Team** and **PartyMax**.
  Gustave Reimagined is patched for coop: his 100-charge counter, the cap luminas and the "starting charges" bonus are
  copied from the host at each turn start like the game's own gauges, and Marking Shot's stun and Virtuose's freeze
  roll the same number on every PC. Untested in game yet; details and test list in `docs/MOD-COMPAT.md`.
- With **PartyMax** (4 heroes in battle), the 4th hero goes to the next player in turn instead of always the host.
  With 3 players this changes nothing: the host gets heroes 1 and 4.
- The switcher installs **Requiem Difficulty**. Its difficulty names go back to **Story / Expeditioner / Expert**.
  More Upgrade Materials' loot table wins over Requiem's, and Requiem's edits to the battle character are merged into
  PartyMax's copy, so both mods work.
- Coop: joiners now get the **host's difficulty** (it is part of the world state that is checked and repaired).
- Lua mods can now share battle state and random rolls with the coop mod through a global `E33Coop` table
  (`docs/MOD-COMPAT.md`).
