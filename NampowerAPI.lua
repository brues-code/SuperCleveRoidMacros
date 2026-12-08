--[[
    NampowerAPI.lua - the parts of Nampower SuperCleveRoidMacros still uses:
    version detection and feature flags, the spell queue settings and channel
    stop, aura-cap slot reads, item location, the GCD, and raw unit health.
    Everything else reads ClassicAPI.
]]

local _G = _G or getfenv(0)
local CleveRoids = _G.CleveRoids

-- Force table creation if not already a table (guards against addon conflicts)
if type(CleveRoids.NampowerAPI) ~= "table" then
    CleveRoids.NampowerAPI = {}
end
local API = CleveRoids.NampowerAPI

--------------------------------------------------------------------------------
-- VERSION DETECTION AND FEATURE FLAGS
--------------------------------------------------------------------------------

-- Cached version info (set during initialization)
API._version = { major = 0, minor = 0, patch = 0, initialized = false }

-- Get Nampower version as major, minor, patch
-- Returns 0, 0, 0 if Nampower not installed
function API.GetVersion()
    if API._version.initialized then
        return API._version.major, API._version.minor, API._version.patch
    end

    if GetNampowerVersion then
        local major, minor, patch = GetNampowerVersion()
        API._version.major = major or 0
        API._version.minor = minor or 0
        API._version.patch = patch or 0
    end
    API._version.initialized = true

    return API._version.major, API._version.minor, API._version.patch
end

-- Check if installed version meets minimum requirement
function API.HasMinimumVersion(reqMajor, reqMinor, reqPatch)
    local major, minor, patch = API.GetVersion()

    if major > reqMajor then
        return true
    elseif major == reqMajor then
        if minor > reqMinor then
            return true
        elseif minor == reqMinor and patch >= (reqPatch or 0) then
            return true
        end
    end
    return false
end

-- Version requirements for each feature
-- Format: { major, minor, patch, globalFunction (optional verification) }
local VERSION_REQUIREMENTS = {
    SpellQueue                 = { 2, 0, 0, "QueueSpellByName" },
    GetCurrentCastingInfo      = { 2, 0, 0, "GetCurrentCastingInfo" },
    GetSpellRec                = { 2, 8, 0, "GetSpellRec" },
    GetItemStats               = { 2, 8, 0, "GetItemStats" },
    GetUnitData                = { 2, 8, 0, "GetUnitData" },
    GetUnitField               = { 2, 8, 0, "GetUnitField" },
    EnhancedSpellFunctions     = { 2, 12, 0 },
    FindPlayerItemSlot         = { 2, 18, 0, "FindPlayerItemSlot" },
    GetCastInfo                = { 2, 18, 0, "GetCastInfo" },
    GetSpellIdCooldown         = { 2, 18, 0, "GetSpellIdCooldown" },
    ChannelStopCastingNextTick = { 2, 18, 0, "ChannelStopCastingNextTick" },
    AuraCastEvents             = { 2, 20, 0 },  -- AURA_CAST_ON_SELF/OTHER events
    AuraDurationEvents         = { 2, 30, 0 },
    GetPlayerAuraDuration      = { 2, 30, 0, "GetPlayerAuraDuration" },
    PlayerIsRooted             = { 2, 36, 0, "PlayerIsRooted" },
    CastSpellByNameUnitToken   = { 2, 37, 0 },  -- CastSpellByName accepts a unit token as 2nd param
    UnitGuidEvents             = { 2, 39, 0 },  -- UNIT_HEALTH_GUID, UNIT_MANA_GUID, etc.
    KeyEvents                  = { 2, 41, 0 },  -- KEY_DOWN / KEY_UP events
}

-- Check if a specific feature is available
-- Uses both version check AND function existence verification
local function HasFeature(featureName)
    local req = VERSION_REQUIREMENTS[featureName]
    if not API.HasMinimumVersion(req[1], req[2], req[3]) then
        return false
    end
    if req[4] then
        return _G[req[4]] ~= nil
    end
    return true
end

-- Feature flags: quick boolean lookups, filled once at load
API.features = {}
do
    local f = API.features
    f.hasNampower = HasFeature("SpellQueue")
    f.hasGetCurrentCastingInfo = HasFeature("GetCurrentCastingInfo")
    f.hasGetSpellRec = HasFeature("GetSpellRec")
    f.hasGetItemStats = HasFeature("GetItemStats")
    f.hasGetUnitData = HasFeature("GetUnitData")
    f.hasGetUnitField = HasFeature("GetUnitField")
    f.hasFindPlayerItemSlot = HasFeature("FindPlayerItemSlot")
    f.hasGetCastInfo = HasFeature("GetCastInfo")
    f.hasGetSpellIdCooldown = HasFeature("GetSpellIdCooldown")
    f.hasChannelStopCastingNextTick = HasFeature("ChannelStopCastingNextTick")
    f.hasAuraCastEvents = HasFeature("AuraCastEvents")
    f.hasAuraDurationEvents = HasFeature("AuraDurationEvents")
    f.hasGetPlayerAuraDuration = HasFeature("GetPlayerAuraDuration")
    f.hasPlayerIsRooted = HasFeature("PlayerIsRooted")
    f.hasCastSpellByNameUnitToken = HasFeature("CastSpellByNameUnitToken")
    f.hasUnitGuidEvents = HasFeature("UnitGuidEvents")
    f.hasKeyEvents = HasFeature("KeyEvents")

    -- Enhanced spell functions: verify by testing
    f.hasEnhancedSpellFunctions = HasFeature("EnhancedSpellFunctions")
    if f.hasEnhancedSpellFunctions and GetSpellTexture then
        local success, result = pcall(function()
            return GetSpellTexture("Attack")
        end)
        f.hasEnhancedSpellFunctions = success and (result ~= nil)
    end
end

--------------------------------------------------------------------------------
-- NAMPOWER SETTINGS ACCESS
--------------------------------------------------------------------------------

-- Defaults of the queue CVars read below
local defaultSettings = {
    NP_QueueCastTimeSpells = "1",
    NP_QueueInstantSpells = "1",
    NP_QueueChannelingSpells = "1",
    NP_QueueTargetingSpells = "1",
    NP_QueueOnSwingSpells = "0",
    NP_QueueSpellsOnCooldown = "1",
}

-- Get a Nampower setting value
-- Priority: NampowerSettings addon (per-character) > CVar > default
local function GetSetting(settingName)
    if Nampower and Nampower.db and Nampower.db.profile then
        if Nampower.db.profile.per_character_settings and Nampower.db.profile[settingName] ~= nil then
            return Nampower.db.profile[settingName]
        end
    end

    local cvarValue = GetCVar(settingName)
    if cvarValue then
        return cvarValue
    end

    return defaultSettings[settingName]
end

-- Get a Nampower setting as a boolean
local function GetSettingBool(settingName)
    local value = GetSetting(settingName)
    if type(value) == "boolean" then
        return value
    end
    return value == "1" or value == true
end

-- Check if spell queuing is enabled for a given spell type
function API.IsQueueingEnabled(spellType)
    if not API.features.hasNampower then
        return false
    end

    if spellType == "cast" or spellType == "casttime" then
        return GetSettingBool("NP_QueueCastTimeSpells")
    elseif spellType == "instant" or spellType == "gcd" then
        return GetSettingBool("NP_QueueInstantSpells")
    elseif spellType == "channel" or spellType == "channeling" then
        return GetSettingBool("NP_QueueChannelingSpells")
    elseif spellType == "targeting" or spellType == "aoe" then
        return GetSettingBool("NP_QueueTargetingSpells")
    elseif spellType == "onswing" or spellType == "swing" then
        return GetSettingBool("NP_QueueOnSwingSpells")
    elseif spellType == "cooldown" then
        return GetSettingBool("NP_QueueSpellsOnCooldown")
    end

    -- Default: all queuing enabled
    return GetSettingBool("NP_QueueCastTimeSpells")
end

--------------------------------------------------------------------------------
-- ITEM LOCATION (v2.18+)
--------------------------------------------------------------------------------

-- Fast item lookup using v2.18 FindPlayerItemSlot
-- Returns item info table compatible with CleveRoids.Items format:
--   { name, itemId, inventoryID } for equipped items
--   { name, itemId, bagID, slot } for bag items
-- Returns nil if item not found
function API.FindItemFast(itemIdOrName)
    if not itemIdOrName or not FindPlayerItemSlot then return nil end

    local bag, slot = FindPlayerItemSlot(itemIdOrName)
    if not slot then return nil end

    local itemInfo = {}
    if bag == nil then
        -- Equipped item - Nampower returns 1-indexed slot directly
        -- (matches WoW API's GetInventoryItemLink which is also 1-indexed)
        local link = GetInventoryItemLink("player", slot)
        if link then
            local _, _, itemId = string.find(link, "item:(%d+)")
            local _, _, name = string.find(link, "|h%[(.-)%]|h")
            itemInfo.inventoryID = slot
            itemInfo.itemId = tonumber(itemId)
            itemInfo.name = name
            itemInfo._source = "nampower_equipped"
            return itemInfo
        end
    else
        local link = GetContainerItemLink(bag, slot)
        if link then
            local _, _, itemId = string.find(link, "item:(%d+)")
            local _, _, name = string.find(link, "|h%[(.-)%]|h")
            local _, count = GetContainerItemInfo(bag, slot)
            itemInfo.bagID = bag
            itemInfo.slot = slot
            itemInfo.itemId = tonumber(itemId)
            itemInfo.name = name
            itemInfo.count = count or 1
            itemInfo._source = "nampower_bag"
            return itemInfo
        end
    end
    return nil
end

-- Check if an item is equipped in a specific slot (fast)
-- Returns true if item matches by ID or name
function API.IsItemInSlot(itemIdOrName, inventorySlot)
    if not itemIdOrName or not inventorySlot then return false end

    -- Use native v2.18 GetEquippedItem if available
    if GetEquippedItem then
        local slotInfo = GetEquippedItem("player", inventorySlot) -- 1-indexed (1-19)
        if slotInfo and slotInfo.itemId then
            local checkId = tonumber(itemIdOrName)
            if checkId then
                return slotInfo.itemId == checkId
            end
            local itemName = C_Item.GetItemNameByID(slotInfo.itemId)
            if itemName then
                return string.lower(itemName) == string.lower(itemIdOrName)
            end
        end
        return false
    end

    -- Fallback: use GetInventoryItemLink
    local link = GetInventoryItemLink("player", inventorySlot)
    if not link then return false end

    local checkId = tonumber(itemIdOrName)
    if checkId then
        local _, _, currentId = string.find(link, "item:(%d+)")
        return currentId and tonumber(currentId) == checkId
    else
        local _, _, currentName = string.find(link, "|h%[(.-)%]|h")
        return currentName and string.lower(currentName) == string.lower(itemIdOrName)
    end
end

--------------------------------------------------------------------------------
-- CAST AND GCD (v2.18+)
--------------------------------------------------------------------------------

-- Get detailed information about current cast/channel
-- Returns table with: castId, spellId, guid, castType, castStartS, castEndS,
--                     castRemainingMs, castDurationMs, gcdEndS, gcdRemainingMs
-- Returns nil if no active cast
local function ReadCastInfo()
    if API.features.hasGetCastInfo and GetCastInfo then
        local ok, result = pcall(GetCastInfo)
        if ok then
            return result
        end
    end

    -- Fallback: use GetCurrentCastingInfo (less detailed, v2.0+)
    if API.features.hasGetCurrentCastingInfo and GetCurrentCastingInfo then
        local castId, _, _, _, channeling = GetCurrentCastingInfo()
        if castId and castId > 0 then
            return {
                spellId = castId,
                castType = channeling == 1 and 3 or 0,  -- 3 = CHANNEL, 0 = NORMAL
            }
        end
    end

    return nil
end

-- Cached spell ID for GCD queries via GetSpellIdCooldown
local _gcdProbeSpellId = nil

-- Get GCD remaining in milliseconds
-- Uses GetSpellIdCooldown (works for instant casts) with GetCastInfo as fast-path
function API.GetGCDRemainingMs()
    -- Fast path: GetCastInfo reports GCD during active casts/channels
    local info = ReadCastInfo()
    if info and info.gcdRemainingMs and info.gcdRemainingMs > 0 then
        return info.gcdRemainingMs
    end

    -- Primary path: GetSpellIdCooldown reads GCD from spell history (works after instant casts)
    if API.features.hasGetSpellIdCooldown and _G.GetSpellIdCooldown then
        -- Get a probe spell ID: first spell in the spellbook
        if not _gcdProbeSpellId then
            local name = GetSpellName(1, BOOKTYPE_SPELL)
            if name and _G.GetSpellIdForName then
                _gcdProbeSpellId = _G.GetSpellIdForName(name)
            end
        end
        if _gcdProbeSpellId then
            local cd = _G.GetSpellIdCooldown(_gcdProbeSpellId)
            if cd and cd.gcdCategoryRemainingMs and cd.gcdCategoryRemainingMs > 0 then
                return cd.gcdCategoryRemainingMs
            end
        end
    end

    return 0
end

-- Stop channeling early on the next tick
-- Only works if NP_QueueChannelingSpells is enabled
function API.StopChannelNextTick()
    if API.features.hasChannelStopCastingNextTick and ChannelStopCastingNextTick then
        ChannelStopCastingNextTick()
        return true
    end
    return false
end

--------------------------------------------------------------------------------
-- AURA SPELL IDS AND SLOTS
--------------------------------------------------------------------------------

-- Hook UnitBuff/UnitDebuff to append spell IDs when SuperWoW is not available
-- SuperWoW extends these to return spell IDs as extra return values.
-- Without SuperWoW, we use GetUnitField(unit, "aura") to look up spell IDs.
-- GetUnitField "aura" returns [1-32]=buff spellIDs, [33-48]=debuff spellIDs
local function InstallAuraSpellIdHooks()
    if CleveRoids.hasSuperwow then return end  -- SuperWoW already provides spell IDs
    if not _G.GetUnitField then return end     -- Need GetUnitField for aura data

    local _origUnitBuff = _G.UnitBuff
    local _origUnitDebuff = _G.UnitDebuff

    -- UnitBuff(unit, index) => texture, stacks, spellID
    _G.UnitBuff = function(unit, index)
        local texture, stacks = _origUnitBuff(unit, index)
        if not texture then return nil end

        local spellID = nil
        local auras = _G.GetUnitField(unit, "aura")
        if auras then
            -- Buff index i maps to aura slot i (1-based)
            spellID = auras[index]
            if spellID and spellID <= 0 then spellID = nil end
        end

        return texture, stacks, spellID
    end

    -- UnitDebuff(unit, index) => texture, stacks, debuffType, spellID
    _G.UnitDebuff = function(unit, index)
        local texture, stacks, debuffType = _origUnitDebuff(unit, index)
        if not texture then return nil end

        local spellID = nil
        local auras = _G.GetUnitField(unit, "aura")
        if auras then
            -- Debuff index i maps to aura slot 32 + i (1-based)
            spellID = auras[32 + index]
            if spellID and spellID <= 0 then spellID = nil end
        end

        return texture, stacks, debuffType, spellID
    end
end

-- Initialize the API module
function API.Initialize()
    InstallAuraSpellIdHooks()
end

-- Get player aura duration info by raw slot index (v2.30+)
-- auraSlot: 0-based raw aura slot (0-31 = buffs, 32-47 = debuffs)
-- Returns: spellId, durationMs, expirationTimeMs (or nil if unavailable)
function API.GetPlayerAuraDuration(auraSlot)
    if not API.features.hasGetPlayerAuraDuration or not _G.GetPlayerAuraDuration then
        return nil, nil, nil
    end
    return _G.GetPlayerAuraDuration(auraSlot)
end

-- Count occupied player buff slots using GetPlayerAuraDuration (v2.30+)
-- Returns: count of occupied buff slots (0-32), or nil if unavailable
function API.CountPlayerBuffSlots()
    if not API.features.hasGetPlayerAuraDuration or not _G.GetPlayerAuraDuration then
        return nil
    end
    local count = 0
    for i = 0, 31 do
        local spellId = _G.GetPlayerAuraDuration(i)
        if spellId and spellId > 0 then
            count = count + 1
        end
    end
    return count
end

-- Count occupied player debuff slots using GetPlayerAuraDuration (v2.30+)
-- Returns: count of occupied debuff slots (0-16), or nil if unavailable
function API.CountPlayerDebuffSlots()
    if not API.features.hasGetPlayerAuraDuration or not _G.GetPlayerAuraDuration then
        return nil
    end
    local count = 0
    for i = 32, 47 do
        local spellId = _G.GetPlayerAuraDuration(i)
        if spellId and spellId > 0 then
            count = count + 1
        end
    end
    return count
end

--------------------------------------------------------------------------------
-- RAW UNIT HEALTH
--------------------------------------------------------------------------------

-- Absolute health via GetUnitField; UnitHealth gives a percentage for units
-- outside the group
function API.GetUnitHealth(unitToken)
    if API.features.hasGetUnitField and GetUnitField then
        local val = GetUnitField(unitToken, "health")
        if val then return val end
    end
    return UnitHealth(unitToken)
end

function API.GetUnitMaxHealth(unitToken)
    if API.features.hasGetUnitField and GetUnitField then
        local val = GetUnitField(unitToken, "maxHealth")
        if val then return val end
    end
    return UnitHealthMax(unitToken)
end
