# XyTracker (Tmog SR Tool)

A Vanilla WoW (1.12) / Turtle WoW raid addon for running **Soft Reserve (SR) + DKP** loot sessions. Members submit `XY [itemlink]` in raid chat, the raid leader gets a live sortable list of who wants what and their current DKP, and everyone can hover an item to see who SR'd it — with real item tooltips and cross-locale English/Chinese support.

Runs on strict Vanilla **Lua 5.0** (`## Interface: 11200`). No DLL dependencies are required; optional enhancements activate automatically when **ClassicAPI**, **UnitXP SP3**, **CNLocale**, **Nampower** / **SuperWoW** / **VanillaHelpers**, or **WoWTranslate** is installed.

---

## Optional Client DLL Mods & Addons

All integrations are feature-detected at runtime and fall back cleanly to stock WoW 1.12 behavior when absent:

| Mod / Addon | Feature | Vanilla-only behavior | With Mod / Addon |
|---|---|---|---|
| **[ClassicAPI](https://github.com/brues-code/ClassicAPI)** | Hover tooltips, inline icons, sync warmup & read-only export | `GameTooltip:SetHyperlink(...)`, text-only item links, name-based tooltip lookup, editable export box | `GameTooltip:SetItemByID(itemID)` + `C_Item.IsItemDataCachedByID` / `RequestLoadItemDataByID` + `ITEM_DATA_LOAD_RESULT` live refresh, inline `\|T<icon>:14:14\|t` icons (`C_Item.GetItemIconByID`), exact `GameTooltip:GetItem()` `itemID` matching, and `EditBox:SetReadOnly(true)` on `XyExportEdit` |
| **[UnitXP SP3](https://codeberg.org/konaka/UnitXP_SP3)** | Taskbar flash & chime notifications | No OS taskbar flash | Calls `UnitXP("notify", "taskbarIcon")` and `UnitXP("notify", "systemSound", "SystemAsterisk")` when the leader starts SR (`XY_START`) or when `RollMonitor` finishes |
| **[CNLocale](https://github.com/paokkerkir/WoW-CNLocale)** | One-click clipboard copy (`Copy All` & Right-Click `Copy Name`) | Highlights text in `XyExportEdit` for manual `Ctrl+C` | Calls `UnitXP("CNLocale", "copy", text)` so English & Chinese names/items copy cleanly to Windows clipboard without `????` |
| **[Nampower](https://github.com/brues-code/nampower)** / **SuperWoW** / **VanillaHelpers** | Save SR Export to disk (`Save File` button) | `Save File` button hidden; copy text from `XyExportEdit` | Writes `XyTracker_<timestamp>.txt` via `WriteCustomFile` (`CustomData/`), `ExportFile` (`imports/`), or `WriteFile` |
| **[WoWTranslate](https://github.com/mycoursehqazsedc00-boop/WoWTranslate)** (Hub v3 fork) | `EN Items` translation | Shows raw client-locale item names | Calls `WoWTranslate_TranslateItemLinks` (`ItemEN`-first so `zhCN` clients still resolve EN names, plus `ItemZH` and `Glossary` abbreviations like `龙牙`/`奈泪`, including mixed link + text SRs) across the SR list, Roll Monitor, tooltips, `XyQuery`, and CSV export |

No other client DLL mods (WeirdUtils) are called by this addon.

---

## Features

- **Admin `XY` / `SR [itemlink]` parsing, `Max SR` cap & member sync-only:** Active SR manager (`IsLeader`) parses case-insensitive `XY ` or `SR ` submissions (with link-color quality fallback and plain-text `[Item]` fallback), enforces the configurable `Max SR: 1–4` per-player limit, and sends a private Whisper confirmation; non-admin members stay synced via `XY_SYNC` (verified against Raid Leader/Officer `rank >= 1`).
- **Private Whisper Lookup:** Whispering `cxxy`, `sr`, or `?sr` to the leader replies privately via `WHISPER` instead of spamming `/raid`.
- **Auto-scan boss loot (`LOOT_OPENED`):** Automatically announces who SR'd qualifying boss/chest loot items (3s debounce).
- **Cross-locale EN/CN Raid Support:** `itemID`-first SR completion (`MarkItemAsCompleted`), duplicate-SR alerts, `CheckItemAndAnnounceWish`, and `XYLISTbyPlayer`, plus both `enUS` and `zhCN` `CHAT_MSG_LOOT` and `/roll` parsing.
- **Class-colored SR list & Right-Click row menu:** Quick menu for `Query SR to Raid`, `Copy Name`, `Whisper Remind SR`, `+1/-1 DKP`, and `Clear SR`.
- **DKP tracking & Auto-Deduct:** Per-member DKP, configurable `Init DKP`, bid tracking (`1`–`4` in raid chat), and automatic loot DKP deduction.
- **Hoverable `O(1)` SR tooltips:** Hovering items in loot, AtlasLoot, or chat links shows everyone who SR'd that `itemID` and their DKP.
- **Roll Monitor (`[SR]` Priority):** Tracks `/roll 1-100` (enUS & zhCN) with `1Hz` title countdown, highlights matching SR rollers with `|cff00ff00[SR]|r` and sorts them above open-roll contenders, and announces `[SR Winner]` or `[Open Roll Winner]`.
- **Wish broadcast, scrollable CSV export & multiline Raid Declaration:** Broadcast sorted SRs to raid chat, export via `XyExportScrollFrame`, and announce multiline raid rules to Raid Warning.
- **Movable Minimap button:** Left-click to toggle; Right-drag to reposition (`XyTrackerOptions.minimapAngle`).

---

## What Was Added / Improved

### Hub v3 Integration, Cross-Locale Fixes & Performance Overhaul
- **WoWTranslate Hub v3 `EN Items`:** Wired `XyTracker_TranslateXyString` into `WoWTranslate_TranslateItemLinks(xy, "en")` (preferring `WoWTranslate_ItemEN[itemId]` so `zhCN` clients still display English item names, plus `ItemZH` and `Glossary` abbreviations like `龙牙`/`奈泪` and mixed link+text SRs), extended to `XYLISTbyPlayer` and `XyQuery`, with hoisted zero-closure `gsub` helpers.
- **Cross-locale `itemID`-first matching & `zhCN` loot/roll fixes:**
  - Fixed missing `zhCN` `CHAT_MSG_LOOT` patterns (`你获得了物品：` / `获得了物品：`) and broken `zhCN` `/roll` regex (`掷出` with optional whitespace and full-width/ASCII parentheses).
  - Upgraded `MarkItemAsCompleted`, `XyTracker_OnXy` duplicate alerts, `CheckItemAndAnnounceWish`, and `XYLISTbyPlayer` to match by `itemID` first so mixed English/Chinese raids always resolve accurately; lowercased `itemColor` hex checks consistently.
- **Anti-storm sync & empty-SR corruption fix:**
  - Fixed empty string `""` (truthy in Lua) in `SendSingleSyncPacket` being sent as `x=,s=<dkp>` and corrupting members' SR to `",s=<dkp>"` — now normalized cleanly to `"---NOSR---"`.
  - Added single-player delta sync `syncXyPlayer(info)` (100% wire-compatible with `receiveXySync`) for individual SR submissions, DKP `±` clicks, and loot auto-deduct, plus a `4s` cooldown on `XY_SYNC_NEW` responses (preventing 40-man raid join storms of `1,599` packets).
- **`O(1)` indices & Lua 5.0 GC elimination:**
  - Split event-driven `xyByPlayer` (`xyPlayerDirty`) and `xyByItemId` (`xyItemIdDirty`) indices so receiving 40 `XY_SYNC` packets runs in `O(N)` instead of `O(N²)`, while `XYLIST1byID`, `XYLISTbyPlayer`, `getXyInfo`, and `CheckItemAndAnnounceWish` resolve in `O(1)`.
  - Throttled Roll Monitor `OnUpdate` title updates to `1Hz` (only on second change, caching frame references), reused a single persistent `XyBroadcastTimer` frame (eliminating C++ Frame leaks), cached all 18 row widgets (`144` `getglobal` calls → `0` per redraw), merged duplicate `GetRaidRosterInfo` loops, switched `NoXyList`/CSV export to `table.concat`, and localized Lua 5.0 stdlib functions.

### Earlier Fixes (Retained)
- Strict Lua 5.0 `string.gfind` compatibility, `VARIABLES_LOADED`/`PLAYER_LOGIN` SavedVariables lifecycle, XML checkbox/anchor/export scroll fixes, `254`-byte `XY_SYNC` trim + truncated packet fallback, `LOOT_OPENED` auto-scan, ClassicAPI inline icons & `ITEM_DATA_LOAD_RESULT` refresh, and UnitXP SP3 taskbar notifications.

---

## Usage

- `/xyt` (or `/Xytrack`) — toggle the main window.
- **Raid Leader (Admin):** Click **Start**, collect `XY [itemlink]` submissions, manage DKP via `+`/`-`, Right-Click, or **Auto Deduct**, then **Stop**, **Export SR**, or **Broadcast SR**.
- **Raid Member:** Submit `XY [itemlink]` in raid chat or whisper `cxxy` to the leader to check your SR & DKP.

## Compatibility Notes

- Requires WoW 1.12 (`## Interface: 11200`).
- SavedVariables: `XyArray`, `DefaultDKP`, `XyTrackerOptions`.
- Wire protocol (`XY_START`, `XY_SYNC_NEW`, `XY_SYNC`) is 100% compatible with earlier versions.
