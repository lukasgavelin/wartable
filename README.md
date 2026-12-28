<p align="center">
  <img src="assets/icon.png" alt="WarTable Logo" width="180" />
</p>

<h1 align="center">WarTable</h1>

<p align="center">
  <strong>AI Character &amp; Leveling Coach Exporter for <em>World of Warcraft: Forever</em></strong>
</p>

WarTable exports a clean, structured snapshot of your character, gear, bags, quests, talents, professions, trained spells, cached bank, and alts—paired with tailored AI coaching instructions ready to paste into your favorite AI chat.

<p align="center">
  <img src="assets/screenshot.png" alt="WarTable Export UI" width="720" />
</p>

## Features

- **One-step copy & paste:** Opening `/wartable` (or clicking WarTable in the minimap Addon Compartment) scans your character and highlights the full export text for immediate `Ctrl+C`. **Works with any AI chat that has web search enabled** (ChatGPT, Claude, Gemini, Perplexity, etc.).
- **Token-aware export scope:** Choose exactly what data to include so you only send what matters—with live character and approximate token counts.
- **Built for *WoW: Forever*:** Tailored, self-contained AI coach prompt covering *WoW: Forever* specifics (40-quest cap, Reagent Bag, custom zones/dungeons, +5% kill-XP cooked food, Cozy Sleeping Bag, Camping buffs, Craftsman's Writs, Waylaid Crates / `Merchant's Favor`, Legacy perks), profession/recipe guardrails, and an explicit warning fallback if an AI lacks live web search.
- **Deterministic recipe & profession checks:** Evaluates bag and bank recipes directly against your skill rank, character level, and tooltip colors (`[CAN LEARN]`, `[LOCKED: needs ...]`, `[ALREADY KNOWN]`) and flags professions at or near tier caps (`AT CAP!` / `NEAR CAP`).
- **Persistent account cache (`WarTableDB`):** Automatically caches character snapshots keyed by `Name-Realm` on login/zone/level/gear changes, remembers your export button choices, tracks alts (plus Total Account Gold), and caches data from in-game windows as you open them: bank contents, known recipes, discovered flight paths, class trainer spells & costs, and mailbox gold/items.
- **Bilingual coaching:** Instructs the AI coach to respond in **English** or **Swedish** (keeping WoW terms in English), or export raw **Data Only** for your own custom prompts.

## Export Options

| Control | Options | Description |
| --- | --- | --- |
| **Mode** | `Briefing`, `Gear & Spec`, `Bags & Gold` | Selects the focus area and relevant data sections. |
| **Goal** | `Solo Speed`, `Keep Spec`, `Healer`, `Tank`, `DPS` | Tells the coach your intended role/spec direction. |
| **Detail** | `Standard`, `Deep` | `Standard` trims to mode-relevant sections; `Deep` includes everything. |
| **Coach** | `Included`, `Data Only` | Prepends synced AI coaching instructions or outputs raw data only. |
| **Lang** | `English`, `Svenska` | Reply language for the AI coach (active when `Coach` is `Included`). |

## Slash Commands

| Command | Description |
| --- | --- |
| `/wartable` | Toggle the WarTable export window. |
| `/wartable save` | Save a full snapshot to `WarTableDB` (run `/reload` to flush to disk). |
| `/wartable reset` | Re-center the export window. |
| `/wartable help` | List available commands. |

You can also click **WarTable** in the minimap **Addon Compartment** menu to toggle the window.

## What Gets Exported

- Character identity, level, race, class, faction, gold, XP & Rested XP, zone/subzone, Hearthstone
- Active buffs (with stacks and remaining duration) and temporary weapon enchants
- Stats read in current form (HP, Mana when applicable, Armor, primary stats, AP/RAP, SP/Heal when applicable, Melee/Ranged/Spell Crit, Haste, Dodge/Parry/Block for Tank/Deep, OutMP5 & CastMP5)
- Talents, structured Professions (`Primary X/2 | Secondary Y/3`, tier labels, modifiers, `AT CAP!` / `NEAR CAP`), Reputation, and Currencies (including `Merchant's Favor`)
- Equipped gear with item IDs, item levels, and tooltip details
- Active quests grouped by zone (`X/40` cap, level, ID, group/tags, objectives, `[COMPLETE]`/`[FAILED]`)
- Bag space summary (including Reagent Bag check), grey trash summary, equippable bag gear (with `id:`, subtype, slot, `req:` level, and unmet-req status), dedicated `[Recipes & Books]` section (with `id:`, `[CAN LEARN]`/`[LOCKED: ...]`/`[ALREADY KNOWN]`, full tooltip details, and vendor value), quest/usable items/crates/unequipped bags (with `id:` and slot count), consumables & materials (preserving `Requires ...` / `Already known` / `LOCKED:` and stack vendor value)
- Highest-rank trained active spells
- Event-driven cached data (updates automatically when you open each window): bank contents (structured, including `[Recipes & Books]`), known profession recipes, discovered flight paths, class trainer unlearned spells & costs (with `STALE` level warning), and mailbox gold/COD/items
- Unread mail indicator and account alts from `WarTableDB` (with last-updated date and Total Account Gold)

## Installation

### Manual
1. Download the release package (or copy `WarTable.toc` and `WarTable.lua`).
2. Place them in a folder named `WarTable` inside your WoW AddOns directory:
   ```
   World of Warcraft/<client>/Interface/AddOns/WarTable/
   ```
3. Restart the game or run `/reload`.

### CurseForge
WarTable is currently submitted to CurseForge for review/approval.

## Repository Structure

```
.
├── WarTable.toc        # Addon manifest (Interface 16001, v1.1.3)
├── WarTable.lua        # Core addon logic, scanner, prompt builder, and UI
├── assets/
│   ├── icon.png        # Project logo
│   └── screenshot.png  # In-game UI screenshot
├── .pkgmeta            # CurseForge / BigWigsMods packager config
├── .gitattributes      # Line-ending & archive rules
├── .gitignore          # Ignored build/OS/editor files
├── CHANGELOG.md        # Version history
└── README.md           # Documentation
```

## Versioning & Releases

This project uses [Semantic Versioning](https://semver.org/) (`vMAJOR.MINOR.PATCH`).  
`v1.0.0` matches the initial CurseForge submission.

For future updates:
1. Bump `## Version:` in `WarTable.toc`
2. Update `CHANGELOG.md`
3. Commit your changes and create a matching git tag (e.g., `git tag -a v1.0.1 -m "Release v1.0.1"`)
