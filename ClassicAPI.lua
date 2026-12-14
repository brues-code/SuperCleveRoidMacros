--[[
    ClassicAPI.lua - ClassicAPI Integration Layer

    ClassicAPI is a client mod (sibling to Nampower/SuperWoW) that backports the
    modern C_* API into the 1.12.1 Lua environment. It is a HARD REQUIREMENT of
    this addon (ClassicAPI v1.22.0+, which added C_Spell.IsSpellReactiveReady
    and PLAYER_IN_COMBAT_CHANGED;
    v1.21.0 added WEAPON_ENCHANT_CHANGED;
    v1.18.10 added UNIT_TARGET; v1.18.0 made C_Spell.IsSpellInRange gate on the target;
    v1.17.0 made GetSpellInfo castTime the player's;
    v1.15.10 added PLAYER_SWING; v1.15.8 scoped
    GetMouseButtonClicked to the click dispatch; v1.15.0 added
    frame:RegisterUnitEvent), so the
    wrappers below call the API directly — no fallbacks. The load-time requirement
    check (Core.lua) uses IsAvailable() to warn when the DLL is missing and
    HasMinimumVersion() when it's too old; users who don't want ClassicAPI should
    run the upstream addon.

    The minimum is not advisory: Utility.lua calls frame:RegisterUnitEvent at file
    scope, so an older ClassicAPI aborts that chunk and leaves most of the addon
    undefined. Raise the Core.lua minimum in step with any new API adopted at file
    scope.

    Detection: the global CLASSIC_API_VERSION is defined once the client has
    booted, encoded as X*10000 + Y*100 + Z for a vX.Y.Z tag (untagged dev builds
    report the sentinel 99999999). See ClassicAPI docs/API.md.

    Currently used for:
    - C_UnitAuras: dispel-type detection (Magic/Curse/Disease/Poison) on any unit,
      powering the [magic]/[curse]/[disease]/[poison]/[dispellable] conditionals.
    - GetUnitSpeed / IsFalling: the [moving] conditional.
    - PLAYER_SWING: the attack timers (Conditionals.lua) behind [swingtimer],
      [rangedtimer], [noslamclip], [slamdelay], [nonextslamclip] and
      [norangedclip].
]]

local _G = _G or getfenv(0)
local CleveRoids = _G.CleveRoids

-- Force table creation if not already a table (guards against addon conflicts)
if type(CleveRoids.ClassicAPI) ~= "table" then
    CleveRoids.ClassicAPI = {}
end
local API = CleveRoids.ClassicAPI

--------------------------------------------------------------------------------
-- VERSION DETECTION
--------------------------------------------------------------------------------

-- Returns the loaded version as major, minor, patch (0, 0, 0 if absent).
function API.GetVersion()
    local v = CLASSIC_API_VERSION or 0
    local major = math.floor(v / 10000)
    local minor = math.floor(v / 100) - major * 100
    return major, minor, v - math.floor(v / 100) * 100
end

-- True if the ClassicAPI client mod is loaded at all.
function API.IsAvailable()
    return CLASSIC_API_VERSION ~= nil
end

-- Check if the loaded ClassicAPI meets a minimum version (major, minor, patch).
function API.HasMinimumVersion(reqMajor, reqMinor, reqPatch)
    local v = CLASSIC_API_VERSION
    if not v then return false end
    local req = (reqMajor or 0) * 10000 + (reqMinor or 0) * 100 + (reqPatch or 0)
    return v >= req
end

--------------------------------------------------------------------------------
-- C_UnitAuras
--------------------------------------------------------------------------------

-- Scan one aura range of `unit` (filter = "HELPFUL" or "HARMFUL") for an aura
-- matching the dispel type. Uses the positional C_UnitAuras.UnitAura (added in
-- ClassicAPI v1.12.1, below this addon's minimum) -- no table allocated per slot, with
-- dispelName as the 4th return. The filtered index self-terminates at the end of
-- the range (nil name); 48 is a backstop over vanilla's 32 helpful / 16 harmful slots.
local function scanDispel(unit, filter, dispelType, wantAny)
    local i = 1
    while i <= 48 do
        local name, _, _, dispelName = C_UnitAuras.UnitAura(unit, i, filter)
        if not name then return false end
        if dispelName and dispelName ~= "" and (wantAny or dispelName == dispelType) then
            return true
        end
        i = i + 1
    end
    return false
end

-- True if `unit` has an aura of the given dispel type.
--   dispelType: "Magic" | "Curse" | "Disease" | "Poison", or "any"/nil for any
--               dispellable aura (any non-empty dispelName).
--   helpful:    true  -> scan buffs   (offensive dispel / strip / purge)
--               false -> scan debuffs (defensive cleanse, default)
function API.UnitHasDispelType(unit, dispelType, helpful)
    if not unit or not UnitExists(unit) then return false end
    local filter = helpful and "HELPFUL" or "HARMFUL"
    local wantAny = (dispelType == nil or dispelType == "any")
    return scanDispel(unit, filter, dispelType, wantAny)
end

-- First matching aura on `unit` by spellID, or nil. With no filter it walks the
-- whole aura array (helpful then harmful), so it finds a debuff even when it has
-- overflowed into an NPC's buff slots -- no 16+32 slot scan, no UnitIsPlayer
-- gate. filter ("HELPFUL"/"HARMFUL") restricts the search. Returns the modern
-- AuraData (spellId, name, applications, duration, expirationTime, dispelName, ...).
function API.GetUnitAuraBySpellID(unit, spellID, filter)
    if not unit or not spellID then return nil end
    return C_UnitAuras.GetUnitAuraBySpellID(unit, spellID, filter)
end

-- First matching aura on `unit` by spell NAME, or nil. Same whole-array search as
-- GetUnitAuraBySpellID; the name is case-sensitive and locale-resolved, so pass it
-- in the client's locale (what C_Spell.GetSpellName returns). filter
-- ("HELPFUL"/"HARMFUL") restricts the search. Prefer the by-ID variant for
-- portability where a spellID is known.
function API.GetAuraDataBySpellName(unit, spellName, filter)
    if not unit or not spellName or spellName == "" then return nil end
    return C_UnitAuras.GetAuraDataBySpellName(unit, spellName, filter)
end

--------------------------------------------------------------------------------
-- GetUnitSpeed
--------------------------------------------------------------------------------

-- Normal unmounted run speed in yards/second; treated as 100% on the speed
-- scale used by the [moving] conditional.
local BASE_RUN_SPEED = 7.0

-- Player's current speed as a percentage of normal run speed (100 = run).
function API.GetPlayerSpeedPercent()
    return ((GetUnitSpeed("player") or 0) / BASE_RUN_SPEED) * 100
end

--------------------------------------------------------------------------------
-- Equipment Set
--------------------------------------------------------------------------------

-- True if the saved equipment set named `name` is currently equipped -- every
-- resolvable item in its target slot (a missing bank-stored piece doesn't
-- disqualify, matching C_EquipmentSet.GetEquipmentSetInfo's isEquipped). Name is
-- an exact, case-sensitive match per GetEquipmentSetID. Returns false for an
-- unknown name or a client without the EquipmentSet API. Powers [equipset]/
-- [noequipset]; the swap side is the reclaimed /equipset command.
function API.IsEquipmentSetEquipped(name)
    if not name or name == "" then return false end
    local setID = C_EquipmentSet.GetEquipmentSetID(name)
    if not setID then return false end
    local _, _, _, isEquipped = C_EquipmentSet.GetEquipmentSetInfo(setID)
    return isEquipped and true or false
end

-- Icon of the saved equipment set named `name` (exact, case-sensitive), or nil
-- for an unknown name.
function API.GetEquipmentSetIcon(name)
    local setID = C_EquipmentSet.GetEquipmentSetID(name)
    if not setID then return nil end
    local _, icon = C_EquipmentSet.GetEquipmentSetInfo(setID)
    return icon
end

--------------------------------------------------------------------------------
-- Weapon Enchant
--------------------------------------------------------------------------------

-- Temporary weapon-enchant state for a slot: "mh" (main), "oh" (off), or
-- "ranged". Returns hasEnchant, expirationMs, charges, enchantID. The enchantID
-- comes from ClassicAPI's modern C_Item.GetWeaponEnchantInfo 12-tuple (the
-- vanilla global omits it), so [mhenchant] can tell WHICH imbue is applied, not
-- just that one exists. Falls back to the vanilla 6-tuple global (enchantID nil,
-- no ranged slot) when the C_Item version is unavailable.
function API.GetWeaponEnchant(slot)
    local hasM, mExp, mChg, mID, hasO, oExp, oChg, oID, hasR, rExp, rChg, rID =
        C_Item.GetWeaponEnchantInfo()
    if slot == "oh" then
        return hasO, oExp, oChg, oID
    elseif slot == "ranged" then
        return hasR, rExp, rChg, rID
    end
    return hasM, mExp, mChg, mID
end

-- Localized name of an item-enchant ID (poison/oil/sharpening stone/permanent),
-- read straight from SpellItemEnchantment.dbc via ClassicAPI -- or nil for an
-- unknown id / a client without C_Item.GetEnchantInfo. Lets [mhenchant:Name]
-- resolve the applied enchant's name without scraping the weapon tooltip.
function API.GetEnchantName(enchantID)
    if not enchantID or enchantID == 0 then return nil end
    local info = C_Item.GetEnchantInfo(enchantID)
    return info and info.name or nil
end

--------------------------------------------------------------------------------
-- Spell
--------------------------------------------------------------------------------

-- Whether `unit` is in range of `spell`: true, false, or nil when the check does
-- not apply -- a rangeless spell (self buff, Arcane Explosion), an absent unit,
-- or a unit the spell cannot be cast at (a heal on an enemy, a damage spell on a
-- friend, the wrong creature type). The engine's own range check, the one the
-- action-button range coloring uses, so melee reach and min range match the
-- client. `spell` is a spellID or a spellbook name, optionally with "(Rank N)";
-- `unit` is any token or GUID string; @Name targets are resolved to one first
-- (CleveRoids.ResolveUnit).
function API.IsSpellInRange(spell, unit)
    if not spell or not unit then return nil end
    return C_Spell.IsSpellInRange(spell, unit)
end
