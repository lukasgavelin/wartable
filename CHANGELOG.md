# Changelog

All notable changes to **WarTable** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.5] - 2026-12-29

### Added
- Registered `QUEST_TURNED_IN` safely to auto-track recently completed quests in `WarTableDB[charKey].completedQuests` (deduplicated rolling buffer of the latest 30, resolving title, quest-log header, and tags from the cached quest snapshot before removal with fallback to `C_QuestLog.GetTitleForQuestID` / `C_QuestLog.GetQuestTagInfo`).
- Stored completed `[Dungeon]` quests separately in `WarTableDB[charKey].completedDungeonQuests` (up to 50) so normal open-world turn-ins do not push them out of the rolling buffer.
- Exported compact zone-grouped `RECENTLY COMPLETED QUESTS` and `COMPLETED DUNGEON QUESTS` lines in `Briefing` and `Deep` (omitting duplicates between the two and skipping empty sections in `Standard`), synced into `EXTRA DATA CHECKS`.

### Improved
- Updated gold targets in `Bags & Gold` and `Briefing` with *WoW: Forever* riding costs: `level 40 Apprentice Riding (100g base / 90g Honored; first mount free)` for `< 40` and `level 60 Journeyman Riding (1,000g base / 900g Honored; first epic mount free via An Epic Ride)` for `40–59`.
- Clarified in `EXTRA DATA CHECKS` that `TRAINED ACTIVE SPELLS` should still be cross-checked against player level even when `CACHED CLASS TRAINER` is uncached or omitted.

## [1.1.4] - 2026-12-28

### Added
- Appended `{Turn-in: ...}` text directly to `[COMPLETE]` quests in `ACTIVE QUESTS` (reading `C_QuestLog.GetNextWaypointText`, `GetQuestLogCompletionText`, or `GetQuestLogQuestText` objectives while safely saving and restoring the player's selected quest), preventing cross-continent routing errors on breadcrumb quests whose quest-log header differs from the turn-in zone.

### Improved
- Updated prompt guardrails to trust exported `{Turn-in: ...}` lines, ignore empty `OffHand` when `MainHand` is `Two-Hand`, never advise vendoring profession tools like `Skinning Knife` kept in bags, and only label professions `AT CAP` / `NEAR CAP` when that tag is exported.
- Refreshed `README.md` with CurseForge availability, route-pivot and guardrail features, an Automatic Window Caches overview table, and `.toc` update/restart guidance.

## [1.1.3] - 2026-12-28

### Improved
- Instructed `Session Briefing` to verify actual turn-in zones/NPCs for `[COMPLETE]` quests via web search instead of assuming the quest-log zone header matches the turn-in location.
- Asked both `Session Briefing` and `Bags & Gold` to report counts for each `Waylaid Crate` bundle option rather than checking only one material.

## [1.1.2] - 2026-12-28

### Improved
- Upgraded `ROLE`, `Rule 2`, and `Session Briefing` prompt to avoid locking recommendations to the player's current zone (`LOC`) or existing `ACTIVE QUESTS`: separates character ground truth from world/route research, shifts routing horizon to the next 1–3 levels, requires comparing (A) local/same-continent, (B) zone/continent pivot (weighing `LOC`, `Hearth`, flight paths, boats/zeppelins, and class travel spells), and (C) dungeon batch, and ends with a concrete `Step 1 -> Step 2 -> Step 3` plan.
- Added prompt guardrails against inventing vendor/AH totals (use exported `vendor:` tags), misreading `Waylaid Crate` bundle lists (ONE bundle, not all), and suggesting smaller bags than the player's smallest equipped bag in `BAGS (bags: ...)` (in both `Briefing` and `Bags & Gold`).

## [1.1.1] - 2026-12-28

### Fixed
- Filtered WoW's red `"Retrieving item information"` placeholder line out of `ParseTooltipData()` so it no longer leaks into `details` or triggers false `LOCKED:` entries (e.g. `Blueprint: Greenhouse` in the bank).
- Fixed `unmetLines` dropping the right-hand type on two-column red tooltip lines (e.g. `One-Hand (Mace)` instead of just `One-Hand`, `Legs (Mail)` instead of just `Legs`).
- Updated `CacheTrainerSpells()` to support both Classic (`name, subName, category`) and modern/alternate (`name, serviceType, texture, reqLevel, subText, category`) `GetTrainerServiceInfo()` return layouts, cache immediately on `TRAINER_SHOW` with a one-time chat confirmation, reset state on `TRAINER_CLOSED`, preserve `trainerServiceCount`/`trainerRawSample` diagnostics, and distinguish scanned-empty vs `"Not scanned yet"` in `Detail: Deep`.
- Stopped already-met `Requires Level N` lines from triggering `id:<itemID>` on normal consumables (`matsMap`), keeping `id:` strictly for locked items and non-level requirements (e.g. `Requires First Aid (50)`).
- Eliminated duplicate `req:N` + `LOCKED: req lvl N` tags on bag gear, recipes, and consumables.
- Changed the profession separator in `ACCOUNT ALTS:` from `/` to `, ` for readability (e.g. `Cooking 26/75, Enchanting 50/75`).
- Added consistent `CACHED MAILBOX` status (`Empty` or `Not scanned yet`) in `Detail: Deep`.
- Capped `CACHED CLASS TRAINER` `[Unavailable]` output to `level + 10` at export time (preserving the full list in `WarTableDB`) and appended a compact hidden count to save tokens.
- Fixed `hasTrainer` emitting an empty `CACHED CLASS TRAINER` header (and Rule 5 mention) in `Gear & Spec` + `Standard` mode when `[Available]` is empty.

## [1.1.0] - 2026-12-26

### Fixed
- Fixed recipes (`classID == 9`) and skill books losing `Requires <Profession> (N)`, `Already known`, and crafted item tooltip details inside `ScanBagsDetailed()` (for both bags and cached bank).
- Preserved non-level `Requires ...` lines, `Already known`, and client red-text requirement locks on consumables/materials (`matsMap`) and special usable items.
- Preserved slot count tooltip lines (e.g. `10 Slot Bag`) on unequipped bags (`INVTYPE_BAG`).
- Filtered the `GetSkillLineInfo()` fallback in `GetProfessionsData()` by profession/secondary headers so weapon skills and languages cannot leak into professions.
- Exported `CURRENCIES` (including `Merchant's Favor`) in `Briefing` + `Standard` mode alongside `Waylaid Crates`.

### Added
- Deterministic recipe and item requirement evaluation (`[CAN LEARN]`, `[LOCKED: needs <Prof> <N>, have <M>]`, `[LOCKED: requires <Prof> <N> (not learned)]`, `[ALREADY KNOWN]`, and client red-text `LOCKED:` lines) computed directly from tooltips, `professions`, and player level.
- Dedicated `[Recipes & Books]` subsection in bag and bank exports (with `itemID`, bind tag, status tag, full tooltip details, and vendor value).
- Structured profession export (`Primary X/2 | Secondary Y/3`), skill modifiers (e.g. `(+15)`), tier labels (`Apprentice`/`Journeyman`/`Expert`/`Artisan`), and `AT CAP!` / `NEAR CAP` warnings.
- Event-driven `WarTableDB` caches (all `pcall`-guarded and event-safe for `Interface: 16001`):
  - **Known Recipes** (`TRADE_SKILL_SHOW` / `TRADE_SKILL_LIST_UPDATE` via `C_TradeSkillUI` with legacy fallback)
  - **Flight Paths** (`TAXIMAP_OPENED`, merged persistently per character)
  - **Class Trainer Spells & Costs** (`TRAINER_SHOW` / `TRAINER_UPDATE`, with `STALE` level warning when you level up)
  - **Mailbox Inbox** (`MAIL_SHOW` / `MAIL_INBOX_UPDATE`, tracking gold, COD count, and attached items)
- `id:<itemID>` on bag/bank gear, recipes, special items, and requirement-gated consumables to improve web-search accuracy across any AI.
- Total Account Gold sum on `ACCOUNT ALTS:`.

### Improved
- Hardened the AI coach prompt for **any AI chat with web search enabled**: explicit no-web-search fallback warning, broader *WoW: Forever* source list, dedicated `PROFESSIONS & RECIPES` gating rule, ground-truth-tag priority / `[unverified]` fallback, and updated Swedish terminology rule.
- Clarified web-search requirement in the `Coach` button tooltip, export status bar, `/wartable help`, and `README.md`.
- Updated `README.md` structure and cached-data documentation.

## [1.0.1] - 2026-12-25

### Fixed
- Fixed undefined `spellID` in `GetTalents()` (`C_Spell.GetSpellName(def.spellID)`).
- Updated export header to read the addon version dynamically (`C_AddOns.GetAddOnMetadata`, fallback `1.0.1`) instead of hardcoded `v2.1`.
- Fixed bank caching missing deposits/withdrawals while the bank is open (`BANKFRAME_CLOSED` + debounced `BAG_UPDATE_DELAYED`).
- Fixed bank scans labeling Soulbound items as `Unbound` by scanning tooltips and omitting the bind tag when unknown.
- Preserved structured bank data (`gear`, `special`, `mats`, `junkSummary`) instead of flattening everything into one line (backwards-compatible with `1.0.0` caches).
- Fixed `matsMap` vendor values being tracked but omitted from exported consumables/materials.
- Fixed `Account Bound` / `Warbound` items being collapsed into `Soulbound`.
- Fixed unequipped bags (`INVTYPE_BAG`) and uncached items (`GetItemInfo` returning `nil`) being silently dumped into materials.
- Fixed `GetBagSpaceSummary()` and `GetPlayerBagIndices()` hardcoding `ReagentBag == 5`.
- Fixed `Bags & Gold` prompt always saying `level 40 mount` regardless of level; now adapts for `< 40` (Apprentice Riding), `40-59` (Journeyman Riding / epic mount), and `60`.
- Keyed `WarTableDB` by `Name-Realm` (using `GetNormalizedRealmName()` / `GetRealmName()`) with automatic migration from `1.0.0` name-only entries to prevent cross-realm collisions.
- Fixed `INVTYPE_NON_EQUIP_IGNORE` / `INVTYPE_NON_EQUIP` items (herbs, cloth, food, potions, quest items, crates, Hearthstone) being misclassified under `[Equippable Gear in Bags]` instead of `[Quest / Usable / Crates / Bags]` and `[Consumables & Materials]` (also properly merges duplicate stacks and vendor values).
- Preserved `This Item Begins a Quest` (e.g. `Craftsman's Writ`) and `Locked` (e.g. `Iron Lockbox`) items with their tooltip notes under `[Quest / Usable / Crates / Bags]`.
- Cleaned WoW pluralization escape sequences (e.g. `|4Min:Min;`, `|4Sec:Sec;`) in `CleanText()`.
- Fixed button hover tooltips not updating in real time when clicking a cycle button while hovered.
- Limited `RAP` / `RangedCrit` collection and export to characters with a ranged weapon (`INVTYPE_RANGED`, `INVTYPE_RANGEDRIGHT`, or `INVTYPE_THROWN`) instead of relics/empty ranged slots.
- Preserved `(req:N)` on consumables/materials when `reqLevel > playerLevel` (e.g. level 40 food on a level 30 character).
- Fixed `GetActiveBuffs()` falling through to `C_UnitAuras.GetAuraDataByIndex` when `GetBuffDataByIndex` returns `nil` at the end of the buff list.
- Fixed tab indentation on `f:Hide()` in `ToggleWarTableUI()`.

### Improved
- Routed `Waylaid Crate` and `Sealed ... Crate` items into `[Quest / Usable / Crates / Bags]` instead of `[Consumables & Materials]`.
- Preserved `Soulbound` and `Account Bound` tags on consumables/materials (combined cleanly with `req:N` when above player level).
- Trimmed redundant item-set piece name lists in `Detail: Standard` mode (keeping set counts and `(N) Set:` bonuses intact; full lists remain in `Detail: Deep`).
- Grouped `ACTIVE QUESTS` by zone header (backwards-compatible with `1.0.0` string entries), displayed `X/40` quest cap for *WoW: Forever*, added `[FAILED]` (`C_QuestLog.IsFailed`), `C_QuestLog.ReadyForTurnIn`, and a collapsed-header note when visible count < total.
- Added `reqLevel` (when above player level), armor/weapon subtype, and slot label to equippable bag gear.
- Added `OutMP5` (`GetManaRegen` base regen), `RAP`, `RangedCrit` (when `RAP > 0`), `Dodge`/`Parry`/`Block` (in `Tank` goal or `Deep`), temporary weapon enchants (`GetWeaponEnchantInfo`), unread mail indicator (`HasNewMail`), snapshot timestamp, and alt last-updated dates.
- Hid zero `Mana`/`SP`/`Heal`/`SpellCrit` fields for non-mana classes.
- Cached the snapshot while the export window is open so cycling UI buttons is instant (re-scans on window open and on `Re-scan & Select All`).
- Persisted UI button selections across sessions in `WarTableDB._settings`.
- Clamped the export frame to the screen (`SetClampedToScreen(true)`), explicitly set `SetMaxLetters(0)` on the edit box, and added `/wartable reset` and `/wartable help`.

## [1.0.0] - 2026-12-25

### Added
- Initial CurseForge release of **WarTable - AI Character & Leveling Coach** for *World of Warcraft: Forever* (`Interface: 16001`).
- In-game export window (`WarTableExportFrame`) with auto-highlighted text for one-step `Ctrl+C` copy, estimated character/token count, movable layout, Escape-to-close, and Addon Compartment support.
- Slash commands: `/wartable` (toggle export UI) and `/wartable save` (save a full snapshot to `WarTableDB`).
- Configurable export controls:
  - **Mode**: `Briefing`, `Gear & Spec`, `Bags & Gold`
  - **Goal**: `Solo Speed`, `Keep Spec`, `Healer`, `Tank`, `DPS`
  - **Detail**: `Standard`, `Deep`
  - **Coach**: `Included`, `Data Only`
  - **Lang**: `English`, `Svenska`
- Dynamic section inclusion synced with tailored *WoW: Forever* AI coaching instructions.
- Automatic background snapshot updates on `PLAYER_ENTERING_WORLD`, `ZONE_CHANGED_NEW_AREA`, `PLAYER_EQUIPMENT_CHANGED`, `PLAYER_LEVEL_UP` (throttled), and bank caching on `BANKFRAME_OPENED`.
- Account-wide alt tracking, equipped gear & bag tooltip parsing, active buffs, stats (form-aware), talents, professions, reputation, currencies, active quests, and highest-rank trained active spells saved to `WarTableDB`.
