-- Place at top of file
local HAS_XP3 = false

-- Localized Lua 5.0 stdlib & WoW APIs for hot-path performance
local strfind   = string.find
local strgfind  = string.gfind
local strgsub   = string.gsub
local strsub    = string.sub
local strlen    = string.len
local strlower  = string.lower
local strupper  = string.upper
local strfmt    = string.format
local tinsert   = table.insert
local tconcat   = table.concat
local tgetn     = table.getn
local twipe     = table.wipe -- ClassicAPI native C++ table.wipe fast-path (nil on stock 1.12)
local mceil     = math.ceil
local _getglobal = getglobal
local _tonumber  = tonumber
local _tostring  = tostring
local _GetTime   = GetTime
local _GetRaidRosterInfo = GetRaidRosterInfo

-- Event-driven O(1) lookup indices (separated so 40-packet XY_SYNC never causes O(N^2) rebuilds)
local xyByPlayer      = {}
local xyByItemId      = {}
local xyByItemName    = {}
local xyPlayerDirty   = true
local xyItemIdDirty   = true

local function XyTracker_MarkIndexDirty()
    xyPlayerDirty = true
    xyItemIdDirty = true
end

local function XyTracker_MarkItemIdDirty()
    xyItemIdDirty = true
end

local function XyTracker_EnsurePlayerIndex()
    if not xyPlayerDirty then return end
    xyPlayerDirty = false
    if twipe then twipe(xyByPlayer) else xyByPlayer = {} end
    if not XyArray then return end
    local n = tgetn(XyArray)
    for i = 1, n do
        local info = XyArray[i]
        if info and info["name"] then
            xyByPlayer[info["name"]] = info
        end
    end
end

local function IndexItemNameKey(rawName, info, seenNames)
    if not rawName or rawName == "" then return end
    local k = strlower(rawName)
    if k == "" then return end
    if not seenNames[k] then
        seenNames[k] = true
        local list = xyByItemName[k]
        if not list then
            list = {}
            xyByItemName[k] = list
        end
        tinsert(list, info)
    end
end

local function XyTracker_EnsureIndex()
    XyTracker_EnsurePlayerIndex()
    if not xyItemIdDirty then return end
    xyItemIdDirty = false
    if twipe then twipe(xyByItemId) else xyByItemId = {} end
    if twipe then twipe(xyByItemName) else xyByItemName = {} end
    if not XyArray then return end
    local n = tgetn(XyArray)
    for i = 1, n do
        local info = XyArray[i]
        if info and info["name"] then
            local xy = info["xy"]
            if xy and xy ~= "" and xy ~= "---NOSR---" then
                local seenNames = {}
                if strfind(xy, "|Hitem:", 1, true) then
                    local seenIds = nil
                    for srID in strgfind(xy, "|Hitem:(%d+):") do
                        if not seenIds or not seenIds[srID] then
                            if not seenIds then seenIds = {} end
                            seenIds[srID] = true
                            local list = xyByItemId[srID]
                            if not list then
                                list = {}
                                xyByItemId[srID] = list
                            end
                            tinsert(list, info)
                        end
                    end
                    for linkName in strgfind(xy, "|h%[(.-)%]|h") do
                        IndexItemNameKey(linkName, info, seenNames)
                    end
                else
                    local hasBracket = false
                    for plainName in strgfind(xy, "%[(.-)%]") do
                        hasBracket = true
                        IndexItemNameKey(plainName, info, seenNames)
                        if WoWTranslate_LookupSync then
                            local tr = WoWTranslate_LookupSync(plainName, "en")
                            if tr and tr ~= "" and tr ~= plainName then
                                IndexItemNameKey(tr, info, seenNames)
                            end
                        end
                    end
                    if not hasBracket then
                        local trimmed = strgsub(strgsub(xy, "^%s+", ""), "%s+$", "")
                        IndexItemNameKey(trimmed, info, seenNames)
                        if WoWTranslate_LookupSync then
                            local tr = WoWTranslate_LookupSync(trimmed, "en")
                            if tr and tr ~= "" and tr ~= trimmed then
                                IndexItemNameKey(tr, info, seenNames)
                            end
                        end
                    end
                end
            end
        end
    end
end

function XyTracker_NotifyTaskbar()
    if HAS_XP3 then
        pcall(UnitXP, "notify", "taskbarIcon")
        -- UnitXP SP3 v94: plays Windows system chime only when WoW is in the background
        pcall(UnitXP, "notify", "systemSound", "SystemAsterisk")
    elseif type(FlashClientIcon) == "function" then
        pcall(FlashClientIcon, true)
    end
end

function XyTracker_CopyToClipboard(text, label)
    if not text or text == "" then return false end
    local ok, res = pcall(UnitXP, "CNLocale", "copy", text)
    if ok and res == "ok" then
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Copied " .. (label or "text") .. " to clipboard.")
        return true
    end
    if XyExportEdit and XyExportFrame and XyExportFrame:IsVisible() then
        XyExportEdit:SetFocus()
        XyExportEdit:HighlightText()
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Text highlighted — press Ctrl+C to copy.")
    else
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Clipboard copy requires CNLocale.dll.")
    end
    return false
end

function XyTracker_SaveExportToFile()
    local edit = _getglobal("XyExportEdit")
    local text = edit and edit:GetText() or ""
    if text == "" then
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Nothing to save.")
        return
    end
    local filename = "XyTracker_" .. date("%Y%m%d_%H%M%S") .. ".txt"
    if type(WriteCustomFile) == "function" then
        WriteCustomFile(filename, text)
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Saved to CustomData\\" .. filename)
    elseif type(ExportFile) == "function" then
        ExportFile(filename, text)
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Saved to imports\\" .. filename)
    elseif type(WriteFile) == "function" then
        WriteFile(filename, "w", text)
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Saved " .. filename)
    else
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: File export requires Nampower, SuperWoW, or VanillaHelpers.")
    end
end

function XyButton_UpdatePosition()
    if XyButtonFrame then
        local angle = (XyTrackerOptions and XyTrackerOptions.minimapAngle) or 200
        XyButtonFrame:ClearAllPoints()
        XyButtonFrame:SetPoint(
            "TOPLEFT", "Minimap", "TOPLEFT",
            54 - (78 * cos(angle)),
            (78 * sin(angle)) - 55
        );
    end
end

function XyButton_OnDragUpdate()
    if not Minimap or not XyButtonFrame then return end
    local mx, my = Minimap:GetCenter()
    local cx, cy = GetCursorPosition()
    local scale = UIParent:GetEffectiveScale()
    cx, cy = cx / scale, cy / scale
    local angle = math.deg(math.atan2(cy - my, mx - cx))
    if not XyTrackerOptions then XyTrackerOptions = {} end
    XyTrackerOptions.minimapAngle = angle
    XyButton_UpdatePosition()
end

-- Plugin constants and global variables
local XyInProgress, NewDKP, IsLeader, Xys, NoXyList, curItem, rollEndTime, rollData, isRolling, LeaderName
local WasInRaid  -- tracks whether we were in a raid last time we checked (locale-independent join/leave detection)
local XyItemCount = {}  -- Tracks SR count per item
XY_BUTTON_HEIGHT = 25;
Xy_SortOptions = { ["method"] = "", ["itemway"] = "" };
UnitPopupButtons["GET_XY"]    = { text = "Look up SR", dist = 0 };
UnitPopupButtons["ADD_DKP"]   = { text = "+DKP", dist = 0, nested = 1 };
UnitPopupButtons["Minus_DKP"] = { text = "-DKP", dist = 0, nested = 1 };

-- DKP submenu buttons
UnitPopupButtons["ADD_DKP_1"]   = { text = "+1dkp", dist = 0 };
UnitPopupButtons["ADD_DKP_2"]   = { text = "+2dkp", dist = 0 };
UnitPopupButtons["ADD_DKP_3"]   = { text = "+3dkp", dist = 0 };
UnitPopupButtons["ADD_DKP_4"]   = { text = "+4dkp", dist = 0 };
UnitPopupButtons["MINUS_DKP_1"] = { text = "-1dkp", dist = 0 };
UnitPopupButtons["MINUS_DKP_2"] = { text = "-2dkp", dist = 0 };
UnitPopupButtons["MINUS_DKP_3"] = { text = "-3dkp", dist = 0 };
UnitPopupButtons["MINUS_DKP_4"] = { text = "-4dkp", dist = 0 };

NewDKP = false

-- Declaration variable
local playerDeclaration = ""

-- Open the declaration editor window
function XyTracker_OnDeclarationButtonClick()
    local declarationWindow  = getglobal("XyTrackerDeclarationFrame")
    local declarationEditBox = getglobal("XyTrackerDeclarationLargeEditBox")

    -- Load saved declaration, prefer XyTrackerOptions value
    if XyTrackerOptions and XyTrackerOptions.Declaration and XyTrackerOptions.Declaration ~= "" then
        declarationEditBox:SetText(XyTrackerOptions.Declaration)
    elseif playerDeclaration and playerDeclaration ~= "" then
        declarationEditBox:SetText(playerDeclaration)
    else
        declarationEditBox:SetText("")
    end

    declarationEditBox:SetFocus()
    declarationWindow:Show()
    DEFAULT_CHAT_FRAME:AddMessage("Declaration window opened")
end

-- Save the declaration text
function XyTracker_SaveDeclaration()
    local declarationEditBox = getglobal("XyTrackerDeclarationLargeEditBox")
    local declarationWindow  = getglobal("XyTrackerDeclarationFrame")
    local newDeclaration = declarationEditBox:GetText()

    playerDeclaration = newDeclaration

    if not XyTrackerOptions then XyTrackerOptions = {} end
    XyTrackerOptions.Declaration = newDeclaration

    if newDeclaration and newDeclaration ~= "" then
        DEFAULT_CHAT_FRAME:AddMessage("Declaration saved: " .. newDeclaration)
    end
    DEFAULT_CHAT_FRAME:AddMessage("Declaration saved to playerDeclaration and XyTrackerOptions.Declaration")
    declarationWindow:Hide()
end

-- Announce the declaration to raid warning channel, line by line
function XyTracker_OnAnnounceDeclarationButtonClick()
    local declarationText = playerDeclaration

    if declarationText and declarationText ~= "" then
        local lineCount  = 0
        local startPos   = 1
        local textLength = string.len(declarationText)

        while startPos <= textLength do
            local endPos = string.find(declarationText, "\n", startPos)
            if not endPos then endPos = textLength + 1 end

            local line = string.sub(declarationText, startPos, endPos - 1)
            if line and line ~= "" then
                lineCount = lineCount + 1
                if lineCount == 1 then
                    SendChatMessage("[Raid Declaration] " .. line, "RAID_WARNING", nil, nil)
                else
                    SendChatMessage(line, "RAID_WARNING", nil, nil)
                end
            end
            startPos = endPos + 1
        end
    else
        DEFAULT_CHAT_FRAME:AddMessage("No declaration set. Please write one first.")
    end
end

local curItemId = nil

local function XyTracker_IsPlayerSRForCurrentRoll(playerName)
    if not curItemId or not playerName or playerName == "" then return false end
    XyTracker_EnsureIndex()
    local info = xyByPlayer[playerName]
    if not info or not info["xy"] or info["xy"] == "" or info["xy"] == "---NOSR---" then
        return false
    end
    return strfind(info["xy"], "|Hitem:" .. curItemId .. ":", 1, true) ~= nil
end

-- Roll monitor feature
function RollStart()
    rollData    = {}
    isRolling   = true
    local duration = tonumber(XyTrackerOptions and XyTrackerOptions.rollTime) or 60
    if duration <= 0 then duration = 60 end
    rollEndTime = GetTime() + duration
    local itemLabel = curItem or "Item"
    SendChatMessage(itemLabel .. " roll started, ends in " .. duration .. " seconds", "RAID", nil, nil)
    if XyTracker_EnsureOnUpdate then XyTracker_EnsureOnUpdate() end
end

function RollEnd()
    rollEndTime = GetTime()
    isRolling   = false
    local itemLabel = curItem or "Item"
    local titleFrame = getglobal("RollMonitorFrameTitle")
    if titleFrame then
        titleFrame:SetText("Roll Monitor: " .. itemLabel)
    end
    if rollData and getn(rollData) > 0 then
        for i = 1, getn(rollData) do
            rollData[i]._hasSR = XyTracker_IsPlayerSRForCurrentRoll(rollData[i]["name"])
        end
        if getn(rollData) > 1 then
            table.sort(rollData, Xy_CompareRolls)
        end
        local winner = rollData[1]
        local tag = winner._hasSR and "[SR Winner]" or "[Open Roll Winner]"
        SendChatMessage(itemLabel .. " " .. tag .. " " .. winner["name"] .. " rolled [" .. winner["roll"] .. "]", "RAID", nil, nil)
    else
        SendChatMessage(itemLabel .. " No one rolled.", "RAID", nil, nil)
    end
    XyTracker_NotifyTaskbar()
end

function RollMonitor_Clear()
    rollData = {}
    RollMonitor_UpdateList()
    getglobal("RollMonitorFrame"):Hide();
end

-- Stores per-player raid chat messages (used for auto-deduct)
local raidMessages = {}

-- Checkbox callbacks
function autoMin_OnClick()        XyTrackerOptions.autoMinDkp      = this:GetChecked() end
function greenMode_OnClick()      XyTrackerOptions.greenModeEnabled = this:GetChecked() end
function blueMode_OnClick()       XyTrackerOptions.blueModeEnabled  = this:GetChecked() end
function purpleMode_OnClick()     XyTrackerOptions.purpleModeEnabled = this:GetChecked() end
function autoClearOnLeave_OnClick() XyTrackerOptions.autoClearOnLeave = this:GetChecked() end

function autoMode_OnClick()
    XyTrackerOptions.XyOnlyMode = this:GetChecked() and 1 or 0
end

function autoAnnounce_OnClick()
    XyTrackerOptions.AutoAnnounce = this:GetChecked() and true or false
end

function translateItems_OnClick()
    XyTrackerOptions.translateItems = this:GetChecked() and true or false
    XyTracker_UpdateList()
    if RollMonitorFrame and RollMonitorFrame:IsVisible() then
        RollMonitor_UpdateList()
    end
end

-- Hoisted replacement helpers (zero per-row closure allocations)
local function XyReplaceItemLinkFallback(prefix, idStr, name, suffix)
    local enDB = WoWTranslate_ItemEN
    local zhDB = WoWTranslate_ItemZH
    local idNum = _tonumber(idStr)
    local enName = (WoWTranslate_GetItemName and idNum and WoWTranslate_GetItemName(idNum))
        or (enDB and idNum and enDB[idNum])
        or (zhDB and zhDB[name])
    if enName and enName ~= "" then
        return prefix .. enName .. suffix
    end
    return prefix .. name .. suffix
end

local function XyReplacePlainBracketFallback(name)
    local zhDB = WoWTranslate_ItemZH
    local enName = zhDB and zhDB[name]
    if enName and enName ~= "" then
        return "[" .. enName .. "]"
    end
    return "[" .. name .. "]"
end

local function XyAddInlineItemIcon(fullLink, idStr)
    local icon = C_Item.GetItemIconByID(_tonumber(idStr))
    if icon and icon ~= "" then
        return "|T" .. icon .. ":14:14|t" .. fullLink
    end
    return fullLink
end

-- Bounded session cache + in-flight tracker for async white-text SR translations via WoWTranslate Hub v3
local xyTextTransCache = {}
local xyTextTransCount = 0
local xyTextInFlight   = {}
local XY_TEXT_CACHE_MAX = 200
local _strbyte = string.byte

local function HasNonAsciiOutsideLinks(str)
    if not str or str == "" then return false end
    local clean = str
    if strfind(clean, "|H", 1, true) then
        clean = strgsub(clean, "|c%x%x%x%x%x%x%x%x|H[^|]+|h%[.-%]|h|r", "")
        clean = strgsub(clean, "|H[^|]+|h%[.-%]|h", "")
    end
    local n = strlen(clean)
    for i = 1, n do
        if _strbyte(clean, i) >= 128 then
            return true
        end
    end
    return false
end

local function SetXyTextCache(raw, translated)
    if xyTextTransCache[raw] == nil then
        if xyTextTransCount >= XY_TEXT_CACHE_MAX then
            xyTextTransCache = {}
            xyTextTransCount = 0
        end
        xyTextTransCount = xyTextTransCount + 1
    end
    xyTextTransCache[raw] = translated
end

-- Translate item links AND plain white-text SRs to English using WoWTranslate Hub v3
-- (when enabled). Preserves underlying |Hitem:...|h links so tooltips and IDs work,
-- and asynchronously translates white-text CJK SRs that are not in ItemZH/Glossary.
function XyTracker_TranslateXyString(xy)
    if not xy or xy == "" or xy == "---NOSR---" then return xy end
    if not (XyTrackerOptions and XyTrackerOptions.translateItems) then return xy end

    local cached = xyTextTransCache[xy]
    if cached then return cached end

    local out = xy
    -- 1. Hub v3 sync pass: ItemEN (links) + ItemZH + Glossary abbreviations (e.g. 龙牙/奈泪)
    if type(WoWTranslate_TranslateItemLinks) == "function" then
        out = WoWTranslate_TranslateItemLinks(xy, "en")
    elseif WoWTranslate_ItemEN or WoWTranslate_ItemZH then
        if strfind(xy, "|Hitem:", 1, true) then
            out = strgsub(xy, "(|Hitem:(%d+):[^|]*|h%[)([^%]]+)(%]|h)", XyReplaceItemLinkFallback)
        else
            out = strgsub(xy, "%[([^%]]+)%]", XyReplacePlainBracketFallback)
        end
    end

    -- 2. Async Hub v3 fallback for white-text CJK SRs not covered by ItemZH / Glossary
    if HasNonAsciiOutsideLinks(out) and type(WoWTranslate_ResolveOrQueue) == "function" then
        local _, _, innerBracket = strfind(out, "^%[(.-)%]$")
        local queryText = (innerBracket and innerBracket ~= "" and not strfind(innerBracket, "[", 1, true)) and innerBracket or out
        local wrapBrackets = (queryText ~= out)

        if not xyTextInFlight[xy] then
            local rawKey = xy
            local syncText, status = WoWTranslate_ResolveOrQueue(queryText, function(translated)
                xyTextInFlight[rawKey] = nil
                if translated and translated ~= "" then
                    local finalText = wrapBrackets and ("[" .. translated .. "]") or translated
                    SetXyTextCache(rawKey, finalText)
                    XyTracker_ScheduleListUpdate()
                    if RollMonitorFrame and RollMonitorFrame:IsVisible() then
                        RollMonitor_UpdateList()
                    end
                end
            end, "LOW", "XyTracker", "en")

            if syncText and syncText ~= "" then
                local finalText = wrapBrackets and ("[" .. syncText .. "]") or syncText
                SetXyTextCache(rawKey, finalText)
                return finalText
            elseif status == "queued" or status == "dedup_attached" then
                xyTextInFlight[rawKey] = true
            end
        end
    end

    return out
end

-- Format SR string for UI display (optional EN translation + ClassicAPI inline item icons)
function XyTracker_FormatDisplayXy(xy)
    local text = XyTracker_TranslateXyString(xy)
    if not text or text == "" or text == "---NOSR---" then return text end
    if CLASSIC_API_VERSION and C_Item and C_Item.GetItemIconByID and strfind(text, "|Hitem:", 1, true) then
        text = strgsub(text, "(|c%x+|Hitem:(%d+):.-|h%[.-%]|h|r)", XyAddInlineItemIcon)
    end
    return text
end

-- Load default DKP value into the input box
function printDefaultDKP()
    getglobal("allDKPFrameTXT"):SetText(DefaultDKP);
end

-- Apply a new default DKP to all members
function NEWDefaultDKP()
    DefaultDKP = getglobal("allDKPFrameTXT"):GetNumber();
    NewDKP     = true
    XyTracker_OnRefreshButtonClick()
    XyTracker_UpdateList()
    SendChatMessage("Info: All members defaulted to " .. DefaultDKP .. " DKP", "RAID", this.language, nil)
end

-- Check if list l contains value v
function contain(v, l)
    if not l then return false end
    local n = getn(l)
    if n > 0 then
        for i = 1, n do
            if v == l[i] then return true end
        end
    end
    return false
end

-- Strip color codes, spaces, lowercase — used for item name matching
function safeCleanString(str)
    if not str or type(str) ~= "string" then return "" end
    local s = string.gsub(str, "|c%x%x%x%x%x%x%x%x", "")
    s = string.gsub(s, "|r", "")
    s = string.gsub(s, "%s+", "")
    s = string.lower(s)
    return s
end

-- Mark a specific item as completed in a player's SR string (itemID-first for mixed EN/CN raids)
function MarkItemAsCompleted(originalWish, completedItemName, completedItemId)
    if not originalWish or type(originalWish) ~= "string" then
        return originalWish
    end
    local completedIdStr = completedItemId and _tostring(completedItemId) or nil
    local cleanedCompleted = (completedItemName and type(completedItemName) == "string") and safeCleanString(completedItemName) or ""
    if not completedIdStr and cleanedCompleted == "" then
        return originalWish
    end

    local foundMatch     = false
    local remainingItems = {}

    -- Handle item link format: |Hitem:...|h[Name]|h
    if strfind(originalWish, "|Hitem:", 1, true) then
        local linkPattern = "|c%x%x%x%x%x%x%x%x|Hitem:.-|h%[.-%]|h|r"
        local namePattern = "|h%[(.-)%]|h"
        local startPos    = 1

        while true do
            local s, e = strfind(originalWish, linkPattern, startPos)
            if not s then
                s, e = strfind(originalWish, "|Hitem:.-|h%[.-%]|h", startPos)
                if not s then break end
            end
            local link = strsub(originalWish, s, e)
            local isMatch = false
            if completedIdStr then
                local _, _, linkId = strfind(link, "|Hitem:(%d+):")
                if linkId and linkId == completedIdStr then
                    isMatch = true
                end
            end
            if not isMatch and cleanedCompleted ~= "" then
                local _, _, itemName = strfind(link, namePattern)
                if itemName then
                    local cleanName = safeCleanString(itemName)
                    if cleanName == cleanedCompleted or
                       strfind(cleanName, cleanedCompleted, 1, true) or
                       strfind(cleanedCompleted, cleanName, 1, true) then
                        isMatch = true
                    end
                end
            end
            if isMatch then
                foundMatch = true
            else
                tinsert(remainingItems, link)
            end
            startPos = e + 1
        end

        if foundMatch then
            if tgetn(remainingItems) > 0 then
                return "|cFF00FFFFPartial SR Done|r" .. tconcat(remainingItems)
            else
                return "|cFF00FFFFAll SR Done|r"
            end
        end
    elseif cleanedCompleted ~= "" then
        -- Handle plain [Item1][Item2] format
        if strfind(originalWish, "%[(.-)%]") then
            for item in strgfind(originalWish, "%[(.-)%]") do
                if item and item ~= "" then
                    local cleanName = safeCleanString(item)
                    if cleanName == cleanedCompleted or
                       strfind(cleanName, cleanedCompleted, 1, true) or
                       strfind(cleanedCompleted, cleanName, 1, true) then
                        foundMatch = true
                    else
                        tinsert(remainingItems, "[" .. item .. "]")
                    end
                end
            end
            if foundMatch then
                if tgetn(remainingItems) > 0 then
                    return "|cFF00FFFFPartial SR Done|r" .. tconcat(remainingItems)
                else
                    return "|cFF00FFFFAll SR Done|r"
                end
            end
        end
    end

    return originalWish
end

-- (Deprecated — kept to avoid errors if called elsewhere)
--[[
function RemoveItemFromXy(xyString, itemId, isComplete)
    if not xyString or xyString == "" or xyString == "---NOSR---" then return xyString end
    if xyString == "|cFF00FFFFAll SR Done|r" then return xyString end
    local pattern = "|Hitem:" .. itemId .. ":.-|h%[.-%]|h"
    local newXy = string.gsub(xyString, pattern, "")
    newXy = string.gsub(newXy, "%s+", " ")
    newXy = string.gsub(newXy, "^%s*(.-)%s*$", "%1")
    if newXy == "" then
        return "|cFF00FFFFAll SR Done|r"
    else
        return isComplete and ("|cFF00FFFFPartial SR Done|r " .. newXy) or newXy
    end
end
--]]

-- Addon initialization
local function XyTracker_InitDefaults()
    if not XyTrackerOptions then XyTrackerOptions = {} end
    if XyTrackerOptions.AutoAnnounce == nil then XyTrackerOptions.AutoAnnounce = false end
    if XyTrackerOptions.greenModeEnabled == nil then XyTrackerOptions.greenModeEnabled = false end
    if XyTrackerOptions.blueModeEnabled == nil then XyTrackerOptions.blueModeEnabled = false end
    if XyTrackerOptions.purpleModeEnabled == nil then XyTrackerOptions.purpleModeEnabled = true end
    if XyTrackerOptions.XyOnlyMode == nil then XyTrackerOptions.XyOnlyMode = 0 end
    if XyTrackerOptions.rollTime == nil then XyTrackerOptions.rollTime = 60 end
    if XyTrackerOptions.autoMinDkp == nil then XyTrackerOptions.autoMinDkp = false end
    if XyTrackerOptions.autoClearOnLeave == nil then XyTrackerOptions.autoClearOnLeave = true end
    if XyTrackerOptions.translateItems == nil then XyTrackerOptions.translateItems = false end
    if XyTrackerOptions.maxSr == nil then XyTrackerOptions.maxSr = 4 end

    if XyArray == nil then XyArray = {} end
    if DefaultDKP == nil then DefaultDKP = 4 end

    if XyTrackerOptions.Declaration and XyTrackerOptions.Declaration ~= "" then
        playerDeclaration = XyTrackerOptions.Declaration
    elseif XyTrackerDeclaration and XyTrackerDeclaration ~= "" then
        playerDeclaration = XyTrackerDeclaration
    else
        playerDeclaration = " "
        XyTrackerOptions.Declaration = playerDeclaration
    end
end

local pendingListUpdate = false
local listUpdateElapsed = 0
local lastRollDisplaySec = -1
local cachedRollFrame = nil
local cachedRollTitle = nil

local function XyTracker_OnUpdateHandler()
    local elapsed = arg1 or 0
    if isRolling and rollEndTime then
        local rem = rollEndTime - _GetTime()
        if rem <= 0 then
            lastRollDisplaySec = -1
            RollEnd()
        else
            local sec = mceil(rem)
            if sec ~= lastRollDisplaySec then
                lastRollDisplaySec = sec
                if not cachedRollFrame then cachedRollFrame = _getglobal("RollMonitorFrame") end
                if not cachedRollTitle then cachedRollTitle = _getglobal("RollMonitorFrameTitle") end
                if cachedRollFrame and cachedRollFrame:IsVisible() and cachedRollTitle then
                    cachedRollTitle:SetText("Roll Monitor: " .. (curItem or "Item") .. " (" .. sec .. "s)")
                end
            end
        end
    else
        lastRollDisplaySec = -1
    end
    if pendingListUpdate then
        listUpdateElapsed = listUpdateElapsed + elapsed
        if listUpdateElapsed >= 0.15 then
            pendingListUpdate = false
            listUpdateElapsed = 0
            XyTracker_UpdateList()
        end
    end
    if not isRolling and not pendingListUpdate then
        this:SetScript("OnUpdate", nil)
    end
end

function XyTracker_EnsureOnUpdate()
    if XyTrackerFrame and not XyTrackerFrame:GetScript("OnUpdate") then
        XyTrackerFrame:SetScript("OnUpdate", XyTracker_OnUpdateHandler)
    end
end

function XyTracker_ScheduleListUpdate()
    pendingListUpdate = true
    listUpdateElapsed = 0
    XyTracker_EnsureOnUpdate()
end

function XyTracker_OnLoad()
    LeaderName = ""  -- Initialize SR manager name

    this:RegisterEvent("VARIABLES_LOADED")
    this:RegisterEvent("PLAYER_LOGIN")

    -- Add SR/DKP options to the party right-click menu
    if UnitPopupMenus["PARTY"] then
        if not contain("GET_XY",    UnitPopupMenus["PARTY"]) then table.insert(UnitPopupMenus["PARTY"], "GET_XY")    end
        if not contain("ADD_DKP",   UnitPopupMenus["PARTY"]) then table.insert(UnitPopupMenus["PARTY"], "ADD_DKP")   end
        if not contain("Minus_DKP", UnitPopupMenus["PARTY"]) then table.insert(UnitPopupMenus["PARTY"], "Minus_DKP") end
    end

    -- Add SR/DKP options to the raid right-click menu
    if UnitPopupMenus["RAID"] then
        if not contain("GET_XY",    UnitPopupMenus["RAID"]) then table.insert(UnitPopupMenus["RAID"], "GET_XY")    end
        if not contain("ADD_DKP",   UnitPopupMenus["RAID"]) then table.insert(UnitPopupMenus["RAID"], "ADD_DKP")   end
        if not contain("Minus_DKP", UnitPopupMenus["RAID"]) then table.insert(UnitPopupMenus["RAID"], "Minus_DKP") end
    end

    -- Slash commands
    SlashCmdList["XYTRACKER"] = XyTracker_OnSlashCommand
    SLASH_XYTRACKER1 = "/xyt"
    SLASH_XYTRACKER2 = "/Xytrack"

    -- Register events
    this:RegisterEvent("CHAT_MSG_SYSTEM")
    this:RegisterEvent("CHAT_MSG_PARTY")
    this:RegisterEvent("CHAT_MSG_RAID")
    this:RegisterEvent("CHAT_MSG_RAID_LEADER")
    this:RegisterEvent("CHAT_MSG_RAID_WARNING")
    this:RegisterEvent("CHAT_MSG_ADDON")
    this:RegisterEvent("CHAT_MSG_WHISPER")
    this:RegisterEvent("CHAT_MSG_LOOT")
    this:RegisterEvent("LOOT_OPENED")
    this:RegisterEvent("RAID_ROSTER_UPDATE")
    this:RegisterForDrag("LeftButton");

    -- Frame style
    this:SetBackdropColor(TOOLTIP_DEFAULT_BACKGROUND_COLOR.r, TOOLTIP_DEFAULT_BACKGROUND_COLOR.g, TOOLTIP_DEFAULT_BACKGROUND_COLOR.b);
    this:SetBackdropBorderColor(RED_FONT_COLOR.r, RED_FONT_COLOR.g, RED_FONT_COLOR.b);

    -- Hook unit popup
    ori_unitpopup1  = UnitPopup_OnClick;
    UnitPopup_OnClick = ple_unitpopup1;

    XyInProgress = false
    NoXyList     = ""
    Xys          = 0
    WasInRaid    = false

    -- Register DKP submenus
    if not UnitPopupMenus["ADD_DKP"] then
        UnitPopupMenus["ADD_DKP"] = { "ADD_DKP_1", "ADD_DKP_2", "ADD_DKP_3", "ADD_DKP_4" };
    end
    if not UnitPopupMenus["Minus_DKP"] then
        UnitPopupMenus["Minus_DKP"] = { "MINUS_DKP_1", "MINUS_DKP_2", "MINUS_DKP_3", "MINUS_DKP_4" };
    end
end

function XYT_InitDropDown()
    XTY_ORGGROUPLOOTDROPDOWN();
    if UIDROPDOWNMENU_MENU_LEVEL == 1 then
        UIDropDownMenu_AddButton { text = "SR Addon Enhanced", notCheckable = 1, isTitle = 1 }
        UIDropDownMenu_AddButton { text = "Bid",  func = xytShowDKP }
        UIDropDownMenu_AddButton { text = "Roll", func = xytRoll    }
    end
end

function xytShowDKP()
    local item = ITEM_QUALITY_COLORS[LootFrame.selectedQuality].hex .. LootFrame.selectedItemName .. FONT_COLOR_CODE_CLOSE;
    SendChatMessage(item .. " Bid if needed", "RAID", this.language, nil)
end

function xytRoll()
    local slot = LootFrame and LootFrame.selectedSlot
    local slotLink = slot and GetLootSlotLink(slot)
    local _, _, idStr = slotLink and strfind(slotLink, "|Hitem:(%d+):")
    curItemId = idStr
    curItem = ITEM_QUALITY_COLORS[LootFrame.selectedQuality].hex .. LootFrame.selectedItemName .. FONT_COLOR_CODE_CLOSE;
    getglobal("RollMonitorFrameTitle"):SetText("Roll Monitor: " .. curItem);
    getglobal("xytRollTime"):SetText(XyTrackerOptions.rollTime);
    getglobal("RollMonitorFrame"):Show();
end

local function XyTracker_RemovePopupItem(menu, value)
    if not menu then return end
    for i = tgetn(menu), 1, -1 do
        if menu[i] == value then
            table.remove(menu, i)
        end
    end
end

function XyTracker_UpdatePopupMenus()
    local menus = { UnitPopupMenus["PARTY"], UnitPopupMenus["RAID"] }
    for i = 1, tgetn(menus) do
        local m = menus[i]
        if m then
            if IsLeader then
                if not contain("ADD_DKP", m)   then tinsert(m, "ADD_DKP")   end
                if not contain("Minus_DKP", m) then tinsert(m, "Minus_DKP") end
            else
                XyTracker_RemovePopupItem(m, "ADD_DKP")
                XyTracker_RemovePopupItem(m, "Minus_DKP")
            end
        end
    end
end

-- Replacement unit popup click handler
function ple_unitpopup1()
    local dropdownFrame = getglobal(UIDROPDOWNMENU_INIT_MENU);
    local button = this.value;
    local name   = dropdownFrame.name;

    if     button == "GET_XY"    then XyQuery(name);
    elseif button == "ADD_DKP_1" then if IsLeader then XyAddDkp(name, 1) end
    elseif button == "ADD_DKP_2" then if IsLeader then XyAddDkp(name, 2) end
    elseif button == "ADD_DKP_3" then if IsLeader then XyAddDkp(name, 3) end
    elseif button == "ADD_DKP_4" then if IsLeader then XyAddDkp(name, 4) end
    elseif button == "MINUS_DKP_1" then if IsLeader then XyMinusDkp(name, 1) end
    elseif button == "MINUS_DKP_2" then if IsLeader then XyMinusDkp(name, 2) end
    elseif button == "MINUS_DKP_3" then if IsLeader then XyMinusDkp(name, 3) end
    elseif button == "MINUS_DKP_4" then if IsLeader then XyMinusDkp(name, 4) end
    else return ori_unitpopup1();
    end

    PlaySound("UChatScrollButton");
end

-- Get or create the SR record for a player (O(1) via xyByPlayer)
function getXyInfo(name)
    if not name or name == "" then return nil end
    local defDkp = DefaultDKP or 4
    XyTracker_EnsureIndex()
    local existing = xyByPlayer[name]
    if existing then
        existing["dkp"] = _tonumber(existing["dkp"]) or defDkp
        return existing
    end
    -- New raid member: create record
    local totalMembers = GetNumRaidMembers()
    if totalMembers and totalMembers > 0 then
        for i = 1, totalMembers do
            local player, rank, subgroup, level, class, fileName = GetRaidRosterInfo(i);
            if name == player then
                local info = { name = name, class = fileName or class, xy = "---NOSR---", dkp = defDkp }
                tinsert(XyArray, info)
                xyByPlayer[name] = info
                NoXyList = NoXyList .. name .. " "
                return info
            end
        end
    end
    return nil
end

-- Update the roll monitor display
function RollMonitor_UpdateList()
    local numRolls = rollData and getn(rollData) or 0
    FauxScrollFrame_Update(RollListScrollFrame, numRolls, 10, 25);
    if numRolls > 0 then
        for i = 1, numRolls do
            rollData[i]._hasSR = XyTracker_IsPlayerSRForCurrentRoll(rollData[i]["name"])
        end
    end
    if numRolls > 1 then
        table.sort(rollData, Xy_CompareRolls);
    end
    local offset = FauxScrollFrame_GetOffset(RollListScrollFrame) or 0;
    for i = 1, 10 do
        local k = offset + i
        if k > numRolls then
            getglobal("RollFrameListButton" .. i):Hide();
        else
            local v = rollData[k]
            local nameFS = getglobal("RollFrameListButton" .. i .. "Name")
            local rollFS = getglobal("RollFrameListButton" .. i .. "Roll")
            if v._hasSR then
                nameFS:SetText("|cff00ff00[SR]|r " .. v["name"])
                nameFS:SetTextColor(0.2, 1.0, 0.2)
                rollFS:SetTextColor(0.2, 1.0, 0.2)
            else
                nameFS:SetText(v["name"])
                nameFS:SetTextColor(1.0, 0.82, 0.0)
                rollFS:SetTextColor(1.0, 1.0, 1.0)
            end
            getglobal("RollFrameListButton" .. i .. "Class"):SetText(ClassDisplayName(v["class"]));
            getglobal("RollFrameListButton" .. i .. "Xy"):SetText(XyTracker_FormatDisplayXy(v["xy"]));
            getglobal("RollFrameListButton" .. i .. "DKP"):SetText(v["dkp"]);
            rollFS:SetText(v["roll"]);
            getglobal("RollFrameListButton" .. i):Show();
        end
    end
end

function Xy_CompareRolls(a1, a2)
    if (a1._hasSR and true or false) ~= (a2._hasSR and true or false) then
        return a1._hasSR and true or false
    end
    return (tonumber(a1["roll"]) or 0) > (tonumber(a2["roll"]) or 0);
end

local CLASS_RGB = {
    WARRIOR = { 0.78, 0.61, 0.43 },
    SHAMAN  = { 0.15, 0.45, 1.00 },
    DRUID   = { 1.00, 0.49, 0.04 },
    ROGUE   = { 1.00, 0.96, 0.41 },
    MAGE    = { 0.41, 0.80, 0.94 },
    PALADIN = { 0.96, 0.55, 0.73 },
    PRIEST  = { 1.00, 1.00, 1.00 },
    WARLOCK = { 0.58, 0.51, 0.79 },
    HUNTER  = { 0.67, 0.83, 0.45 },
}

-- Cached row widget references (eliminates 144 getglobal + string concats per redraw)
local rowWidgetsCache = nil
local function GetRowWidgets()
    if rowWidgetsCache then return rowWidgetsCache end
    rowWidgetsCache = {}
    for i = 1, 18 do
        local prefix = "XyFrameListButton" .. i
        rowWidgetsCache[i] = {
            btn      = _getglobal(prefix),
            nameFS   = _getglobal(prefix .. "Name"),
            classFS  = _getglobal(prefix .. "Class"),
            xyFS     = _getglobal(prefix .. "Xy"),
            dkpFS    = _getglobal(prefix .. "DKP"),
            addBtn   = _getglobal(prefix .. "AddDkp"),
            minusBtn = _getglobal(prefix .. "MinusDkp"),
        }
    end
    return rowWidgetsCache
end

-- Rebuild and display the SR list (single GetRaidRosterInfo pass + cached widgets + table.concat)
function XyTracker_UpdateList()
    local noXyParts = {}
    local noXyCount = 0
    Xys      = 0
    local totalMembers       = GetNumRaidMembers()
    local inRaid             = (totalMembers and totalMembers > 0)
    local defDkp             = DefaultDKP or 4
    local currentRaidMembers = {}

    if inRaid then
        XyTracker_EnsureIndex()
        for i = 1, totalMembers do
            local name, rank, subgroup, level, class, fileName = _GetRaidRosterInfo(i)
            if name then
                currentRaidMembers[name] = true
                local classToken = fileName or class
                local info = xyByPlayer[name]
                if info then
                    info["class"] = classToken
                    info["dkp"] = _tonumber(info["dkp"]) or defDkp
                else
                    info = { name = name, class = classToken, xy = "---NOSR---", dkp = defDkp }
                    tinsert(XyArray, info)
                    xyByPlayer[name] = info
                end

                if IsLeader and NewDKP then info["dkp"] = defDkp end
                if info["xy"] and info["xy"] ~= "---NOSR---" and info["xy"] ~= "" then
                    Xys = Xys + 1
                else
                    noXyCount = noXyCount + 1
                    noXyParts[noXyCount] = name
                end
            end
        end

        if IsLeader then NewDKP = false end
    end
    NoXyList = (noXyCount > 0) and (tconcat(noXyParts, " ") .. " ") or ""

    -- Status text
    if inRaid then
        XyTrackerFrameStatusText:SetText(
            XyTracker_If(Xys == totalMembers,
                "All members have SR",
                strfmt("%d without SR", totalMembers - Xys)))
    else
        XyTrackerFrameStatusText:SetText("Not in a raid group")
    end
    if XyTrackerFrameStatusText:IsVisible() == false then
        XyTrackerFrameStatusText:Show()
    end

    -- Build display array (current raid members only)
    local displayArray = {}
    local displayCount = 0
    local xyCount = tgetn(XyArray)
    if xyCount > 0 and inRaid then
        for i = 1, xyCount do
            local item = XyArray[i]
            if currentRaidMembers[item["name"]] then
                displayCount = displayCount + 1
                displayArray[displayCount] = item
            end
        end
    end

    FauxScrollFrame_Update(XyListScrollFrame, displayCount, 18, 25)
    local rows = GetRowWidgets()

    if displayCount > 0 then
        local offset = FauxScrollFrame_GetOffset(XyListScrollFrame)
        for i = 1, 18 do
            local rw = rows[i]
            local k = offset + i
            if k > displayCount then
                if rw.btn then
                    rw.btn.rawXy = nil
                    rw.btn:Hide()
                end
            else
                local v = displayArray[k]
                rw.btn.rawXy = v["xy"]
                rw.nameFS:SetText(v["name"])
                rw.classFS:SetText(ClassDisplayName(v["class"]))
                local rgb = v["class"] and CLASS_RGB[strupper(v["class"])]
                if rgb then
                    rw.nameFS:SetTextColor(rgb[1], rgb[2], rgb[3])
                    rw.classFS:SetTextColor(rgb[1], rgb[2], rgb[3])
                else
                    rw.nameFS:SetTextColor(1, 0.82, 0)
                    rw.classFS:SetTextColor(1, 1, 1)
                end
                rw.xyFS:SetText(XyTracker_FormatDisplayXy(v["xy"]))
                rw.dkpFS:SetText(v["dkp"])
                if IsLeader then
                    rw.addBtn:Show()
                    rw.minusBtn:Show()
                else
                    rw.addBtn:Hide()
                    rw.minusBtn:Hide()
                end
                rw.btn:Show()
            end
        end
    else
        for i = 1, 18 do
            if rows[i].btn then rows[i].btn:Hide() end
        end
    end
end

function XyTracker_If(expr, a, b)
    return expr and a or b
end

-- Locale-independent replacement/companion for the "you come into a raid
-- group" / "you left this raid group" CHAT_MSG_SYSTEM checks further down:
-- those only match one client language, so on the "wrong" locale the old
-- SR list from last raid would silently stick around until the new leader
-- manually hit Start. RAID_ROSTER_UPDATE fires the same way on every
-- client, so we drive the actual clear/resync off the GetNumRaidMembers()
-- transition instead. This only touches local state and the existing
-- XY_SYNC_NEW / XY_SYNC addon-message protocol, so it stays fully
-- compatible with older client-side copies of this addon.
function XyTracker_OnRaidRosterUpdate()
    local nowInRaid = GetNumRaidMembers() > 0

    if WasInRaid and not nowInRaid then
        -- Just left the raid group
        IsLeader   = false
        LeaderName = ""
        XyTracker_UpdateLeaderText()
        EnableLeaderOperation()
        if XyTrackerOptions.autoClearOnLeave then
            if not StaticPopup_Visible("XYTRACKER_CONFIRM_RESET") then
                StaticPopup_Show("XYTRACKER_CONFIRM_RESET")
            end
        else
            XyTracker_DoActualClear()
        end
    elseif (not WasInRaid) and nowInRaid then
        -- Just joined a (new) raid group. Drop whatever the previous raid
        -- left behind and pull the authoritative list from the current
        -- leader instead of showing stale SR data until someone hits Start.
        XyTracker_DoActualClear()
        SendAddonMessage("XY_SYNC_NEW", "", "RAID")
    end

    WasInRaid = nowInRaid
    XyTracker_UpdateList()
end

function XyTracker_OnSlashCommand(msg)
    if XyTrackerFrame:IsVisible() then XyTracker_HideXyWindow()
    else XyTracker_ShowXyWindow() end
end

function XyTracker_UpdateMaxSrButton()
    local btn = _getglobal("XyTrackerFrameMaxSrButton")
    if btn then
        local maxSr = _tonumber(XyTrackerOptions and XyTrackerOptions.maxSr) or 4
        btn:SetText("Max SR: " .. maxSr)
        if IsLeader then
            btn:Show()
        else
            btn:Hide()
        end
    end
end

function XyTracker_CycleMaxSr()
    if not IsLeader then return end
    if not XyTrackerOptions then XyTrackerOptions = {} end
    local cur = _tonumber(XyTrackerOptions.maxSr) or 4
    cur = cur + 1
    if cur > 4 then cur = 1 end
    XyTrackerOptions.maxSr = cur
    XyTracker_UpdateMaxSrButton()
    DEFAULT_CHAT_FRAME:AddMessage("XyTracker: Max SR per player set to " .. cur .. ".")
end

function XyTracker_ShowXyWindow()
    if DefaultDKP == nil then DefaultDKP = 4 end
    if not XyTrackerOptions then XyTrackerOptions = {} end
    getglobal("autoModeButtons"):SetChecked((XyTrackerOptions.XyOnlyMode == 1 or XyTrackerOptions.XyOnlyMode == true) and 1 or 0);
    getglobal("autoAnnounceButton"):SetChecked(XyTrackerOptions.AutoAnnounce and 1 or 0);
    getglobal("autoMinButtons"):SetChecked(XyTrackerOptions.autoMinDkp and 1 or 0);
    getglobal("greenModeButtons"):SetChecked(XyTrackerOptions.greenModeEnabled and 1 or 0);
    getglobal("blueModeButtons"):SetChecked(XyTrackerOptions.blueModeEnabled and 1 or 0);
    getglobal("purpleModeButtons"):SetChecked(XyTrackerOptions.purpleModeEnabled and 1 or 0);
    getglobal("clearOnLeaveButton"):SetChecked(XyTrackerOptions.autoClearOnLeave and 1 or 0);
    if getglobal("translateItemsButton") then
        getglobal("translateItemsButton"):SetChecked(XyTrackerOptions.translateItems and 1 or 0);
    end

    if not playerDeclaration or playerDeclaration == "" then
        playerDeclaration = XyTrackerDeclaration or ""
    end

    -- Show/hide declaration buttons based on leader status
    if IsLeader then
        getglobal("XyTrackerFrameDeclarationButton"):Show()
        getglobal("XyTrackerFrameAnnounceDeclarationButton"):Show()
    else
        getglobal("XyTrackerFrameDeclarationButton"):Hide()
        getglobal("XyTrackerFrameAnnounceDeclarationButton"):Hide()
    end
    XyTracker_UpdateMaxSrButton()

    XyTracker_UpdateLeaderText()
    ShowUIPanel(XyTrackerFrame)
end

function XyTracker_HideXyWindow()
    HideUIPanel(XyTrackerFrame)
end

-- Announce SR info when an item link appears in raid chat (outside SR phase)
-- [FIX] Previously used `return` inside this loop, which aborted the whole
-- function the moment ONE item in the message didn't qualify (wrong color,
-- or GetItemInfo not cached yet) -- silently dropping any later item link
-- in the same message, e.g. a leader pasting multiple drops at once. Now
-- each item link is evaluated independently so the rest still get announced.
function CheckItemAndAnnounceWish(msg, sender)
    if not XyTrackerOptions or not XyTrackerOptions.AutoAnnounce then return end
    if not msg or string.find(msg, "%*%*") then return end
    if string.find(msg, "^%s*[xX][yY]%s+") or string.find(msg, "^%s*[xX][yY]|")
       or string.find(msg, "^%s*[sS][rR]%s+") or string.find(msg, "^%s*[sS][rR]|") then
        return
    end
	if not IsLeader then return end

    for itemLink in string.gfind(msg, "|Hitem:.-|h.-|h") do
        local _, _, targetID   = string.find(itemLink, "|Hitem:(%d+):")
        local _, _, targetName = string.find(itemLink, "|h%[(.-)%]|h")

        if targetID then
            -- Only announce for purple/orange (and optionally blue/green) items
            local itemName, itemRank, itemQuality = GetItemInfo(targetID)
            if not itemQuality then
                local _, _, hex = string.find(itemLink, "^|c(%x+)|H")
                if hex then
                    local lc = string.lower(hex)
                    if     lc == "ff1eff00" then itemQuality = 2
                    elseif lc == "ff0070dd" then itemQuality = 3
                    elseif lc == "ffa335ee" then itemQuality = 4
                    elseif lc == "ffff8000" then itemQuality = 5
                    end
                end
            end
            local shouldAnnounce = false
            if itemQuality == 5 then shouldAnnounce = true end  -- Orange (legendary): always announce
            if itemQuality == 4 and XyTrackerOptions.purpleModeEnabled then shouldAnnounce = true end
            if itemQuality == 3 and XyTrackerOptions.blueModeEnabled  then shouldAnnounce = true end
            if itemQuality == 2 and XyTrackerOptions.greenModeEnabled  then shouldAnnounce = true end

            if shouldAnnounce then
                XyTracker_EnsureIndex()
                local wishPlayers = {}
                local seenPlayers = {}
                local defDkp = DefaultDKP or 4

                -- O(1) fast-path for itemID-linked SRs via xyByItemId
                local idList = xyByItemId[targetID]
                if idList then
                    for i = 1, tgetn(idList) do
                        local info = idList[i]
                        if info and info["name"] and not seenPlayers[info["name"]] then
                            seenPlayers[info["name"]] = true
                            tinsert(wishPlayers, { name = info["name"], dkp = info["dkp"] or defDkp })
                        end
                    end
                end

                -- Fallback scan only for plain-text [Item] SRs (entries without |Hitem:)
                if targetName then
                    local cleanTarget = safeCleanString(targetName)
                    if cleanTarget ~= "" then
                        for i = 1, tgetn(XyArray) do
                            local info = XyArray[i]
                            local xy = info and info["xy"] or ""
                            if info and not seenPlayers[info["name"]] and xy ~= "" and xy ~= "---NOSR---" and xy ~= "|cFF00FFFFAll SR Done|r" and not strfind(xy, "|Hitem:", 1, true) then
                                for plainName in strgfind(xy, "%[(.-)%]") do
                                    local cleanPlain = safeCleanString(plainName)
                                    if cleanPlain ~= "" and (cleanPlain == cleanTarget or
                                       strfind(cleanTarget, cleanPlain, 1, true) or
                                       strfind(cleanPlain, cleanTarget, 1, true)) then
                                        seenPlayers[info["name"]] = true
                                        tinsert(wishPlayers, { name = info["name"], dkp = info["dkp"] or defDkp })
                                        break
                                    end
                                end
                            end
                        end
                    end
                end

                local wishCount = tgetn(wishPlayers)
                if wishCount > 0 then
                    local nameParts = {}
                    for idx = 1, wishCount do
                        local p = wishPlayers[idx]
                        nameParts[idx] = p.name .. " (" .. p.dkp .. "dkp)"
                    end
                    SendChatMessage("*" .. (targetName or targetID) .. "* total " .. wishCount .. " SR: " .. tconcat(nameParts, ", "), "RAID", nil, nil)
                else
                    SendChatMessage("*" .. (targetName or targetID) .. "* no SR, open for bids (1-4) or /roll", "RAID", nil, nil)
                end
            end
        end
    end
end

-- Helper: deprecated, replaced by MarkItemAsCompleted
-- function RemoveItemFromXy(xyString, itemId, isComplete) ... end

function XyTracker_OnEvent(event)
    if event == "VARIABLES_LOADED" then
        XyTracker_InitDefaults()
        getglobal("autoModeButtons"):SetChecked((XyTrackerOptions.XyOnlyMode == 1 or XyTrackerOptions.XyOnlyMode == true) and 1 or 0)
        getglobal("autoAnnounceButton"):SetChecked(XyTrackerOptions.AutoAnnounce and 1 or 0)
        getglobal("autoMinButtons"):SetChecked(XyTrackerOptions.autoMinDkp and 1 or 0)
        getglobal("greenModeButtons"):SetChecked(XyTrackerOptions.greenModeEnabled and 1 or 0)
        getglobal("blueModeButtons"):SetChecked(XyTrackerOptions.blueModeEnabled and 1 or 0)
        getglobal("purpleModeButtons"):SetChecked(XyTrackerOptions.purpleModeEnabled and 1 or 0)
        getglobal("clearOnLeaveButton"):SetChecked(XyTrackerOptions.autoClearOnLeave and 1 or 0)
        if getglobal("translateItemsButton") then
            getglobal("translateItemsButton"):SetChecked(XyTrackerOptions.translateItems and 1 or 0)
        end
        return
    end

    if event == "PLAYER_LOGIN" then
        XyTracker_InitDefaults()
        HAS_XP3 = pcall(UnitXP, "nop", "nop")
        if CLASSIC_API_VERSION then
            this:RegisterEvent("ITEM_DATA_LOAD_RESULT")
        end
        XyButton_UpdatePosition()
        WasInRaid = (GetNumRaidMembers() > 0)
        XyTracker_UpdateList()
        if WasInRaid then
            SendAddonMessage("XY_SYNC_NEW", "", "RAID")
        end
        if type(WoWTranslate_RegisterCallback) == "function" then
            WoWTranslate_RegisterCallback("ON_TRANSLATED", function(rawText, translated, targetLang)
                if not rawText or rawText == "" or not translated or translated == "" then return end
                local activeTarget = (WoWTranslateDB and WoWTranslateDB.incomingToLang) or "en"
                if targetLang and targetLang ~= activeTarget then return end
                local invalidated = false
                if xyTextTransCache[rawText] ~= nil then
                    xyTextTransCache[rawText] = nil
                    if xyTextTransCount > 0 then xyTextTransCount = xyTextTransCount - 1 end
                    invalidated = true
                end
                if xyTextTransCount > 0 then
                    for k in pairs(xyTextTransCache) do
                        if strfind(k, rawText, 1, true) then
                            xyTextTransCache[k] = nil
                            if xyTextTransCount > 0 then xyTextTransCount = xyTextTransCount - 1 end
                            invalidated = true
                        end
                    end
                end
                if invalidated then
                    XyTracker_MarkItemIdDirty()
                    XyTracker_ScheduleListUpdate()
                    if RollMonitorFrame and RollMonitorFrame:IsVisible() then
                        RollMonitor_UpdateList()
                    end
                end
            end)
        end
        XyTracker_UpdatePopupMenus()
        return
    end

    if event == "ITEM_DATA_LOAD_RESULT" and arg2 then
        if XyTrackerFrame and XyTrackerFrame:IsVisible() then
            XyTracker_ScheduleListUpdate()
        end
        if XyTracker_HoveredRow and GameTooltip:IsVisible() and GameTooltip:IsOwned(XyTracker_HoveredRow) then
            XyTracker_RowOnEnter(XyTracker_HoveredRow)
        end
        return
    end

    if isRolling and rollEndTime and GetTime() > rollEndTime then RollEnd() end

    if event == "CHAT_MSG_RAID" or event == "CHAT_MSG_RAID_LEADER" then
        -- Track numeric bids (1-4) for auto-deduct
        local number = tonumber(arg1)
        if number and number >= 1 and number <= 4 then
            raidMessages[arg2] = { message = number, timestamp = GetTime() }
            -- Announce current DKP
            if IsLeader then
                local info = getXyInfo(arg2)
                if info then
                    local current = tonumber(info["dkp"]) or 0
                    SendChatMessage(arg2 .. " bids " .. number .. "dkp, current: [" .. current .. "]", "RAID", nil, nil)
                end
            end
        end
        XyTracker_OnSystemMessage()
    end

    -- Auto-deduct DKP when loot is received (supports enUS & zhCN patterns)
    if event == "CHAT_MSG_LOOT" and XyTrackerOptions and XyTrackerOptions.autoMinDkp then
        local player, itemLink
        local _, _, p1, l1 = strfind(arg1, "(.+) receives loot: (.+)%.")
        if p1 and l1 then
            player, itemLink = p1, l1
        else
            local _, _, lSelf = strfind(arg1, "You receive loot: (.+)%.")
            if lSelf then
                player, itemLink = UnitName("player"), lSelf
            else
                local _, _, p2, l2 = strfind(arg1, "(.+) receives item: (.+)%.")
                if p2 and l2 then
                    player, itemLink = p2, l2
                else
                    -- zhCN loot patterns: 你获得了物品：[Link]。 / Player获得了物品：[Link]。
                    local _, _, lZhSelf = strfind(arg1, "^你获得了物品：(.+)")
                    if lZhSelf then
                        player, itemLink = UnitName("player"), strgsub(lZhSelf, "。$", "")
                    else
                        local _, _, pZh, lZh = strfind(arg1, "^(.+)获得了物品：(.+)")
                        if pZh and lZh then
                            player, itemLink = pZh, strgsub(lZh, "。$", "")
                        end
                    end
                end
            end
        end
        if player and itemLink then
            local currentTime   = _GetTime()
            local playerMessage = raidMessages[player]

            if playerMessage and (currentTime - playerMessage.timestamp) <= 60 then
                local _, _, itemColor = strfind(itemLink, "|c(%x+)|H")
                local lcColor = itemColor and strlower(itemColor) or ""
                local shouldDeduct    = false

                if     lcColor == "ffa335ee" and XyTrackerOptions.purpleModeEnabled then shouldDeduct = true
                elseif lcColor == "ff0070dd" and XyTrackerOptions.blueModeEnabled  then shouldDeduct = true
                elseif lcColor == "ff1eff00" and XyTrackerOptions.greenModeEnabled  then shouldDeduct = true
                elseif lcColor == "ffff8000" then shouldDeduct = true
                end

                if shouldDeduct and IsLeader then
                    local info   = getXyInfo(player)
                    local number = playerMessage.message

                    if info then
                        local curDkp = _tonumber(info["dkp"]) or (DefaultDKP or 4)
                        -- Deduct DKP based on bid number
                        if     number == 0 then -- No deduct, just remove item
                        elseif number == 5 then -- No deduct (SR fulfilled at cost)
                        elseif number <= 4 then
                            info["dkp"] = curDkp - number
                            SendChatMessage(player .. " -" .. number .. "dkp, remaining: [" .. info["dkp"] .. "]", "RAID", nil, nil)
                        else
                            local deduct = number - 5
                            info["dkp"]  = curDkp - deduct
                            SendChatMessage(player .. " -" .. deduct .. "dkp (bid " .. number .. "dkp - 5dkp), remaining: [" .. info["dkp"] .. "]", "RAID", nil, nil)
                        end

                        -- Remove obtained item from SR (itemID-first for cross-locale raids)
                        if info["xy"] and info["xy"] ~= "---NOSR---" and info["xy"] ~= "|cFF00FFFFAll SR Done|r" then
                            local _, _, lootItemId = strfind(itemLink, "|Hitem:(%d+):")
                            local _, _, itemName = strfind(itemLink, "|h%[(.-)%]|h")
                            if not itemName then
                                _, _, itemName = strfind(itemLink, "%[(.-)%]")
                            end
                            if (lootItemId and lootItemId ~= "") or (itemName and itemName ~= "") then
                                local oldXy = info["xy"]
                                info["xy"]  = MarkItemAsCompleted(oldXy, itemName, lootItemId)
                                if info["xy"] ~= oldXy then
                                    XyTracker_MarkIndexDirty()
                                    if info["xy"] == "|cFF00FFFFAll SR Done|r" then
                                        SendChatMessage(player .. " has completed all SR items", "RAID", this.language, nil)
                                    elseif strfind(info["xy"], "^|cFF00FFFFPartial SR Done|r") then
                                        local remaining = strgsub(info["xy"], "^|cFF00FFFFPartial SR Done|r", "")
                                        SendChatMessage(player .. " received an SR item, remaining SR: " .. remaining, "RAID", this.language, nil)
                                    end
                                end
                            end
                        end

                        XyTracker_ScheduleListUpdate()
                        syncXyPlayer(info)
                        raidMessages[player] = nil
                    end
                end
            end
        end
    end

    -- Auto-scan boss loot on LOOT_OPENED when AutoAnnounce is enabled (3s debounce)
    if event == "LOOT_OPENED" and IsLeader and XyTrackerOptions and XyTrackerOptions.AutoAnnounce then
        local now = GetTime()
        if not XyTracker_LastLootScan or (now - XyTracker_LastLootScan) >= 3 then
            XyTracker_LastLootScan = now
            local numLoot = GetNumLootItems()
            if numLoot and numLoot > 0 then
                local seen = {}
                for i = 1, numLoot do
                    if LootSlotIsItem(i) then
                        local link = GetLootSlotLink(i)
                        if link and not seen[link] then
                            seen[link] = true
                            CheckItemAndAnnounceWish(link, UnitName("player"))
                        end
                    end
                end
            end
        end
    end

    -- Announce SR when item links appear in raid chat
    if event == "CHAT_MSG_RAID" or event == "CHAT_MSG_RAID_LEADER" or event == "CHAT_MSG_RAID_WARNING" then
        CheckItemAndAnnounceWish(arg1, arg2)
    end

    -- Whisper "cxxy", "sr", or "?sr" to look up your SR privately via Whisper
    if event == "CHAT_MSG_WHISPER" and IsLeader then
        local wcmd = strlower(strgsub(arg1 or "", "^%s*(.-)%s*$", "%1"))
        if wcmd == "cxxy" or wcmd == "sr" or wcmd == "?sr" then
            XyQuery(arg2, nil, "WHISPER")
        end
    end

    -- SR started by leader/officer: verify sender rank >= 1 (works on cross-faction raids)
    if event == "CHAT_MSG_ADDON" and arg1 == "XY_START" and not IsLeader then
        if XyTracker_IsRaidOfficer(arg4) then
            DisableLeaderOperation()
            LeaderName = arg4
            XyTracker_UpdateLeaderText()
            XyTracker_NotifyTaskbar()
        end
    end

    -- Member requests sync: leader sends data (4s cooldown prevents 40-man join storms)
    if event == "CHAT_MSG_ADDON" and arg1 == "XY_SYNC_NEW" and IsLeader then
        syncXy(false)
    end

    -- Receive sync data from leader/officer (rank >= 1)
    if event == "CHAT_MSG_ADDON" and arg1 == "XY_SYNC" and not IsLeader then
        if XyTracker_IsRaidOfficer(arg4) then
            receiveXySync(arg2, arg4)
        end
    end

    -- Primary, locale-independent join/leave + refresh handling. Fires on
    -- any raid roster change; XyTracker_OnRaidRosterUpdate() only acts on
    -- the actual in-raid/out-of-raid edge, so mid-raid roster churn (people
    -- joining/leaving around you) doesn't re-trigger a clear.
    if event == "RAID_ROSTER_UPDATE" then
        XyTracker_OnRaidRosterUpdate()
    end

    -- Legacy locale-specific fallback (enUS wording only). Left in place in
    -- case RAID_ROSTER_UPDATE is ever unavailable, but WasInRaid guards
    -- XyTracker_OnRaidRosterUpdate() above so on a matching client both
    -- checks firing for the same transition is harmless.
    if event == "CHAT_MSG_SYSTEM" and arg1 == "you come into a raid group" then
        SendAddonMessage("XY_SYNC_NEW", "", "RAID")
    end

    if event == "CHAT_MSG_SYSTEM" and arg1 == "you left this raid group" then
        IsLeader   = false
        LeaderName = ""
        XyTracker_UpdateLeaderText()
        EnableLeaderOperation()
        if XyTrackerOptions.autoClearOnLeave then
            if not StaticPopup_Visible("XYTRACKER_CONFIRM_RESET") then
                StaticPopup_Show("XYTRACKER_CONFIRM_RESET")
            end
        else
            XyTracker_DoActualClear()
        end
    end

    -- Roll monitor: capture /roll results while rolling is active (enUS & zhCN)
    if event == "CHAT_MSG_SYSTEM" and isRolling and rollEndTime and rollEndTime > _GetTime() then
        local _, _, player, roll, min_roll, max_roll = strfind(arg1, "(.+) rolls (%d+) %((%d+)-(%d+)%)")
        if not player then
            _, _, player, roll, min_roll, max_roll = strfind(arg1, "(.+)掷出%s*(%d+)（(%d+)-(%d+)）")
        end
        if not player then
            _, _, player, roll, min_roll, max_roll = strfind(arg1, "(.+)掷出%s*(%d+)%((%d+)-(%d+)%)")
        end
        if player and min_roll == "1" and max_roll == "100" then
            local exis = false
            for i = 1, getn(rollData) do
                if rollData[i]["name"] == player then exis = true; break end
            end
            if not exis then
                local xyInfo = getXyInfo(player)
                table.insert(rollData, {
                    name  = player,
                    roll  = roll,
                    class = xyInfo and xyInfo["class"] or "",
                    xy    = xyInfo and xyInfo["xy"] or "---NOSR---",
                    dkp   = xyInfo and xyInfo["dkp"] or (DefaultDKP or 4)
                })
                RollMonitor_UpdateList()
            end
        end
    end
end

local LINK_COLOR_QUALITY = {
    ["ff1eff00"] = 2,
    ["ff0070dd"] = 3,
    ["ffa335ee"] = 4,
    ["ffff8000"] = 5,
}

-- Verify sender is Raid Leader or Raid Assistant (rank >= 1; cross-faction safe)
function XyTracker_IsRaidOfficer(senderName)
    if not senderName or senderName == "" then return false end
    local totalMembers = GetNumRaidMembers()
    if not totalMembers or totalMembers <= 0 then return false end
    for i = 1, totalMembers do
        local name, rank = _GetRaidRosterInfo(i)
        if name == senderName then
            return (rank and rank >= 1) and true or false
        end
    end
    return false
end

-- Parse raid messages and update SR data (admin/leader only, requires XY or SR prefix)
function XyTracker_OnSystemMessage()
    if not IsLeader or not XyInProgress then return end
    if not arg1 then return end

    local _, xyEnd = string.find(arg1, "^%s*[xX][yY]%s+")
    if not xyEnd then
        _, xyEnd = string.find(arg1, "^%s*[sS][rR]%s+")
    end
    if not xyEnd then
        local _, xyPipeEnd = string.find(arg1, "^%s*[xX][yY]|")
        if not xyPipeEnd then
            _, xyPipeEnd = string.find(arg1, "^%s*[sS][rR]|")
        end
        if not xyPipeEnd then return end
        xyEnd = xyPipeEnd - 1
    end

    local maxSr = _tonumber(XyTrackerOptions and XyTrackerOptions.maxSr) or 4
    if maxSr < 1 then maxSr = 1 elseif maxSr > 4 then maxSr = 4 end

    local links = ""
    local count = 0
    local truncated = false
    if string.find(arg1, "|Hitem:") then
        for link in string.gfind(arg1, "|c%x+|Hitem:.-|h%[.-%]|h|r") do
            local _, _, itemID = string.find(link, "|Hitem:(%d+):")
            local _, _, itemQuality = GetItemInfo(itemID)
            if not itemQuality then
                local _, _, hex = string.find(link, "^|c(%x+)|H")
                itemQuality = hex and LINK_COLOR_QUALITY[string.lower(hex)] or nil
            end
            if itemQuality and itemQuality >= 3 then
                if count < maxSr then
                    links = links .. link
                    count = count + 1
                else
                    truncated = true
                    break
                end
            end
        end
    else
        -- Plain-text fallback: e.g. "XY myItem" or "SR [myItem]"
        local rawText = string.sub(arg1, xyEnd + 1)
        rawText = string.gsub(rawText, "^%s*(.-)%s*$", "%1")
        if rawText ~= "" then
            if string.find(rawText, "^%[.*%]$") then
                links = rawText
            else
                links = "[" .. rawText .. "]"
            end
        end
    end
    if links ~= "" then
        XyTracker_OnXy(arg2, links)
        XyTracker_ScheduleListUpdate()
        syncXyPlayer(getXyInfo(arg2))
        if truncated and arg2 and arg2 ~= "" then
            SendChatMessage("Max SR is " .. maxSr .. ". Only your first " .. maxSr .. " item(s) were recorded.", "WHISPER", nil, arg2)
        end
    end
end

function receiveXySync(msg, sender)
    DisableLeaderOperation()
    LeaderName = sender or ""
    XyTracker_UpdateLeaderText()
    local defDkp = DefaultDKP or 4

    -- Sync header packet
    for n, x in strgfind(msg, "n=(.+),x=(.+)") do
        Xys     = _tonumber(x) or 0
        XyArray = {}
        XyTracker_MarkIndexDirty()
        XyTracker_ScheduleListUpdate()
        return
    end

    -- Player data packets (O(1) incremental xyByPlayer update; lazy xyItemId rebuild avoids O(N^2) on 40-man sync)
    XyTracker_EnsurePlayerIndex()
    local matchedPacket = false
    for p, c, x, s in strgfind(msg, "p=(.+),c=(.+),x=(.+),s=(.+)") do
        matchedPacket = true
        local cleanVal = (x == "---NOSR---") and "" or x
        local info = xyByPlayer[p]
        if info then
            info["class"] = c
            info["xy"]    = cleanVal
            info["dkp"]   = _tonumber(s) or defDkp
        else
            info = {
                name  = p,
                class = c,
                xy    = cleanVal,
                dkp   = _tonumber(s) or defDkp
            }
            tinsert(XyArray, info)
            xyByPlayer[p] = info
        end
        XyTracker_MarkItemIdDirty()
        if x and x ~= "---NOSR---" and C_Item and C_Item.IsItemDataCachedByID and C_Item.RequestLoadItemDataByID then
            for itemIDStr in strgfind(x, "|Hitem:(%d+):") do
                local itemID = _tonumber(itemIDStr)
                if itemID and not C_Item.IsItemDataCachedByID(itemID) then
                    C_Item.RequestLoadItemDataByID(itemID)
                end
            end
        end
        XyTracker_ScheduleListUpdate()
    end

    -- Fallback for truncated >254-byte XY_SYNC packets from older/other clients (missing ",s=<dkp>")
    if not matchedPacket then
        local _, _, p, c, x = strfind(msg, "^p=([^,]+),c=([^,]+),x=(.+)$")
        if p and c and x then
            local cleanX = ""
            if strfind(x, "|Hitem:", 1, true) then
                local parts = {}
                for link in strgfind(x, "|c%x+|Hitem:.-|h%[.-%]|h|r") do
                    tinsert(parts, link)
                end
                cleanX = tconcat(parts)
            elseif x ~= "---NOSR---" then
                cleanX = x
            end
            local info = xyByPlayer[p]
            if info then
                info["class"] = c
                info["xy"]    = cleanX
                info["dkp"]   = _tonumber(info["dkp"]) or defDkp
            else
                info = {
                    name  = p,
                    class = c,
                    xy    = cleanX,
                    dkp   = defDkp
                }
                tinsert(XyArray, info)
                xyByPlayer[p] = info
            end
            XyTracker_MarkItemIdDirty()
            if cleanX ~= "" and C_Item and C_Item.IsItemDataCachedByID and C_Item.RequestLoadItemDataByID then
                for itemIDStr in strgfind(cleanX, "|Hitem:(%d+):") do
                    local itemID = _tonumber(itemIDStr)
                    if itemID and not C_Item.IsItemDataCachedByID(itemID) then
                        C_Item.RequestLoadItemDataByID(itemID)
                    end
                end
            end
            XyTracker_ScheduleListUpdate()
        end
    end
end

local lastFullSyncTime = 0
local FULL_SYNC_COOLDOWN = 4

local function SendSingleSyncPacket(info, defDkp)
    if not info or not info["name"] then return end
    -- P0 fix: empty string "" is truthy in Lua; must normalize "" to "---NOSR---"
    -- so receiveXySync's "x=(.+),s=(.+)" never drops into the truncated fallback!
    local rawXy = info["xy"]
    local xy    = (rawXy and rawXy ~= "") and rawXy or "---NOSR---"
    local dkp   = info["dkp"]   or defDkp
    local class = info["class"] or "none"
    local prefix = "p=" .. info["name"] .. ",c=" .. class .. ",x="
    local suffix = ",s=" .. dkp
    local maxXyLen = 254 - strlen(prefix) - strlen(suffix)
    if strlen(xy) > maxXyLen and maxXyLen > 0 then
        local parts = {}
        local usedLen = 0
        for link in strgfind(xy, "|c%x+|Hitem:.-|h%[.-%]|h|r") do
            local llen = strlen(link)
            if usedLen + llen <= maxXyLen then
                tinsert(parts, link)
                usedLen = usedLen + llen
            else
                break
            end
        end
        xy = (usedLen > 0) and tconcat(parts) or strsub(xy, 1, maxXyLen)
    end
    SendAddonMessage("XY_SYNC", prefix .. xy .. suffix, "RAID")
end

-- Delta-sync a single player's SR/DKP (100% backward-compatible with receiveXySync)
function syncXyPlayer(info)
    if not info then return end
    SendSingleSyncPacket(info, DefaultDKP or 4)
end

function syncXy(force)
    local now = _GetTime()
    if force == false and (now - lastFullSyncTime) < FULL_SYNC_COOLDOWN then
        return
    end
    lastFullSyncTime = now
    local n = tgetn(XyArray)
    if n > 0 then
        local defDkp = DefaultDKP or 4
        SendAddonMessage("XY_SYNC", "n=" .. n .. ",x=" .. (Xys or 0), "RAID")
        for i = 1, n do
            SendSingleSyncPacket(XyArray[i], defDkp)
        end
    end
end

function DisableLeaderOperation()
    -- Must be kept: prevents members who were leaders before joining from retaining access
    XyInProgress = false
    XyTracker_UpdatePopupMenus()
    XyTracker_UpdateMaxSrButton()
    getglobal("XyTrackerFrameStartButton"):Hide();
    getglobal("XyTrackerFrameStopButton"):Hide();
    getglobal("XyTrackerFrameResetButton"):Hide();
    -- NOSR count and export buttons remain visible for members
    getglobal("XyTrackerFrameChuShiHua_DKP"):Hide();
    getglobal("XyTrackerFrameDeclarationButton"):Hide();
    getglobal("XyTrackerFrameAnnounceDeclarationButton"):Hide();
    getglobal("XyTrackerDeclarationLargeEditBox"):Hide();
end

function EnableLeaderOperation()
    XyInProgress = false
    XyTracker_UpdatePopupMenus()
    XyTracker_UpdateMaxSrButton()
    getglobal("XyTrackerFrameStartButton"):Show();
    getglobal("XyTrackerFrameStopButton"):Hide();
    getglobal("XyTrackerFrameResetButton"):Show();
    getglobal("XyTrackerFrameAnnounceButton"):Show();
    getglobal("XyTrackerFrameBroadcastButton"):Show();
    getglobal("XyTrackerFrameExportButton"):Show();
    getglobal("XyTrackerFrameChuShiHua_DKP"):Show();
    getglobal("XyTrackerFrameDeclarationButton"):Show();
    getglobal("XyTrackerFrameAnnounceDeclarationButton"):Show();
end

function XyQuery(player, dkpnumber, channel)
    XyTracker_EnsureIndex()
    local info = xyByPlayer[player]
    if info then
        local xy         = XyTracker_TranslateXyString(info["xy"] or "")
        local currentDKP = info["dkp"]
        local chatType   = (channel == "WHISPER") and "WHISPER" or "RAID"
        local target     = (chatType == "WHISPER") and player or nil
        if dkpnumber and dkpnumber ~= 0 then
            if dkpnumber > 0 then
                SendChatMessage(player .. " +[" .. dkpnumber .. "]dkp, remaining: [" .. currentDKP .. "]", chatType, nil, target)
            else
                SendChatMessage(player .. " -[" .. (0 - dkpnumber) .. "]dkp, remaining: [" .. currentDKP .. "]", chatType, nil, target)
            end
        else
            SendChatMessage(player .. " SR: [" .. xy .. "], remaining dkp: [" .. currentDKP .. "]", chatType, nil, target)
        end
    elseif channel == "WHISPER" and player and player ~= "" then
        SendChatMessage("No SR record found for " .. player .. ".", "WHISPER", nil, player)
    end
end

function XyTracker_OnXy(name, Xy)
    local info = getXyInfo(name)
    if not info then return end
    info["xy"] = Xy
    XyTracker_MarkIndexDirty()

    if IsLeader then
        XyTracker_ShowXyWindow()
        if XyInProgress and name and name ~= "" and name ~= UnitName("player") then
            SendChatMessage("SR recorded: " .. XyTracker_TranslateXyString(Xy), "WHISPER", nil, name)
        end
    end

    -- Alert if multiple players SR the same item (O(1) itemID-first index, cross-locale safe)
    if XyTrackerOptions and XyTrackerOptions.AutoAnnounce and Xy then
        XyTracker_EnsureIndex()
        for srId, itemName in strgfind(Xy, "|Hitem:(%d+):.-|h%[(.-)%]|h") do
            local list = xyByItemId[srId]
            local count = list and tgetn(list) or 0
            if count >= 2 then
                local displayName = XyTracker_TranslateXyString("[" .. itemName .. "]")
                displayName = strgsub(displayName, "^%[(.-)%]$", "%1")
                SendChatMessage("*" .. displayName .. "* already has " .. count .. " ppl SR", "RAID", nil, nil)
            end
        end
    end
end

function XyTracker_OnStartButtonClick()
    if GetNumRaidMembers() > 1 then
        IsLeader   = true
        LeaderName = UnitName("player")
        XyTracker_UpdatePopupMenus()
        XyTracker_UpdateLeaderText()
        SendChatMessage("Welcome to the raid! Type XY [itemlink] in raid chat to submit your SR", "RAID", nil, nil);
        XyInProgress = true
        getglobal("XyTrackerFrameStartButton"):Hide()
        getglobal("XyTrackerFrameStopButton"):Show()
        XyTracker_ShowXyWindow()
        SendAddonMessage("XY_START", "", "RAID")  -- Notify members SR has started
    else
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: You must be in a raid group to start SR.")
    end
end

function XyTracker_OnStopButtonClick()
    SendChatMessage("SR phase ended. SR is now locked.", "RAID", this.language, nil)
    XyInProgress = false
end

function XyTracker_OnClearButtonClick()
    StaticPopup_Show("XYTRACKER_CONFIRM_RESET")
end

-- Reset confirmation popup
StaticPopupDialogs["XYTRACKER_CONFIRM_RESET"] = {
    text      = "Reset all member SR data?",
    button1   = "OK",
    button2   = "Cancel",
    OnAccept  = function() XyTracker_DoActualClear() end,
    timeout   = 0,
    whileDead = true,
    hideOnEscape = true
}

function XyTracker_DoActualClear()
    XyArray    = {}
    XyTracker_MarkIndexDirty()
    XyItemCount = {}  -- Clear SR item counts
    NoXyList   = ""
    local defDkp = DefaultDKP or 4
    local totalMembers = GetNumRaidMembers()
    if totalMembers and totalMembers > 0 then
        for i = 1, totalMembers do
            local name, rank, subgroup, level, class, fileName = GetRaidRosterInfo(i);
            if name then
                local info = { name = name, class = fileName or class, dkp = defDkp, xy = "---NOSR---" }
                table.insert(XyArray, info)
                NoXyList = NoXyList .. name .. " "
            end
        end
    end
    XyTracker_UpdateList()
    if IsLeader then syncXy() end
end

function XyTracker_OnRefreshButtonClick()
    local totalMembers = GetNumRaidMembers()
    local defDkp = DefaultDKP or 4
    if totalMembers and totalMembers > 0 then
        -- Index existing data by player name
        local existingWishes = {}
        for i = 1, getn(XyArray) do
            local info = XyArray[i]
            existingWishes[info["name"]] = { index = i, xy = info["xy"], dkp = info["dkp"] or defDkp, class = info["class"] }
        end

        -- Ensure all current raid members have a record
        for i = 1, totalMembers do
            local name, rank, subgroup, level, class, fileName = GetRaidRosterInfo(i)
            if name then
                local classToken = fileName or class
                if existingWishes[name] then
                    XyArray[existingWishes[name].index]["class"] = classToken  -- Update class
                else
                    tinsert(XyArray, { name = name, class = classToken, xy = "---NOSR---", dkp = defDkp })
                    XyTracker_MarkIndexDirty()
                end
            end
        end

        if IsLeader then syncXy() end
    end
    XyTracker_UpdateList()
end

function XyTracker_OnAnnounceButtonClick()
if not IsLeader then return end
    if NoXyList == "" then
        SendChatMessage("Everyone has submitted their SR!", "RAID", this.language, nil);
    else
        SendChatMessage("The following players have NOT submitted SR, please do so ASAP: " .. NoXyList, "RAID", this.language, nil);
    end
end

-- Broadcast timer for reading out the full SR list
XyBroadcastTimer        = nil
XyCurrentBroadcastIndex = 0
XyBroadcastList         = {}

function XyTracker_OnBroadcastWishesButtonClick()
if not IsLeader then return end
    if XyBroadcastTimer then XyBroadcastTimer:Cancel(); XyBroadcastTimer = nil; end

    local currentLanguage    = this.language
    local totalMembers       = GetNumRaidMembers()
    local currentRaidMembers = {}
    local defDkp             = DefaultDKP or 4

    if totalMembers and totalMembers > 0 then
        for i = 1, totalMembers do
            local rname = GetRaidRosterInfo(i)
            if rname then currentRaidMembers[rname] = true end
        end

        XyBroadcastList = {}
        for i = 1, getn(XyArray) do
            if currentRaidMembers[XyArray[i]["name"]] then
                table.insert(XyBroadcastList, XyArray[i])
            end
        end

        XyCurrentBroadcastIndex = 1

        -- Describe sort order
        local sortText = Xy_SortOptions.method ~= "" and Xy_SortOptions.method or "name"
        sortText = sortText .. (Xy_SortOptions.itemway == "desc" and " (desc)" or " (asc)")
        SendChatMessage("Sorted by |cffff0000" .. sortText .. "|r - SR report:", "RAID", currentLanguage, nil);

        -- Send one message every 0.5 seconds (reuse single persistent frame to prevent Frame leaks)
        if not XyBroadcastTimer then
            XyBroadcastTimer = CreateFrame("Frame")
            XyBroadcastTimer.Cancel = function(self)
                self:SetScript("OnUpdate", nil)
                self:Hide()
            end
        end
        XyBroadcastTimer.elapsed = 0
        XyBroadcastTimer:Show()
        XyBroadcastTimer:SetScript("OnUpdate", function()
            this.elapsed = this.elapsed + (arg1 or 0)
            if this.elapsed >= 0.5 then
                this.elapsed = 0
                if XyCurrentBroadcastIndex <= tgetn(XyBroadcastList) then
                    local info = XyBroadcastList[XyCurrentBroadcastIndex]
                    if info and info["xy"] and info["xy"] ~= "---NOSR---" and info["xy"] ~= "" then
                        SendChatMessage(strfmt("*SR* %s (%s): %s [%sdkp]",
                            info["name"], ClassDisplayName(info["class"]), info["xy"], _tostring(info["dkp"] or defDkp)),
                            "RAID", currentLanguage, nil)
                    end
                    XyCurrentBroadcastIndex = XyCurrentBroadcastIndex + 1
                else
                    SendChatMessage("SR report complete.", "RAID", currentLanguage, nil)
                    this:Cancel()
                end
            end
        end)
    else
        DEFAULT_CHAT_FRAME:AddMessage("XyTracker: You must be in a raid group.")
    end
end

function XyTracker_OnExportButtonClick()
    local totalMembers       = GetNumRaidMembers()
    local currentRaidMembers = {}
    local displayArray       = {}
    local defDkp             = DefaultDKP or 4

    if totalMembers and totalMembers > 0 then
        for i = 1, totalMembers do
            local rname = _GetRaidRosterInfo(i)
            if rname then currentRaidMembers[rname] = true end
        end
        for i = 1, tgetn(XyArray) do
            if currentRaidMembers[XyArray[i]["name"]] then
                tinsert(displayArray, XyArray[i])
            end
        end
    end
    if tgetn(displayArray) == 0 then displayArray = XyArray end

    local csvLines = {}
    for i = 1, tgetn(displayArray) do
        local row = displayArray[i]
        local xy = XyTracker_TranslateXyString(row["xy"] or "")
        local dkp = row["dkp"] or defDkp
        csvLines[i] = ClassDisplayName(row["class"]) .. "-" .. row["name"] .. "-" .. xy .. "-remaining:[" .. dkp .. "]dkp"
    end
    local csvText = (tgetn(csvLines) > 0) and (tconcat(csvLines, "\n") .. "\n") or ""

    local edit = _getglobal("XyExportEdit")
    if edit then
        if edit.SetReadOnly then
            edit:SetReadOnly(true)
        end
        edit:SetText(csvText)
    end
    if XyExportScrollFrame and XyExportScrollFrame.UpdateScrollChildRect then
        XyExportScrollFrame:UpdateScrollChildRect()
    end
    local saveBtn = _getglobal("XyExportSaveButton")
    if saveBtn then
        if type(WriteCustomFile) == "function" or type(ExportFile) == "function" or type(WriteFile) == "function" then
            saveBtn:Show()
        else
            saveBtn:Hide()
        end
    end
    _getglobal("XyExportFrame"):Show()
end

function Xy_FixZero(num)
    return (num < 10) and ("0" .. num) or num
end

function Xy_Date()
    local t = date("*t");
    return strsub(t.year,3) .. "-" .. Xy_FixZero(t.month) .. "-" .. Xy_FixZero(t.day) .. " " ..
           Xy_FixZero(t.hour) .. ":" .. Xy_FixZero(t.min) .. ":" .. Xy_FixZero(t.sec);
end

function XyAddDkp(player, score)
    if not IsLeader then return end
    if not player or not score then return end
    local info = getXyInfo(player)
    if info then
        info["dkp"] = (_tonumber(info["dkp"]) or (DefaultDKP or 4)) + score
        XyTracker_ScheduleListUpdate(); XyQuery(player, score); syncXyPlayer(info)
    end
end

function XyMinusDkp(player, score)
    if not IsLeader then return end
    if not player or not score then return end
    local info = getXyInfo(player)
    if info then
        info["dkp"] = (_tonumber(info["dkp"]) or (DefaultDKP or 4)) - score
        XyTracker_ScheduleListUpdate(); XyQuery(player, -score); syncXyPlayer(info)
    end
end

function XySortOptions(method)
    if Xy_SortOptions.method == method then
        Xy_SortOptions.itemway = (Xy_SortOptions.itemway == "asc") and "desc" or "asc"
    else
        Xy_SortOptions.method  = method
        Xy_SortOptions.itemway = "asc"
    end
    Xy_SortDkp(); XyTracker_UpdateList();
end

function Xy_SortDkp()
    table.sort(XyArray, Xy_CompareDkps);
end

-- [FIX] The old `(way=="asc") and (c1<c2) or (c1>c2)` idiom breaks when
-- `c1<c2` is false: Lua's `and/or` falls through to `(c1>c2)` regardless of
-- `way`, so an ascending sort returned true for BOTH c1<c2 and c1>c2 pairs.
-- That's not a valid strict ordering, and table.sort's quicksort can walk
-- off the end of the array when fed one -- which is what the "attempt to
-- index a2 (a nil value)" crash on column-header click actually was.
function Xy_CompareDkps(a1, a2)
    local method = Xy_SortOptions["method"]
    local way    = Xy_SortOptions["itemway"]
    local c1, c2 = a1[method], a2[method]
    if method == "dkp" then  -- Ensure numeric comparison
        c1 = tonumber(c1) or 0
        c2 = tonumber(c2) or 0
    else  -- string columns (name/class/xy): avoid comparing a missing field
        c1 = c1 or ""
        c2 = c2 or ""
    end
    if way == "asc" then
        return c1 < c2
    else
        return c1 > c2
    end
end

function ExtractItemName(xy)
    if string.find(xy, "|Hitem:") then
        local _, _, name = string.find(xy, "|h%[(.-)%]|h")
        return name or xy
    end
    return xy
end

-- Show a real item tooltip when hovering a row's SR column, instead of the
-- plain colored item-name text. Reads the full raw link straight back off
-- the FontString (SetText/GetText round-trips it unchanged, escape codes
-- and all), so no separate storage is needed.
--
-- When ClassicAPI is installed, GameTooltip:SetItemByID + C_Item's cache
-- check/request avoid the "Retrieving item information" placeholder for
-- items the client hasn't seen yet; without ClassicAPI this degrades to
-- the plain vanilla GameTooltip:SetHyperlink path, so it still works on a
-- client running none of the referenced mods.
-- Optional AtlasLoot v4.2+ O(1) drop-source lookup (returns boss/raid/profession string or nil)
local function GetAtlasLootSource(itemID)
    if not itemID then return nil end
    if type(AtlasLoot) == "table" and type(AtlasLoot.TooltipStringsItem) == "table" then
        local src = AtlasLoot.TooltipStringsItem[itemID]
        if type(src) == "string" and src ~= "" then
            return src
        end
    end
    return nil
end

local function TooltipAlreadyContainsText(tt, needle)
    if not tt or not needle or needle == "" then return false end
    local n = tt:NumLines() or 0
    local startLine = n > 6 and (n - 5) or 1
    for i = startLine, n do
        local fs = _getglobal("GameTooltipTextLeft" .. i)
        local txt = fs and fs:GetText()
        if txt and strfind(txt, needle, 1, true) then
            return true
        end
    end
    return false
end

function XyTracker_RowOnEnter(self)
    local id     = self:GetID()
    local xyText = _getglobal("XyFrameListButton" .. id .. "Xy")
    local xy     = self.rawXy or (xyText and xyText:GetText())
    if not xy or xy == "" or xy == "---NOSR---" then return end

    XyTracker_HoveredRow = self
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")

    local shownFirst = false
    for hyperlink, itemName in strgfind(xy, "|H(item:[%-%d:]+)|h%[(.-)%]|h") do
        local _, _, itemIDStr = strfind(hyperlink, "^item:(%d+)")
        local itemID = _tonumber(itemIDStr)
        local src = GetAtlasLootSource(itemID)
        if not shownFirst then
            if itemID and C_Item and C_Item.IsItemDataCachedByID and not C_Item.IsItemDataCachedByID(itemID) then
                C_Item.RequestLoadItemDataByID(itemID)  -- warms the cache for next hover; this pass may still show name-only
            end

            if itemID and GameTooltip.SetItemByID then
                GameTooltip:SetItemByID(itemID)
            else
                GameTooltip:SetHyperlink(hyperlink)
            end
            if src and not TooltipAlreadyContainsText(GameTooltip, src) then
                GameTooltip:AddLine("Drop: " .. src, 0.6, 0.85, 1.0)
            end
            shownFirst = true
        else
            -- Tooltip can only show full stats for one item; list any
            -- additional SR'd items by name underneath it (with AtlasLoot boss source if available).
            if src then
                GameTooltip:AddLine(itemName .. " |cff99ccff(" .. src .. ")|r", 1, 1, 1)
            else
                GameTooltip:AddLine(itemName, 1, 1, 1)
            end
        end
    end

    if shownFirst then
        GameTooltip:Show()
    elseif xy ~= "" then
        GameTooltip:SetText("SR (Text): " .. xy, 1, 1, 1)
        GameTooltip:Show()
    end
end

local XyRowContextMenuFrame = CreateFrame("Frame", "XyRowContextMenuFrame", UIParent, "UIDropDownMenuTemplate")
local XyRowContextMember = nil

local function XyTracker_InitRowMenu()
    if not XyRowContextMember or XyRowContextMember == "" then return end
    local member = XyRowContextMember

    UIDropDownMenu_AddButton({ text = member, isTitle = 1, notCheckable = 1 })
    UIDropDownMenu_AddButton({
        text = "Query SR to Raid",
        notCheckable = 1,
        func = function() XyQuery(member) end
    })
    UIDropDownMenu_AddButton({
        text = "Copy Name",
        notCheckable = 1,
        func = function() XyTracker_CopyToClipboard(member, member) end
    })
    UIDropDownMenu_AddButton({
        text = "Whisper Remind SR",
        notCheckable = 1,
        func = function()
            SendChatMessage("Please submit your SR in raid chat: XY [itemlink]", "WHISPER", nil, member)
        end
    })
    if IsLeader then
        UIDropDownMenu_AddButton({
            text = "+1 DKP",
            notCheckable = 1,
            func = function() XyAddDkp(member, 1) end
        })
        UIDropDownMenu_AddButton({
            text = "-1 DKP",
            notCheckable = 1,
            func = function() XyMinusDkp(member, 1) end
        })
        UIDropDownMenu_AddButton({
            text = "Clear SR",
            notCheckable = 1,
            func = function()
                local info = getXyInfo(member)
                if info then
                    info["xy"] = "---NOSR---"
                    XyTracker_UpdateList()
                    syncXy()
                end
            end
        })
    end
end

function XyTracker_RowOnClick(self, button)
    if button ~= "RightButton" then return end
    local id = self:GetID()
    local nameFS = getglobal("XyFrameListButton" .. id .. "Name")
    local member = nameFS and nameFS:GetText()
    if not member or member == "" then return end

    XyRowContextMember = member
    UIDropDownMenu_Initialize(XyRowContextMenuFrame, XyTracker_InitRowMenu, "MENU")
    ToggleDropDownMenu(1, nil, XyRowContextMenuFrame, "cursor", 0, 0)
end

-- Return SR list string for an item, matched by itemID rather than display
-- name. Name-based matching (XYLIST1 below) can't tell apart two items that
-- happen to share a name (recolors, different-tier items with the same
-- title, enchanted/suffixed variants) -- itemID can't collide that way.
-- Used when the tooltip hooks below can get a real itemID (ClassicAPI's
-- GameTooltip:GetItem()); falls back to XYLIST1(name) when they can't.
-- O(1) indexed SR list lookup by itemID (eliminates per-hover full XyArray gfind scans)
function XYLIST1byID(itemID)
    if XyArray == nil or not itemID then return nil end
    XyTracker_EnsureIndex()
    local list = xyByItemId[_tostring(itemID)]
    if not list then return nil end
    local num = tgetn(list)
    if num == 0 then return nil end

    local defDkp = DefaultDKP or 4
    local parts = {}
    local p = 0
    for i = 1, num do
        local info = list[i]
        local color = ClasstoColor(info["class"])
        local dkp = info["dkp"] or defDkp
        if p == 3 then
            parts[i] = "\n " .. color .. info["name"] .. "|r(" .. dkp .. "dkp)"
            p = 0
        else
            parts[i] = " " .. color .. info["name"] .. "|r(" .. dkp .. "dkp)"
        end
        p = p + 1
    end
    return "\n SR: " .. tconcat(parts) .. "|cff9FFFA0\n  --total (" .. num .. ") ppl SR--\n|r"
end

-- AtlasLoot tooltip: show SR players when hovering items
if AtlasLootTooltip then
    Xytooltip = CreateFrame("Frame", "Xytooltip", AtlasLootTooltip)
    Xytooltip:SetScript("OnShow", function()
        local namelist
        if AtlasLootTooltip.GetItem then  -- ClassicAPI extension: real itemID, no name collisions
            local _, _, itemID = AtlasLootTooltip:GetItem()
            namelist = itemID and XYLIST1byID(itemID)
        end
        if not namelist then
            local left1 = getglobal("AtlasLootTooltipTextLeft1")
            local Itemname = left1 and left1:GetText()
            namelist = Itemname and XYLIST1(Itemname)
        end
        if namelist then
            AtlasLootTooltip:AddLine(namelist)
            AtlasLootTooltip:Show()
        end
    end)
end

-- GameTooltip: show SR players when hovering items in world
if GameTooltip then
    Xytooltip2 = CreateFrame("Frame", "Xytooltip2", GameTooltip)
    Xytooltip2:SetScript("OnShow", function()
        local namelist
        if GameTooltip.GetItem then  -- ClassicAPI extension: real itemID, no name collisions
            local _, _, itemID = GameTooltip:GetItem()
            namelist = itemID and XYLIST1byID(itemID)
        end
        if not namelist then
            local left1 = getglobal("GameTooltipTextLeft1")
            local Itemname = left1 and left1:GetText()
            -- Try as item name, then as player name
            namelist = Itemname and (XYLIST1(Itemname) or XYLISTbyPlayer(Itemname))
        end
        if namelist then
            GameTooltip:AddLine(namelist)
            GameTooltip:Show()
        end
    end)
end

-- ItemRefTooltip: show SR players when clicking item links in chat
if ItemRefTooltip then
    Xytooltip3 = CreateFrame("Frame", "Xytooltip3", ItemRefTooltip)
    Xytooltip3:SetScript("OnShow", function()
        local namelist
        if ItemRefTooltip.GetItem then  -- ClassicAPI extension: real itemID, no name collisions
            local _, _, itemID = ItemRefTooltip:GetItem()
            namelist = itemID and XYLIST1byID(itemID)
        end
        if not namelist then
            local left1 = getglobal("ItemRefTooltipTextLeft1")
            local Itemname = left1 and left1:GetText()
            namelist = Itemname and XYLIST1(Itemname)
        end
        if namelist then
            ItemRefTooltip:AddLine(namelist)
            ItemRefTooltip:Show()
        end
    end)
end

-- Returns a WoW color code for the given class name.
-- [FIX] Added else fallback to prevent nil concatenation crash when class is unknown.
-- [FIX] class is now stored as GetRaidRosterInfo's locale-independent token
-- (e.g. "HUNTER", uppercase) rather than the localized display name, so
-- lowercase it before matching -- this still also matches old saved data
-- that has the class stored lowercase from before that change.
function ClasstoColor(class)
    class = class and string.lower(class) or ""
    if     class == 'warrior' then return "|cffC79C6E"
    elseif class == 'shaman'  then return "|cff2773FF"
    elseif class == 'druid'   then return "|cffFF7D0A"
    elseif class == 'rogue'   then return "|cffFFF569"
    elseif class == 'mage'    then return "|cff69CCFF"
    elseif class == 'paladin' then return "|cffF58CBA"
    elseif class == 'priest'  then return "|cffFFFFFF"
    elseif class == 'warlock' then return "|cff9482C9"
    elseif class == 'hunter'  then return "|cffABD473"
    else                           return "|cffFFFFFF"  -- Default white (handles unknown/non-English class names)
    end
end

-- Maps GetRaidRosterInfo's locale-independent class token to a readable
-- English name for the Class column / export / broadcast text. Falls back
-- to returning whatever was passed in unchanged, so old saved data (or a
-- sync packet from someone still on a previous addon version) doesn't
-- break -- it just won't be prettified until it self-heals (see
-- XyTracker_UpdateList, which refreshes every current member's class
-- token from the local client on each update).
local CLASS_TOKEN_TO_DISPLAY = {
    WARRIOR = "Warrior", PALADIN = "Paladin", HUNTER = "Hunter",
    ROGUE   = "Rogue",   PRIEST  = "Priest",   SHAMAN = "Shaman",
    MAGE    = "Mage",    WARLOCK = "Warlock",  DRUID  = "Druid",
}
function ClassDisplayName(class)
    if not class or class == "" then return "" end
    return CLASS_TOKEN_TO_DISPLAY[string.upper(class)] or class
end

-- Return SR list string for an item (single-item SR per player)
function XYLIST(Iname)
    if XyArray == nil then return nil end
    local num = 0; local itemname = ""; local NOW
    for i = 1, getn(XyArray) do
        local name = XyArray[i]["name"]
        local xy   = XyArray[i]["xy"] or ""
        local _, _, xy_name = string.find(xy, "|h%[(.-)%]|h|r")
        if xy_name and xy_name == Iname then
            local color = ClasstoColor(XyArray[i]["class"])
            itemname = itemname .. " " .. color .. name .. "|r(" .. XyArray[i]["dkp"] .. "dkp)"
            NOW = xy_name; num = num + 1
        end
    end
    if itemname ~= "" and NOW then
        return "[" .. NOW .. "]" .. "|cffFFFF00(" .. num .. ")|r ppl sr:" .. itemname
    end
    return nil
end

-- Return SR list string for an item (O(1) indexed fast-path for both linked & plain-text SRs)
function XYLIST1(Iname)
    if XyArray == nil or not Iname or Iname == "" then return nil end
    XyTracker_EnsureIndex()
    local list = xyByItemName[strlower(Iname)]
    if list then
        local num = tgetn(list)
        if num > 0 then
            local defDkp = DefaultDKP or 4
            local parts = {}
            local p = 0
            for i = 1, num do
                local info = list[i]
                local color = ClasstoColor(info["class"])
                local dkp = info["dkp"] or defDkp
                if p == 3 then
                    parts[i] = "\n " .. color .. info["name"] .. "|r(" .. dkp .. "dkp)"
                    p = 0
                else
                    parts[i] = " " .. color .. info["name"] .. "|r(" .. dkp .. "dkp)"
                end
                p = p + 1
            end
            return "\n SR: " .. tconcat(parts) .. "|cff9FFFA0\n  --total (" .. num .. ") ppl SR--\n|r"
        end
    end
    -- Fallback for stripped/cleaned plain-text punctuation variants
    local defDkp = DefaultDKP or 4
    local cleanIname = safeCleanString(Iname)
    if cleanIname == "" then return nil end
    local parts = {}
    local num = 0; local p = 0
    for i = 1, tgetn(XyArray) do
        local info = XyArray[i]
        local xy   = info["xy"] or ""
        if xy ~= "" and not strfind(xy, "|Hitem:", 1, true) then
            for item_name in strgfind(xy, "%[(.-)%]") do
                local cleanPlain = safeCleanString(item_name)
                if cleanPlain ~= "" and cleanPlain == cleanIname then
                    num = num + 1
                    local color = ClasstoColor(info["class"])
                    local dkp = info["dkp"] or defDkp
                    if p == 3 then
                        parts[num] = "\n " .. color .. info["name"] .. "|r(" .. dkp .. "dkp)"
                        p = 0
                    else
                        parts[num] = " " .. color .. info["name"] .. "|r(" .. dkp .. "dkp)"
                    end
                    p = p + 1
                end
            end
        end
    end
    if num > 0 then
        return "\n SR: " .. tconcat(parts) .. "|cff9FFFA0\n  --total (" .. num .. ") ppl SR--\n|r"
    end
    return nil
end

-- Return SR info string for a player by name (O(1) player & itemID lookup + optional EN translation)
function XYLISTbyPlayer(playername)
    if XyArray == nil or not playername or playername == "" then return nil end
    XyTracker_EnsureIndex()
    local defDkp = DefaultDKP or 4

    local _, _, extracted = strfind(playername, " (%S+)")
    playername = extracted or playername

    local info = xyByPlayer[playername]
    if not info then return nil end
    local rawXy = info["xy"] or ""
    if rawXy == "" or rawXy == "---NOSR---" then return nil end
    local dkp = info["dkp"] or defDkp

    local num = 0
    local _, _, firstItemId = strfind(rawXy, "|Hitem:(%d+):")
    if firstItemId and xyByItemId[firstItemId] then
        num = tgetn(xyByItemId[firstItemId])
    else
        local _, _, extracted2 = strfind(rawXy, "|h%[(.-)%]|h")
        local playxy = extracted2 or rawXy
        local n = tgetn(XyArray)
        for i = 1, n do
            local xy = XyArray[i]["xy"] or ""
            if xy ~= "" and xy ~= "---NOSR---" then
                local _, _, xy_name = strfind(xy, "|h%[(.-)%]|h")
                xy_name = xy_name or xy
                if xy_name and xy_name == playxy then
                    num = num + 1
                end
            end
        end
    end

    local displayXy = XyTracker_TranslateXyString(rawXy)
    return " SR: " .. displayXy .. " (" .. dkp .. "dkp)\n   |cff9FFFA0--(" .. num .. ") ppl SR--|r"
end

-- Update the SR manager name display at the bottom of the frame
function XyTracker_UpdateLeaderText()
    local leaderText = getglobal("XyTrackerFrameLeaderName")
    if leaderText then
        if LeaderName and LeaderName ~= "" then
            leaderText:SetText("Manager: " .. LeaderName)
            leaderText:Show()
        else
            leaderText:SetText("")
            leaderText:Hide()
        end
    end
end
