--[[
    NampowerAPI.lua - the parts of Nampower SuperCleveRoidMacros still uses:
    version detection and feature flags, the spell queue settings and channel
    stop, aura-cap slot reads, the GCD, and raw unit health. Nampower v3.0+ is
    required, so these call it without feature checks. Everything else reads
    ClassicAPI.
]]

local _G = _G or getfenv(0)
local CleveRoids = _G.CleveRoids

-- Force table creation if not already a table (guards against addon conflicts)
if type(CleveRoids.NampowerAPI) ~= "table" then
    CleveRoids.NampowerAPI = {}
end
local API = CleveRoids.NampowerAPI

--------------------------------------------------------------------------------
-- VERSION DETECTION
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
-- CAST AND GCD (v2.18+)
--------------------------------------------------------------------------------

-- Cached spell ID for GCD queries via GetSpellIdCooldown
local _gcdProbeSpellId = nil

-- Get GCD remaining in milliseconds
-- Uses GetSpellIdCooldown (works for instant casts) with GetCastInfo as fast-path
function API.GetGCDRemainingMs()
    -- Fast path: GetCastInfo reports GCD during active casts/channels
    local ok, info = pcall(GetCastInfo)
    if ok and info and info.gcdRemainingMs and info.gcdRemainingMs > 0 then
        return info.gcdRemainingMs
    end

    -- GetSpellIdCooldown reads GCD from spell history (works after instant casts)
    -- Probe spell: the first spell in the spellbook
    if not _gcdProbeSpellId then
        local name = GetSpellName(1, BOOKTYPE_SPELL)
        if name then
            _gcdProbeSpellId = GetSpellIdForName(name)
        end
    end
    if _gcdProbeSpellId then
        local cd = GetSpellIdCooldown(_gcdProbeSpellId)
        if cd and cd.gcdCategoryRemainingMs and cd.gcdCategoryRemainingMs > 0 then
            return cd.gcdCategoryRemainingMs
        end
    end

    return 0
end

-- Stop channeling early on the next tick
-- Only works if NP_QueueChannelingSpells is enabled
function API.StopChannelNextTick()
    ChannelStopCastingNextTick()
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
    return _G.GetPlayerAuraDuration(auraSlot)
end

-- Count occupied player buff slots using GetPlayerAuraDuration (v2.30+)
-- Returns: count of occupied buff slots (0-32)
function API.CountPlayerBuffSlots()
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
-- Returns: count of occupied debuff slots (0-16)
function API.CountPlayerDebuffSlots()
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
    return GetUnitField(unitToken, "health") or UnitHealth(unitToken)
end

function API.GetUnitMaxHealth(unitToken)
    return GetUnitField(unitToken, "maxHealth") or UnitHealthMax(unitToken)
end
