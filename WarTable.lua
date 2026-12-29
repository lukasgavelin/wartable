local ADDON_NAME = ...
local ADDON_VERSION = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON_NAME or "WarTable", "Version")) or "1.1.5"

local QUEST_LOG_CAP = 40
local COMPLETED_QUESTS_LIMIT = 30
local COMPLETED_DUNGEON_LIMIT = 50

local frame = CreateFrame("Frame")
local function SafeRegisterEvent(ev)
    pcall(frame.RegisterEvent, frame, ev)
end

SafeRegisterEvent("PLAYER_ENTERING_WORLD")
SafeRegisterEvent("ZONE_CHANGED_NEW_AREA")
SafeRegisterEvent("PLAYER_EQUIPMENT_CHANGED")
SafeRegisterEvent("PLAYER_LEVEL_UP")
SafeRegisterEvent("BANKFRAME_OPENED")
SafeRegisterEvent("BANKFRAME_CLOSED")
SafeRegisterEvent("BAG_UPDATE_DELAYED")
SafeRegisterEvent("TRADE_SKILL_SHOW")
SafeRegisterEvent("TRADE_SKILL_LIST_UPDATE")
SafeRegisterEvent("TAXIMAP_OPENED")
SafeRegisterEvent("TRAINER_SHOW")
SafeRegisterEvent("TRAINER_UPDATE")
SafeRegisterEvent("TRAINER_CLOSED")
SafeRegisterEvent("MAIL_SHOW")
SafeRegisterEvent("MAIL_INBOX_UPDATE")
SafeRegisterEvent("MAIL_CLOSED")
SafeRegisterEvent("QUEST_TURNED_IN")

local lastBgSave = 0
local uiFrame = nil
local cachedSnap = nil
local bankOpen = false
local bankSavePending = false
local recipeSavePending = false
local trainerOpen = false
local trainerAnnounced = false
local trainerSavePending = false
local mailSavePending = false
local mailOpen = false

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
    { id = "on",  label = "Included",  tip = "Prepends tailored WoW: Forever AI instructions (best pasted into an AI chat with web search enabled)." },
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

local function IsRedColor(col)
    if type(col) ~= "table" then return false end
    local r, g, b = col.r, col.g, col.b
    if type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return false end
    return r >= 0.8 and g <= 0.35 and b <= 0.35
end

local function ParseTooltipData(tip)
    local info = {
        bind = nil,
        details = {},
        useLines = {},
        reqLines = {},
        unmetLines = {},
        startsQuest = false,
        locked = false,
        alreadyKnown = false,
    }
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
            local leftLow = left:lower()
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
            elseif low:find("^durability ") or low:find("^sell price") or low:find("^<right click") or low:find("retrieving item information") or low:find("^retrieving ") or combined:find("^\"[^\"]+\"$") then
                -- Skip noise, uncached placeholders, and flavor quotes
            else
                local isKnownLine = (low == "already known") or low:find("^already known")
                if isKnownLine then
                    info.alreadyKnown = true
                end
                if low:find("^use:") or low:find("^equip:") or low:find("^chance on hit:") then
                    table.insert(info.useLines, combined)
                    table.insert(info.details, combined)
                else
                    if low:find("begins a quest") then info.startsQuest = true end
                    if low == "locked" then info.locked = true end
                    if low:find("^requires ") or low:find("^classes:") or low:find("^races:") then
                        table.insert(info.reqLines, combined)
                    end
                    table.insert(info.details, combined)
                end
                if not isKnownLine and IsRedColor(line.leftColor) and left ~= "" then
                    table.insert(info.unmetLines, right ~= "" and combined or left)
                elseif IsRedColor(line.rightColor) and right ~= "" and not leftLow:find("^durability") then
                    table.insert(info.unmetLines, left ~= "" and combined or right)
                end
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

local function GetQuestTurnInHint(qid, questLogIndex, selectionState)
    local hint = ""
    if C_QuestLog and C_QuestLog.GetNextWaypointText and qid > 0 then
        local ok, wp = pcall(C_QuestLog.GetNextWaypointText, qid)
        if ok and wp and wp ~= "" then hint = CleanText(wp) end
    end
    if hint == "" and qid > 0 then
        local canSelect = (C_QuestLog and C_QuestLog.SetSelectedQuest) or SelectQuestLogEntry
        if canSelect then
            if not selectionState.saved then
                selectionState.saved = true
                if C_QuestLog and C_QuestLog.GetSelectedQuest then
                    local ok, sel = pcall(C_QuestLog.GetSelectedQuest)
                    if ok then selectionState.qid = sel end
                end
                if GetQuestLogSelection then
                    local ok, idx = pcall(GetQuestLogSelection)
                    if ok then selectionState.idx = idx end
                end
            end
            selectionState.dirty = true
            if C_QuestLog and C_QuestLog.SetSelectedQuest then
                pcall(C_QuestLog.SetSelectedQuest, qid)
            elseif SelectQuestLogEntry then
                pcall(SelectQuestLogEntry, questLogIndex)
            end
        end
        if GetQuestLogCompletionText then
            local ok, ct = pcall(GetQuestLogCompletionText)
            if (not ok or not ct or ct == "") and questLogIndex then
                ok, ct = pcall(GetQuestLogCompletionText, questLogIndex)
            end
            if ok and ct and ct ~= "" then hint = CleanText(ct) end
        end
        if hint == "" and GetQuestLogQuestText then
            local ok, _, objText = pcall(GetQuestLogQuestText)
            if ok and objText and objText ~= "" then hint = CleanText(objText) end
        end
    end
    if #hint > 180 then
        hint = hint:sub(1, 177) .. "..."
    end
    return hint
end

local function GetQuests()
    local quests = {}
    local currentHeader = ""
    local numQuests = nil
    local selectionState = { saved = false, dirty = false, qid = nil, idx = nil }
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
                    local tagName = ""
                    local tagStr = ""
                    if C_QuestLog.GetQuestTagInfo and qid > 0 then
                        local tagInfo = C_QuestLog.GetQuestTagInfo(qid)
                        if tagInfo and tagInfo.tagName and tagInfo.tagName ~= "" then
                            tagName = tagInfo.tagName
                            tagStr = " [" .. tagName .. "]"
                        end
                    end
                    if info.suggestedGroup and info.suggestedGroup > 1 and tagStr == "" then
                        tagName = string.format("Group:%d", info.suggestedGroup)
                        tagStr = " [" .. tagName .. "]"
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
                        local turnIn = SafeCall(function() return GetQuestTurnInHint(qid, i, selectionState) end, "")
                        statusStr = (turnIn and turnIn ~= "") and (" [COMPLETE] {Turn-in: " .. turnIn .. "}") or " [COMPLETE]"
                    elseif #objParts > 0 then
                        statusStr = " {" .. table.concat(objParts, ", ") .. "}"
                    end
                    table.insert(quests, {
                        header = (currentHeader ~= "" and currentHeader) or "Other",
                        text = string.format("[%d] %s (id:%d)%s%s", lvl, info.title or "?", qid, tagStr, statusStr),
                        id = qid > 0 and qid or nil,
                        title = info.title or "?",
                        level = lvl,
                        tag = (tagName ~= "") and tagName or nil,
                    })
                end
            end
        end
    end
    if selectionState.dirty then
        if C_QuestLog and C_QuestLog.SetSelectedQuest and selectionState.qid and selectionState.qid > 0 then
            pcall(C_QuestLog.SetSelectedQuest, selectionState.qid)
        elseif SelectQuestLogEntry and selectionState.idx then
            pcall(SelectQuestLogEntry, selectionState.idx)
        end
    end
    return quests, numQuests
end

local PRIMARY_SKILL_LINES = {
    [164] = true, -- Blacksmithing
    [165] = true, -- Leatherworking
    [171] = true, -- Alchemy
    [182] = true, -- Herbalism
    [186] = true, -- Mining
    [197] = true, -- Tailoring
    [202] = true, -- Engineering
    [333] = true, -- Enchanting
    [393] = true, -- Skinning
    [755] = true, -- Jewelcrafting
    [773] = true, -- Inscription
}

local SECONDARY_SKILL_LINES = {
    [129] = true, -- First Aid
    [185] = true, -- Cooking
    [356] = true, -- Fishing
    [794] = true, -- Archaeology
}

local function GetProfessionTierLabel(maxRank)
    maxRank = tonumber(maxRank) or 0
    if maxRank <= 75 then return "Apprentice" end
    if maxRank <= 150 then return "Journeyman" end
    if maxRank <= 225 then return "Expert" end
    if maxRank <= 300 then return "Artisan" end
    return "Master+"
end

local function GetProfessionsData()
    local profs = {}
    local meta = {}
    if GetProfessions then
        local indices = { GetProfessions() }
        for _, idx in pairs(indices) do
            if idx then
                local name, _, rank, maxRank, _, _, skillLine, skillModifier = GetProfessionInfo(idx)
                if name then
                    rank = tonumber(rank) or 0
                    maxRank = tonumber(maxRank) or 0
                    skillModifier = tonumber(skillModifier) or 0
                    profs[name] = rank .. "/" .. maxRank
                    local cat = "Unknown"
                    if skillLine and PRIMARY_SKILL_LINES[skillLine] then
                        cat = "Primary"
                    elseif skillLine and SECONDARY_SKILL_LINES[skillLine] then
                        cat = "Secondary"
                    end
                    table.insert(meta, {
                        name = name,
                        rank = rank,
                        maxRank = maxRank,
                        modifier = skillModifier,
                        skillLine = skillLine,
                        category = cat,
                    })
                end
            end
        end
    end
    if next(profs) == nil and GetNumSkillLines then
        local currentHeader = ""
        for i = 1, GetNumSkillLines() do
            local name, isHeader, _, rank, numTempPoints, skillModifier, maxRank = GetSkillLineInfo(i)
            if isHeader then
                currentHeader = (name or ""):lower()
            elseif name and maxRank and maxRank > 1 then
                local isProfHeader = currentHeader:find("profession") or currentHeader:find("trade") or currentHeader:find("secondary")
                if isProfHeader then
                    rank = tonumber(rank) or 0
                    maxRank = tonumber(maxRank) or 0
                    local mod = (tonumber(numTempPoints) or 0) + (tonumber(skillModifier) or 0)
                    profs[name] = rank .. "/" .. maxRank
                    local cat = currentHeader:find("secondary") and "Secondary" or "Primary"
                    table.insert(meta, {
                        name = name,
                        rank = rank,
                        maxRank = maxRank,
                        modifier = mod,
                        skillLine = nil,
                        category = cat,
                    })
                end
            end
        end
    end
    table.sort(meta, function(a, b) return a.name < b.name end)
    return profs, meta
end

local function BuildProfLookup(profMeta, profsLegacy)
    local lookup = {}
    if type(profMeta) == "table" and #profMeta > 0 then
        for _, p in ipairs(profMeta) do
            if p.name then
                lookup[p.name:lower()] = {
                    name = p.name,
                    rank = tonumber(p.rank) or 0,
                    maxRank = tonumber(p.maxRank) or 0,
                    modifier = tonumber(p.modifier) or 0,
                }
            end
        end
    elseif type(profsLegacy) == "table" then
        for name, val in pairs(profsLegacy) do
            local r, m = tostring(val):match("^(%d+)%s*/%s*(%d+)")
            lookup[name:lower()] = {
                name = name,
                rank = tonumber(r) or 0,
                maxRank = tonumber(m) or 0,
                modifier = 0,
            }
        end
    end
    return lookup
end

local function FormatProfessionEntry(p)
    local rank = tonumber(p.rank) or 0
    local maxRank = tonumber(p.maxRank) or 0
    local mod = tonumber(p.modifier) or 0
    local tier = GetProfessionTierLabel(maxRank)
    local modStr = mod ~= 0 and string.format(" (%+d)", mod) or ""
    local capFlag = ""
    if maxRank > 0 and maxRank < 300 then
        if rank >= maxRank then
            capFlag = " - AT CAP!"
        elseif (maxRank - rank) <= 10 then
            capFlag = " - NEAR CAP"
        end
    end
    return string.format("%s %d/%d%s [%s%s]", p.name, rank, maxRank, modStr, tier, capFlag)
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

local function IsRecipeOrSkillBook(meta, tip, name)
    if meta.classID == 9 or meta.itemType == "Recipe" then
        return true
    end
    if type(name) == "string" then
        if name:find("^Recipe:") or name:find("^Pattern:") or name:find("^Plans:")
            or name:find("^Formula:") or name:find("^Schematic:") or name:find("^Manual:")
            or name:find("^Design:") or name:find("^Technique:") then
            return true
        end
    end
    if tip and tip.useLines and tip.reqLines and #tip.reqLines > 0 then
        for _, u in ipairs(tip.useLines) do
            local ul = u:lower()
            if ul:find("teaches you") or ul:find("raises your potential") or ul:find("permanently increases your") then
                return true
            end
        end
    end
    return false
end

local function EvaluateItemStatus(meta, tip, profLookup, playerLevel, isRecipe)
    if not tip then return nil end
    if tip.alreadyKnown then
        return "ALREADY KNOWN"
    end

    local locks = {}
    local seen = {}
    local function addLock(msg)
        if not msg or msg == "" then return end
        local k = msg:lower()
        if not seen[k] then
            seen[k] = true
            table.insert(locks, msg)
        end
    end

    local matchedProfReqLines = {}
    local hasLevelLock = false
    if tip.reqLines and profLookup then
        for _, req in ipairs(tip.reqLines) do
            local profName, reqSkillStr = req:match("^Requires%s+(.-)%s*%((%d+)%)$")
            if profName and reqSkillStr then
                local reqSkill = tonumber(reqSkillStr) or 0
                local p = profLookup[profName:lower()]
                if not p then
                    addLock(string.format("requires %s %d (not learned)", profName, reqSkill))
                    matchedProfReqLines[req:lower()] = true
                elseif p.rank < reqSkill then
                    addLock(string.format("needs %s %d, have %d", p.name, reqSkill, p.rank))
                    matchedProfReqLines[req:lower()] = true
                end
            else
                local reqLvl = tonumber(req:match("^Requires%s+Level%s+(%d+)$"))
                if reqLvl then
                    if reqLvl > playerLevel then
                        addLock("req lvl " .. reqLvl)
                        hasLevelLock = true
                    end
                end
            end
        end
    end

    if not hasLevelLock and meta and meta.reqLevel and meta.reqLevel > playerLevel then
        addLock("req lvl " .. meta.reqLevel)
    end

    if tip.unmetLines then
        for _, ul in ipairs(tip.unmetLines) do
            local low = ul:lower()
            local reqLvl = tonumber(low:match("^requires%s+level%s+(%d+)$"))
            if reqLvl then
                if reqLvl > playerLevel then addLock("req lvl " .. reqLvl) end
            elseif not matchedProfReqLines[low] then
                addLock(ul)
            end
        end
    end

    if #locks > 0 then
        return "LOCKED: " .. table.concat(locks, "; ")
    end
    if isRecipe then
        return "CAN LEARN"
    end
    return nil
end

local function ScanBagsDetailed(bagList, deepTooltips, profLookup)
    local getSlots = C_Container and C_Container.GetContainerNumSlots
    local getLink = C_Container and C_Container.GetContainerItemLink
    local getInfo = C_Container and C_Container.GetContainerItemInfo
    local playerLevel = (UnitLevel and UnitLevel("player")) or 0

    local gearItems = {}
    local recipesMap = {}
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
                local itemID = tonumber(link:match("item:(%d+)"))
                local idTag = itemID and ("id:" .. itemID) or nil
                local cInfo = getInfo and getInfo(bag, slot)
                local count = (type(cInfo) == "table" and cInfo.stackCount) or 1
                local meta = GetItemMeta(link)
                local stackVendor = (meta.sellPrice or 0) * count

                if not meta.name then
                    if not specialItems[name] then
                        specialItems[name] = { count = count, note = idTag and (idTag .. "; Uncached") or "Uncached" }
                    else
                        specialItems[name].count = specialItems[name].count + count
                    end
                elseif meta.quality == 0 then
                    junkCount = junkCount + 1
                    junkCopper = junkCopper + stackVendor
                elseif meta.equipLoc == "INVTYPE_BAG" then
                    local tip = deepTooltips and GetTooltipForBagItem(bag, slot, link) or { details = {} }
                    local noteParts = { "Bag" }
                    if idTag then table.insert(noteParts, idTag) end
                    for _, d in ipairs(tip.details or {}) do
                        if d:lower():find("slot") then
                            table.insert(noteParts, d)
                            break
                        end
                    end
                    if tip.bind then table.insert(noteParts, tip.bind) end
                    if stackVendor > 0 then table.insert(noteParts, "vendor:" .. FormatMoney(stackVendor)) end
                    if not specialItems[name] then
                        specialItems[name] = { count = count, note = table.concat(noteParts, "; ") }
                    else
                        specialItems[name].count = specialItems[name].count + count
                    end
                elseif meta.equipLoc and meta.equipLoc ~= "" and meta.equipLoc ~= "INVTYPE_NON_EQUIP_IGNORE" and meta.equipLoc ~= "INVTYPE_NON_EQUIP" then
                    local tip = deepTooltips and GetTooltipForBagItem(bag, slot, link) or { details = {} }
                    local status = deepTooltips and EvaluateItemStatus(meta, tip, profLookup, playerLevel, false) or nil
                    local hasStatusReqLvl = status and status:find("req lvl ", 1, true)
                    local metaParts = {}
                    if idTag then table.insert(metaParts, idTag) end
                    if tip.bind then table.insert(metaParts, tip.bind) end
                    local slotLabel = meta.equipLoc:gsub("^INVTYPE_", "")
                    if meta.itemSubType and meta.itemSubType ~= "" then
                        table.insert(metaParts, meta.itemSubType .. " " .. slotLabel)
                    else
                        table.insert(metaParts, slotLabel)
                    end
                    table.insert(metaParts, "ilvl:" .. (meta.ilvl or 0))
                    if meta.reqLevel and meta.reqLevel > playerLevel and not hasStatusReqLvl then
                        table.insert(metaParts, "req:" .. meta.reqLevel)
                    end
                    if stackVendor > 0 then
                        table.insert(metaParts, "vendor:" .. FormatMoney(stackVendor))
                    end
                    local statusTag = status and (" [" .. status .. "]") or ""
                    local detailStr = #tip.details > 0 and (" [" .. table.concat(tip.details, "; ") .. "]") or ""
                    table.insert(gearItems, string.format("%s (%s)%s%s",
                        name, table.concat(metaParts, ", "), statusTag, detailStr))
                else
                    local tip = deepTooltips and GetTooltipForBagItem(bag, slot, link) or { useLines = {}, details = {}, reqLines = {}, unmetLines = {} }
                    local isRecipe = IsRecipeOrSkillBook(meta, tip, name)
                    local isQuest = (tip.bind == "Quest") or tip.startsQuest or (meta.classID == 12) or (meta.itemType == "Quest")
                    local isCrate = name:find("^Waylaid Crate") or name:find("^Sealed .*Crate")
                    if isRecipe then
                        if not recipesMap[name] then
                            local status = deepTooltips and EvaluateItemStatus(meta, tip, profLookup, playerLevel, true) or nil
                            local hasStatusReqLvl = status and status:find("req lvl ", 1, true)
                            local noteParts = {}
                            if idTag then table.insert(noteParts, idTag) end
                            if tip.bind then table.insert(noteParts, tip.bind) end
                            if meta.reqLevel and meta.reqLevel > playerLevel and not hasStatusReqLvl then
                                table.insert(noteParts, "req:" .. meta.reqLevel)
                            end
                            local detailParts = {}
                            for _, d in ipairs(tip.details or {}) do
                                table.insert(detailParts, d)
                            end
                            local statusTag = status and (" [" .. status .. "]") or ""
                            local detailStr = (#detailParts > 0) and (" [" .. table.concat(detailParts, "; ") .. "]") or ""
                            recipesMap[name] = {
                                count = count,
                                copper = stackVendor,
                                meta = (#noteParts > 0) and (" (" .. table.concat(noteParts, ", ") .. ")") or "",
                                statusTag = statusTag,
                                detailStr = detailStr,
                            }
                        else
                            recipesMap[name].count = recipesMap[name].count + count
                            recipesMap[name].copper = recipesMap[name].copper + stackVendor
                        end
                    elseif isQuest or isCrate or tip.locked or (#tip.useLines > 0 and meta.classID ~= 0) then
                        if not specialItems[name] then
                            local status = deepTooltips and EvaluateItemStatus(meta, tip, profLookup, playerLevel, false) or nil
                            local noteParts = {}
                            if idTag then table.insert(noteParts, idTag) end
                            if tip.bind then table.insert(noteParts, tip.bind) end
                            if status then table.insert(noteParts, status) end
                            if tip.locked or tip.startsQuest or isCrate or (tip.reqLines and #tip.reqLines > 0) or tip.alreadyKnown then
                                for _, d in ipairs(tip.details) do table.insert(noteParts, d) end
                            else
                                for _, u in ipairs(tip.useLines) do table.insert(noteParts, u) end
                            end
                            if meta.reqLevel and meta.reqLevel > playerLevel then
                                table.insert(noteParts, "req:" .. meta.reqLevel)
                            end
                            specialItems[name] = { count = count, copper = stackVendor, note = table.concat(noteParts, "; ") }
                        else
                            specialItems[name].count = specialItems[name].count + count
                            specialItems[name].copper = (specialItems[name].copper or 0) + stackVendor
                        end
                    else
                        if not matsMap[name] then
                            local status = deepTooltips and EvaluateItemStatus(meta, tip, profLookup, playerLevel, false) or nil
                            local hasStatusReqLvl = status and status:find("req lvl ", 1, true)
                            local nonLevelReqs = {}
                            for _, r in ipairs(tip.reqLines or {}) do
                                if not r:lower():find("^requires level %d+$") then
                                    table.insert(nonLevelReqs, r)
                                end
                            end
                            local metaTags = {}
                            if tip.bind == "Soulbound" or tip.bind == "Account Bound" then
                                table.insert(metaTags, tip.bind)
                            end
                            if meta.reqLevel and meta.reqLevel > playerLevel and not hasStatusReqLvl then
                                table.insert(metaTags, "req:" .. meta.reqLevel)
                            end
                            if status then
                                table.insert(metaTags, status)
                                if idTag then table.insert(metaTags, 1, idTag) end
                            elseif #nonLevelReqs > 0 and idTag then
                                table.insert(metaTags, 1, idTag)
                            end
                            local detailParts = {}
                            for _, r in ipairs(nonLevelReqs) do
                                table.insert(detailParts, r)
                            end
                            for _, u in ipairs(tip.useLines or {}) do
                                table.insert(detailParts, u)
                            end
                            local metaStr = (#metaTags > 0) and (" (" .. table.concat(metaTags, ", ") .. ")") or ""
                            local useNote = (#detailParts > 0) and (" [" .. table.concat(detailParts, "; ") .. "]") or ""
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

    local recipesList = {}
    for name, d in pairs(recipesMap) do
        local qty = d.count > 1 and (" x" .. d.count) or ""
        local vendorStr = (d.copper and d.copper > 0) and (" (vendor:" .. FormatMoney(d.copper) .. ")") or ""
        table.insert(recipesList, name .. qty .. d.meta .. d.statusTag .. d.detailStr .. vendorStr)
    end
    table.sort(recipesList)

    local specialList = {}
    for name, d in pairs(specialItems) do
        local qty = d.count > 1 and (" x" .. d.count) or ""
        local n = (d.note and d.note ~= "") and (" (" .. d.note .. ")") or ""
        local v = (d.copper and d.copper > 0 and not (d.note and d.note:find("vendor:"))) and (" (vendor:" .. FormatMoney(d.copper) .. ")") or ""
        table.insert(specialList, name .. qty .. n .. v)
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
        recipes = recipesList,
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

local function EnsureCurrentDBEntry()
    local charKey, legacyName = GetCharKey()
    if not charKey then return nil, nil end
    WarTableDB = WarTableDB or {}
    if not WarTableDB[charKey] and legacyName and legacyName ~= charKey and type(WarTableDB[legacyName]) == "table" then
        WarTableDB[charKey] = WarTableDB[legacyName]
        WarTableDB[legacyName] = nil
    end
    WarTableDB[charKey] = WarTableDB[charKey] or {}
    return WarTableDB[charKey], charKey
end

local function CacheKnownRecipes()
    local entry = EnsureCurrentDBEntry()
    if not entry then return false end

    local profName = nil
    local rank, maxRank = 0, 0
    local recipes = {}
    local seen = {}

    if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeInfo then
        if C_TradeSkillUI.GetBaseProfessionInfo then
            local ok, base = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
            if ok and type(base) == "table" and base.professionName and base.professionName ~= "" then
                profName = base.professionName
                rank = tonumber(base.skillLevel or base.rank) or 0
                maxRank = tonumber(base.maxSkillLevel or base.maxRank) or 0
            end
        end
        if (not profName or profName == "") and C_TradeSkillUI.GetChildProfessionInfo then
            local ok, child = pcall(C_TradeSkillUI.GetChildProfessionInfo)
            if ok and type(child) == "table" and child.professionName and child.professionName ~= "" then
                profName = child.professionName
                rank = tonumber(child.skillLevel or child.rank) or 0
                maxRank = tonumber(child.maxSkillLevel or child.maxRank) or 0
            end
        end
        if profName and profName ~= "" then
            local ok, ids = pcall(C_TradeSkillUI.GetAllRecipeIDs)
            if ok and type(ids) == "table" then
                for _, rid in ipairs(ids) do
                    local rOk, info = pcall(C_TradeSkillUI.GetRecipeInfo, rid)
                    if rOk and type(info) == "table" and info.learned and info.name and info.name ~= "" and not seen[info.name] then
                        seen[info.name] = true
                        table.insert(recipes, info.name)
                    end
                end
            end
        end
    end

    if (not profName or profName == "") and GetTradeSkillLine and GetNumTradeSkills and GetTradeSkillInfo then
        local ok, name, r, m = pcall(GetTradeSkillLine)
        if ok and name and name ~= "" and name ~= "UNKNOWN" then
            profName = name
            rank = tonumber(r) or 0
            maxRank = tonumber(m) or 0
            local num = GetNumTradeSkills() or 0
            for i = 1, num do
                local sOk, sName, sType = pcall(GetTradeSkillInfo, i)
                if sOk and sName and sName ~= "" and sType ~= "header" and sType ~= "subheader" and not seen[sName] then
                    seen[sName] = true
                    table.insert(recipes, sName)
                end
            end
        end
    end

    if not profName or profName == "" or #recipes == 0 then return false end
    table.sort(recipes)
    entry.knownRecipes = type(entry.knownRecipes) == "table" and entry.knownRecipes or {}
    entry.knownRecipes[profName] = {
        rank = rank,
        maxRank = maxRank,
        count = #recipes,
        list = recipes,
        updated = date("%Y-%m-%d %H:%M"),
    }
    return true, profName, #recipes
end

local function CacheFlightPaths()
    if not (NumTaxiNodes and TaxiNodeName and TaxiNodeGetType) then return false end
    local entry = EnsureCurrentDBEntry()
    if not entry then return false end
    local num = NumTaxiNodes() or 0
    if num <= 0 then return false end

    entry.flightPaths = type(entry.flightPaths) == "table" and entry.flightPaths or {}
    local added = 0
    for i = 1, num do
        local nType = TaxiNodeGetType(i)
        if nType == "CURRENT" or nType == "REACHABLE" then
            local name = TaxiNodeName(i)
            if name and name ~= "" and not entry.flightPaths[name] then
                entry.flightPaths[name] = true
                added = added + 1
            end
        end
    end
    entry.flightPathsUpdated = date("%Y-%m-%d %H:%M")
    local total = 0
    for _ in pairs(entry.flightPaths) do total = total + 1 end
    return true, added, total
end

local TRAINER_STATES = {
    available = true,
    unavailable = true,
    used = true,
    header = true,
}

local function CacheTrainerSpells()
    if not (GetNumTrainerServices and GetTrainerServiceInfo) then return false end
    if IsTradeskillTrainer then
        local ok, isTS = pcall(IsTradeskillTrainer)
        if ok and isTS then return false end
    end
    local entry = EnsureCurrentDBEntry()
    if not entry then return false end

    local num = GetNumTrainerServices() or 0
    if num <= 0 then return false end

    local available = {}
    local unavailable = {}
    local sample = nil
    for i = 1, num do
        local ok, v1, v2, v3, v4, v5, v6 = pcall(GetTrainerServiceInfo, i)
        if ok and v1 and v1 ~= "" then
            if not sample then
                sample = string.format("%s | %s | %s | %s | %s | %s",
                    tostring(v1), tostring(v2), tostring(v3), tostring(v4), tostring(v5), tostring(v6))
            end
            local name, subName, category, fallbackReqLvl = v1, nil, nil, 0
            local s2 = type(v2) == "string" and v2:lower() or nil
            local s3 = type(v3) == "string" and v3:lower() or nil
            local s6 = type(v6) == "string" and v6:lower() or nil
            if s3 and TRAINER_STATES[s3] then
                -- Classic signature: name, subName, category, isExpanded
                subName = (type(v2) == "string" and v2) or nil
                category = s3
            elseif s2 and TRAINER_STATES[s2] then
                -- Modern/alt signature: name, serviceType, texture, reqLevel, subText, category
                category = s2
                subName = (type(v5) == "string" and v5) or nil
                fallbackReqLvl = tonumber(v4) or 0
            elseif s6 and TRAINER_STATES[s6] then
                category = s6
                subName = (type(v5) == "string" and v5) or nil
                fallbackReqLvl = tonumber(v4) or 0
            end

            if category == "available" or category == "unavailable" then
                local cost = 0
                if GetTrainerServiceCost then
                    local cOk, cVal = pcall(GetTrainerServiceCost, i)
                    if cOk and tonumber(cVal) then cost = tonumber(cVal) end
                end
                local reqLvl = fallbackReqLvl
                if GetTrainerServiceLevelReq then
                    local lOk, lVal = pcall(GetTrainerServiceLevelReq, i)
                    if lOk and tonumber(lVal) and tonumber(lVal) > 0 then reqLvl = tonumber(lVal) end
                end
                local label = (subName and subName ~= "") and string.format("%s (%s)", name, subName) or name
                local parts = {}
                if reqLvl > 0 and category == "unavailable" then table.insert(parts, "lvl:" .. reqLvl) end
                if cost > 0 then table.insert(parts, FormatMoney(cost)) end
                local formatted = (#parts > 0) and (label .. " [" .. table.concat(parts, ", ") .. "]") or label
                if category == "available" then
                    table.insert(available, formatted)
                else
                    table.insert(unavailable, formatted)
                end
            end
        end
    end

    table.sort(available)
    table.sort(unavailable)
    entry.trainerSpells = {
        available = available,
        unavailable = unavailable,
    }
    entry.trainerServiceCount = num
    entry.trainerRawSample = (#available == 0 and #unavailable == 0) and sample or nil
    entry.trainerLevel = (UnitLevel and UnitLevel("player")) or 0
    entry.trainerUpdated = date("%Y-%m-%d %H:%M")
    return true, #available, #unavailable, num
end

local function CacheMailInbox()
    if not (GetInboxNumItems and GetInboxHeaderInfo) then return false end
    local entry = EnsureCurrentDBEntry()
    if not entry then return false end

    local numItems, totalItems = GetInboxNumItems()
    numItems = tonumber(numItems) or 0
    totalItems = tonumber(totalItems) or numItems
    local totalCopper = 0
    local codCount = 0
    local itemMap = {}
    local itemOrder = {}
    local maxAttach = ATTACHMENTS_MAX_RECEIVE or 16

    for i = 1, numItems do
        local _, _, _, _, money, codAmount, _, hasItem = GetInboxHeaderInfo(i)
        money = tonumber(money) or 0
        codAmount = tonumber(codAmount) or 0
        if codAmount > 0 then
            codCount = codCount + 1
        elseif money > 0 then
            totalCopper = totalCopper + money
        end
        if hasItem and hasItem ~= 0 and GetInboxItemLink then
            for a = 1, maxAttach do
                local ok, link = pcall(GetInboxItemLink, i, a)
                if ok and link then
                    local iName = link:match("%[(.-)%]") or link
                    local cnt = 1
                    if GetInboxItem then
                        local _, _, _, itemCount = GetInboxItem(i, a)
                        if tonumber(itemCount) and tonumber(itemCount) > 0 then cnt = tonumber(itemCount) end
                    end
                    if not itemMap[iName] then
                        itemMap[iName] = cnt
                        table.insert(itemOrder, iName)
                    else
                        itemMap[iName] = itemMap[iName] + cnt
                    end
                end
            end
        end
    end

    table.sort(itemOrder)
    local items = {}
    for _, iName in ipairs(itemOrder) do
        local cnt = itemMap[iName]
        table.insert(items, cnt > 1 and (iName .. " x" .. cnt) or iName)
    end

    entry.mail = {
        count = numItems,
        totalCount = totalItems,
        copper = totalCopper,
        moneyStr = FormatMoney(totalCopper),
        codCount = codCount,
        items = items,
    }
    entry.mailUpdated = date("%Y-%m-%d %H:%M")
    return true
end

local function IsDungeonQuestTag(tag)
    return type(tag) == "string" and tag:lower():find("dungeon", 1, true) ~= nil
end

local function FindQuestInList(qList, questID)
    if type(qList) ~= "table" then return nil end
    local idNeedle = "(id:" .. questID .. ")"
    for _, q in ipairs(qList) do
        if type(q) == "table" then
            if q.id == questID then
                return q
            end
            if not q.id and type(q.text) == "string" and q.text:find(idNeedle, 1, true) then
                return q
            end
        end
    end
    return nil
end

local function PushUniqueCompletedQuest(list, rec, maxItems)
    for i = #list, 1, -1 do
        if type(list[i]) == "table" and list[i].id == rec.id then
            table.remove(list, i)
        end
    end
    table.insert(list, 1, rec)
    while #list > maxItems do
        table.remove(list)
    end
end

local function RecordCompletedQuest(questID)
    questID = tonumber(questID)
    if not questID or questID <= 0 then return false end
    local entry = EnsureCurrentDBEntry()
    if not entry then return false end

    local match = FindQuestInList(entry.quests, questID)
    if not match and cachedSnap and cachedSnap ~= entry then
        match = FindQuestInList(cachedSnap.quests, questID)
    end

    local title, header, tag = nil, nil, nil
    if match then
        if match.header and match.header ~= "" and match.header ~= "Other" then
            header = match.header
        end
        if match.title and match.title ~= "" and match.title ~= "?" then
            title = match.title
        elseif type(match.text) == "string" then
            title = match.text:match("^%[%d+%]%s+(.-)%s+%(id:%d+%)")
        end
        if match.tag and match.tag ~= "" then
            tag = match.tag
        elseif type(match.text) == "string" then
            local afterId = match.text:match("%(id:%d+%)%s*(.*)")
            local bracketTag = afterId and afterId:match("^%[([^%]]+)%]")
            if bracketTag and bracketTag ~= "COMPLETE" and bracketTag ~= "FAILED" then
                tag = bracketTag
            end
        end
    end

    if not title or title == "" then
        title = SafeCall(function()
            return C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(questID)
        end, nil)
    end
    if not title or title == "" then
        title = "Quest #" .. questID
    end

    if not tag and C_QuestLog and C_QuestLog.GetQuestTagInfo then
        tag = SafeCall(function()
            local ti = C_QuestLog.GetQuestTagInfo(questID)
            return (ti and ti.tagName and ti.tagName ~= "") and ti.tagName or nil
        end, nil)
    end

    local rec = {
        id = questID,
        title = title,
        header = header,
        tag = tag,
        completedAt = date("%Y-%m-%d %H:%M"),
    }

    entry.completedQuests = type(entry.completedQuests) == "table" and entry.completedQuests or {}
    PushUniqueCompletedQuest(entry.completedQuests, rec, COMPLETED_QUESTS_LIMIT)

    if IsDungeonQuestTag(tag) then
        entry.completedDungeonQuests = type(entry.completedDungeonQuests) == "table" and entry.completedDungeonQuests or {}
        PushUniqueCompletedQuest(entry.completedDungeonQuests, rec, COMPLETED_DUNGEON_LIMIT)
    end

    return true
end

local function FormatCompletedQuestGroups(list, excludeIds)
    if type(list) ~= "table" or #list == 0 then return "", 0 end
    local grouped = {}
    local headerOrder = {}
    local count = 0
    for _, q in ipairs(list) do
        if type(q) == "table" and q.title and not (excludeIds and q.id and excludeIds[q.id]) then
            local h = (q.header and q.header ~= "") and q.header or "Other"
            if not grouped[h] then
                grouped[h] = {}
                table.insert(headerOrder, h)
            end
            local label = q.title
            if q.tag and q.tag ~= "" and not IsDungeonQuestTag(q.tag) then
                label = label .. " [" .. q.tag .. "]"
            end
            table.insert(grouped[h], label)
            count = count + 1
        end
    end
    if count == 0 then return "", 0 end
    local parts = {}
    for _, h in ipairs(headerOrder) do
        table.insert(parts, "[" .. h .. "] " .. table.concat(grouped[h], ", "))
    end
    return table.concat(parts, "; "), count
end

local function GetAccountAlts(currentKey)
    local alts = {}
    local altCopper = 0
    for altKey, altData in pairs(WarTableDB or {}) do
        if altKey ~= currentKey and altKey:sub(1, 1) ~= "_" and type(altData) == "table" and altData.level then
            local aProfs = {}
            for pk, pv in pairs(altData.professions or {}) do table.insert(aProfs, pk .. " " .. pv) end
            table.sort(aProfs)
            local dateStr = altData.updated and (", " .. altData.updated:sub(1, 10)) or ""
            local c = tonumber(altData.copper) or ((tonumber(altData.gold) or 0) * 10000)
            altCopper = altCopper + c
            table.insert(alts, string.format("%s (Lvl %d %s, %s%s%s)",
                altKey, altData.level, altData.class or "?", altData.moneyStr or ((altData.gold or 0) .. "g"),
                #aProfs > 0 and (", " .. table.concat(aProfs, ", ")) or "", dateStr))
        end
    end
    table.sort(alts)
    return alts, altCopper
end

local function CollectSnapshot(deepMode, isBankEvent)
    local existing, charKey = EnsureCurrentDBEntry()
    if not existing or not charKey then return nil end

    if isBankEvent then
        local bankLookup = BuildProfLookup(existing.professionsMeta, existing.professions)
        local bankScanned = SafeCall(function() return ScanBagsDetailed(GetBankBagIndices(), true, bankLookup) end, {})
        existing.bank = {
            gear = bankScanned.gear or {},
            recipes = bankScanned.recipes or {},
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

    local profs, profsMeta = nil, nil
    do
        local ok, p, pm = pcall(GetProfessionsData)
        if ok then
            profs = p or {}
            profsMeta = pm or {}
        else
            profs = {}
            profsMeta = {}
        end
    end
    local profLookup = BuildProfLookup(profsMeta, profs)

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
        professions = profs,
        professionsMeta = profsMeta,
        reputation = SafeCall(GetReputation, {}),
        bagSpace = SafeCall(GetBagSpaceSummary, ""),
        gear = SafeCall(function() return GetGear(deepMode) end, {}),
        quests = quests,
        numQuests = numQuests,
        bagsDetailed = deepMode and SafeCall(function() return ScanBagsDetailed(playerBags, true, profLookup) end, nil) or existing.bagsDetailed,
        currencies = deepMode and SafeCall(GetCurrencies, {}) or (existing.currencies or {}),
        spells = deepMode and SafeCall(GetTrainedSpells, {}) or (existing.spells or {}),
        bank = existing.bank,
        bankUpdated = existing.bankUpdated,
        knownRecipes = existing.knownRecipes,
        flightPaths = existing.flightPaths,
        flightPathsUpdated = existing.flightPathsUpdated,
        trainerSpells = existing.trainerSpells,
        trainerServiceCount = existing.trainerServiceCount,
        trainerRawSample = existing.trainerRawSample,
        trainerLevel = existing.trainerLevel,
        trainerUpdated = existing.trainerUpdated,
        mail = existing.mail,
        mailUpdated = existing.mailUpdated,
        completedQuests = existing.completedQuests,
        completedDungeonQuests = existing.completedDungeonQuests,
    }

    WarTableDB[charKey] = snap
    return snap
end

local function HasBankData(bank)
    if type(bank) ~= "table" then return false end
    if bank.gear or bank.recipes or bank.special or bank.mats or bank.junkSummary then
        return (bank.gear and #bank.gear > 0)
            or (bank.recipes and #bank.recipes > 0)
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
    local incCompletedQ = isDeep or (mode == "briefing")
    local incBagGear    = true
    local incBagRecipes = isDeep or (mode ~= "gear")
    local incBagSpecial = isDeep or (mode ~= "gear")
    local incBagMats    = isDeep or (mode ~= "gear")
    local incSpells     = isDeep or (mode == "gear")
    local incTrainer    = isDeep or (mode == "gear")
    local incKnownRec   = isDeep or (mode == "economy")
    local incFlightP    = isDeep or (mode == "briefing")
    local incMail       = isDeep or (mode == "economy")
    local incBank       = isDeep or (mode == "economy")
    local incAlts       = isDeep or (mode == "economy")
    local incCurrencies = true

    local alts, altCopper = {}, 0
    if incAlts then
        alts, altCopper = GetAccountAlts(charKey)
    end
    local hasSpells  = incSpells and snap.spells and #snap.spells > 0
    local hasTrainer = incTrainer and type(snap.trainerSpells) == "table"
        and ((snap.trainerSpells.available and #snap.trainerSpells.available > 0)
            or (isDeep and snap.trainerSpells.unavailable and #snap.trainerSpells.unavailable > 0))
    local hasKnownRec = incKnownRec and type(snap.knownRecipes) == "table" and next(snap.knownRecipes) ~= nil
    local fpList = {}
    if incFlightP and type(snap.flightPaths) == "table" then
        for fpName in pairs(snap.flightPaths) do table.insert(fpList, fpName) end
        table.sort(fpList)
    end
    local hasFPs  = #fpList > 0
    local hasMail = incMail and type(snap.mail) == "table" and (snap.mail.count or 0) > 0
    local hasBank = incBank and HasBankData(snap.bank)
    local hasAlts = incAlts and #alts > 0
    local dungeonCompletedIds = nil
    local completedDungeonStr, completedDungeonCount = "", 0
    if incCompletedQ and type(snap.completedDungeonQuests) == "table" and #snap.completedDungeonQuests > 0 then
        dungeonCompletedIds = {}
        for _, q in ipairs(snap.completedDungeonQuests) do
            if type(q) == "table" and q.id then dungeonCompletedIds[q.id] = true end
        end
        completedDungeonStr, completedDungeonCount = FormatCompletedQuestGroups(snap.completedDungeonQuests, nil)
    end
    local completedQStr, completedQCount = "", 0
    if incCompletedQ and type(snap.completedQuests) == "table" and #snap.completedQuests > 0 then
        completedQStr, completedQCount = FormatCompletedQuestGroups(snap.completedQuests, dungeonCompletedIds)
    end
    local hasCompletedQ = completedQCount > 0
    local hasCompletedDungeonQ = completedDungeonCount > 0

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

    if type(snap.professionsMeta) == "table" and #snap.professionsMeta > 0 then
        local primList, secList, otherList = {}, {}, {}
        for _, p in ipairs(snap.professionsMeta) do
            local formatted = FormatProfessionEntry(p)
            if p.category == "Primary" then
                table.insert(primList, formatted)
            elseif p.category == "Secondary" then
                table.insert(secList, formatted)
            else
                table.insert(otherList, formatted)
            end
        end
        addData(string.format("PROFESSIONS (Primary %d/2 | Secondary %d/3):", #primList, #secList))
        if #primList > 0 then addData("  [Primary] " .. table.concat(primList, " | ")) end
        if #secList > 0 then addData("  [Secondary] " .. table.concat(secList, " | ")) end
        if #otherList > 0 then addData("  [Other] " .. table.concat(otherList, " | ")) end
    else
        local profList = {}
        for k, v in pairs(snap.professions or {}) do table.insert(profList, k .. " " .. v) end
        table.sort(profList)
        addData("PROFESSIONS: " .. (#profList > 0 and table.concat(profList, " | ") or "None"))
    end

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

    if hasCompletedQ then
        addData("")
        addData(string.format("RECENTLY COMPLETED QUESTS (%d): %s", completedQCount, completedQStr))
    elseif incCompletedQ and isDeep and not hasCompletedDungeonQ then
        addData("")
        addData("RECENTLY COMPLETED QUESTS: None recorded yet (auto-tracks as you turn in quests).")
    end
    if hasCompletedDungeonQ then
        if not hasCompletedQ then addData("") end
        addData(string.format("COMPLETED DUNGEON QUESTS (%d): %s", completedDungeonCount, completedDungeonStr))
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
    if incBagRecipes and bd.recipes and #bd.recipes > 0 then
        addData("  [Recipes & Books]:")
        for _, r in ipairs(bd.recipes) do addData("    * " .. r) end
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
    if hasTrainer then
        addData("")
        local stale = (snap.trainerLevel and snap.trainerLevel < snap.level)
            and string.format(" [STALE: scanned at lvl %d, now lvl %d]", snap.trainerLevel, snap.level)
            or ""
        addData(string.format("CACHED CLASS TRAINER (updated %s)%s:", snap.trainerUpdated or "?", stale))
        if snap.trainerSpells.available and #snap.trainerSpells.available > 0 then
            addData("  [Available]: " .. table.concat(snap.trainerSpells.available, ", "))
        end
        if isDeep and snap.trainerSpells.unavailable and #snap.trainerSpells.unavailable > 0 then
            local maxLvl = (snap.level or 0) + 10
            local shownUnavail = {}
            local hiddenUnavail = 0
            for _, u in ipairs(snap.trainerSpells.unavailable) do
                local reqLvl = tonumber(u:match("%[lvl:(%d+)"))
                if not reqLvl or reqLvl <= maxLvl then
                    table.insert(shownUnavail, u)
                else
                    hiddenUnavail = hiddenUnavail + 1
                end
            end
            if #shownUnavail > 0 then
                local suffix = hiddenUnavail > 0 and string.format(" (+%d higher-level spell(s) hidden)", hiddenUnavail) or ""
                local label = hiddenUnavail > 0 and "  [Unavailable (next 10 lvls)]: " or "  [Unavailable]: "
                addData(label .. table.concat(shownUnavail, ", ") .. suffix)
            elseif hiddenUnavail > 0 then
                addData(string.format("  [Unavailable]: %d higher-level spell(s) hidden (all > lvl %d)", hiddenUnavail, maxLvl))
            end
        end
    elseif incTrainer and isDeep then
        addData("")
        if type(snap.trainerSpells) == "table" then
            local diag = snap.trainerRawSample and (" | sample: " .. snap.trainerRawSample) or ""
            addData(string.format("CACHED CLASS TRAINER (updated %s): 0 available/unavailable of %d service(s)%s",
                snap.trainerUpdated or "?", snap.trainerServiceCount or 0, diag))
        else
            addData("CACHED CLASS TRAINER: Not scanned yet (visit a class trainer once to cache unlearned spells & costs).")
        end
    end
    if hasKnownRec then
        addData("")
        local rNames = {}
        for pName in pairs(snap.knownRecipes) do table.insert(rNames, pName) end
        table.sort(rNames)
        addData("CACHED KNOWN RECIPES:")
        for _, pName in ipairs(rNames) do
            local rData = snap.knownRecipes[pName]
            local dt = rData.updated and rData.updated:sub(1, 10) or "?"
            local skillStr = (rData.maxRank and rData.maxRank > 0) and string.format(" %d/%d", rData.rank or 0, rData.maxRank) or ""
            if isDeep then
                addData(string.format("  [%s%s — %d known, %s]: %s", pName, skillStr, rData.count or 0, dt, table.concat(rData.list or {}, ", ")))
            else
                addData(string.format("  [%s%s — %d known, %s]", pName, skillStr, rData.count or 0, dt))
            end
        end
    elseif incKnownRec and isDeep then
        addData("")
        addData("CACHED KNOWN RECIPES: Not scanned yet (open a profession window once to cache learned recipes).")
    end
    if hasFPs then
        addData("")
        addData(string.format("CACHED FLIGHT PATHS (%d discovered, updated %s): %s",
            #fpList, snap.flightPathsUpdated and snap.flightPathsUpdated:sub(1, 10) or "?", table.concat(fpList, " | ")))
    elseif incFlightP and isDeep then
        addData("")
        addData("CACHED FLIGHT PATHS: Not scanned yet (open a Flight Master once to cache discovered routes).")
    end
    if hasMail then
        addData("")
        local m = snap.mail
        local mParts = { string.format("%d/%d mail", m.count or 0, m.totalCount or m.count or 0) }
        if (m.copper or 0) > 0 then table.insert(mParts, "gold:" .. (m.moneyStr or FormatMoney(m.copper))) end
        if (m.codCount or 0) > 0 then table.insert(mParts, m.codCount .. " COD") end
        if m.items and #m.items > 0 then table.insert(mParts, "items: " .. table.concat(m.items, ", ")) end
        addData(string.format("CACHED MAILBOX (updated %s): %s", snap.mailUpdated or "?", table.concat(mParts, " | ")))
    elseif incMail and isDeep then
        addData("")
        if type(snap.mail) == "table" then
            addData(string.format("CACHED MAILBOX (updated %s): Empty", snap.mailUpdated or "?"))
        else
            addData("CACHED MAILBOX: Not scanned yet (open a mailbox once to cache pending gold/items).")
        end
    end
    if hasBank then
        addData("")
        local b = snap.bank
        if b.gear or b.recipes or b.special or b.mats or b.junkSummary then
            addData(string.format("CACHED BANK (updated %s):", snap.bankUpdated or "?"))
            if b.junkSummary then addData("  [Grey Trash]: " .. b.junkSummary) end
            if b.gear and #b.gear > 0 then
                addData("  [Gear]:")
                for _, g in ipairs(b.gear) do addData("    * " .. g) end
            end
            if b.recipes and #b.recipes > 0 then
                addData("  [Recipes & Books]:")
                for _, r in ipairs(b.recipes) do addData("    * " .. r) end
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
        local totalAccountCopper = (snap.copper or 0) + altCopper
        addData(string.format("ACCOUNT ALTS (Total Account Gold: %s): %s", FormatMoney(totalAccountCopper), table.concat(alts, " | ")))
    end

    if not includeCoach then
        return table.concat(dataLines, "\n")
    end

    -- Build Coach header strictly synced to included data blocks
    local promptLines = {}
    local function addPrompt(s) table.insert(promptLines, s) end

    addPrompt("ROLE: Act as a concrete, factual, scannable min-max coach for World of Warcraft: Forever (short bullets, specific zone/hub/quest names and level brackets—no fluff).")
    addPrompt("PLAYER INTENT / SPEC GOAL: " .. goalFull)
    addPrompt(isSv
        and "LANGUAGE: Answer strictly in Swedish (keep WoW item, quest, spell, profession, recipe, buff, talent, and zone names in English)."
        or "LANGUAGE: Answer in English.")
    addPrompt("RULES:")
    addPrompt("1. Search current web sources for WoW: Forever (e.g. Wowhead, Warcraft Tavern, Icy Veins, Method, Warperia, Mobalytics, classicwowforever.com) before advising. If you do NOT have live web search access, say so clearly at the top and warn before giving WoW: Forever-specific advice instead of guessing. Do NOT assume 2004 Vanilla, SoD, or Retail mechanics without verifying WoW: Forever specifics (40-quest cap, Reagent Bag, custom zones/dungeons, +5% kill-XP cooked food, Cozy Sleeping Bag 3-stack buff, profession Camping buffs, Craftsman's Writs, Waylaid Crates / Merchant's Favor, Legacy perks).")
    addPrompt("2. Respect PLAYER INTENT above (do not advise respeccing away from their chosen role if they picked 'Keep Current Spec' or a dungeon role). Treat exported data as ground truth for character state ([CAN LEARN], [LOCKED: ...], [ALREADY KNOWN], req:N, [FAILED], AT CAP!, STATS form); do NOT invent vendor/AH values (use exported vendor: tags) or ask for screenshots. Do NOT limit route advice to LOC or ACTIVE QUESTS—actively search for better zones, hubs, quest chains, and custom WoW: Forever content outside the log. If data is missing, say so explicitly or mark claims [unverified].")
    addPrompt("3. PROFESSIONS & RECIPES: Never advise learning, crafting, training, or using a recipe/rank/item unless the player's exported PROFESSIONS skill and CHAR level meet its requirement (or it is tagged [CAN LEARN]). WoW: Forever uses Apprentice (1-75), Journeyman (75-150), Expert (150-225), and Artisan (225-300) caps with profession-specific level, book, and quest unlocks—verify before advising. Only label a profession AT CAP or NEAR CAP if that tag is exported.")

    local extras = {}
    if hasSpells then
        local trainerNote = (not hasTrainer) and " (even if CACHED CLASS TRAINER is uncached or omitted)" or ""
        table.insert(extras, "cross-check TRAINED ACTIVE SPELLS against level " .. snap.level .. trainerNote .. " to flag skipped core spell ranks (and low-priority ranks worth skipping to save gold)")
    end
    if hasCompletedQ then
        table.insert(extras, "check RECENTLY COMPLETED QUESTS to avoid recommending already-cleared hubs or quests")
    end
    if hasCompletedDungeonQ then
        table.insert(extras, "check COMPLETED DUNGEON QUESTS so you do not recommend re-running completed one-and-done dungeon quests")
    end
    if hasTrainer then
        table.insert(extras, "review CACHED CLASS TRAINER unlearned spells/costs (noting any STALE level warning) to decide what to train vs skip")
    end
    if hasKnownRec then
        table.insert(extras, "use CACHED KNOWN RECIPES when matching bag/bank materials or deciding whether to keep/sell recipes")
    end
    if hasFPs then
        table.insert(extras, "use CACHED FLIGHT PATHS when estimating travel time and quest routing")
    end
    if hasMail then
        table.insert(extras, "include pending gold/items from CACHED MAILBOX in gold & bag cleanup")
    end
    if hasBank then
        table.insert(extras, "factor in CACHED BANK items to avoid duplicate purchases or suggest retrieving/depositing materials")
    end
    if hasAlts then
        table.insert(extras, "note useful ACCOUNT ALTS synergies (profession cooldowns/materials or Total Account Gold support)")
    end

    local goldGoal = "level 40 Apprentice Riding (100g base / 90g Honored; first mount free) & core training"
    if snap.level >= 60 then
        goldGoal = "endgame consumables, enchants, upgrades & alt funding"
    elseif snap.level >= 40 then
        goldGoal = "level 60 Journeyman Riding (1,000g base / 900g Honored; first epic mount free via An Epic Ride) & core training"
    end

    if mode == "gear" then
        addPrompt("4. FOCUS (Gear & Spec Audit): (a) Evaluate talent synergy & next 5 talent points for " .. goalFull .. ", (b) Compare EQUIPPED GEAR vs Equippable Gear in Bags slot-by-slot using the exported tooltip stats (if MainHand is Two-Hand, ignore empty OffHand), (c) Flag empty/lagging slots and the easiest Forever quest/dungeon/reputation upgrades near level " .. snap.level .. ".")
    elseif mode == "economy" then
        addPrompt("4. FOCUS (Bags & Gold Cleanup): (a) Give a clear action list for bag items (Turn-in / Auction House / Bank / Vendor / Keep) to fund " .. goldGoal .. " (note: Waylaid Crates require ANY ONE listed bundle, not all—report counts for each bundle option; never sell profession tools like Skinning Knife held in bags), (b) Respect [CAN LEARN] / [LOCKED: ...] / [ALREADY KNOWN] on recipes, (c) Check bag & Reagent Bag upgrade priority (only suggest equipping a bag if it has more slots than the smallest bag in BAGS (bags: ...)) and flag profession bottlenecks/caps relative to level " .. snap.level .. ".")
    else
        local ridingNote = (snap.level < 60) and ("target: " .. goldGoal .. "; ") or ""
        addPrompt("4. FOCUS (Session Briefing): Deliver 4 actionable sections: (1) Next Move & Route Options (next 1-3 levels; do NOT assume the player wants to stay in LOC): Compare (A) Best local / same-continent move, (B) Best zone or continent pivot (weighing fresh quest density & level brackets vs travel time via LOC, Hearth, CACHED FLIGHT PATHS, boats/zeppelins, and class travel spells such as Teleport: Moonglade / Astral Recall / portals), and (C) Dungeon batch (only when stacking quests once at mid-level). Trust exported {Turn-in: ...} lines on [COMPLETE] quests and verify via web search when absent—do NOT assume the quest-log header matches the turn-in zone. Pick one winner and end with a numbered Step 1 -> Step 2 -> Step 3 plan naming exact hubs, pickups, and turn-in order. (2) Missed Forever Multipliers (check ACTIVE BUFFS vs food/sleeping bag tooltips in bags, Camping & Legacy perks). (3) Gear Bottlenecks & Bag Swaps for " .. goalFull .. " (if MainHand is Two-Hand, ignore empty OffHand; only suggest equipping a bag if it has more slots than the smallest bag in BAGS (bags: ...); Waylaid Crates require ONE listed bundle, not all—report counts for each bundle option). (4) Gold & Profession Discipline (" .. ridingNote .. "respect recipe tags & AT CAP!/NEAR CAP flags; never sell profession tools like Skinning Knife held in bags).")
    end

    if #extras > 0 then
        addPrompt("5. EXTRA DATA CHECKS: Also " .. table.concat(extras, "; ") .. ".")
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
    local pasteHint = coachOn
        and "Press Ctrl+C & paste into an AI chat with web search enabled."
        or "Highlighted & ready: press Ctrl+C to copy raw data."
    uiFrame.statusText:SetText(string.format("%d chars (~%d tokens) — %s", chars, estTokens, pasteHint))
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

frame:SetScript("OnEvent", function(_, event, arg1)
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
    elseif event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_LIST_UPDATE" then
        if not recipeSavePending then
            if C_Timer and C_Timer.After then
                recipeSavePending = true
                C_Timer.After(0.4, function()
                    recipeSavePending = false
                    CacheKnownRecipes()
                end)
            else
                CacheKnownRecipes()
            end
        end
    elseif event == "TAXIMAP_OPENED" then
        local ok, added, total = CacheFlightPaths()
        if ok and added and added > 0 then
            print(string.format("|cff00ff88WarTable:|r Cached %d new flight path(s) (%d total).", added, total))
        end
    elseif event == "TRAINER_SHOW" then
        trainerOpen = true
        trainerAnnounced = false
        local ok, avail, unavail, total = CacheTrainerSpells()
        if ok then
            trainerAnnounced = true
            print(string.format("|cff00ff88WarTable:|r Class trainer cached (%d available, %d unavailable / %d services).", avail or 0, unavail or 0, total or 0))
        end
    elseif event == "TRAINER_UPDATE" then
        if not trainerSavePending then
            if C_Timer and C_Timer.After then
                trainerSavePending = true
                C_Timer.After(0.3, function()
                    trainerSavePending = false
                    if trainerOpen then
                        local ok, avail, unavail, total = CacheTrainerSpells()
                        if ok and not trainerAnnounced then
                            trainerAnnounced = true
                            print(string.format("|cff00ff88WarTable:|r Class trainer cached (%d available, %d unavailable / %d services).", avail or 0, unavail or 0, total or 0))
                        end
                    end
                end)
            else
                local ok, avail, unavail, total = CacheTrainerSpells()
                if ok and not trainerAnnounced then
                    trainerAnnounced = true
                    print(string.format("|cff00ff88WarTable:|r Class trainer cached (%d available, %d unavailable / %d services).", avail or 0, unavail or 0, total or 0))
                end
            end
        end
    elseif event == "TRAINER_CLOSED" then
        trainerOpen = false
        trainerAnnounced = false
    elseif event == "MAIL_SHOW" or event == "MAIL_INBOX_UPDATE" then
        mailOpen = true
        if not mailSavePending then
            if C_Timer and C_Timer.After then
                mailSavePending = true
                C_Timer.After(0.5, function()
                    mailSavePending = false
                    if mailOpen then
                        CacheMailInbox()
                    end
                end)
            else
                CacheMailInbox()
            end
        end
    elseif event == "MAIL_CLOSED" then
        mailOpen = false
    elseif event == "QUEST_TURNED_IN" then
        RecordCompletedQuest(arg1)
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
        print("  /wartable — Toggle the export window (paste into an AI chat with web search enabled)")
        print("  /wartable save — Save a full snapshot to WarTableDB")
        print("  /wartable reset — Re-center the export window")
        print("  /wartable help — Show this help message")
    else
        ToggleWarTableUI()
    end
end
