--[[
    Tien's Coolers - shared core.

    Build 42 slows food rot only for containers whose parent IsoObject is a powered
    fridge/freezer (Food.updateAge -> isInFridge/isInFreezer + sourceGrid:haveElectricity).
    A cooler carried in your inventory has no parent object, so there is no vanilla hook
    to hang portable cooling on. Instead this mod asks the game to bring each item's
    ageing up to date, measures how much it applied since the last pass, and gives part
    of that ageing back, which produces exactly the same result as a slower rot rate and
    needs no per-tick presence. Asking first is not a detail: nothing ages food on its
    own in single player, so left alone the ageing arrives in lumps far larger than the
    pass that has to rebate them. See CF.ageFood.
]]

TienCoolers = TienCoolers or {}
local CF = TienCoolers

-- Keep in step with modversion in mod.info. The client and the server compare these
-- at login: a dedicated server only picks up a new Workshop build when it restarts,
-- and half this mod lives on the server, so a stale one fails in ways that look like
-- bugs (nothing works on the ground, nothing works in a fridge).
CF.VERSION = "1.5.6"

-- Prints what the mod is doing with containers it does not own, on both machines, at
-- most a line a minute. Set true when a server needs tracing.
CF.DEBUG = false

function CF.debug(fmt, ...)
    if CF.DEBUG then
        print("TienCoolers: " .. string.format(fmt, ...))
    end
end

CF.ICE_BAG = "TienCoolers.IceBag"
CF.ICE_BAG_TAINTED = "TienCoolers.IceBagTainted"

-- fullType -> cooling power, where 1.0 is one full bag of ice.
-- Other mods may add their own cold sources to this table.
CF.IceSources = {
    ["TienCoolers.IceBag"] = 1.0,
    ["TienCoolers.IceBagTainted"] = 1.0,
}

-- fullType -> the fluid a cold source melts back into, by name, for the ones that are
-- water at all. A Cold Pack is gel and has no entry. Ice made from tainted water is its
-- own item, because freezing is not filtering: what went in dirty comes out dirty.
CF.Meltwater = {
    ["TienCoolers.IceBag"] = "Water",
    ["TienCoolers.IceBagTainted"] = "TaintedWater",
}

-- fullType -> what the bag weighs with nothing in it, for the cold sources whose weight
-- is the water frozen inside them. The rest of a bag of ice is WaterPerBag litres, at
-- the one unit of weight a litre that B42 gives water in a bottle, and it goes as the
-- ice melts. A Cold Pack keeps its own weight. Other mods may add their own.
CF.IceWeights = {
    ["TienCoolers.IceBag"] = 0.1,
    ["TienCoolers.IceBagTainted"] = 0.1,
}

-- fullType -> order of use, lowest first. The bags a bag of ice can be frozen in, which
-- have to be empty. Every vanilla item that shows up as a Plastic Bag counts, the grocery
-- bags that spawn full included, and garbage bags go last because they are worth more as
-- containers. Other mods may add their own.
CF.PlasticBags = {
    ["Base.Plasticbag"] = 1,
    ["Base.Plasticbag_Bags"] = 1,
    ["Base.Plasticbag_Clothing"] = 1,
    ["Base.GroceryBag1"] = 1,
    ["Base.GroceryBag2"] = 1,
    ["Base.GroceryBag3"] = 1,
    ["Base.GroceryBag4"] = 1,
    ["Base.GroceryBag5"] = 1,
    ["Base.GroceryBagGourmet"] = 1,
    ["Base.Garbagebag"] = 2,
    ["Base.Bag_TrashBag"] = 2,
}

-- What a spent bag of ice leaves behind when nobody recorded what it was frozen in: one
-- found in a freezer, or one made before bags were needed.
CF.PLASTIC_BAG = "Base.Plasticbag"

-- fullType -> true. Bags that behave as insulated coolers.
-- Other mods may add their own cooler bags to this table.
CF.CoolerBags = {
    ["Base.Cooler"] = true,
    ["Base.Cooler_Beer"] = true,
    ["Base.Cooler_Meat"] = true,
    ["Base.Cooler_Soda"] = true,
    ["Base.Cooler_Seafood"] = true,
}

-- Food.getFoodRotSpeed(), keyed by SandboxVars.FoodRotSpeed.
local ROT_SPEED = { 1.7, 1.4, 1.0, 0.7, 0.4 }

-- Food.getFridgeFactor(), keyed by SandboxVars.FridgeFactor (the "Refrigeration
-- Effectiveness" sandbox option). Vanilla applies this to powered fridges *and*
-- freezers; a cooler is measured as a fraction of it.
local FRIDGE_FACTOR = { 0.4, 0.3, 0.2, 0.1, 0.03, 0.0 }

-- ISInventoryPane tints a row blue whenever getHeat() < 1, at the strength of
-- getInvHeat() = 1 - (heat - 0.2) / 0.8. A powered fridge sets 0.2, so ice matches it
-- and a cooler reads a shade warmer.
CF.ICE_HEAT = 0.2
CF.COOLER_HEAT = 0.35

local MAX_NESTING = 3

function CF.opt(name, default)
    local vars = SandboxVars and SandboxVars.TienCoolers
    if not vars then return default end
    local v = vars[name]
    if v == nil then return default end
    return v
end

-- The one beta switch, off by default, so a save that updates plays exactly as it did.
-- On, ice behaves like the water it is made of: tainted water makes tainted ice, a new
-- bag of ice needs a plastic bag to freeze in, meltwater can be caught, a melted bag
-- fills again only from water set to freeze beside it, water freezes at a steady rate
-- into bags, and a bag weighs the water in it.
function CF.reworkedIce()
    return CF.opt("ReworkedIce", false) == true
end

function CF.worldHours()
    return GameTime.getInstance():getWorldAgeHours()
end

function CF.foodRotSpeed()
    local v = SandboxVars and SandboxVars.FoodRotSpeed
    return ROT_SPEED[v] or 1.0
end

function CF.fridgeFactor()
    local v = SandboxVars and SandboxVars.FridgeFactor
    return FRIDGE_FACTOR[v] or 0.2
end

-- "Cooling Strength" is how much of a working fridge's cooling a cooler manages, so the
-- rot rate is read off the line between no cooling at all and whatever the player's
-- Refrigeration Effectiveness gives a real fridge: 1 makes the two equal, the default 0.5
-- gets a cooler half way there, 0 leaves food to rot as though the box were empty. The
-- slider stops at 1, so a box of melting ice can never beat a machine and there is no
-- hidden floor to make the setting lie about what it does. Reading it against the fridge
-- also means the mod follows a modded or dialled-down refrigeration game for free.
function CF.coolFactor()
    local strength = CF.opt("CoolStrength", 0.5)
    if strength < 0.0 then strength = 0.0 end
    if strength > 1.0 then strength = 1.0 end
    return 1.0 - strength * (1.0 - CF.fridgeFactor())
end

-- Percent of its frozenness food loses an hour in the open: Food.updateFreezing thaws it
-- from 100 to 0 in an hour and a half.
CF.THAW_RATE = 100.0 / 1.5

-- The same scale for thawing. A powered fridge makes frozen food take twice as long to
-- thaw, whatever Refrigeration Effectiveness says, so that is the end a Cooling Strength
-- of 1 reaches, and a cooler never beats a fridge at this either.
function CF.thawFactor()
    local strength = CF.opt("CoolStrength", 0.5)
    if strength < 0.0 then strength = 0.0 end
    if strength > 1.0 then strength = 1.0 end
    return 1.0 - strength * 0.5
end

-- An item's modData if it has any, else nil. getModData() creates a table on an item that
-- has none, and most of what a pass walks past is loot this mod never wrote anything on.
local function notes(item)
    if item:hasModData() then return item:getModData() end
    return nil
end
CF.notes = notes

-- Where in the world an item is, however many bags deep: its square, and the car it is in
-- if it is in one. Nil for a square nobody can name.
--
-- The holder is asked before the parent, because a bag that was dropped once keeps the
-- spot it lay on as its container's parent after it is picked up again.
local function whereabouts(item)
    for _ = 1, 8 do
        if item:hasWorldItem() then return item:getWorldItem():getSquare(), nil end
        local container = item:getContainer()
        if not container then return nil, nil end
        local holder = container:getContainingItem()
        if not holder then
            local parent = container:getParent()
            if not parent then return nil, nil end
            local car = nil
            if instanceof(parent, "BaseVehicle") then
                car = parent
            elseif instanceof(parent, "IsoPlayer") then
                car = parent:getVehicle()
            end
            return parent:getSquare(), car
        end
        item = holder
    end
    return nil, nil
end

-- The air around an item, in Celsius: the weather outdoors, the room indoors, a car's
-- cabin in a car, and whatever a stove or a campfire beside it adds. This is the number
-- the game works a character's own temperature out from.
function CF.airTemperature(item)
    local cm = getClimateManager()
    if not cm then return 20.0 end
    local ok, temp = pcall(function()
        local square, car = whereabouts(item)
        if not square then return cm:getTemperature() end
        if car then return cm:getAirTemperatureForSquare(square, car) end
        return cm:getAirTemperatureForSquare(square)
    end)
    return ok and temp or 20.0
end

-- Ice melts faster in a Kentucky summer than in a January cold snap, and not at all in
-- air at or below freezing.
function CF.tempMult(item)
    local temp = CF.airTemperature(item)
    if temp <= 0 then return 0.0 end
    local m = 0.5 + temp / 40.0
    if m > 2.0 then m = 2.0 end
    return m
end

function CF.isCoolerBag(item)
    return item ~= nil and CF.CoolerBags[item:getFullType()] == true
end

-- Returns the cooling power of item if it is a cold source, otherwise nil.
function CF.icePower(item)
    if not item then return nil end
    local ft = item:getFullType()
    local power = CF.IceSources[ft]
    if power then return power end

    if ft == "Base.Coldpack" and CF.opt("UseColdpacks", true) then
        power = CF.opt("ColdpackPower", 0.4)
        -- Nil rather than zero: a zero-power cold source is still a cold source
        -- everywhere else in here, and consumeIce divides by the power to work out how
        -- much of a bag it spent. Turning the strength down to nothing means off.
        if power and power > 0 then return power end
    end
    return nil
end

-- Bags of ice are drainables so the vanilla UI shows how much is left; anything else
-- (a Coldpack, say) carries its charge in modData.
--
-- A drainable cannot hold the real number, though. B42 keeps the charge as an integer
-- count of uses - setCurrentUsesFloat is `uses = round(f / useDelta)`, and
-- getCurrentUsesFloat hands back `uses * useDelta` - so at the bag's UseDelta of 0.02 the
-- field only holds fiftieths. A pass one game minute long melts about 0.0003 of a bag,
-- which rounds straight back to the use it started on. Every pass. So ice in a cooler
-- you are carrying, ticked every game minute, never melts at all, while the same bag
-- left on the floor - ticked rarely, and five times faster - empties normally, and in
-- multiplayer the two copies drift until the bag reads full in your hands and empty the
-- moment you set it down.
--
-- So the exact charge is ours, in modData, and the item's own field is the display of
-- it. If something outside this mod moves that field - a fresh copy streamed from the
-- server, a player using the item - it disagrees by more than rounding can explain, and
-- the item wins.
function CF.getCharge(item)
    local md = item:getModData()

    if instanceof(item, "DrainableComboItem") then
        local shown = item:getCurrentUsesFloat()
        local exact = md.tcCharge
        if exact == nil then return shown end

        local step = item:getUseDelta()
        if step == nil or step <= 0 then step = 1.0 end
        -- Rounding can never account for a whole step, so anything past that is somebody
        -- else's doing.
        if math.abs(shown - exact) > step then return shown end
        return exact
    end

    if md.tcCharge == nil then md.tcCharge = 1.0 end
    return md.tcCharge
end

-- The charge, without telling anyone. The server uses this for what a client reports
-- about its own bags, where sending the number straight back would be worse than
-- useless: ItemStatsPacket applies a drainable's charge as `(int)(maxUses * usedDelta)`,
-- which truncates, and at several charges (0.98, 0.92, 0.8 among them) that lands a whole
-- use below the one sent. CF.getCharge reads a gap of more than a step as a correction, so
-- the client's bag can lose a use each time the server answers it.
function CF.storeCharge(item, value)
    if value < 0 then value = 0 end
    if value > 1 then value = 1 end

    item:getModData().tcCharge = value

    if instanceof(item, "DrainableComboItem") then
        item:setUsedDelta(value)   -- the bar the player sees, to the nearest use
    end
    CF.updateIceWeight(item, value)
    return value
end

-- Weigh a bag of ice by the water in it: the empty bag, plus WaterPerBag litres for a
-- full one and the matching share of that for a partly melted one. So the weight follows
-- the sandbox setting, and melting into a bottle moves the weight across rather than
-- making or losing any.
--
-- Only with Reworked Ice on. The script's Weight is the one the bag has always had, and
-- the game has no idea the item should get lighter: DrainableComboItem.updateWeight does nothing for an item
-- with no WeightEmpty and no ReplaceOnDeplete, which is what keeps it from overwriting
-- this. A custom weight is saved with the item and travels with it when it is sent.
-- Every machine works it out from the charge for itself, like everything else here.
function CF.updateIceWeight(item, charge)
    local empty = CF.IceWeights[item:getFullType()]
    if not empty then return end

    -- Off, a bag weighs what its script says, and one weighed while the switch was on
    -- goes back to that.
    if not CF.reworkedIce() then
        if item:isCustomWeight() then
            local script = item:getScriptItem()
            local weight = script and script:getActualWeight()
            if weight then
                item:setActualWeight(weight)
                item:setWeight(weight)
            end
            item:setCustomWeight(false)
        end
        return
    end

    local weight = empty + CF.opt("WaterPerBag", 5.0) * (charge or CF.getCharge(item))
    item:setCustomWeight(true)
    item:setActualWeight(weight)
    item:setWeight(weight)
end

function CF.setCharge(item, value)
    value = CF.storeCharge(item, value)

    if instanceof(item, "DrainableComboItem") then
        CF.syncCharge(item)
    else
        CF.syncModData(item)
    end
    return value
end

-- True on the machine allowed to create an item, or to change how much fluid one holds,
-- anywhere at all: the server, or the game itself offline. In B42 sendAddItemToContainer
-- and sendItemStats only do anything on a server, so a plastic bag a client hands back or
-- water a client pours into a bottle exists on that client alone. The server never has it
-- and never saves it, and moving the thing later asks the server for an item it does not
-- know about.
function CF.mayCreate()
    return not isClient()
end

-- Whether clearing this spent bag away is the server's job wherever it is. It is when
-- something has to happen along with the removal that only a server can do: a plastic bag
-- to hand back, or the last of the meltwater to pour (see CF.settleIce). A client that
-- removed the ice itself, which B42 would let it do, would leave the server with no bag
-- of ice to notice was spent, and neither would ever happen.
--
-- With Reworked Ice off and no plastic bag owed, nothing comes of the removal but the
-- removal, and it stays with whoever owns the container, exactly as before 1.5.0.
function CF.serverClearsIce(item)
    return CF.reworkedIce()
        or type(item:getModData().tcWrap) == "string"
end

-- Clear a spent bag of ice away and give back the bag it was frozen in, if one is owed.
--
-- A spent bag left in place is inert: its charge is zero, so it cools nothing and reads
-- as empty. Whoever may clear it does so on their next pass, and when that is the server
-- and the bag is in a client's hands, it is never more than a few seconds.
function CF.destroyIce(item)
    local container = item:getContainer()
    if not container then return end
    if CF.serverClearsIce(item) then
        if not CF.mayCreate() then return end
    elseif not CF.mayTransfer(container) then
        return
    end

    local wrapper = nil
    if CF.Meltwater[item:getFullType()] then
        wrapper = item:getModData().tcWrap
        if type(wrapper) ~= "string" and CF.reworkedIce() then
            wrapper = CF.PLASTIC_BAG
        end
    end

    CF.removeItem(container, item)
    if type(wrapper) == "string" then CF.addItem(container, wrapper) end
end

-- Pull an item's temperature down to `target`, never up: something just out of a freezer
-- stays as cold as it was. Vanilla lerps heat back towards the surrounding container
-- every update, so this is re-applied each pass and food warms up on its own once it
-- leaves the cooler or the ice runs out.
function CF.chill(item, target)
    if not CF.opt("ShowColdTint", true) then return end
    if not (instanceof(item, "Food") or instanceof(item, "DrainableComboItem")) then return end
    if item:getHeat() > target then
        item:setHeat(target)
    end
end

-- Container type strings the game itself treats as refrigerated. ItemContainer.isFreezer
-- is a plain string compare against "freezer" and nothing else, so anything the base game
-- or a mod names differently has to be listed rather than inferred.
CF.ColdContainerTypes = {
    fridge = true,
    freezer = true,
    icecream = true,
}

-- Whether the world object a container belongs to is refrigeration, asked of the sprite
-- rather than of the container.
--
-- This is what makes every freezer work rather than only the upright ones. A chest
-- freezer carries the Freezer tile property but no `container` property at all, so
-- IsoObject.createContainersFromSpriteProperties hands it a single container typed
-- "freezer" and it answers isFreezer(). An upright fridge carries both IsFridge and
-- Freezer and gets two, "fridge" and "freezer". But an object that names its container
-- something of its own *and* carries Freezer - a butcher's display case in the base game,
-- and whatever a furniture mod invents - gets that named container alongside the freezer
-- one, and the named half answers neither. Reading the object's properties catches all
-- three shapes, including kinds this mod has never heard of.
local function objectIsRefrigeration(inventory)
    local parent = inventory:getParent()
    if not parent then return false end

    -- Sprite properties are not guaranteed to exist on an arbitrary object, and the
    -- has() overloads are resolved by argument type on the Java side, so keep a bad
    -- container from taking the whole pass down with it.
    local ok, cold = pcall(function()
        local props = parent:getProperties()
        if not props then return false end
        return props:has("Freezer") == true or props:has("IsFridge") == true
    end)
    return ok and cold == true
end

-- A fridge or a freezer, whether or not it is running. Kept apart from the powered
-- check so the context menu can tell "this is not the right kind of container" from
-- "this is the right container and the power is out" - the second is a silent failure
-- otherwise, and looks exactly like the mod not working.
local function isColdContainer(inventory)
    if not inventory then return false end
    if inventory:isFridge() == true or inventory:isFreezer() == true then return true end
    if CF.ColdContainerTypes[inventory:getType()] then return true end
    return objectIsRefrigeration(inventory)
end
CF.isColdContainer = isColdContainer

local function containerIsCold(inventory)
    if not isColdContainer(inventory) then return false end
    return inventory:isPowered() == true
end
CF.containerIsCold = containerIsCold

--[[ Multiplayer ]]

-- The model is vanilla's. Food.updateAge() is never sent over the wire: every machine
-- recomputes it from a timestamp on the item (lastAged) plus state everyone already
-- agrees on - world time, whether the container is a powered fridge, the sandbox
-- settings - so all copies land on the same number without anyone being authoritative.
-- This mod works the same way. A pass is (state, elapsed time) in, new state out, so
-- every machine runs it against its own copy of a container and they converge. Nothing
-- has to be pushed, which is why a cooler on the floor updates live on the screen of
-- whoever is looking at it.
--
-- Only real transfers need one machine to decide, because two machines each doing one
-- means two of the item: creating bags of ice out of water, in particular. Those are
-- gated on CF.mayTransfer and otherwise left to the server, which clients nudge (see
-- CF.processAddress and TienCooler_Server.lua) so its copy - the one that gets saved -
-- keeps up and the transfers actually happen.
--
-- What a player carries is the one place that model is not enough. The server's copy of
-- a carried cooler is the one that gets saved when the player logs out, and B42 moves
-- items on the server and sends the result back, so taking a steak out of the cooler
-- hands the player the server's steak. That copy has to hold the carrying client's
-- numbers, not merely numbers worked out the same way, so the client reports them and
-- the server writes them in. See CF.reportCarried and onCarried in TienCooler_Server.lua.
--
-- Nothing below needs an isClient() guard: the vanilla send*/sync* helpers do nothing
-- offline, which is how vanilla itself calls them. What they do need is a player who is
-- standing somewhere - see placed().

-- Set by the server while it acts on a client's request, so the helpers below know
-- which connection to answer. nil everywhere else.
CF.syncPlayer = nil

local function syncingPlayer()
    return CF.syncPlayer or getSpecificPlayer(0)
end

-- Whether a player is far enough into the world to address a packet to.
--
-- A player object exists well before it is placed on the map, and the loot window is
-- built during that gap: ISPlayerData.createPlayerData makes the inventory UI, and making
-- it refreshes its container list, which fires OnRefreshInventoryWindowContainers and
-- runs a full pass of this mod. The packet is assembled before the game decides whether
-- it has anywhere to go, and assembling it works out where the item lives by reading
-- player.square, so a player who has not been put down yet takes the send down with a
-- NullPointerException out of ContainerID.setInventoryContainer. Offline included: the
-- send is a no-op, but the packet is built first and it is the building that throws.
--
-- getSquare() alone does not settle it. It answers with the square the player stands on
-- (IsoMovingObject.current) and only falls back to player.square, which the game copies
-- over from current during the player's own update. On a login the player is given a
-- current square before its first update, so getSquare() already says yes while
-- player.square is still nil, and the send throws all the same. Lua cannot read the
-- field, so a local player counts as placed only once it has been updated:
-- OnPlayerUpdate fires after the copy. A new character is a new object with nothing
-- copied yet, so it starts over. Players on other machines and on a server are not
-- updated here and keep the plain check.
local updated = {}

Events.OnCreatePlayer.Add(function(playerNum)
    updated[playerNum] = nil
end)

Events.OnPlayerUpdate.Add(function(player)
    if player:isLocalPlayer() then updated[player:getPlayerNum()] = true end
end)

local function placed(player)
    if player == nil or player:getSquare() == nil then return false end
    if player:isLocalPlayer() then return updated[player:getPlayerNum()] == true end
    return true
end

function CF.placed(player)
    return placed(player)
end

-- Whether a change made now could be announced, for callers that keep no record of the
-- change beyond the change itself and so had better not make it yet. True when there is
-- nobody to answer on at all, which is a dedicated server outside a request: the helpers
-- below have their own way through for that one.
function CF.canSync()
    local player = syncingPlayer()
    return player == nil or placed(player)
end

-- A drainable's remaining charge rides along with the item's stats.
function CF.syncCharge(item)
    sendItemStats(item)
end

-- So does what is left in a fluid container, which is how the vanilla fill and empty
-- actions push a jug's new level out. Without this the water drawn off to make ice
-- disappears only on the machine that did the drawing: every other client keeps drawing
-- a full bucket until something else makes it re-read the item, and picking it up then
-- reveals it was empty all along.
function CF.syncFluid(item)
    sendItemStats(item)
end

-- Item modData does not travel on its own; a Coldpack keeps its charge there.
function CF.syncModData(item)
    local player = syncingPlayer()
    if placed(player) then syncItemModData(player, item) end
end

-- Custom names (the "(Iced)" suffix) live in the item's fields.
--
-- A dedicated server outside a client's request has no player to answer on - no local
-- one, and nobody asked - so it broadcasts instead. That path addresses the item by its
-- own container rather than by a player, which is why it is not also the way out for a
-- player who merely has no square yet: there the answer is to wait, not to shout.
function CF.syncFields(item)
    local player = syncingPlayer()
    if player then
        if placed(player) then syncItemFields(player, item) end
    else
        item:syncItemFields()
    end
end

-- The car a cooler lies in, when `container` is that cooler's inside: in a trunk, a
-- glove box or on a seat. nil anywhere else.
--
-- The server's sendAddItemToContainer and sendRemoveItemFromContainer choose who to
-- tell from the container itself (GameServer ~2475, 42.21): the player carrying it,
-- else the players near its parent object, else near the bag's world item. A cooler in
-- a car has none of those - its container is only given a parent by being dropped, and
-- then keeps the spot it was dropped on - so ice cleared away or a plastic bag handed
-- back in a trunk cooler reached nobody, and the players kept seeing the old contents.
-- The address in the packet is fine (the car, the part, the cooler's id); only who gets
-- it was wrong. So the send is made with the car as the container's parent for the
-- length of the call, which builds and sends the packets there and then.
-- Zomboid Fixes B42's BagContentsSync does the same for every mod; both together are
-- harmless, since each puts back the parent it found.
local function carHolding(container)
    if not isServer() or container:getCharacter() then return nil end
    local holder = container:getContainingItem()
    if not holder or holder:getWorldItem() then return nil end
    local outer = holder:getContainer()
    if not outer or outer:getContainingItem() then return nil end
    local parent = outer:getParent()
    if parent and instanceof(parent, "BaseVehicle") then return parent end
    return nil
end

local function sendFrom(container, send)
    local car = carHolding(container)
    if not car then return send() end

    -- Put back even if the send throws: a cooler left parented to the car would be
    -- announced to that car's players wherever it went next.
    local parent = container:getParent()
    container:setParent(car)
    local ok, err = pcall(send)
    container:setParent(parent)
    if not ok then error(err) end
end

function CF.addItem(container, fullType)
    local item = container:AddItem(fullType)
    if item then
        sendFrom(container, function() sendAddItemToContainer(container, item) end)
    end
    return item
end

-- On a client this only ever runs on what its own player carries (CF.ownsContainer). Build
-- 42.23 made sendRemoveItemFromContainer a server-only call (LuaManager ~12311 in 42.23.0-RC4:
-- the client branch is gone), so a spent bag a client cleared stayed in the server's copy, the
-- one that is saved, and came back at the next login. So a client asks the server by command
-- instead, on 42.22 too (one path for both builds); the server's removal comes back to this
-- client as a no-op.
function CF.removeItem(container, item)
    container:Remove(item)
    if isClient() then
        local player = CF.carryingPlayer(container)
        if player and player:isLocalPlayer() then
            sendClientCommand(player, "TienCoolers", "removeCarried", { item = item:getID() })
        end
        return
    end
    sendFrom(container, function() sendRemoveItemFromContainer(container, item) end)
end

-- A cooler inside a backpack inside your inventory resolves to your inventory.
local function outermostContainer(inventory)
    for _ = 1, MAX_NESTING + 1 do
        local item = inventory:getContainingItem()
        if not item then break end
        local parent = item:getContainer()
        if not parent then break end
        inventory = parent
    end
    return inventory
end

-- True when this machine may add or remove items here. Everyone computes; only the
-- machine that owns a container is allowed to change what is in it.
function CF.mayTransfer(inventory)
    return CF.ownsContainer(inventory)
end

-- The player carrying this container, if one is, however deep it is buried: a cooler
-- inside a backpack on someone's back answers with that someone.
function CF.carryingPlayer(inventory)
    if not inventory then return nil end
    local parent = outermostContainer(inventory):getParent()
    if not parent or not instanceof(parent, "IsoPlayer") then return nil end
    return parent
end

-- True when this machine is the one whose writes to `inventory` will be kept.
function CF.ownsContainer(inventory)
    if not inventory then return false end

    local carrier = CF.carryingPlayer(inventory)

    -- On a client, what its own player carries and nothing else.
    if isClient() then
        return carrier ~= nil and carrier:isLocalPlayer() == true
    end

    -- Offline every container is this machine's, and on a server so is everything out
    -- in the world - but not what a *remote* player is carrying. That client ticks its
    -- own bags (see TienCooler_Client.lua) and the server ticks its copy of them too,
    -- which is fine for a computation and is two of the item for a transfer. The pass
    -- converges without anyone being authoritative; only adding and removing has to be
    -- one machine's job, and there it is the machine holding the bag.
    if carrier and isServer() and not carrier:isLocalPlayer() then return false end
    return true
end

-- Item containers cannot travel over the wire, but "the third container of the second
-- object at x,y,z" can. Returns nil for a container the server cannot look up again,
-- which includes the loot window's floor list (a UI-only container).
function CF.addressContainer(inventory)
    if not inventory then return nil end

    local part = inventory:getVehiclePart()
    if part then
        local vehicle = inventory:getVehicle()
        if not vehicle then return nil end
        return { v = vehicle:getId(), p = part:getId() }
    end

    -- Ask this before the parent: dropping a bag wraps it in an IsoWorldInventoryObject
    -- and calls IsoObject.setContainer, which makes that object the container's parent.
    -- So a bag on the ground does have a parent, it just is not one of the square's
    -- objects - it is one of its world objects, named by item id instead. Bags held by
    -- a player have no world item and fall through, as does the loot window's floor
    -- list, which has no containing item at all.
    local held = inventory:getContainingItem()
    if held and held:hasWorldItem() then
        return CF.addressGroundItem(held)
    end

    local parent = inventory:getParent()
    if not parent then return nil end

    local square = parent:getSquare()
    if not square then return nil end

    local objects = square:getObjects()
    for i = 0, objects:size() - 1 do
        if objects:get(i) == parent then
            return { x = square:getX(), y = square:getY(), z = square:getZ(),
                     o = i, c = parent:getContainerIndex(inventory) }
        end
    end
    return nil
end

-- The same for a single item lying on the ground, which is how a loose bag of ice or
-- a jug of water set down outside is named.
function CF.addressGroundItem(item)
    if not (item and item:hasWorldItem()) then return nil end
    -- Not item:getSquare(): that one answers with the square of the character holding
    -- the item, so it is nil for exactly the case this function exists for. The world
    -- object an item on the ground is drawn as is the thing that knows where it lies.
    local ground = item:getWorldItem():getSquare()
    if not ground then return nil end
    return { x = ground:getX(), y = ground:getY(), z = ground:getZ(), g = item:getID() }
end

function CF.resolveGroundItem(address)
    if type(address) ~= "table" or not address.g then return nil end
    local square = getSquare(address.x, address.y, address.z)
    if not square then return nil end

    local dropped = square:getWorldObjects()
    for i = 0, dropped:size() - 1 do
        local item = dropped:get(i):getItem()
        if item and item:getID() == address.g then return item end
    end
    return nil
end

-- The other half of addressContainer, run on the server against its own world.
function CF.resolveContainer(address)
    if type(address) ~= "table" then return nil end

    if address.v then
        local vehicle = getVehicleById(address.v)
        if not vehicle then return nil end
        local part = vehicle:getPartById(address.p)
        return part and part:getItemContainer() or nil
    end

    if not (address.x and address.y and address.z) then return nil end
    local square = getSquare(address.x, address.y, address.z)
    if not square then return nil end

    if address.g then
        local item = CF.resolveGroundItem(address)
        if item and item:IsInventoryContainer() then return item:getInventory() end
        return nil
    end

    if not (address.o and address.c) then return nil end
    local objects = square:getObjects()
    local index = math.floor(address.o)
    if index < 0 or index >= objects:size() then return nil end
    return objects:get(index):getContainerByIndex(math.floor(address.c))
end

--[[ Food ageing ]]

-- Hand back part of the thawing, the way CF.ageFood hands back part of the ageing. Runs
-- right after the game caught the item up. Returns true when the food would have thawed
-- by now but the cooler kept it frozen, so that the caller takes back its ageing too:
-- frozen food does not age.
--
-- tcThaw is how frozen the food was at the last look, tcFrozen whether the game called it
-- frozen then. The two are not the same thing: food is frozen from the moment it reaches
-- 100 until it is back at 0, and food on its way up to 100 is not frozen yet.
local function slowThaw(item, md, factor, dt, sameCooler)
    local left = item:getFreezingTime()
    local prev, wasFrozen = md.tcThaw, md.tcFrozen
    if left <= 0 and prev == nil then return false end

    local kept = false
    if sameCooler and prev ~= nil and left < prev and factor < 1.0 then
        local thawed, cap = prev - left, dt * CF.THAW_RATE
        local new = left
        if left > 0 then
            new = left + (thawed < cap and thawed or cap) * (1.0 - factor)
        elseif thawed <= cap + 0.01 then
            -- At 0 the game stops counting, so work out where the cooler would have it. More
            -- thawing than this interval has room for was done somewhere else, and food that
            -- came back thawed stays thawed.
            new = prev - cap * factor
        end
        if new > left then
            kept = wasFrozen == true and not item:isFrozen()
            item:setFreezingTime(new)
            if kept then
                item:setFrozen(true)
                -- The server's own catch-up may just have told everyone it thawed.
                sendItemStats(item)
            end
            left = item:getFreezingTime()
        end
    end

    if left > 0 then
        md.tcThaw, md.tcFrozen = left, item:isFrozen()
    else
        md.tcThaw, md.tcFrozen = nil, nil
    end
    return kept
end

-- Hand back part of the ageing the game applied to this item since we last saw it.
-- `dt` bounds how much of that ageing can have happened inside the cooler, so an item
-- dropped into a full cooler cannot claim credit for rotting it did on a shelf.
-- `thaw` is the same as `factor` for thawing, and left out where nothing slows it.
function CF.ageFood(item, factor, dt, rotSpeed, coolerId, thaw)
    if not instanceof(item, "Food") then return end

    -- The game does not age food as time passes. It ages food when something asks it
    -- to, from a timestamp on the item, and in single player the only thing that ever
    -- asks is ISInventoryPane - once a frame, for whichever container that window
    -- happens to be drawing:
    --
    --     if instanceof(item, 'InventoryItem') then item:updateAge() end
    --
    -- (Food.update() does the same, but only `if (GameServer.server)`.) So a cabbage in
    -- a cooler holds its age for as long as nobody looks and then jumps the whole gap in
    -- one frame when the player opens their inventory. That lump lands inside a single
    -- pass of ours, and a pass may only rebate the sliver of rot that could have
    -- happened since the pass before it - so an hour of rot arriving in a one-minute
    -- pass was rebated one minute's worth and the other fifty-nine were kept. A cooler
    -- preserved nothing at all unless the player sat with the inventory window open.
    --
    -- So ask for the catch-up here, before measuring. The game's clock for this item is
    -- then our clock, `aged` is exactly this interval's worth of rot, and the cap below
    -- goes back to meaning what it says. It is the same call the inventory pane makes,
    -- so nothing new happens to the item - it just happens on time.
    item:updateAge()

    local md = item:getModData()
    local age = item:getAge()
    local prev = md.tcAge

    if slowThaw(item, md, thaw or 1.0, dt, md.tcCooler == coolerId)
            and prev ~= nil and prev < age then
        item:setAge(prev)
        age = item:getAge()
    end

    -- Rotten food has nothing left to save, but only food that was rotten the last time we
    -- looked. A player back from a few days away brings the whole absence in one lump, and
    -- when that lump carries a steak past its rotten mark, asking isRotten() now would skip
    -- the rebate that should have kept it short of the mark: the steak stays rotten for good.
    local wasRotten = item:isRotten() and not (prev ~= nil and prev < item:getOffAgeMax())

    if item:isFrozen() or wasRotten or item:getOffAgeMax() >= 1000000000 then
        md.tcAge = age
        md.tcCooler = coolerId
        return
    end

    if prev == nil or md.tcCooler ~= coolerId or age < prev then
        md.tcAge = age
        md.tcCooler = coolerId
        return
    end

    local aged = age - prev
    if aged > 0 and factor < 1.0 then
        local cap = dt * rotSpeed / 24.0
        local cooled = aged < cap and aged or cap
        age = prev + (aged - cooled) + cooled * factor
        item:setAge(age)
        -- Food.age is a float and this is a Lua double, so read back what the item
        -- actually kept. Noting the number we meant to write instead leaves the two a
        -- rounding apart, and next pass that difference is measured as rot.
        age = item:getAge()
    end

    md.tcAge = age
    md.tcCooler = coolerId
end

--[[ Ice ]]

-- With Reworked Ice on, a bag of ice is the water frozen in it and nothing more. Whatever
-- melts leaves the bag, into a bottle set to catch it or onto the floor, so a melted bag
-- never refreezes by itself: it is topped up from water set to freeze in the same fridge or
-- freezer (see CF.processFreezing, further down). Off, it refreezes in any powered fridge
-- or freezer, as it always has.

-- Spend `amount` ice units across the bags in the cooler, emptiest bag first, and return
-- how much of a bagful each one melted, for CF.settleIce. A bag that runs out is left at
-- zero for CF.settleIce too, which pours the last of its water before it clears it away.
local function consumeIce(iceItems, amount)
    local melts = {}
    for _, entry in ipairs(iceItems) do
        if amount <= 0 then break end
        local charge = CF.getCharge(entry.item)
        local available = charge * entry.power
        local taken = available < amount and available or amount
        amount = amount - taken
        local left = charge - taken / entry.power
        if left <= 0.0001 then left = 0 end
        CF.setCharge(entry.item, left)
        melts[#melts + 1] = { item = entry.item, amount = charge - left }
    end
    return melts
end

--[[ Catching meltwater ]]

-- A container in a cooler can be set to catch the water from the ice melting beside it.
-- The mark is the player's choice, so it lives on the item like the freezing mark, and
-- it only means anything inside a cooler: CF.processItem clears it anywhere else, so a
-- bottle taken out and put back has to be set again.
function CF.isCatching(item)
    local md = notes(item)
    return md ~= nil and md.tcCatch == true
end

-- Part of Reworked Ice, off unless the sandbox turns it on.
function CF.meltwaterEnabled()
    return CF.reworkedIce()
end

function CF.canCatchMeltwater(item)
    if not CF.meltwaterEnabled() then return false end
    if not item or CF.icePower(item) then return false end
    local container = item:getContainer()
    local holder = container and container:getContainingItem()
    if not (holder and CF.isCoolerBag(holder)) then return false end
    local fc = item:getFluidContainer()
    local water = Fluid and Fluid.Water
    return fc ~= nil and water ~= nil and fc:canAddFluid(water) == true
end

-- CF.syncModData only reaches anyone from the server, so on a client this is local and
-- the mark travels by the setCatching command instead (see TienCooler_Client.lua).
function CF.startCatching(item)
    item:getModData().tcCatch = true
    CF.syncModData(item)
end

function CF.stopCatching(item)
    item:getModData().tcCatch = nil
    CF.syncModData(item)
end

-- What a cooler keeps cold: everything in it, and everything in the bags in it, so a
-- lunchbox put in a cooler is as cold as the steak beside it. A cooler inside a cooler is
-- not opened: it keeps its own ice and its own clock, and comes back in the second list
-- for the caller to run a pass of its own on.
local function coolerContents(inventory)
    local contents, coolers = {}, {}
    local function gather(container, depth)
        local list = container:getItems()
        for i = 0, list:size() - 1 do
            local item = list:get(i)
            if CF.isCoolerBag(item) then
                coolers[#coolers + 1] = item
            else
                contents[#contents + 1] = item
                if depth < MAX_NESTING and item:IsInventoryContainer() then
                    local inside = item:getInventory()
                    if inside then gather(inside, depth + 1) end
                end
            end
        end
    end
    gather(inventory, 0)
    return contents, coolers
end

-- Run what one bag has just melted, `water` bagfuls of it, into the catching containers,
-- in the order they sit in the cooler, as far as they have room.
--
-- Only water melting right now is poured. What melted with nothing set to catch it, and
-- what finds no room, is lost: setting a bottle later does not bring back water that
-- melted before it.
local function pourMeltwater(bag, water, catchers)
    if water <= 0.0001 then return end

    local name = CF.Meltwater[bag:getFullType()]
    if not name then return end                 -- a cold pack is gel, not water
    local fluid = Fluid and Fluid[name]
    if not fluid then return end

    local owed = water * CF.opt("WaterPerBag", 5.0)
    for _, catcher in ipairs(catchers) do
        if owed <= 0.0001 then break end
        local fc = catcher:getFluidContainer()
        if fc and fc:canAddFluid(fluid) then
            local room = fc:getFreeCapacity()
            local poured = room < owed and room or owed
            if poured > 0 then
                fc:addFluid(fluid, poured)
                CF.syncFluid(catcher)
                owed = owed - poured
            end
        end
    end
end

-- Pour what just melted in one cooler into whatever is catching it, then clear away the
-- bags with nothing left frozen in them. Pouring changes what the server keeps, so only a
-- server pours (CF.mayCreate), and a client sees the water arrive when the server's pass
-- sends it. Clearing away follows CF.destroyIce.
--
-- `melts` is a list of { item, amount }, how much of a bagful each bag melted in the pass
-- being settled. Nil for a pass that melted nothing: a cooler in a freezer, or the first
-- look at one.
function CF.settleIce(inventory, melts)
    if not inventory then return end

    local bags, catchers = {}, {}
    for _, item in ipairs((coolerContents(inventory))) do
        if CF.icePower(item) then
            bags[#bags + 1] = item
        elseif item:getContainer() == inventory and CF.isCatching(item)
                and item:getFluidContainer() then
            catchers[#catchers + 1] = item
        end
    end

    if melts and #catchers > 0 and CF.meltwaterEnabled() and CF.mayCreate() then
        for _, melt in ipairs(melts) do pourMeltwater(melt.item, melt.amount, catchers) end
    end

    -- CF.destroyIce decides who may clear each one.
    for _, bag in ipairs(bags) do
        if CF.getCharge(bag) <= 0.0001 then CF.destroyIce(bag) end
    end
end

-- Melt or refreeze a cold source that is not sitting in a cooler.
function CF.tickIce(item, isCold)
    local md = item:getModData()
    local now = CF.worldHours()
    local last = md.tcLast

    -- The gap since the last look belongs to where the item *was* through it, not to
    -- wherever it happens to be at this instant. Without that, a bag pulled out of a
    -- freezer nobody had ticked for a day has a day of melting applied the moment it
    -- lands in your hands - and a bag only lives about nine hours outside, so it is
    -- destroyed on the way out of the freezer that was keeping it.
    local wasCold = md.tcCold
    if wasCold == nil then wasCold = isCold end

    md.tcLast = now
    md.tcCold = isCold

    -- Every look, not only when the charge moves: a bag straight out of the loot table,
    -- or one saved before the setting changed, weighs what the script says until then.
    CF.updateIceWeight(item)

    if CF.getCharge(item) > 0 then
        CF.chill(item, CF.ICE_HEAT)
    end

    if last == nil or now <= last then return end

    local dt = now - last
    local charge = CF.getCharge(item)

    if wasCold then
        CF.refreeze(item, dt)
        return
    end

    local life = CF.opt("IceLifeHours", 48.0) * CF.opt("IceLifeOutsideMult", 0.2)
    if life <= 0 then life = 1 end
    charge = charge - dt * CF.tempMult(item) / life
    if charge <= 0 then
        CF.setCharge(item, 0)
        CF.destroyIce(item)
    else
        CF.setCharge(item, charge)
    end
end

--[[ Turning water into ice ]]

-- Fluids a bag of ice can be made out of, by name rather than by object: this file is
-- loaded before the game will necessarily hand one over, and a name this build does not
-- have has to be skipped rather than becoming a nil in the middle of the list. Other
-- mods may add their own.
--
-- Tainted water counts. A bottle filled from a rain barrel or a lake is tainted in B42,
-- and refusing those silently, with no menu entry and no reason given, reads exactly like
-- the mod not working. With Reworked Ice on it makes a Bag of Ice
-- (Tainted), which melts back into tainted water; off, an ordinary one. Purified water is Fluid.Water already;
-- purifying converts it.
CF.FreezableFluids = { "Water", "TaintedWater" }

-- Any of these in a container makes all of its water tainted, however little there is.
CF.TaintedFluids = { "TaintedWater" }

local function containsAny(fc, names)
    for _, name in ipairs(names) do
        local fluid = Fluid and Fluid[name]
        if fluid and fc:contains(fluid) then return true end
    end
    return false
end

local function fluidIsFreezable(fc)
    return containsAny(fc, CF.FreezableFluids)
end

function CF.isTaintedWater(fc)
    return fc ~= nil and containsAny(fc, CF.TaintedFluids)
end

-- The empty bags in a container that a bag of ice could be frozen in, the ones to use
-- first at the front. Nil when the sandbox says no bag is needed.
function CF.emptyPlasticBags(inventory)
    if not CF.reworkedIce() then return nil end

    local found = {}
    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        local order = CF.PlasticBags[item:getFullType()]
        if order and item:IsInventoryContainer() then
            local inside = item:getInventory()
            if inside and inside:getItems():size() == 0 then
                found[#found + 1] = { item = item, order = order, index = i }
            end
        end
    end
    -- Stable on the container's own order, so every machine picks the same bag.
    table.sort(found, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.index < b.index
    end)
    return found
end

function CF.canFreezeWater(item)
    if not item then return false end
    local fc = item:getFluidContainer()
    if not fc then return false end
    if not fluidIsFreezable(fc) then return false end
    -- Any amount will do: what is marked in one fridge pools, so a glass that could
    -- never make a bag on its own still counts towards one.
    return fc:getAmount() > 0
end

function CF.isFreezingWater(item)
    local md = notes(item)
    return md ~= nil and md.tcFreezing == true
end

-- The mark is the one piece of this mod's state a player can see in a menu, so it has
-- to reach the other machines. CF.syncModData is server-only, so on a client these are
-- purely local and the flag travels by the setFreezing command instead (see
-- TienCooler_Client.lua); on the server it goes straight out to everyone nearby.
function CF.startFreezingWater(item)
    local md = item:getModData()
    md.tcFreezing = true
    md.tcFreezeStart = CF.worldHours()
    local fluid = item:getFluidContainer()
    md.tcFreezeAmount = fluid and fluid:getAmount() or nil
    CF.syncModData(item)
end

function CF.stopFreezingWater(item)
    local md = item:getModData()
    md.tcFreezing = nil
    md.tcFreezeStart = nil
    md.tcFreezeAmount = nil
    CF.syncModData(item)
end

-- Called for every item in a powered fridge/freezer. Water marked for freezing turns
-- into ice at a steady rate while it sits there.
-- Marked water that is no longer in the cold is forgotten, so it cannot be marked in a
-- freezer, carried around and dropped back in to finish instantly. The making of the
-- ice itself happens a level up, in processFreezing, because it pools.
function CF.tickFreezing(item, isCold)
    local md = item:getModData()
    if not md.tcFreezing then return end

    if not isCold then
        CF.stopFreezingWater(item)
        return
    end

    local now = CF.worldHours()
    if md.tcFreezeStart == nil or md.tcFreezeStart > now then
        md.tcFreezeStart = now
    end
end

--[[ Freezing with Reworked Ice ]]

-- Water set to freeze turns to ice at its own pace, and the ice goes into bags.
--
-- Each container freezes the water it held when it was set to freeze over FreezeHours, a
-- steady tcFreezeAmount / FreezeHours units an hour. So the water decides how fast ice is
-- made and the bags only decide where it goes: two buckets make twice the ice of one in
-- the same time, and ten melted bags beside one glass do not make it freeze any faster.
-- Everything set to freeze is ice FreezeHours later, which is the wait the old timer had.
--
-- The ice fills the bags that are not yet full, fullest first, so one bag is finished
-- before the next is started, and a melted bag is topped up the same way as a new one.
-- When no bag can take it, a new one is made once there is a use of ice for it (MIN_BAG).
-- A full bag holds WaterPerBag units.
--
-- tcFreezeStart is how far a container's water has been frozen up to. A pass turns what
-- froze since then into ice and moves it on by as much as found a bag. Ice with nowhere to
-- go, for want of a plastic bag to start a new bag in, is not lost but not taken yet
-- either, and goes in all at once when a bag turns up, as it did with the timer.
--
-- Water from a container holding any tainted water is tainted ice.
-- Each kind fills bags of its own kind first, then makes new ones. It goes into a bag of
-- the other kind only when none of that kind's water is freezing beside it: so a melted
-- clean bag set in with tainted water alone is topped up with it and turns tainted, while
-- clean and tainted water freezing side by side keep apart and spoil no clean ice. Clean
-- ice in a tainted bag just leaves it tainted.

-- The smallest bag worth making, as a share of a bagful: one use of the drainable, the
-- least its own field can show.
local MIN_BAG = 0.02

local function tainting()
    return CF.reworkedIce()
end

local function isTaintedBag(item)
    return tainting() and item:getFullType() == CF.ICE_BAG_TAINTED
end

-- Units an hour a container freezes: what it held when set to freeze, over FreezeHours.
-- Water poured in afterwards raises the note, so it is frozen by the same deadline. A
-- mark from before 1.5.2 has no note and takes what is in there now.
local function freezeRate(md, amount)
    local recorded = md.tcFreezeAmount
    if type(recorded) ~= "number" or recorded < amount then
        recorded = amount
        md.tcFreezeAmount = recorded
    end
    return recorded / CF.opt("FreezeHours", 7.0)
end

-- The water set to freeze in a container, split clean and tainted (all of it "clean",
-- meaning ordinary, with tainted ice off), each with how much of it has frozen by now.
local function markedWater(inventory, now)
    local taintedOn = tainting()
    local water = { clean = {}, tainted = {}, cleanPool = 0.0, taintedPool = 0.0 }

    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        local md = notes(item)
        if md and md.tcFreezing then
            local fluid = item:getFluidContainer()
            local amount = fluid and fluid:getAmount() or 0
            if amount > 0 and fluidIsFreezable(fluid) then
                local rate = freezeRate(md, amount)
                local start = md.tcFreezeStart or now
                if start > now then start = now end
                local ready = rate * (now - start)
                if ready > amount then ready = amount end
                local entry = { item = item, fluid = fluid, amount = amount, rate = rate,
                                start = start, ready = ready }
                if taintedOn and CF.isTaintedWater(fluid) then
                    water.tainted[#water.tainted + 1] = entry
                    water.taintedPool = water.taintedPool + amount
                else
                    water.clean[#water.clean + 1] = entry
                    water.cleanPool = water.cleanPool + amount
                end
            end
        end
    end
    return water
end

-- The bags of ice in a fridge or freezer that are not yet full, loose or in a cooler,
-- fullest first and then in the order they sit, so every machine agrees.
local function fillingBags(inventory)
    local bags = {}
    local function collect(container)
        local list = container:getItems()
        for i = 0, list:size() - 1 do
            local item = list:get(i)
            if CF.Meltwater[item:getFullType()] then
                local charge = CF.getCharge(item)
                if charge > 0.0001 and charge < 0.9999 then
                    bags[#bags + 1] = { item = item, charge = charge, order = #bags + 1 }
                end
            end
        end
    end

    collect(inventory)
    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        if CF.isCoolerBag(item) and item:getInventory() then collect(item:getInventory()) end
    end
    table.sort(bags, function(a, b)
        if a.charge ~= b.charge then return a.charge > b.charge end
        return a.order < b.order
    end)
    return bags
end

-- Tainted ice in a clean bag makes it a tainted bag. They are separate items, so this is
-- a swap, keeping everything noted on the bag. Nil if the container will not take it.
local function taintBag(bag)
    local container = bag:getContainer()
    if not container then return nil end
    local tainted = CF.addItem(container, CF.ICE_BAG_TAINTED)
    if not tainted then return nil end

    local from, into = bag:getModData(), tainted:getModData()
    for k, v in pairs(from) do into[k] = v end
    local charge = CF.getCharge(bag)
    CF.removeItem(container, bag)
    CF.setCharge(tainted, charge)
    return tainted
end

-- Put `units` of ice of one kind into bags, by the rules above, and return how much found
-- a bag. `ctx` carries what the kinds share within one pass: the bags, the plastic bags
-- left to start new ones in, and whether each kind's water is freezing here at all.
local function placeIce(ctx, tainted, units)
    local perBag = ctx.perBag
    local placed = 0.0

    local otherFreezing = ctx.taintedFreezing
    if tainted then otherFreezing = ctx.cleanFreezing end
    for round = 1, 2 do
        if round == 2 and otherFreezing then break end
        for _, bag in ipairs(ctx.bags) do
            if units - placed <= 0.0001 then break end
            local sameKind = isTaintedBag(bag.item) == tainted
            if (round == 1) == sameKind and bag.charge < 0.9999 then
                local take = (1.0 - bag.charge) * perBag
                if take > units - placed then take = units - placed end
                local item = bag.item
                if tainted and not sameKind then item = taintBag(item) end
                if item then
                    bag.item = item
                    bag.charge = bag.charge + take / perBag
                    CF.setCharge(item, bag.charge)
                    placed = placed + take
                end
            end
        end
    end

    -- A new bag for what is left, whole bags first. Each needs an empty plastic bag, when
    -- the sandbox says so. Make the ice before paying for it: CF.addItem is
    -- ItemContainer.AddItem, which answers nil rather than raising when it will not take
    -- the item, and a nil after spending would have destroyed the water and the plastic
    -- bag for nothing. Whatever could not be built stays as water, for the next pass.
    while units - placed >= MIN_BAG * perBag - 1e-9 do
        if ctx.wrappers and ctx.used >= #ctx.wrappers then break end
        local bag = CF.addItem(ctx.inventory, tainted and CF.ICE_BAG_TAINTED or CF.ICE_BAG)
        if not bag then break end

        local wrapper = nil
        if ctx.wrappers then
            ctx.used = ctx.used + 1
            wrapper = ctx.wrappers[ctx.used].item
            CF.removeItem(ctx.inventory, wrapper)
        end

        local take = units - placed
        if take > perBag then take = perBag end
        CF.setCharge(bag, take / perBag)
        local md = bag:getModData()
        md.tcLast = ctx.now
        -- The bag comes back as the kind it went in as, so a garbage bag is not quietly
        -- traded down for a grocery bag.
        if wrapper then md.tcWrap = wrapper:getFullType() end
        ctx.bags[#ctx.bags + 1] = { item = bag, charge = take / perBag, order = #ctx.bags + 1 }
        placed = placed + take
    end
    return placed
end

-- Take what found a bag out of the water it froze from, each container giving its share
-- of what was ready, and move each one's clock on by what it gave.
local function drawFrozen(entries, ready, placed)
    if ready <= 0 or placed <= 0 then return end
    local share = placed / ready
    if share > 1 then share = 1 end
    for _, entry in ipairs(entries) do
        local taken = entry.ready * share
        if taken > 0 then
            entry.fluid:removeFluid(taken)
            CF.syncFluid(entry.item)
            if entry.amount - taken <= 0.0001 then
                CF.stopFreezingWater(entry.item)
            else
                -- Travels with the mark on the next pass (see CF.processFreezing).
                entry.item:getModData().tcFreezeStart = entry.start + taken / entry.rate
            end
        end
    end
end

local function readyIn(entries)
    local total = 0.0
    for _, entry in ipairs(entries) do total = total + entry.ready end
    return total
end

-- Refreeze a cold source that has sat in the cold for `dt` hours, a whole one every
-- FreezeHours. With Reworked Ice on a bag of ice does not: what melted has left it, and
-- it fills again only from water freezing beside it (CF.processFreezing). A cold pack is
-- gel sealed in its pack, and refreezes by itself either way.
function CF.refreeze(item, dt)
    if CF.Meltwater[item:getFullType()] and CF.reworkedIce() then return end
    local charge = CF.getCharge(item)
    local frozen = charge + dt / CF.opt("FreezeHours", 7.0)
    if frozen > 1.0 then frozen = 1.0 end
    if frozen > charge then CF.setCharge(item, frozen) end
end

-- What is set to freeze in one container and how far along it is. Nothing in the mod
-- needs this; the player does. Returns the water set to freeze, what one bag takes, the
-- hours until all of it is ice, how many empty plastic bags are in there to start new
-- bags in (nil when none are needed), and how much of the water the bags already in there
-- cannot take, which is what needs a new bag.
local function reworkedProgress(inventory)
    local now = CF.worldHours()
    local perBag = CF.opt("WaterPerBag", 5.0)
    local water = markedWater(inventory, now)

    local remaining = 0.0
    for _, entries in ipairs({ water.clean, water.tainted }) do
        for _, entry in ipairs(entries) do
            local hours = entry.amount / entry.rate - (now - entry.start)
            if hours > remaining then remaining = hours end
        end
    end

    local pooled = water.cleanPool + water.taintedPool
    local room = 0.0
    for _, bag in ipairs(fillingBags(inventory)) do room = room + (1.0 - bag.charge) * perBag end
    local spare = pooled - room
    if spare < 0 then spare = 0 end

    local bags = CF.emptyPlasticBags(inventory)
    return pooled, perBag, remaining, bags and #bags or nil, spare
end

-- Water freezes by the container, not by the bottle: everything set to freeze in one
-- fridge feeds the same bags, so three glasses fill a bag between them where none of them
-- could alone.
local function reworkedFreezing(inventory, isCold)
    local now = CF.worldHours()
    local marked = false

    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        local md = notes(item)
        if md and md.tcFreezing then
            if not isCold then
                CF.stopFreezingWater(item)
            elseif not item:getFluidContainer() then
                CF.stopFreezingWater(item)      -- nothing to freeze in there
            else
                if md.tcFreezeStart == nil or md.tcFreezeStart > now then
                    md.tcFreezeStart = now
                end
                marked = true
                -- Say so again: a client that walked out of range and back has a freshly
                -- streamed copy of this item, and modData does not ride along with one,
                -- so without this its menu offers "Freeze Into Ice" on water that is
                -- already freezing, and taking that offer restarts the clock. Server-only,
                -- and only for water actually set to freeze, so it costs nothing anywhere
                -- else.
                CF.syncModData(item)
            end
        end
    end
    if not marked then return end

    -- Making the ice is a transfer, not a computation: if every machine that can see
    -- this fridge made bags there would be a bag per machine. Leave it for whoever owns
    -- the container, which on a client is the server that a nudge will bring round to
    -- it, and keep the water marked until then.
    if not CF.mayTransfer(inventory) then return end

    local water = markedWater(inventory, now)
    local ctx = {
        inventory = inventory,
        now = now,
        perBag = CF.opt("WaterPerBag", 5.0),
        bags = fillingBags(inventory),
        wrappers = CF.emptyPlasticBags(inventory),
        used = 0,
        cleanFreezing = water.cleanPool > 0,
        taintedFreezing = water.taintedPool > 0,
    }

    local cleanReady = readyIn(water.clean)
    drawFrozen(water.clean, cleanReady, placeIce(ctx, false, cleanReady))
    local taintedReady = readyIn(water.tainted)
    drawFrozen(water.tainted, taintedReady, placeIce(ctx, true, taintedReady))
end

--[[ Freezing without Reworked Ice ]]

-- How the mod has always frozen water, and the default. Water set to freeze sits for
-- FreezeHours and then turns into whole bags of ice, as many as the water pooled across
-- the fridge makes; what is left short of a bag waits for more. Tainted water makes an
-- ordinary bag, no plastic bag is needed, and a melted bag refreezes by itself.

-- Take up to `owed` units from the entries, emptiest first, so the small containers come
-- out empty rather than every one keeping a dribble. Returns what is still owed.
local function drawEmptiestFirst(entries, owed)
    table.sort(entries, function(a, b) return a.left < b.left end)
    for _, entry in ipairs(entries) do
        if owed <= 0.0001 then break end
        local taken = entry.left < owed and entry.left or owed
        entry.left = entry.left - taken
        owed = owed - taken
    end
    return owed
end

local function classicProgress(inventory)
    local now = CF.worldHours()
    local wait = CF.opt("FreezeHours", 7.0)
    local pooled, remaining = 0.0, 0.0

    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        local md = notes(item)
        if md and md.tcFreezing then
            local fluid = item:getFluidContainer()
            local amount = fluid and fluid:getAmount() or 0
            if amount > 0 then
                pooled = pooled + amount
                local left = wait - (now - (md.tcFreezeStart or now))
                if left < 0 then left = 0 end
                if left > remaining then remaining = left end
            end
        end
    end
    return pooled, CF.opt("WaterPerBag", 5.0), remaining, nil, 0
end

local function classicFreezing(inventory, isCold)
    local now = CF.worldHours()
    local wait = CF.opt("FreezeHours", 7.0)
    local ready, pool = {}, 0.0

    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        local md = notes(item)
        if md and md.tcFreezing then
            if not isCold then
                CF.stopFreezingWater(item)
            else
                if md.tcFreezeStart == nil or md.tcFreezeStart > now then
                    md.tcFreezeStart = now
                end
                local fluid = item:getFluidContainer()
                local amount = fluid and fluid:getAmount() or 0
                if amount > 0 and now - md.tcFreezeStart >= wait then
                    ready[#ready + 1] = { item = item, fluid = fluid, amount = amount, left = amount }
                    pool = pool + amount
                elseif not fluid then
                    CF.stopFreezingWater(item)      -- nothing to freeze in there
                else
                    -- Still waiting. Say so again: a client that walked out of range and
                    -- back has a freshly streamed copy of this item, and modData does not
                    -- ride along with one, so without this its menu offers "Freeze Into
                    -- Ice" on water that is already freezing, and taking that offer
                    -- restarts the clock. Server-only, and only for water actually
                    -- waiting, so it costs nothing anywhere else.
                    CF.syncModData(item)
                end
            end
        end
    end

    local perBag = CF.opt("WaterPerBag", 5.0)
    local wanted = math.floor(pool / perBag)
    if wanted < 1 then return end

    -- Making the ice is a transfer, not a computation: if every machine that can see
    -- this fridge made bags there would be a bag per machine. Leave it for whoever owns
    -- the container, which on a client is the server that a nudge will bring round to
    -- it, and keep the water marked until then.
    if not CF.mayTransfer(inventory) then return end

    -- Make the ice before paying for it, and pay only for what turned up: CF.addItem
    -- answers nil when the container will not take the item, and whatever could not be
    -- built stays marked and waiting.
    local made = 0
    for _ = 1, wanted do
        local bag = CF.addItem(inventory, CF.ICE_BAG)
        if not bag then break end
        CF.setCharge(bag, 1.0)
        bag:getModData().tcLast = now
        made = made + 1
    end
    if made < 1 then return end

    drawEmptiestFirst(ready, made * perBag)
    for _, entry in ipairs(ready) do
        local taken = entry.amount - entry.left
        if taken > 0 then
            entry.fluid:removeFluid(taken)
            CF.syncFluid(entry.item)
            if entry.left <= 0.0001 then
                CF.stopFreezingWater(entry.item)
            else
                entry.item:getModData().tcFreezeStart = now   -- the next bag takes as long
                CF.syncModData(entry.item)
            end
        end
    end
end

--[[ Freezing ]]

-- What is set to freeze in one container and how far along it is, for the menu. Returns
-- the water set to freeze, what one bag takes and the hours still to wait, and with
-- Reworked Ice on also how many empty plastic bags there are to start new bags in and
-- how much water the bags already there cannot take.
function CF.freezeProgress(inventory)
    if CF.reworkedIce() then return reworkedProgress(inventory) end
    return classicProgress(inventory)
end

-- Called for every container a pass walks, before its items.
function CF.processFreezing(inventory, isCold)
    if CF.reworkedIce() then return reworkedFreezing(inventory, isCold) end
    return classicFreezing(inventory, isCold)
end

--[[ Coolers ]]

local function coolerId(coolerItem)
    local md = coolerItem:getModData()
    if not md.tcId then
        md.tcId = tostring(ZombRand(2000000000)) .. "-" .. tostring(ZombRand(2000000000))
    end
    return md.tcId
end

local ICED_KEY = "IGUI_TienCoolers_Iced"

-- A dedicated server has no translations loaded for a modded key, and the name it
-- writes is the one every client then reads, so fall back to plain English rather than
-- stamping the raw key onto the item. A label written by the server is in the server's
-- language for everyone: unavoidable, since the label lives in the item's name.
local function icedSuffix()
    return " " .. (getTextOrNull(ICED_KEY) or "(Iced)")
end

-- Names already carrying a label have to be recognised so they can be repaired rather
-- than labelled twice, including ones stamped with the raw key by an older version.
local function stripLabel(name)
    for _, suffix in ipairs({ icedSuffix(), " " .. ICED_KEY }) do
        if #name > #suffix and string.sub(name, -#suffix) == suffix then
            return string.sub(name, 1, #name - #suffix)
        end
    end
    return name
end

function CF.updateCoolerName(coolerItem, iced)
    -- Switching the option off has to fall through to the unlabelling branch, otherwise
    -- a cooler that is already labelled keeps its suffix for the rest of the save.
    if not CF.opt("RenameCoolers", true) then
        iced = false
    end

    -- The name on the item decides, never a flag in its modData: modData travels with
    -- an item across the wire and the custom name does not always follow, so a copy can
    -- arrive claiming to be labelled while reading "Cooler". Reading the name back also
    -- leaves a cooler the player has renamed themselves alone.
    local name = coolerItem:getName()
    local base = stripLabel(name)
    local wanted = iced and (base .. icedSuffix()) or base

    -- Older versions kept this state in modData. The name is the truth now.
    local md = coolerItem:getModData()
    md.tcNamed, md.tcBaseName = nil, nil

    if name ~= wanted then
        -- The name on the item is the only record that this happened, so a rename that
        -- cannot be announced yet is not made at all: renaming now and losing the send
        -- would leave every other machine reading the old name for good, because the
        -- next pass would find the name already right and have nothing to send. Passes
        -- repeat, so this one is made by whichever pass first has somebody to tell.
        if not CF.canSync() then return end
        coolerItem:setName(wanted)
        CF.syncFields(coolerItem)
    end
end

-- Melt the ice in one cooler and roll back the rot it prevented.
function CF.processCooler(coolerItem, isCold, depth)
    local inventory = coolerItem:getInventory()
    depth = depth or 0
    if not inventory or depth > MAX_NESTING then return end

    local id = coolerId(coolerItem)
    local md = coolerItem:getModData()
    local now = CF.worldHours()
    local last = md.tcLast
    md.tcLast = now

    local contents, coolers = coolerContents(inventory)
    for _, inner in ipairs(coolers) do CF.processCooler(inner, isCold, depth + 1) end

    local iceItems, totalIce = {}, 0.0
    for _, item in ipairs(contents) do
        local power = CF.icePower(item)
        if power then
            -- So it does not melt twice once taken out, and so that whoever ticks it
            -- next knows a cooler is not a freezer: the gap it spent in here was spent
            -- being used up, not being refilled - unless the cooler itself was in one.
            item:getModData().tcLast = now
            item:getModData().tcCold = isCold
            local charge = CF.getCharge(item)
            CF.updateIceWeight(item, charge)
            if charge > 0 then
                CF.chill(item, CF.ICE_HEAT)
                iceItems[#iceItems + 1] = { item = item, power = power }
                totalIce = totalIce + charge * power
            end
        end
    end

    CF.updateCoolerName(coolerItem, totalIce > 0)

    local dt = (last ~= nil and now > last) and (now - last) or 0

    -- Already done at this very moment: the same cooler is often reached several times
    -- in one frame (through the inventory, the bag holding it, its own container button,
    -- and the same again in a second window). Nothing has elapsed, so there is nothing to
    -- age, chill or settle, and walking the food again is pure cost - Food.updateAge
    -- searches the cell's whole list of processed items for every chilled item. Food put
    -- in at this same moment takes its baseline on the next pass instead.
    if last ~= nil and dt <= 0 then return end

    if dt <= 0 then
        -- First sight of this cooler: take an ageing baseline, but show the chill now.
        for _, item in ipairs(contents) do
            CF.ageFood(item, 1.0, 0, 0, id)
            if totalIce > 0 and not CF.icePower(item) then
                CF.chill(item, CF.COOLER_HEAT)
            end
        end
        CF.settleIce(inventory, nil)
        return
    end

    -- Sitting in a powered fridge or freezer: the vanilla rot rules already apply to
    -- the food (getOutermostContainer walks past the cooler), so only recharge the ice.
    -- With Reworked Ice on, a bag of ice in here is topped up by the freezer's own pass
    -- instead, from the water set to freeze in it, which reaches into coolers (see
    -- CF.processFreezing), and only a cold pack refreezes here.
    if isCold then
        for _, entry in ipairs(iceItems) do
            CF.refreeze(entry.item, dt)
        end
        for _, item in ipairs(contents) do
            CF.ageFood(item, 1.0, dt, 0, id)
        end
        CF.settleIce(inventory, nil)
        return
    end

    local coverage = 0.0
    local melts = nil
    if totalIce > 0 then
        local meltPerHour = CF.tempMult(coolerItem) / CF.opt("IceLifeHours", 48.0)
        local covered = dt                      -- below freezing nothing melts
        if meltPerHour * dt > totalIce then covered = totalIce / meltPerHour end
        coverage = covered / dt
        melts = consumeIce(iceItems, covered * meltPerHour)
    end

    local factor = coverage * CF.coolFactor() + (1.0 - coverage)
    local thaw = coverage * CF.thawFactor() + (1.0 - coverage)
    local rotSpeed = CF.foodRotSpeed()
    -- Partly melted ice reads as a partial chill rather than snapping back to warm.
    local chillTarget = 1.0 - coverage * (1.0 - CF.COOLER_HEAT)
    for _, item in ipairs(contents) do
        CF.ageFood(item, factor, dt, rotSpeed, id, thaw)
        if coverage > 0 and not CF.icePower(item) then
            CF.chill(item, chillTarget)
        end
    end
    CF.settleIce(inventory, melts)
end

-- What the client carrying these coolers has worked out about them, as ids and numbers
-- so it survives the wire: for each cooler, the age of every piece of food in it, how
-- frozen it still is, and the charge of every cold source. Run it after the pass, so every
-- cooler has its id and every number is the settled one. Coolers inside bags are found the
-- same way the pass finds them.
function CF.reportCarried(inventory, depth, coolers)
    coolers = coolers or {}
    depth = depth or 0
    if not inventory or depth > MAX_NESTING then return coolers end

    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        local item = list:get(i)
        if CF.isCoolerBag(item) then
            local tag = item:getModData().tcId
            local inside = item:getInventory()
            if tag and inside then
                local entries = {}
                for _, content in ipairs((coolerContents(inside))) do
                    if CF.icePower(content) then
                        entries[#entries + 1] = { id = content:getID(), charge = CF.getCharge(content) }
                    elseif instanceof(content, "Food") then
                        local thaw = content:getFreezingTime()
                        entries[#entries + 1] = { id = content:getID(), age = content:getAge(),
                                                  thaw = thaw > 0 and thaw or nil }
                    end
                end
                coolers[#coolers + 1] = { id = item:getID(), tag = tag, items = entries }
            end
            -- For the coolers inside this one, which answer for themselves.
            CF.reportCarried(inside, depth + 1, coolers)
        elseif item:IsInventoryContainer() then
            CF.reportCarried(item:getInventory(), depth + 1, coolers)
        end
    end
    return coolers
end

--[[ Traversal ]]

-- Whether the pass currently running found anything this mod owns work for: a cooler, a
-- cold source, or water marked to freeze. A client uses it to decide whether the server
-- is worth nudging about a container, which is the difference between a packet for every
-- shelf, counter and cupboard in the room and a packet for the one that matters. The
-- walk visits all of it anyway, so this costs an increment.
local passWork = 0

local function noteWork()
    passWork = passWork + 1
end

-- Walk a container, cooling what needs cooling and melting what needs melting.
function CF.processContainer(inventory, isCold, depth)
    if not inventory then return end
    depth = depth or 0
    if depth > MAX_NESTING then return end

    local contents = {}
    local list = inventory:getItems()
    for i = 0, list:size() - 1 do
        contents[#contents + 1] = list:get(i)
    end

    CF.processFreezing(inventory, isCold)

    for _, item in ipairs(contents) do
        CF.processItem(item, isCold, depth)
    end
end

-- Set by the server while it walks what a remote player carries. The coolers in there
-- are that player's client's to work out and report (see onCarried in
-- TienCooler_Server.lua), so the walk passes them by. nil everywhere else.
CF.leaveCoolers = nil

-- One item's worth of work. A cooler has to go through processCooler rather than have
-- its contents walked, or the ice inside it melts at the out-in-the-open rate and the
-- food inside it never gets its rot rebated.
function CF.processItem(item, isCold, depth)
    if CF.isCoolerBag(item) then
        noteWork()
        if not CF.leaveCoolers then CF.processCooler(item, isCold, depth) end
    elseif CF.icePower(item) then
        noteWork()
        CF.tickIce(item, isCold)
    else
        local md = notes(item)
        if md then
            -- Everything in a cooler goes through processCooler instead, so anything
            -- reaching here has been taken out of one and is not catching any more.
            if md.tcCatch then CF.stopCatching(item) end
            if md.tcFreezing then
                noteWork()
                CF.tickFreezing(item, isCold)
            end
        end
        -- getInventory() only exists on InventoryContainer; asking a plain item
        -- (an equipped belt, say) for one is an error, not a nil.
        if item:IsInventoryContainer() then
            local nested = item:getInventory()
            if nested then
                CF.processContainer(nested, isCold or containerIsCold(nested), (depth or 0) + 1)
            end
        end
    end
end

-- Containers that are a *listing* rather than a place: a UI view that gathers up items
-- which live somewhere else and shows them in one pane. Several popular mods add one.
--
-- Walking one is not a harmless duplicate pass, it is a wrong one. The listing is not a
-- fridge, so the walk reads every item in it as out in the open: water set to freeze in a
-- freezer is un-marked by CF.tickFreezing, and CF.tickIce writes tcCold = false onto a bag
-- of ice that is sitting in one, so the next pass that runs on the real container bills it
-- for the whole gap at the melting-in-the-open rate. Both the real container and the
-- listing are in the same loot window, so both are walked in the same pass and the later
-- of the two wins - which is to say the mod stops working while the listing is on screen,
-- and the freezer is the thing it stops working on.
--
-- Named rather than detected. The obvious test - no parent object and no containing item
-- - is true of the base game's own floor list, and that one has to be walked: a cooler or
-- a bag of ice set down on the ground is reached through it. So the ones to skip are
-- listed by the type string their author gave them.
CF.UIContainerTypes = {
    ["proxInv"] = true,            -- Proximity Inventory (B42)
    ["local"] = true,              -- Proximity Inventory (B41), CleanUI
    ["proximityInv"] = true,       -- BetterContainers
    ["twistInv_corpses"] = true,   -- BetterContainers, the corpse pane
}

function CF.isUIContainer(inventory)
    if not inventory then return false end
    return CF.UIContainerTypes[inventory:getType()] == true
end

-- Returns whether the pass found anything worth another machine's attention.
function CF.processTopLevel(inventory)
    if not inventory then return false end
    passWork = 0

    -- Everything in here is reached through its own container in the same sweep, so
    -- skipping the listing loses nothing and walking it corrupts what the real pass did.
    if CF.isUIContainer(inventory) then return false end

    -- The loot window gives a cooler bag its own container button, so this can be
    -- handed the inside of a cooler. Walking that as an ordinary container would melt
    -- the ice in it at the out-in-the-open rate and never label or rebate anything, so
    -- go back up to the cooler itself and process it as one. The same goes for a bag in a
    -- cooler, which some inventory mods give a button of its own.
    local around = inventory
    for _ = 1, MAX_NESTING + 1 do
        local held = around:getContainingItem()
        if not held then break end
        around = held:getContainer()
        if CF.isCoolerBag(held) then
            CF.processItem(held, around ~= nil and containerIsCold(outermostContainer(around)), 0)
            return passWork > 0
        end
        if not around then break end
    end

    CF.processContainer(inventory, containerIsCold(inventory), 0)
    return passWork > 0
end

-- What one machine can see of an item, so a client's view and the server's can be laid
-- side by side. Both halves of the mod print this for the same cooler.
function CF.describe(item)
    if not item then return "nothing" end

    local text = item:getFullType() .. "#" .. tostring(item:getID())
    local inventory = item:IsInventoryContainer() and item:getInventory() or nil
    if inventory then
        local contents, ice = {}, 0.0
        local list = inventory:getItems()
        for i = 0, list:size() - 1 do
            local content = list:get(i)
            contents[#contents + 1] = content:getFullType()
            local power = CF.icePower(content)
            if power then ice = ice + CF.getCharge(content) * power end
        end
        text = text .. string.format(" holding %d [%s] ice=%.2f",
            list:size(), table.concat(contents, " "), ice)
    end
    return text .. " named " .. tostring(item:getName())
end

-- What the server can see lying on a square, for when it cannot find what a client
-- asked about. Item ids are the one thing in an address that has to agree across the
-- wire, so print both sides of that comparison.
local function groundReport(address)
    local square = getSquare(address.x, address.y, address.z)
    if not square then return "no such square" end

    local seen, dropped = {}, square:getWorldObjects()
    for i = 0, dropped:size() - 1 do
        local item = dropped:get(i):getItem()
        seen[#seen + 1] = item and (item:getFullType() .. "#" .. tostring(item:getID())) or "?"
    end
    if #seen == 0 then return "square holds nothing" end
    return "square holds " .. table.concat(seen, ", ")
end

-- Run a pass on whatever a client's address names, and say what that was. Nothing on
-- the ground is ever cold: a powered fridge is an object, not a dropped item.
function CF.processAddress(address)
    if type(address) ~= "table" then return "not an address" end

    if address.g then
        local item = CF.resolveGroundItem(address)
        if not item then
            return string.format("item #%s not on the ground at %s,%s,%s - %s",
                tostring(address.g), tostring(address.x), tostring(address.y),
                tostring(address.z), groundReport(address))
        end
        local before = CF.describe(item)
        CF.processItem(item, false, 0)

        -- No attempt to push this back out. Nothing lying on the ground is in a
        -- container, and sendItemStats and syncItemFields both address an item by the
        -- container holding it, so neither can carry a dropped item's state. The one
        -- call that does reach a world object, transmitCompleteItemToClients, ADDS an
        -- object rather than updating one: clients end up with a second cooler beside
        -- the first, and the ghost cannot be picked up because the server has only
        -- ever had one. So the server keeps the true state - it is the copy that gets
        -- saved - and a client catches up when the item is streamed again or picked
        -- up, at which point its own pass reconciles the whole gap from the timestamp.
        return "ground " .. before .. " -> " .. CF.describe(item)
    end

    local container = CF.resolveContainer(address)
    if not container then
        return string.format("no container at %s,%s,%s object %s index %s",
            tostring(address.x), tostring(address.y), tostring(address.z),
            tostring(address.o), tostring(address.c))
    end
    CF.processTopLevel(container)
    return "container " .. tostring(container:getType())
end
