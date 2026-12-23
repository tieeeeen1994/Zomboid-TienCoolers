--[[
    Tien's Coolers - loot.

    Bags of ice turn up wherever the pre-outbreak world kept them frozen: shop display
    freezers first, then household and garage chest freezers.
]]

require "Items/ProceduralDistributions"
require "TienCoolers/TienCooler_Shared"

local FREEZERS = {
    FreezerFrozenFood   = 10,
    FreezerIceCream     = 8,
    FreezerGeneric      = 3,
    FreezerHoarder      = 5,
    FreezerRich         = 3,
    FreezerGarage       = 4,
    FreezerFarmStorage  = 4,
    SafehouseFreezer    = 3,
    CrateChestFreezer   = 4,
}

local ICE_BAG = "TienCoolers.IceBag"

-- Where the bag of ice sits in a loot list, which goes name, weight, name, weight.
local function findIce(items)
    for i = 1, #items, 2 do
        if items[i] == ICE_BAG then return i end
    end
    return nil
end

-- Put ice into the freezer lists, or take it back out, to match the sandbox setting.
-- Returns whether anything had to change.
local function applyIceLoot()
    local wanted = TienCoolers.opt("SpawnIceInLoot", true) == true
    local changed = false
    for listName, weight in pairs(FREEZERS) do
        local distribution = ProceduralDistributions.list[listName]
        local items = distribution and distribution.items
        local at = items and findIce(items)
        if items and wanted and not at then
            table.insert(items, ICE_BAG)
            table.insert(items, weight)
            changed = true
        elseif at and not wanted then
            table.remove(items, at + 1)
            table.remove(items, at)
            changed = true
        end
    end
    return changed
end

-- The setting is not always known in time. Continuing a single player save, IsoWorld.init
-- fires OnPreDistributionMerge, then loads the save's sandbox settings, then has
-- ItemPickerJava.Parse read these lists, so the merge only ever sees the default and
-- "Spawn Ice in Freezers" switched off did nothing after the first session. So look again
-- once the settings are in, which is still before any of the world is loaded, and have the
-- lists read again if they changed. A dedicated server and a new game know the setting
-- from the start and change nothing here, and a client rolls no loot.
local function checkIceLoot()
    if isClient() then return end
    if applyIceLoot() then ItemPickerJava.Parse() end
end

Events.OnPreDistributionMerge.Add(applyIceLoot)
Events.OnInitGlobalModData.Add(checkIceLoot)
