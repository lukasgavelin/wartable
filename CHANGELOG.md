# Changelog

All notable changes to **WarTable** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
