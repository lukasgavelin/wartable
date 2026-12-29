# WarTable Backlog & Roadmap

Ordered list of proposed improvements to work through step by step.  
Tracked separately from CurseForge release zips (ignored in `.pkgmeta`).

---

## P0 — Next Up (High Impact)

- [x] **Track recently completed quests (`QUEST_TURNED_IN`)** *(pending live verification on `16001`)*
  - *Problem:* AI guides can send you back to already-cleared hubs (e.g. *Shimmering Flats* after completing most Mirage Raceway quests) because only `ACTIVE QUESTS` are exported.
  - *Plan:* Register `QUEST_TURNED_IN` safely (`SafeRegisterEvent`). Resolve quest title, header/zone, and tag (`[Dungeon]`, etc.) from the latest `snap.quests` lookup before removal (falling back to `C_QuestLog.GetTitleForQuestID`), and keep a rolling buffer of the latest **25–30** turned-in quests in `WarTableDB[charKey].completedQuests`.
  - *Export:* Print a compact `RECENTLY COMPLETED QUESTS:` line in `Briefing` and `Deep`, and sync it into `RULES` / `EXTRA DATA CHECKS` so the AI avoids recommending cleared hubs.
  - *Est. token cost:* Low (~100–250 chars).

- [x] **Include verified riding/mount gold targets in prompts**
  - *Problem:* AI called ~14.5g at level 33 *"solid progress"* toward level 40 riding and previously hallucinated *"40g mount"*.
  - *Plan:* Update `< 40` target wording in `Bags & Gold` (and optionally `Briefing`) to state *WoW: Forever*'s Apprentice Riding cost (`100g base / 90g Honored; first mount free`). Verify level 60 Journeyman Riding cost before stating exact numbers for `>= 40`.
  - *Done:* Updated both `Bags & Gold` and `Briefing`; `< 40` cites `100g base / 90g Honored; first mount free` and `40–59` cites `1,000g base / 900g Honored; first epic mount free via An Epic Ride`.
  - *Est. token cost:* Negligible (~10 tokens).

---

## P1 — Quality, Verification & Token Efficiency (Medium Impact)

- [x] **Keep completed `[Dungeon]` quests separately from the rolling buffer** *(pending live verification on `16001`)*
  - *Problem:* Normal open-world turn-ins will push dungeon completions out of a 25–30 quest ring buffer.
  - *Plan:* Reuse the quest tag captured at turn-in time (from P0) to keep a tiny `completedDungeonQuests` list so the AI never recommends re-running a one-and-done dungeon quest batch.

- [ ] **Finish live verification on `Interface: 16001`**
  - [ ] `RECENTLY COMPLETED QUESTS` / `COMPLETED DUNGEON QUESTS`: turn in a normal quest and a `[Dungeon]` quest, then verify grouping, persistence after `/reload`, and deduplication.
  - [ ] `CACHED CLASS TRAINER`: verify `[Available]` list, `[Unavailable]` `level + 10` cap, and no empty header in `Gear & Spec` + `Standard`.
  - [ ] `CACHED MAILBOX`: verify non-empty mail (`gold:` + `items:`) persists after `MAIL_CLOSED`.
  - [ ] Recipes & caps: spot-check `[CAN LEARN]`, `[ALREADY KNOWN]`, and `AT CAP!` live.
  - [ ] UI modes: quick check of `Lang: Svenska` and `Coach: Data Only`.

- [x] **Clarify spell-rank cross-check when trainer is uncached**
  - *Problem:* Some AI runs skip checking `TRAINED ACTIVE SPELLS` altogether whenever `CACHED CLASS TRAINER` says `Not scanned yet`.
  - *Plan:* Add a short clause to `EXTRA DATA CHECKS` reminding the AI to still cross-check `TRAINED ACTIVE SPELLS` against player level even if trainer costs are uncached.

- [ ] **Optional `Mode: Route` (lean leveling-route export)**
  - *Problem:* When only asking *"where should I go next?"*, gear tooltips, talents, and bags add ~2,000+ unneeded tokens.
  - *Plan:* Add a 4th export mode containing only identity, XP/rested, active buffs, `LOC`/`Hearth`, professions summary, `ACTIVE QUESTS`, `RECENTLY COMPLETED QUESTS`, `CACHED FLIGHT PATHS`, and class travel spells. Revisit after P0 is live-tested.

---

## P2 — Future Caches & Polish (Lower Priority)

- [ ] **Auction House active listings cache**
  - Verify whether `Interface: 16001` uses `C_AuctionHouse` (`OWNED_AUCTIONS_UPDATED`) or legacy AH events (`AUCTION_OWNED_LIST_UPDATE`) before implementing.

- [ ] **Cross-alt material matching**
  - `WarTableDB` already stores each alt's `bagsDetailed`, `bank`, `knownRecipes`, and `mail`. Add a compact summary highlighting alt items relevant to active `Waylaid Crates` or locked recipes (without dumping full alt inventories).

- [ ] **Profession trainer rank/cost cache**
  - Optionally capture next trainable profession tier + cost when `IsTradeskillTrainer()` is true.

- [ ] **Parent continent on `LOC` / `Hearth`**
  - Check whether `C_Map.GetMapInfo` parent chain cleanly exposes `Kalimdor` vs `Eastern Kingdoms` on `16001` to make cross-continent pivot reasoning easier.

- [ ] **Minor cleanup & visual polish**
  - Inspect why `Bloody Map` / `Tome of Dalaran` landed under `[Consumables & Materials]` in the bank (tooltip wording vs `classID`).
  - Clean the occasional double space in `Waylaid Crate` tooltips (`Use:  - `) when WoW omits the leading header line.
  - Optionally note realm ruleset / PvE vs PvP (if exposed by API) so AIs do not assume PvP ganking risk.
  - Refresh `assets/screenshot.png` to show the latest `v1.1.x` export UI and status hint.
