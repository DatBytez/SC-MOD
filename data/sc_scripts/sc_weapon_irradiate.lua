--[[
DESCRIPTION: Applies additional Irradiate effects to each newly struck beam tile.
        - Hits apply continuous crew damage and an animated overlay.
        - Each application maintains an independent duration and damage level.
        - Irradiated crew damage all eligible crew in their current room.
        - Crew struck by Irradiate periodically apply additional erosion to their current room.
        - Damage from multiple applications is cumulative.
TAG: <sc-irradiate/>
DEPENDENCIES: sc_tag.lua, sc_helpers.lua, Multiverse userdata_table
]]

local helpers = mods.sc.helpers
local userdata_table = mods.multiverse.userdata_table
local irradiateWeapons = {}

mods.sc.irradiate = mods.sc.irradiate or {}

mods.sc.tag.register("weapon", "sc-irradiate", irradiateWeapons)

local excludedDrones = helpers.blueprint_list_to_set("SC_LIST_CREW_DRONES")

local IRRADIATE_DURATION = 25
local EROSION_PULSE_INTERVAL = 1

local ANIMATION_NAME = "sc_irradiate"
local OFFSET_X = -32
local OFFSET_Y = -32

function mods.sc.irradiate.is_active(crew)
    local data = userdata_table(crew, "mods.sc.irradiate")
    return data.applications ~= nil and #data.applications > 0
end

function mods.sc.irradiate.clear(crew)
    local data = userdata_table(crew, "mods.sc.irradiate")

    data.applications = nil
    data.animation = nil
end

local function get_tile_center(shipId, location)
    if Hyperspace.ShipGraph.GetShipInfo(shipId):GetSelectedRoom(location.x, location.y, true) == -1 then return nil end

    return Hyperspace.Pointf(
        math.floor(location.x / 35) * 35 + 17.5,
        math.floor(location.y / 35) * 35 + 17.5
    )
end

local function get_irradiate_blueprint_name(projectile, damage)
    if not irradiateWeapons[projectile.extend.name] then return nil end
    if damage.iDamage <= 0 then return nil end

    local level = math.min(math.floor(damage.iDamage), 5)
    return "TERRAN_IRRADIATE_EROSION_" .. level
end

local function get_irradiate_level(projectile)
    if not projectile or not projectile.extend then return nil end

    local level = projectile.extend.name:match("^TERRAN_IRRADIATE_EROSION_(%d+)$")
    return level and tonumber(level)
end

local function spawn_irradiate_impact(shipManager, projectile, location, blueprintName)
    local target = get_tile_center(shipManager.iShipId, location)
    if not target then return end

    local blueprint = Hyperspace.Blueprints:GetWeaponBlueprint(blueprintName)
    local spaceManager = Hyperspace.Global.GetInstance():GetCApp().world.space

    spaceManager:CreateLaserBlast(blueprint, target, shipManager.iShipId, projectile.ownerId, target, shipManager.iShipId, 0)
end

local function spawn_erosion_pulse(crew, data)
    local shipManager = Hyperspace.ships(crew.currentShipId)
    if not shipManager or crew.iRoomId < 0 then return end

    local target = shipManager:GetRoomCenter(crew.iRoomId)
    local blueprint = Hyperspace.Blueprints:GetWeaponBlueprint("TERRAN_IRRADIATE_EROSION_PULSE_" .. data.level)
    local spaceManager = Hyperspace.Global.GetInstance():GetCApp().world.space

    spaceManager:CreateLaserBlast(blueprint, target, shipManager.iShipId, data.ownerId, target, shipManager.iShipId, 0)
end

local function apply_radiation_damage(crew, damage, ownerId)
    local shipManager = Hyperspace.ships(crew.currentShipId)
    if not shipManager or crew.iRoomId < 0 then return end

    local roomId = crew.iRoomId

    for i = 0, shipManager.vCrewList:size() - 1 do
        local target = shipManager.vCrewList[i]

        if not target.bDead
            and target.currentShipId == crew.currentShipId
            and target.iRoomId == roomId
            and target.iShipId ~= ownerId
            and not excludedDrones[target:GetSpecies()] then

            target:DirectModifyHealth(-damage)
        end
    end
end

script.on_internal_event(Defines.InternalEvents.DAMAGE_BEAM, function(shipManager, projectile, location, damage, _realNewTile, beamHitType)
    if beamHitType == Defines.BeamHit.SAME_TILE then
        return Defines.Chain.CONTINUE, beamHitType
    end

    local blueprintName = get_irradiate_blueprint_name(projectile, damage)

    if blueprintName then
        spawn_irradiate_impact(shipManager, projectile, location, blueprintName)
    end

    return Defines.Chain.CONTINUE, beamHitType
end)

script.on_internal_event(Defines.InternalEvents.DAMAGE_AREA_HIT, function(shipManager, projectile, location)
    local level = get_irradiate_level(projectile)
    if not level then return end

    local x = math.floor(location.x)
    local y = math.floor(location.y)

    for i = 0, shipManager.vCrewList:size() - 1 do
        local crew = shipManager.vCrewList[i]

        if not crew.bDead
            and crew.currentShipId == shipManager.iShipId
            and not excludedDrones[crew:GetSpecies()]
            and crew:ContainsPoint(x, y) then

            local data = userdata_table(crew, "mods.sc.irradiate")

            data.applications = data.applications or {}

            table.insert(data.applications, {
                level = level,
                duration = IRRADIATE_DURATION,
                pulseTimer = EROSION_PULSE_INTERVAL,
                ownerId = projectile.ownerId
            })

            if not data.animation then
                data.animation = Hyperspace.Animations:GetAnimation(ANIMATION_NAME)
                data.animation.tracker:SetLoop(true, 0)
                data.animation:Start(true)
            end
        end
    end
end)

script.on_internal_event(Defines.InternalEvents.CREW_LOOP, function(crew)
    local data = userdata_table(crew, "mods.sc.irradiate")
    if not data.applications then return end

    if crew.bDead or crew.currentShipId < 0 or crew.iRoomId < 0 then
        mods.sc.irradiate.clear(crew)
        return
    end

    local frameTime = Hyperspace.FPS.SpeedFactor / 16
    local totalDamage = 0

    for i = #data.applications, 1, -1 do
        local application = data.applications[i]
        local activeTime = math.min(frameTime, application.duration)

        totalDamage = totalDamage + application.level * activeTime

        application.duration = application.duration - activeTime
        application.pulseTimer = application.pulseTimer - activeTime

        while application.pulseTimer <= 0 do
            spawn_erosion_pulse(crew, application)
            application.pulseTimer = application.pulseTimer + EROSION_PULSE_INTERVAL
        end

        if application.duration <= 0 then
            table.remove(data.applications, i)
        end
    end

    if totalDamage > 0 then
        apply_radiation_damage(crew, totalDamage)
    end

    if crew.bDead or #data.applications == 0 then
        mods.sc.irradiate.clear(crew)
        return
    end

    data.animation:Update()
end)

script.on_render_event(Defines.RenderEvents.CREW_MEMBER_HEALTH,
    function(crew)
    end,
    function(crew)
        if crew.bDead then return end

        local data = userdata_table(crew, "mods.sc.irradiate")
        if not data.applications or not data.animation then return end

        local position = crew:GetPosition()

        data.animation.position.x = position.x + OFFSET_X
        data.animation.position.y = position.y + OFFSET_Y

        data.animation:OnRender(
            1,
            Graphics.GL_Color(1, 1, 1, 1),
            false
        )
    end
)