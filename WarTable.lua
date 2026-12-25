local ADDON_NAME = ...
local ADDON_VERSION = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON_NAME or "WarTable", "Version")) or "1.0.1"

local QUEST_LOG_CAP = 40

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
frame:RegisterEvent("PLAYER_LEVEL_UP")
frame:RegisterEvent("BANKFRAME_OPENED")
frame:RegisterEvent("BANKFRAME_CLOSED")
frame:RegisterEvent("BAG_UPDATE_DELAYED")

local lastBgSave = 0
local uiFrame = nil
local cachedSnap = nil
local bankOpen = false
local bankSavePending = false

local MODES = {
    { id = "briefing", label = "Briefing",    tip = "Full session plan: best XP route, missed Forever buffs, gear swaps, and gold priorities." },
    { id = "gear",     label = "Gear & Spec", tip = "Focused audit comparing talents, trained spells, equipped gear, and gear in bags." },
    { id = "economy",  label = "Bags & Gold", tip = "Item-by-item cleanup (AH, bank, vendor, turn-ins) and profession bottlenecks." },
}

local GOALS = {
    { id = "solo",   label = "Solo Speed", full = "Fastest Solo Leveling", tip = "Optimize for solo kill speed, sustain, and minimal downtime." },
    { id = "keep",   label = "Keep Spec",  full = "Keep Current Spec",     tip = "Optimize within current talent direction without suggesting a full respec." },
    { id = "healer", label = "Healer",     full = "Dungeon Healer",        tip = "Prioritize healing throughput, mana regen, and dungeon readiness." },
    { id = "tank",   label = "Tank",       full = "Dungeon Tank",          tip = "Prioritize mitigation, stamina, threat, and tanking gear swaps." },
    { id = "dps",    label = "DPS",        full = "Dungeon DPS",           tip = "Prioritize group damage output for dungeons." },
}

local DETAILS = {
    { id = "standard", label = "Standard", tip = "Includes only the sections relevant to your selected Mode (saves AI tokens)." },
    { id = "deep",     label = "Deep",     tip = "Includes every section: quests, all bag items, trained spell ranks, cached bank, currencies, and alts." },
}

local COACH_MODES = {
    { id = "on",  label = "Included",  tip = "Prepends tailored WoW: Forever AI instructions matching the exported sections." },
    { id = "raw", label = "Data Only", tip = "Exports clean character data only (ideal if you use your own custom GPT or saved AI skill)." },
}

local LANGS = {
    { id = "en", label = "English", tip = "Instructs the AI coach to reply in English." },
    { id = "sv", label = "Svenska", tip = "Instructs the AI coach to reply in Swedish (keeping WoW terms in English)." },
}

local uiState = { mode = 1, goal = 1, detail = 1, coach = 1, lang = 1 }

local function ClampIndex(val, maxVal)
    val = tonumber(val)
    if not val or val < 1 or val > maxVal then return 1 end
    return math.floor(val)
end

local function GetCharKey()
    local name = UnitName("player")
    if not name or name == "Unknown" then return nil, nil end
    local realm = (GetNormalizedRealmName and GetNormalizedRealmName())
        or (GetRealmName and GetRealmName())
        or ""
    realm = tostring(realm):gsub("%s+", "")
    if realm ~= "" then
        return name .. "-" .. realm, name
    end
    return name, name
end

local function LoadUIState()
    local db = WarTableDB
    if not (db and type(db._settings) == "table") then return end
    local s = db._settings
    uiState.mode = ClampIndex(s.mode, #MODES)
    uiState.goal = ClampIndex(s.goal, #GOALS)
    uiState.detail = ClampIndex(s.detail, #DETAILS)
    uiState.coach = ClampIndex(s.coach, #COACH_MODES)
    uiState.lang = ClampIndex(s.lang, #LANGS)
end

local function SaveUIState()
    WarTableDB = WarTableDB or {}
    WarTableDB._settings = {
        mode = uiState.mode,
        goal = uiState.goal,
        detail = uiState.detail,
        coach = uiState.coach,
        lang = uiState.lang,
    }
end

local function SafeCall(fn, fallback)
    local ok, res = pcall(fn)
    if ok and res ~= nil then return res end
    return fallback
end

local function CleanText(s)
    if not s or s == "" then return "" end
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "")
    s = s:gsub("(%d+%s*)|4([^:;]+):([^;]+);", function(num, sing, plur)
        local n = tonumber(num:match("%d+"))
        return num .. ((n == 1) and sing or plur)
    end)
    s = s:gsub("|4([^:;]+):[^;]+;", "%1")
    s = s:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

local function FormatMoney(copper)
    copper = tonumber(copper) or 0
    if copper <= 0 then return "0c" end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then table.insert(parts, g .. "g") end
    if s > 0 or (g > 0 and c > 0) then table.insert(parts, s .. "s") end
    if c > 0 and g == 0 then table.insert(parts, c .. "c") end
    return table.concat(parts, " ")
end

local function GetCurrentZone(existingZone)
    local z = GetRealZoneText and GetRealZoneText() or ""
    if (not z or z == "" or z == "Unknown") and C_Map and C_Map.GetBestMapForUnit then
        local mapID = C_Map.GetBestMapForUnit("player")
        local info = mapID and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
        if info and info.name and info.name ~= "" then z = info.name end
    end
    if not z or z == "" or z == "Unknown" then
        z = (GetZoneText and GetZoneText()) or existingZone or "Unknown"
    end
    return z
end

local function ParseTooltipData(tip)
    local info = { bind = nil, details = {}, useLines = {}, startsQuest = false, locked = false }
    if not tip or not tip.lines then return info end

    for i = 2, #tip.lines do
        local line = tip.lines[i]
        if TooltipUtil and TooltipUtil.SurfaceArgs then
            pcall(TooltipUtil.SurfaceArgs, line)
        end
        local left = CleanText(line.leftText)
        local right = CleanText(line.rightText)
        local combined = (right ~= "" and left ~= "") and (left .. " (" .. right .. ")") or (left ~= "" and left or right)

        if combined ~= "" then
            local low = combined:lower()
            if not info.bind and (low:find("account bound") or low:find("warbound")) then
                info.bind = "Account Bound"
            elseif not info.bind and low == "soulbound" then
                info.bind = "Soulbound"
            elseif not info.bind and low:find("binds when equipped") then
                info.bind = "BoE"
            elseif not info.bind and low:find("binds when picked up") then
                info.bind = "BoP"
            elseif not info.bind and low == "quest item" then
                info.bind = "Quest"
            elseif low:find("^durability ") or low:find("^sell price") or low:find("^<right click") or combined:find("^\"[^\"]+\"$") then
                -- Skip noise and flavor quotes
            elseif low:find("^use:") or low:find("^equip:") or low:find("^chance on hit:") then
                table.insert(info.useLines, combined)
                table.insert(info.details, combined)
            else
                if low:find("begins a quest") then info.startsQuest = true end
                if low == "locked" then info.locked = true end
                table.insert(info.details, combined)
            end
        end
    end
    return info
end

local function CompactTooltipForStandard(line)
    if not line or type(line) ~= "string" then return line end
    local prefix, bracket, suffix = line:match("^(.-)%[(.*)%](.*)$")
    if not bracket then return line end

    local parts = {}
    for seg in bracket:gmatch("([^;]+)") do
        table.insert(parts, (seg:gsub("^%s+", ""):gsub("%s+$", "")))
    end

    local out = {}
    local skipPieces = 0
    for _, seg in ipairs(parts) do
        if skipPieces > 0 then
            if seg:find("^%(%d+%) Set:") or seg:find("^Requires ") or seg:find("^Classes:")
                or seg:find("^Use:") or seg:find("^Equip:") or seg:find("^Chance on hit:") then
                skipPieces = 0
                table.insert(out, seg)
            else
                skipPieces = skipPieces - 1
            end
        else
            table.insert(out, seg)
            local _, total = seg:match("^.+ %((%d+)/(%d+)%)$")
            if total then
                skipPieces = tonumber(total) or 0
            end
        end
    end

    return prefix .. "[" .. table.concat(out, "; ") .. "]" .. suffix
end

local function GetTooltipForInventory(slotId)
    if C_TooltipInfo and C_TooltipInfo.GetInventoryItem then
        local ok, tip = pcall(C_TooltipInfo.GetInventoryItem, "player", slotId)
        if ok and tip then return ParseTooltipData(tip) end
    end
    return { details = {}, useLines = {} }
end

local function GetTooltipForBagItem(bag, slot, link)
    if C_TooltipInfo then
        if C_TooltipInfo.GetBagItem then
            local ok, tip = pcall(C_TooltipInfo.GetBagItem, bag, slot)
            if ok and tip then return ParseTooltipData(tip) end
        end
        if link and C_TooltipInfo.GetHyperlink then
            local ok, tip = pcall(C_TooltipInfo.GetHyperlink, link)
            if ok and tip then return ParseTooltipData(tip) end
        end
    end
    return { details = {}, useLines = {} }
end

local function GetItemMeta(link)
    local fn = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not fn or not link then return {} end
    local name, _, quality, ilvl, reqLevel, itemType, itemSubType, _, equipLoc, _, sellPrice, classID = fn(link)
    local detIlvlFn = (C_Item and C_Item.GetDetailedItemLevelInfo) or GetDetailedItemLevelInfo
    local realIlvl = (detIlvlFn and detIlvlFn(link)) or ilvl or 0
    return {
        name = name,
        quality = quality or 1,
        ilvl = realIlvl,
        reqLevel = reqLevel or 0,
        itemType = itemType or "",
        itemSubType = itemSubType or "",
        equipLoc = equipLoc or "",
        sellPrice = sellPrice or 0,
        classID = classID
    }
end

local function GetCurrentFormName()
    if not GetShapeshiftForm then return "Humanoid/Default" end
    local idx = GetShapeshiftForm()
    if not idx or idx == 0 then return "Humanoid/Caster" end
    if GetShapeshiftFormInfo then
        local _, active, _, spellID = GetShapeshiftFormInfo(idx)
        if active and spellID then
            local sName = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID))
                or (GetSpellInfo and GetSpellInfo(spellID))
            if sName then return sName end
        end
    end
    return "Form #" .. tostring(idx)
end

local function GetStats()
    local names = { "STR", "AGI", "STA", "INT", "SPI" }
    local stats = {}
    for i, label in ipairs(names) do
        local _, effective = UnitStat("player", i)
        stats[label] = effective or 0
    end
    local apBase, apPos, apNeg = UnitAttackPower("player")
    if apBase then stats.AP = (apBase or 0) + (apPos or 0) + (apNeg or 0) end
    if UnitRangedAttackPower then
        local rangedLink = GetInventoryItemLink and GetInventoryItemLink("player", 18)
        local rMeta = rangedLink and GetItemMeta(rangedLink)
        local rLoc = rMeta and rMeta.equipLoc or ""
        if rLoc == "INVTYPE_RANGED" or rLoc == "INVTYPE_RANGEDRIGHT" or rLoc == "INVTYPE_THROWN" then
            local rBase, rPos, rNeg = UnitRangedAttackPower("player")
            local rap = (rBase or 0) + (rPos or 0) + (rNeg or 0)
            if rap > 0 then stats.RAP = rap end
        end
    end
    if GetSpellBonusDamage then
        local maxSP = 0
        for school = 2, 7 do
            local sp = GetSpellBonusDamage(school) or 0
            if sp > maxSP then maxSP = sp end
        end
        stats.SP = maxSP
    end
    if GetSpellBonusHealing then stats.Heal = GetSpellBonusHealing() or 0 end
    if UnitArmor then
        local _, effectiveArmor = UnitArmor("player")
        stats.Armor = effectiveArmor or 0
    end
    stats.HP = UnitHealthMax("player") or 0
    stats.Mana = UnitPowerMax("player", 0) or 0
    if GetCritChance then stats.MeleeCrit = string.format("%.1f%%", GetCritChance() or 0) end
    if GetRangedCritChance then stats.RangedCrit = string.format("%.1f%%", GetRangedCritChance() or 0) end
    if GetSpellCritChance then
        local maxSC = 0
        for school = 2, 7 do
            local sc = GetSpellCritChance(school) or 0
            if sc > maxSC then maxSC = sc end
        end
        stats.SpellCrit = string.format("%.1f%%", maxSC)
    end
    if GetHaste then stats.Haste = string.format("%.1f%%", GetHaste() or 0) end
    if GetDodgeChance then stats.Dodge = string.format("%.1f%%", GetDodgeChance() or 0) end
    if GetParryChance then stats.Parry = string.format("%.1f%%", GetParryChance() or 0) end
    if GetBlockChance then stats.Block = string.format("%.1f%%", GetBlockChance() or 0) end
    if GetManaRegen then
        local baseRegen, castRegen = GetManaRegen()
        if baseRegen and baseRegen > 0 then
            stats.MP5_Out = math.floor(baseRegen * 5 + 0.5)
            stats.MP5_Cast = math.floor((castRegen or 0) * 5 + 0.5)
        end
    end
    stats.Form = GetCurrentFormName()
    return stats
end

local function GetActiveBuffs()
    local buffs = {}
    if not C_UnitAuras then return buffs end
    local getter = C_UnitAuras.GetBuffDataByIndex or C_UnitAuras.GetAuraDataByIndex
    if not getter then return buffs end

    for i = 1, 40 do
        local aura
        if C_UnitAuras.GetBuffDataByIndex then
            aura = C_UnitAuras.GetBuffDataByIndex("player", i)
        else
            aura = C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")
        end
        if not aura then break end
        local entry = aura.name or "Unknown"
        if aura.applications and aura.applications > 1 then
            entry = entry .. " x" .. aura.applications
        end
        if aura.expirationTime and aura.expirationTime > 0 then
            local rem = math.max(0, aura.expirationTime - GetTime())
            if rem > 0 then
                entry = entry .. string.format(" (%dm)", math.ceil(rem / 60))
            end
        end
        table.insert(buffs, entry)
    end
    return buffs
end

local function GetTempWeaponEnchants()
    local enchants = {}
    if not GetWeaponEnchantInfo then return enchants end
    local hasMH, mhExp, mhCharges, _, hasOH, ohExp, ohCharges = GetWeaponEnchantInfo()
    if hasMH then
        local parts = { "MainHand" }
        if mhExp and mhExp > 0 then table.insert(parts, math.ceil(mhExp / 60000) .. "m") end
        if mhCharges and mhCharges > 0 then table.insert(parts, mhCharges .. " chg") end
        table.insert(enchants, table.concat(parts, " "))
    end
    if hasOH then
        local parts = { "OffHand" }
        if ohExp and ohExp > 0 then table.insert(parts, math.ceil(ohExp / 60000) .. "m") end
        if ohCharges and ohCharges > 0 then table.insert(parts, ohCharges .. " chg") end
        table.insert(enchants, table.concat(parts, " "))
    end
    return enchants
end

local function GetGear(withTooltips)
    local orderedSlots = {
        {1, "Head"}, {2, "Neck"}, {3, "Shoulder"}, {15, "Back"}, {5, "Chest"},
        {9, "Wrist"}, {10, "Hands"}, {6, "Waist"}, {7, "Legs"}, {8, "Feet"},
        {11, "Finger1"}, {12, "Finger2"}, {13, "Trinket1"}, {14, "Trinket2"},
        {16, "MainHand"}, {17, "OffHand"}, {18, "Ranged"}
    }
    local gear = {}
    for _, s in ipairs(orderedSlots) do
        local slotId, slotName = s[1], s[2]
        local link = GetInventoryItemLink("player", slotId)
        if link then
            local id = tonumber(link:match("item:(%d+)")) or 0
            local name = link:match("%[(.-)%]") or link
            local meta = GetItemMeta(link)
            local line = string.format("%s (id:%d, ilvl:%d)", name, id, meta.ilvl or 0)
            if withTooltips then
                local tip = GetTooltipForInventory(slotId)
                if #tip.details > 0 then
                    line = line .. " [" .. table.concat(tip.details, "; ") .. "]"
                end
            end
            gear[slotName] = line
        else
            gear[slotName] = "EMPTY"
        end
    end
    return gear
end

local function GetQuests()
    local quests = {}
    local currentHeader = ""
    local numQuests = nil
    if C_QuestLog and C_QuestLog.GetNumQuestLogEntries then
        local numEntries, totalQuests = C_QuestLog.GetNumQuestLogEntries()
        numQuests = totalQuests
        for i = 1, (numEntries or 0) do
            local info = C_QuestLog.GetInfo(i)
            if info then
                if info.isHeader then
                    currentHeader = info.title or ""
                elseif not info.isHidden then
                    local qid = info.questID or 0
                    local lvl = info.difficultyLevel or info.level or 0
                    local failed = C_QuestLog.IsFailed and qid > 0 and C_QuestLog.IsFailed(qid)
                    local done = (C_QuestLog.IsComplete and qid > 0 and C_QuestLog.IsComplete(qid))
                        or (C_QuestLog.ReadyForTurnIn and qid > 0 and C_QuestLog.ReadyForTurnIn(qid))
                    local tagStr = ""
                    if C_QuestLog.GetQuestTagInfo and qid > 0 then
                        local tagInfo = C_QuestLog.GetQuestTagInfo(qid)
                        if tagInfo and tagInfo.tagName then tagStr = " [" .. tagInfo.tagName .. "]" end
                    end
                    if info.suggestedGroup and info.suggestedGroup > 1 and tagStr == "" then
                        tagStr = string.format(" [Group:%d]", info.suggestedGroup)
                    end
                    local objParts = {}
                    if not done and not failed and C_QuestLog.GetQuestObjectives and qid > 0 then
                        local objs = C_QuestLog.GetQuestObjectives(qid) or {}
                        for _, o in ipairs(objs) do
                            if o.text and o.text ~= "" then
                                table.insert(objParts, CleanText(o.text))
                            end
                        end
                    end
                    local statusStr = ""
                    if failed then
                        statusStr = " [FAILED]"
                    elseif done then
                        statusStr = " [COMPLETE]"
                    elseif #objParts > 0 then
                        statusStr = " {" .. table.concat(objParts, ", ") .. "}"
                    end
                    table.insert(quests, {
                        header = (currentHeader ~= "" and currentHeader) or "Other",
                        text = string.format("[%d] %s (id:%d)%s%s", lvl, info.title or "?", qid, tagStr, statusStr),
                    })
                end
            end
        end
    end
    return quests, numQuests
end

local function GetProfessionsData()
    local profs = {}
    if GetProfessions then
        local indices = { GetProfessions() }
        for _, idx in pairs(indices) do
            if idx then
                local name, _, rank, maxRank = GetProfessionInfo(idx)
                if name then profs[name] = rank .. "/" .. maxRank end
            end
        end
    end
    if next(profs) == nil and GetNumSkillLines then
        for i = 1, GetNumSkillLines() do
            local name, isHeader, _, rank, _, _, maxRank = GetSkillLineInfo(i)
            if name and not isHeader and maxRank and maxRank > 1 then
                profs[name] = rank .. "/" .. maxRank
            end
        end
    end
    return profs
end

local function GetTalents()
    local picks = {}
    if C_ClassTalents and C_Traits and C_ClassTalents.GetActiveConfigID then
        local configID = C_ClassTalents.GetActiveConfigID()
        if configID and configID > 0 then
            local configInfo = C_Traits.GetConfigInfo(configID)
            if configInfo and configInfo.treeIDs then
                for _, treeID in ipairs(configInfo.treeIDs) do
                    local nodes = C_Traits.GetTreeNodes(treeID) or {}
                    for _, nodeID in ipairs(nodes) do
                        local node = C_Traits.GetNodeInfo(configID, nodeID)
                        if node and node.activeRank and node.activeRank > 0 then
                            local entryID = node.activeEntry and node.activeEntry.entryID
                            local entry = entryID and C_Traits.GetEntryInfo(configID, entryID)
                            local def = entry and entry.definitionID and C_Traits.GetDefinitionInfo(entry.definitionID)
                            local name = def and def.overrideName
                            if (not name or name == "") and def and def.spellID then
                                name = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(def.spellID))
                                    or (GetSpellInfo and GetSpellInfo(def.spellID))
                            end
                            if name then
                                table.insert(picks, string.format("%s (%d/%d)", name, node.activeRank, node.maxRanks or node.activeRank))
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(picks)
    return { picks = picks }
end

local function GetReputation()
    local standingNames = { "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered", "Exalted" }
    local reps = {}
    if C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex then
        for i = 1, C_Reputation.GetNumFactions() do
            local f = C_Reputation.GetFactionDataByIndex(i)
            if f and f.name and not f.isHeader then
                local s = f.reaction or 4
                local cur = (f.currentStanding or 0) - (f.currentReactionThreshold or 0)
                local maxVal = (f.nextReactionThreshold or 0) - (f.currentReactionThreshold or 0)
                if s ~= 4 or cur > 0 then
                    reps[f.name] = string.format("%s (%d/%d)", standingNames[s] or tostring(s), cur, maxVal)
                end
            end
        end
    end
    return reps
end

local function GetPlayerBagIndices()
    local bags = { 0, 1, 2, 3, 4 }
    local reagentIdx = Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag
    if reagentIdx and reagentIdx > 4 then table.insert(bags, reagentIdx) end
    return bags
end

local function GetBankBagIndices()
    local reagentIdx = (Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag) or 5
    local bankMain = (Enum and Enum.BagIndex and Enum.BagIndex.Bank) or -1
    local list = { bankMain }
    local firstBankBag = (reagentIdx == 5) and 6 or 5
    for b = firstBankBag, firstBankBag + 6 do
        table.insert(list, b)
    end
    return list
end

local function GetBagSpaceSummary()
    local getSlots = C_Container and C_Container.GetContainerNumSlots
    local getFree = C_Container and C_Container.GetContainerNumFreeSlots
    local total, free = 0, 0
    local sizes = {}
    for bag = 0, 4 do
        local s = getSlots and getSlots(bag) or 0
        local f = getFree and getFree(bag) or 0
        total = total + s
        free = free + f
        table.insert(sizes, tostring(s))
    end
    local reagentIdx = Enum and Enum.BagIndex and Enum.BagIndex.ReagentBag
    local rSlots = (reagentIdx and getSlots and getSlots(reagentIdx)) or 0
    local rNote = (rSlots > 0) and string.format(" + ReagentBag:%d", rSlots) or " (ReagentBag: NONE)"
    return string.format("%d/%d used, %d free (bags: %s)%s", total - free, total, free, table.concat(sizes, ","), rNote)
end

local function ScanBagsDetailed(bagList, deepTooltips)
    local getSlots = C_Container and C_Container.GetContainerNumSlots
    local getLink = C_Container and C_Container.GetContainerItemLink
    local getInfo = C_Container and C_Container.GetContainerItemInfo
    local playerLevel = (UnitLevel and UnitLevel("player")) or 0

    local gearItems = {}
    local specialItems = {}
    local matsMap = {}
    local junkCopper = 0
    local junkCount = 0

    for _, bag in ipairs(bagList) do
        local slots = getSlots and getSlots(bag) or 0
        for slot = 1, slots do
            local link = getLink and getLink(bag, slot)
            if link then
                local name = link:match("%[(.-)%]") or link
                local cInfo = getInfo and getInfo(bag, slot)
                local count = (type(cInfo) == "table" and cInfo.stackCount) or 1
                local meta = GetItemMeta(link)
                local stackVendor = (meta.sellPrice or 0) * count

                if not meta.name then
                    if not specialItems[name] then
                        specialItems[name] = { count = count, note = "Uncached" }
                    else
                        specialItems[name].count = specialItems[name].count + count
                    end
                elseif meta.quality == 0 then
                    junkCount = junkCount + 1
                    junkCopper = junkCopper + stackVendor
                elseif meta.equipLoc == "INVTYPE_BAG" then
                    local tip = deepTooltips and GetTooltipForBagItem(bag, slot, link) or { details = {} }
                    local noteParts = { "Bag" }
                    if tip.bind then table.insert(noteParts, tip.bind) end
                    if stackVendor > 0 then table.insert(noteParts, "vendor:" .. FormatMoney(stackVendor)) end
                    if not specialItems[name] then
                        specialItems[name] = { count = count, note = table.concat(noteParts, "; ") }
                    else
                        specialItems[name].count = specialItems[name].count + count
                    end
                elseif meta.equipLoc and meta.equipLoc ~= "" and meta.equipLoc ~= "INVTYPE_NON_EQUIP_IGNORE" and meta.equipLoc ~= "INVTYPE_NON_EQUIP" then
                    local tip = deepTooltips and GetTooltipForBagItem(bag, slot, link) or { details = {} }
                    local metaParts = {}
                    if tip.bind then table.insert(metaParts, tip.bind) end
                    local slotLabel = meta.equipLoc:gsub("^INVTYPE_", "")
                    if meta.itemSubType and meta.itemSubType ~= "" then
                        table.insert(metaParts, meta.itemSubType .. " " .. slotLabel)
                    else
                        table.insert(metaParts, slotLabel)
                    end
                    table.insert(metaParts, "ilvl:" .. (meta.ilvl or 0))
                    if meta.reqLevel and meta.reqLevel > playerLevel then
                        table.insert(metaParts, "req:" .. meta.reqLevel)
                    end
                    if stackVendor > 0 then
                        table.insert(metaParts, "vendor:" .. FormatMoney(stackVendor))
                    end
                    local detailStr = #tip.details > 0 and (" [" .. table.concat(tip.details, "; ") .. "]") or ""
                    table.insert(gearItems, string.format("%s (%s)%s",
                        name, table.concat(metaParts, ", "), detailStr))
                else
                    local tip = deepTooltips and GetTooltipForBagItem(bag, slot, link) or { useLines = {}, details = {} }
                    local isQuest = (tip.bind == "Quest") or tip.startsQuest or (meta.classID == 12) or (meta.itemType == "Quest")
                    local isCrate = name:find("^Waylaid Crate") or name:find("^Sealed .*Crate")
                    if isQuest or isCrate or tip.locked or (#tip.useLines > 0 and meta.classID ~= 0) then
                        if not specialItems[name] then
                            local noteParts = {}
                            if tip.bind then table.insert(noteParts, tip.bind) end
                            if tip.locked or tip.startsQuest then
                                for _, d in ipairs(tip.details) do table.insert(noteParts, d) end
                            else
                                for _, u in ipairs(tip.useLines) do table.insert(noteParts, u) end
                            end
                            if meta.reqLevel and meta.reqLevel > playerLevel then
                                table.insert(noteParts, "req:" .. meta.reqLevel)
                            end
                            specialItems[name] = { count = count, note = table.concat(noteParts, "; ") }
                        else
                            specialItems[name].count = specialItems[name].count + count
                        end
                    else
                        if not matsMap[name] then
                            local useNote = (#tip.useLines > 0) and (" [" .. table.concat(tip.useLines, "; ") .. "]") or ""
                            local metaTags = {}
                            if tip.bind == "Soulbound" or tip.bind == "Account Bound" then
                                table.insert(metaTags, tip.bind)
                            end
                            if meta.reqLevel and meta.reqLevel > playerLevel then
                                table.insert(metaTags, "req:" .. meta.reqLevel)
                            end
                            local metaStr = (#metaTags > 0) and (" (" .. table.concat(metaTags, ", ") .. ")") or ""
                            matsMap[name] = { count = count, copper = stackVendor, note = metaStr .. useNote }
                        else
                            matsMap[name].count = matsMap[name].count + count
                            matsMap[name].copper = matsMap[name].copper + stackVendor
                        end
                    end
                end
            end
        end
    end

    table.sort(gearItems)

    local specialList = {}
    for name, d in pairs(specialItems) do
        local qty = d.count > 1 and (" x" .. d.count) or ""
        local n = (d.note and d.note ~= "") and (" (" .. d.note .. ")") or ""
        table.insert(specialList, name .. qty .. n)
    end
    table.sort(specialList)

    local matsList = {}
    for name, d in pairs(matsMap) do
        local qty = d.count > 1 and (" x" .. d.count) or ""
        local vendorStr = (d.copper and d.copper > 0) and (" (vendor:" .. FormatMoney(d.copper) .. ")") or ""
        table.insert(matsList, name .. qty .. d.note .. vendorStr)
    end
    table.sort(matsList)

    return {
        gear = gearItems,
        special = specialList,
        mats = matsList,
        junkSummary = junkCount > 0 and string.format("%d grey items (vendor: %s)", junkCount, FormatMoney(junkCopper)) or nil
    }
end

local function GetCurrencies()
    local list = {}
    if not (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListSize) then return list end
    for i = 1, C_CurrencyInfo.GetCurrencyListSize() do
        local c = C_CurrencyInfo.GetCurrencyListInfo(i)
        if c and not c.isHeader and c.quantity and c.quantity > 0 and c.name then
            table.insert(list, string.format("%s: %d", c.name, c.quantity))
        end
    end
    return list
end

local function GetTrainedSpells()
    local highest = {}
    local order = {}
    if not (C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines) then return order end
    local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local spellType = (Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell) or 1

    for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
        local sLine = C_SpellBook.GetSpellBookSkillLineInfo(line)
        if sLine and (not sLine.offSpecID or sLine.offSpecID == 0) then
            local offset = sLine.itemIndexOffset or 0
            local count = sLine.numSpellBookItems or 0
            for slot = offset + 1, offset + count do
                local info = C_SpellBook.GetSpellBookItemInfo(slot, bank)
                if info and info.itemType == spellType and not info.isOffSpec and not info.isPassive then
                    local name, subName = C_SpellBook.GetSpellBookItemName(slot, bank)
                    if name and name ~= "" then
                        local rankNum = subName and tonumber(subName:match("(%d+)")) or 0
                        if not highest[name] or rankNum >= highest[name].rank then
                            if not highest[name] then table.insert(order, name) end
                            highest[name] = { rank = rankNum, sub = (subName and subName ~= "") and subName or nil }
                        end
                    end
                end
            end
        end
    end

    table.sort(order)
    local out = {}
    for _, name in ipairs(order) do
        local d = highest[name]
        table.insert(out, d.sub and string.format("%s (%s)", name, d.sub) or name)
    end
    return out
end

local function GetAccountAlts(currentKey)
    local alts = {}
    for altKey, altData in pairs(WarTableDB or {}) do
        if altKey ~= currentKey and altKey:sub(1, 1) ~= "_" and type(altData) == "table" and altData.level then
            local aProfs = {}
            for pk, pv in pairs(altData.professions or {}) do table.insert(aProfs, pk .. " " .. pv) end
            table.sort(aProfs)
            local dateStr = altData.updated and (", " .. altData.updated:sub(1, 10)) or ""
            table.insert(alts, string.format("%s (Lvl %d %s, %s%s%s)",
                altKey, altData.level, altData.class or "?", altData.moneyStr or ((altData.gold or 0) .. "g"),
                #aProfs > 0 and (", " .. table.concat(aProfs, "/")) or "", dateStr))
        end
    end
    table.sort(alts)
    return alts
end

local function CollectSnapshot(deepMode, isBankEvent)
    local charKey, legacyName = GetCharKey()
    if not charKey then return nil end

    WarTableDB = WarTableDB or {}
    if not WarTableDB[charKey] and legacyName and legacyName ~= charKey and type(WarTableDB[legacyName]) == "table" then
        WarTableDB[charKey] = WarTableDB[legacyName]
        WarTableDB[legacyName] = nil
    end
    local existing = WarTableDB[charKey] or {}

    if isBankEvent then
        local bankScanned = SafeCall(function() return ScanBagsDetailed(GetBankBagIndices(), true) end, {})
        existing.bank = {
            gear = bankScanned.gear or {},
            special = bankScanned.special or {},
            mats = bankScanned.mats or {},
            junkSummary = bankScanned.junkSummary,
        }
        existing.bankUpdated = date("%Y-%m-%d %H:%M")
        WarTableDB[charKey] = existing
        return existing
    end

    local level = UnitLevel("player") or 0
    local xp = UnitXP("player") or 0
    local xpMax = UnitXPMax("player") or 0
    if level == 0 or (level < 60 and xpMax == 0) then return existing end

    local _, class = UnitClass("player")
    local _, race = UnitRace("player")
    local rested = GetXPExhaustion() or 0
    local xpPct = xpMax > 0 and ((xp / xpMax) * 100) or 0
    local copper = GetMoney() or 0
    local playerBags = GetPlayerBagIndices()
    local quests, numQuests = nil, nil
    do
        local ok, q, n = pcall(GetQuests)
        if ok then
            quests = q or {}
            numQuests = n
        else
            quests = {}
        end
    end

    local snap = {
        updated = date("%Y-%m-%d %H:%M"),
        class = class or "UNKNOWN",
        race = race or "Unknown",
        faction = UnitFactionGroup("player") or "Unknown",
        level = level,
        xpRaw = xp,
        xpMax = xpMax,
        rested = rested,
        xp = string.format("%d/%d (%.0f%%, rested:%d)", xp, xpMax, xpPct, rested),
        copper = copper,
        gold = math.floor(copper / 10000),
        moneyStr = FormatMoney(copper),
        zone = GetCurrentZone(existing.zone),
        subzone = GetSubZoneText() or "",
        hearthstone = GetBindLocation() or "Unknown",
        hasMail = (HasNewMail and HasNewMail()) or false,
        stats = SafeCall(GetStats, {}),
        buffs = SafeCall(GetActiveBuffs, {}),
        weaponEnchants = SafeCall(GetTempWeaponEnchants, {}),
        talents = SafeCall(GetTalents, { picks = {} }),
        professions = SafeCall(GetProfessionsData, {}),
        reputation = SafeCall(GetReputation, {}),
        bagSpace = SafeCall(GetBagSpaceSummary, ""),
        gear = SafeCall(function() return GetGear(deepMode) end, {}),
        quests = quests,
        numQuests = numQuests,
        bagsDetailed = deepMode and SafeCall(function() return ScanBagsDetailed(playerBags, true) end, nil) or existing.bagsDetailed,
        currencies = deepMode and SafeCall(GetCurrencies, {}) or (existing.currencies or {}),
        spells = deepMode and SafeCall(GetTrainedSpells, {}) or (existing.spells or {}),
        bank = existing.bank,
        bankUpdated = existing.bankUpdated,
    }

    WarTableDB[charKey] = snap
    return snap
end

local function HasBankData(bank)
    if type(bank) ~= "table" then return false end
    if bank.gear or bank.special or bank.mats or bank.junkSummary then
        return (bank.gear and #bank.gear > 0)
            or (bank.special and #bank.special > 0)
            or (bank.mats and #bank.mats > 0)
            or (bank.junkSummary ~= nil)
    end
    return #bank > 0
end

local function BuildPromptExport(forceRescan)
    local charKey, legacyName = GetCharKey()
    local charName = legacyName or "Player"
    if forceRescan or not cachedSnap then
        cachedSnap = CollectSnapshot(true, false)
    end
    local snap = cachedSnap
    if not snap then return "Character data not ready yet. Please try again in a moment." end

    local mode = MODES[uiState.mode].id
    local goalId = GOALS[uiState.goal].id
    local goalFull = GOALS[uiState.goal].full
    local isDeep = (DETAILS[uiState.detail].id == "deep")
    local includeCoach = (COACH_MODES[uiState.coach].id == "on")
    local isSv = (LANGS[uiState.lang].id == "sv")

    -- Lego-sync: decide exact sections based on Mode + Detail
    local incTalents    = isDeep or (mode ~= "economy")
    local incEquipFull  = isDeep or (mode ~= "economy")
    local incQuests     = isDeep or (mode == "briefing")
    local incBagGear    = true
    local incBagSpecial = isDeep or (mode ~= "gear")
    local incBagMats    = isDeep or (mode ~= "gear")
    local incSpells     = isDeep or (mode == "gear")
    local incBank       = isDeep or (mode == "economy")
    local incAlts       = isDeep or (mode == "economy")
    local incCurrencies = isDeep or (mode == "economy")

    local alts = incAlts and GetAccountAlts(charKey) or {}
    local hasSpells = incSpells and snap.spells and #snap.spells > 0
    local hasBank   = incBank and HasBankData(snap.bank)
    local hasAlts   = incAlts and #alts > 0

    local dataLines = {}
    local function addData(s) table.insert(dataLines, s) end

    addData("=== WARTABLE v" .. ADDON_VERSION .. " EXPORT (WoW: Forever) ===")
    addData("EXPORT SCOPE: Mode=" .. MODES[uiState.mode].label .. " | Intent=" .. goalFull .. " | Detail=" .. DETAILS[uiState.detail].label .. (snap.updated and (" | Snapshot=" .. snap.updated) or ""))
    local restedPct = (snap.xpMax and snap.xpMax > 0) and math.floor((snap.rested / snap.xpMax) * 100 + 0.5) or 0
    addData(string.format("CHAR: %s | Lvl %d %s %s (%s) | Money: %s",
        charName, snap.level, snap.race, snap.class, snap.faction, snap.moneyStr or (snap.gold .. "g")))
    addData(string.format("XP: %d/%d (%.0f%%) | Rested: %d (%d%% of a lvl)",
        snap.xpRaw or 0, snap.xpMax or 0, (snap.xpMax and snap.xpMax > 0) and ((snap.xpRaw / snap.xpMax) * 100) or 0, snap.rested or 0, restedPct))
    local mailNote = (snap.hasMail and (isDeep or mode ~= "gear")) and " | Mail: UNREAD" or ""
    addData(string.format("LOC: %s%s | Hearth: %s%s",
        snap.zone, (snap.subzone ~= "" and (" (" .. snap.subzone .. ")") or ""), snap.hearthstone, mailNote))
    addData("ACTIVE BUFFS: " .. ((snap.buffs and #snap.buffs > 0) and table.concat(snap.buffs, ", ") or "NONE"))
    if snap.weaponEnchants and #snap.weaponEnchants > 0 then
        addData("WEAPON ENCHANTS: " .. table.concat(snap.weaponEnchants, ", "))
    end

    local st = snap.stats or {}
    local statParts = {
        "HP " .. (st.HP or 0),
    }
    if (st.Mana or 0) > 0 then table.insert(statParts, "Mana " .. st.Mana) end
    table.insert(statParts, "Armor " .. (st.Armor or 0))
    table.insert(statParts, "STR " .. (st.STR or 0))
    table.insert(statParts, "AGI " .. (st.AGI or 0))
    table.insert(statParts, "STA " .. (st.STA or 0))
    table.insert(statParts, "INT " .. (st.INT or 0))
    table.insert(statParts, "SPI " .. (st.SPI or 0))
    table.insert(statParts, "AP " .. (st.AP or 0))
    if st.RAP then table.insert(statParts, "RAP " .. st.RAP) end
    if (st.Mana or 0) > 0 or (st.SP or 0) > 0 then table.insert(statParts, "SP " .. (st.SP or 0)) end
    if (st.Mana or 0) > 0 or (st.Heal or 0) > 0 then table.insert(statParts, "Heal " .. (st.Heal or 0)) end
    table.insert(statParts, "MeleeCrit " .. (st.MeleeCrit or "0%"))
    if st.RAP and st.RangedCrit then table.insert(statParts, "RangedCrit " .. st.RangedCrit) end
    if (st.Mana or 0) > 0 or (st.SP or 0) > 0 then table.insert(statParts, "SpellCrit " .. (st.SpellCrit or "0%")) end
    table.insert(statParts, "Haste " .. (st.Haste or "0%"))
    if goalId == "tank" or isDeep then
        if st.Dodge then table.insert(statParts, "Dodge " .. st.Dodge) end
        if st.Parry then table.insert(statParts, "Parry " .. st.Parry) end
        if st.Block then table.insert(statParts, "Block " .. st.Block) end
    end
    if st.MP5_Out then table.insert(statParts, "OutMP5 " .. st.MP5_Out) end
    if st.MP5_Cast then table.insert(statParts, "CastMP5 " .. st.MP5_Cast) end
    addData(string.format("STATS (Read in %s): %s", st.Form or "Default", table.concat(statParts, " | ")))

    if incTalents then
        local tPicks = (snap.talents and snap.talents.picks) or {}
        addData("TALENTS: " .. (#tPicks > 0 and table.concat(tPicks, ", ") or "None"))
    end

    local profList = {}
    for k, v in pairs(snap.professions or {}) do table.insert(profList, k .. " " .. v) end
    table.sort(profList)
    addData("PROFESSIONS: " .. (#profList > 0 and table.concat(profList, " | ") or "None"))

    local repList = {}
    for k, v in pairs(snap.reputation or {}) do table.insert(repList, k .. ": " .. v) end
    table.sort(repList)
    if #repList > 0 then addData("REPUTATION: " .. table.concat(repList, " | ")) end

    if incCurrencies and snap.currencies and #snap.currencies > 0 then
        addData("CURRENCIES: " .. table.concat(snap.currencies, " | "))
    end

    if incEquipFull then
        addData("")
        addData("EQUIPPED GEAR:")
        local slotOrder = { "Head","Neck","Shoulder","Back","Chest","Wrist","Hands","Waist","Legs","Feet","Finger1","Finger2","Trinket1","Trinket2","MainHand","OffHand","Ranged" }
        for _, sl in ipairs(slotOrder) do
            local line = (snap.gear and snap.gear[sl]) or "EMPTY"
            if not isDeep then line = CompactTooltipForStandard(line) end
            addData("  " .. sl .. ": " .. line)
        end
    end

    if incQuests then
        local qList = snap.quests or {}
        local qCount = snap.numQuests or #qList
        local hiddenNote = (snap.numQuests and snap.numQuests > #qList) and " (some headers collapsed)" or ""
        addData("")
        addData(string.format("ACTIVE QUESTS (%d/%d)%s:", qCount, QUEST_LOG_CAP, hiddenNote))
        local grouped = {}
        local headerOrder = {}
        local legacy = {}
        for _, q in ipairs(qList) do
            if type(q) == "table" and q.header and q.text then
                if not grouped[q.header] then
                    grouped[q.header] = {}
                    table.insert(headerOrder, q.header)
                end
                table.insert(grouped[q.header], q.text)
            else
                table.insert(legacy, tostring(q))
            end
        end
        table.sort(headerOrder)
        for _, h in ipairs(headerOrder) do
            addData("  [" .. h .. "]")
            for _, text in ipairs(grouped[h]) do
                addData("    - " .. text)
            end
        end
        for _, text in ipairs(legacy) do
            addData("  - " .. text)
        end
    end

    addData("")
    addData("BAGS (" .. (snap.bagSpace or "") .. "):")
    local bd = snap.bagsDetailed or {}
    if incBagMats and bd.junkSummary then addData("  [Grey Trash]: " .. bd.junkSummary) end
    if incBagGear and bd.gear and #bd.gear > 0 then
        addData("  [Equippable Gear in Bags]:")
        for _, g in ipairs(bd.gear) do
            addData("    * " .. (isDeep and g or CompactTooltipForStandard(g)))
        end
    end
    if incBagSpecial and bd.special and #bd.special > 0 then
        addData("  [Quest / Usable / Crates / Bags]:")
        for _, s in ipairs(bd.special) do addData("    * " .. s) end
    end
    if incBagMats and bd.mats and #bd.mats > 0 then
        addData("  [Consumables & Materials]: " .. table.concat(bd.mats, ", "))
    end

    if hasSpells then
        addData("")
        addData("TRAINED ACTIVE SPELLS (Highest Rank): " .. table.concat(snap.spells, ", "))
    end
    if hasBank then
        addData("")
        local b = snap.bank
        if b.gear or b.special or b.mats or b.junkSummary then
            addData(string.format("CACHED BANK (updated %s):", snap.bankUpdated or "?"))
            if b.junkSummary then addData("  [Grey Trash]: " .. b.junkSummary) end
            if b.gear and #b.gear > 0 then
                addData("  [Gear]:")
                for _, g in ipairs(b.gear) do addData("    * " .. g) end
            end
            if b.special and #b.special > 0 then
                addData("  [Quest / Usable / Crates / Bags]:")
                for _, s in ipairs(b.special) do addData("    * " .. s) end
            end
            if b.mats and #b.mats > 0 then
                addData("  [Consumables & Materials]: " .. table.concat(b.mats, ", "))
            end
        else
            addData(string.format("CACHED BANK (updated %s): %s", snap.bankUpdated or "?", table.concat(b, ", ")))
        end
    elseif incBank then
        addData("")
        addData("CACHED BANK: Not scanned yet (open your bank in-game once to cache it).")
    end
    if hasAlts then
        addData("")
        addData("ACCOUNT ALTS: " .. table.concat(alts, " | "))
    end

    if not includeCoach then
        return table.concat(dataLines, "\n")
    end

    -- Build Coach header strictly synced to included data blocks
    local promptLines = {}
    local function addPrompt(s) table.insert(promptLines, s) end

    addPrompt("ROLE: Act as a concise, factual min-max coach for World of Warcraft: Forever.")
    addPrompt("PLAYER INTENT / SPEC GOAL: " .. goalFull)
    addPrompt(isSv
        and "LANGUAGE: Answer strictly in Swedish (keep WoW item, quest, spell, and zone names in English)."
        or "LANGUAGE: Answer in English.")
    addPrompt("RULES:")
    addPrompt("1. Search current web sources (Wowhead Forever, Warcraft Tavern, Forever class guides) before advising. Do NOT assume 2004 Vanilla or SoD mechanics without checking WoW: Forever specifics (custom zones/dungeons, +5% kill-XP cooked food, Cozy Sleeping Bag 3-stack buff, profession Camping buffs, Craftsman's Writs, Legacy perks). Clearly separate verified Forever facts from assumptions.")
    addPrompt("2. Respect PLAYER INTENT above (do not advise respeccing away from their chosen role if they picked 'Keep Current Spec' or a dungeon role). Stick strictly to the exported sections below and do NOT ask for screenshots of missing UI panels.")

    local extras = {}
    if hasSpells then
        table.insert(extras, "cross-check TRAINED ACTIVE SPELLS against level " .. snap.level .. " to flag skipped core spell ranks (and low-priority ranks worth skipping to save gold)")
    end
    if hasBank then
        table.insert(extras, "factor in CACHED BANK items to avoid duplicate purchases or suggest retrieving/depositing materials")
    end
    if hasAlts then
        table.insert(extras, "note useful ACCOUNT ALTS synergies (profession cooldowns/materials or gold support)")
    end

    if mode == "gear" then
        addPrompt("3. FOCUS (Gear & Spec Audit): (a) Evaluate talent synergy & next 5 talent points for " .. goalFull .. ", (b) Compare EQUIPPED GEAR vs Equippable Gear in Bags slot-by-slot using the exported tooltip stats, (c) Flag empty/lagging slots and the easiest Forever quest/dungeon/reputation upgrades near level " .. snap.level .. ".")
    elseif mode == "economy" then
        local goldGoal = "level 40 Apprentice Riding & core training"
        if snap.level >= 60 then
            goldGoal = "endgame consumables, enchants, upgrades & alt funding"
        elseif snap.level >= 40 then
            goldGoal = "level 60 Journeyman Riding / epic mount & core training"
        end
        addPrompt("3. FOCUS (Bags & Gold Cleanup): (a) Give a clear action list for bag items (Turn-in / Auction House / Bank / Vendor / Keep) to fund " .. goldGoal .. ", (b) Check bag & Reagent Bag upgrade priority, (c) Flag profession bottlenecks relative to level " .. snap.level .. ".")
    else
        addPrompt("3. FOCUS (Session Briefing): Deliver 4 concise sections: (1) Best Immediate XP Move & Route (rate High/Med/Low value weighing Rested XP & quest cluster density vs travel time; apply 'all quests once at mid-level' for dungeons), (2) Missed Forever Multipliers (check ACTIVE BUFFS vs food/sleeping bag tooltips in bags, Camping & Legacy perks), (3) Gear Bottlenecks & Bag Swaps for " .. goalFull .. ", (4) Gold & Profession Discipline.")
    end

    if #extras > 0 then
        addPrompt("4. EXTRA DATA CHECKS: Also " .. table.concat(extras, "; ") .. ".")
    end

    addPrompt("")
    return table.concat(promptLines, "\n") .. "\n" .. table.concat(dataLines, "\n")
end

local function RefreshExportUI(forceRescan)
    if not uiFrame then return end
    local coachOn = (COACH_MODES[uiState.coach].id == "on")

    uiFrame.btnMode:SetText("Mode: " .. MODES[uiState.mode].label)
    uiFrame.btnGoal:SetText("Goal: " .. GOALS[uiState.goal].label)
    uiFrame.btnDetail:SetText("Detail: " .. DETAILS[uiState.detail].label)
    uiFrame.btnCoach:SetText("Coach: " .. COACH_MODES[uiState.coach].label)
    uiFrame.btnLang:SetText("Lang: " .. LANGS[uiState.lang].label)
    uiFrame.btnLang:SetAlpha(coachOn and 1.0 or 0.45)

    local text = BuildPromptExport(forceRescan)
    uiFrame.editBox:SetText(text)
    uiFrame.editBox:HighlightText()
    uiFrame.editBox:SetFocus()

    local chars = #text
    local estTokens = math.ceil(chars / 4)
    uiFrame.statusText:SetText(string.format("%d chars (~%d tokens) — Highlighted & ready: press Ctrl+C and paste into your AI chat.", chars, estTokens))
end

local function CreateCycleButton(parent, width, x, y, onClick, getTooltipFn)
    local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    btn:SetSize(width, 24)
    btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    local fs = btn:GetFontString()
    if fs then
        fs:SetWidth(width - 14)
        fs:SetWordWrap(false)
    end
    local function ShowTooltip(self)
        if not getTooltipFn then return end
        local title, body = getTooltipFn()
        if title and GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(title, 0, 1, 0.55)
            if body then GameTooltip:AddLine(body, 1, 1, 1, true) end
            GameTooltip:AddLine("Click to cycle", 0.6, 0.6, 0.6)
            GameTooltip:Show()
        end
    end
    btn:SetScript("OnClick", function(self)
        onClick(self)
        if GameTooltip and GameTooltip:IsOwned(self) then
            ShowTooltip(self)
        end
    end)
    if getTooltipFn then
        btn:SetScript("OnEnter", ShowTooltip)
        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
    end
    return btn
end

local function ToggleWarTableUI()
    if not uiFrame then
        local f = CreateFrame("Frame", "WarTableExportFrame", UIParent)
        f:Hide()
        f:SetSize(720, 520)
        f:SetPoint("CENTER")
        f:SetFrameStrata("DIALOG")
        f:SetMovable(true)
        f:SetClampedToScreen(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        tinsert(UISpecialFrames, "WarTableExportFrame")

        local bg = f:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.07, 0.08, 0.11, 0.96)

        local headerBg = f:CreateTexture(nil, "ARTWORK")
        headerBg:SetPoint("TOPLEFT", 0, 0)
        headerBg:SetPoint("TOPRIGHT", 0, 0)
        headerBg:SetHeight(32)
        headerBg:SetColorTexture(0.14, 0.16, 0.22, 1)

        local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        title:SetPoint("LEFT", headerBg, "LEFT", 12, 0)
        title:SetText("|cff00ff88WarTable|r — WoW: Forever AI Coach Export")

        local closeBtn = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -2, -2)

        f.btnMode = CreateCycleButton(f, 160, 12, -40, function()
            uiState.mode = (uiState.mode % #MODES) + 1
            SaveUIState()
            RefreshExportUI(false)
        end, function()
            local m = MODES[uiState.mode]
            return "Export Mode: " .. m.label, m.tip
        end)

        f.btnGoal = CreateCycleButton(f, 150, 178, -40, function()
            uiState.goal = (uiState.goal % #GOALS) + 1
            SaveUIState()
            RefreshExportUI(false)
        end, function()
            local g = GOALS[uiState.goal]
            return "Spec / Role Goal: " .. g.full, g.tip
        end)

        f.btnDetail = CreateCycleButton(f, 130, 334, -40, function()
            uiState.detail = (uiState.detail % #DETAILS) + 1
            SaveUIState()
            RefreshExportUI(false)
        end, function()
            local d = DETAILS[uiState.detail]
            return "Data Detail: " .. d.label, d.tip
        end)

        f.btnCoach = CreateCycleButton(f, 132, 470, -40, function()
            uiState.coach = (uiState.coach % #COACH_MODES) + 1
            SaveUIState()
            RefreshExportUI(false)
        end, function()
            local c = COACH_MODES[uiState.coach]
            return "AI Coach Prompt: " .. c.label, c.tip
        end)

        f.btnLang = CreateCycleButton(f, 100, 608, -40, function()
            uiState.lang = (uiState.lang % #LANGS) + 1
            SaveUIState()
            RefreshExportUI(false)
        end, function()
            local l = LANGS[uiState.lang]
            return "Reply Language: " .. l.label, l.tip
        end)

        local scrollBg = f:CreateTexture(nil, "ARTWORK")
        scrollBg:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -72)
        scrollBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 42)
        scrollBg:SetColorTexture(0.03, 0.03, 0.05, 0.95)

        local sf = CreateFrame("ScrollFrame", "WarTableExportScrollFrame", f, "UIPanelScrollFrameTemplate")
        sf:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -78)
        sf:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -36, 48)

        local eb = CreateFrame("EditBox", nil, sf)
        eb:SetMultiLine(true)
        eb:SetAutoFocus(false)
        eb:SetMaxLetters(0)
        eb:SetFontObject(ChatFontNormal)
        eb:SetWidth(655)
        eb:SetScript("OnEscapePressed", function() f:Hide() end)
        sf:SetScrollChild(eb)

        sf:EnableMouse(true)
        sf:SetScript("OnMouseDown", function()
            eb:SetFocus()
            eb:HighlightText()
        end)

        local refreshBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        refreshBtn:SetSize(145, 24)
        refreshBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
        refreshBtn:SetText("Re-scan & Select All")
        refreshBtn:SetScript("OnClick", function() RefreshExportUI(true) end)

        local status = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        status:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 16)
        f.statusText = status
        f.editBox = eb

        uiFrame = f
    end

    if uiFrame:IsShown() then
        uiFrame:Hide()
    else
        uiFrame:Show()
        RefreshExportUI(true)
    end
end

function WarTable_OnAddonCompartmentClick()
    ToggleWarTableUI()
end

frame:SetScript("OnEvent", function(_, event)
    if event == "BANKFRAME_OPENED" then
        bankOpen = true
        CollectSnapshot(false, true)
        print("|cff00ff88WarTable:|r Bank contents cached.")
    elseif event == "BANKFRAME_CLOSED" then
        bankOpen = false
    elseif event == "BAG_UPDATE_DELAYED" then
        if bankOpen and not bankSavePending then
            if C_Timer and C_Timer.After then
                bankSavePending = true
                C_Timer.After(0.5, function()
                    bankSavePending = false
                    if bankOpen then
                        CollectSnapshot(false, true)
                    end
                end)
            else
                CollectSnapshot(false, true)
            end
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        LoadUIState()
        if C_Timer and C_Timer.After then
            C_Timer.After(3, function() CollectSnapshot(false, false) end)
        else
            CollectSnapshot(false, false)
        end
    else
        local now = GetTime()
        if (now - lastBgSave) >= 15 then
            lastBgSave = now
            CollectSnapshot(false, false)
        end
    end
end)

SLASH_WARTABLE1 = "/wartable"
SlashCmdList["WARTABLE"] = function(msg)
    local cmd = (msg or ""):lower():match("^%s*(.-)%s*$")
    if cmd == "save" then
        CollectSnapshot(true, false)
        print("|cff00ff88WarTable:|r Snapshot saved to WarTableDB (/reload writes to disk).")
    elseif cmd == "reset" then
        if uiFrame then
            uiFrame:ClearAllPoints()
            uiFrame:SetPoint("CENTER")
            print("|cff00ff88WarTable:|r Window position reset.")
        else
            print("|cff00ff88WarTable:|r Window has not been opened yet.")
        end
    elseif cmd == "help" then
        print("|cff00ff88WarTable v" .. ADDON_VERSION .. " commands:|r")
        print("  /wartable — Toggle the export window")
        print("  /wartable save — Save a full snapshot to WarTableDB")
        print("  /wartable reset — Re-center the export window")
        print("  /wartable help — Show this help message")
    else
        ToggleWarTableUI()
    end
end
