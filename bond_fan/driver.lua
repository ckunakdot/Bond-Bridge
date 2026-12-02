print("[BondFan] driver.lua LOADED v4")

FAN = FAN or {}
FAN.map = {}
FAN.maxSpeed = 3
PROXY = 5001
LINK  = 999
FILTER_TYPE = "CF"

local function dbg(...)
    local m = Properties and Properties["Debug Mode"] or "Off"; if m=="Off" then return end
    local p={}; for _,v in ipairs({...}) do p[#p+1]=tostring(v) end
    local s="[BondFan] "..table.concat(p," ")
    if m=="Print" or m=="Print and Log" then print(s) end
    if m=="Log" or m=="Print and Log" then C4:DebugLog(s) end
end
local function jdecode(s) local ok,t=pcall(function() return C4:JsonDecode(s) end); if ok then return t end end
local function bondId() return Properties["Bond Device ID"] or "" end

local function toGateway(cmd, t) C4:SendToProxy(LINK, cmd, t or {}, "COMMAND") end

function FAN.register()
    FAN.lastSpeed, FAN.lastDir = nil, nil
    if bondId() ~= "" then
        toGateway("REGISTER", { bond_id = bondId() })
        toGateway("GET_STATE", { bond_id = bondId() })
        dbg("registered as", bondId())
    end
end

function FAN.action(name, argument)
    if bondId() == "" then dbg("no device selected"); return end
    local t = { bond_id = bondId(), action = name }
    if argument ~= nil then t.argument = tostring(argument) end
    toGateway("ACTION", t)
end

function FAN.populate(str)
    local FS, RS = string.char(31), string.char(30)
    FAN.map = {}; local items = { "-- select --" }
    for rec in string.gmatch(str or "", "[^"..RS.."]+") do
        local f = {}
        for fld in string.gmatch(rec..FS, "([^"..FS.."]*)"..FS) do f[#f+1] = fld end
        local id, name, typ, subtype, acts = f[1], f[2], f[3], f[4], f[5] or ""
        local keep = (typ=="CF") or acts:find("SetSpeed")
        if id and keep then
            local label = ((name or id) .. "  [" .. id .. "]"):gsub(",", " ")
            FAN.map[label] = id; items[#items+1] = label
        end
    end
    C4:UpdatePropertyList("Bond Device", table.concat(items, ","))
    dbg("device list: " .. (#items-1) .. " match(es)")
end

local GATEWAY_MSG = { DEVICE_LIST=true, META=true, STATE=true }

FAN.regOK = false
FAN.regForId = nil
function FAN.armRegWatch()
    if FAN.regOK and FAN.regForId == bondId() then return end
    FAN.regOK = false
    if FAN.regTimer then FAN.regTimer:Cancel() end
    FAN.regTimer = C4:SetTimer(8000, function()
        if FAN.regOK then FAN.regTimer = nil; return end
        if bondId() ~= "" then
            toGateway("REGISTER", { bond_id = bondId() })
            toGateway("GET_STATE", { bond_id = bondId() })
            toGateway("GET_DEVICE_LIST", {})
        end
        FAN.armRegWatch()
    end, false)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}

    if strCommand:find("^KEYPAD_") or strCommand=="MATCH_LED_STATE" or strCommand=="NEW_KEYPAD_BUTTON" then return end
    if GATEWAY_MSG[strCommand] then
        if (strCommand=="META" or strCommand=="STATE") and tParams.__id and tostring(tParams.__id) ~= bondId() then return end
        if strCommand=="META" or strCommand=="STATE" then FAN.regOK=true; FAN.regForId=bondId(); if FAN.regTimer then FAN.regTimer:Cancel(); FAN.regTimer=nil end end
        if strCommand == "DEVICE_LIST" then FAN.populate(tParams.json or "[]")
        elseif strCommand == "META" then
            C4:UpdateProperty("Device Info", (tParams.name or "?").."  ["..(tParams.type or "?").."]")
        elseif strCommand == "STATE" then FAN.reflect(tParams) end
        return
    end

    dbg("proxy ->", strCommand)
    if strCommand == "GET_CONNECTED_STATE" then
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", "True", "NOTIFY")
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
    elseif strCommand == "GET_CURRENT_SPEED" or strCommand == "GET_SPEED" then
        C4:SendToProxy(PROXY, "CURRENT_SPEED", { SPEED = FAN.lastSpeed or 0 }, "NOTIFY")
    elseif strCommand == "ON" or strCommand == "TURN_ON" then FAN.action("TurnOn")
    elseif strCommand == "OFF" or strCommand == "TURN_OFF" then FAN.action("TurnOff")
    elseif strCommand == "TOGGLE" or strCommand == "CLICK_TOGGLE_BUTTON" then FAN.action("TogglePower")
    elseif strCommand == "CYCLE_SPEED_UP" then
        local s = math.min((FAN.lastSpeed or 0) + 1, FAN.maxSpeed); FAN.action("SetSpeed", s)
    elseif strCommand == "CYCLE_SPEED_DOWN" then
        local s = (FAN.lastSpeed or 0) - 1
        if s <= 0 then FAN.action("TurnOff") else FAN.action("SetSpeed", s) end
    elseif strCommand == "SET_SPEED" then
        local spd = tonumber(tParams.SPEED or tParams.LEVEL or 0) or 0
        if spd <= 0 then FAN.action("TurnOff")
        else if spd > FAN.maxSpeed then spd = FAN.maxSpeed end FAN.action("SetSpeed", spd) end
    elseif strCommand == "SET_DIRECTION" or strCommand == "TOGGLE_DIRECTION" then
        local dir = tParams.DIRECTION
        if dir == "reverse" or dir == "-1" or dir == -1 then FAN.action("SetDirection", -1)
        elseif dir == "forward" or dir == "1" or dir == 1 then FAN.action("SetDirection", 1)
        else FAN.action("ToggleDirection") end
    else dbg("unhandled proxy cmd:", strCommand) end
end

function FAN.reflect(st)
    local power = tonumber(st.power) or 0
    local speed = tonumber(st.speed) or 0
    local idx = (power == 1) and speed or 0

    if FAN.lastSpeed ~= idx then
        FAN.lastSpeed = idx

        C4:SendToProxy(PROXY, "CURRENT_SPEED", { SPEED = idx }, "NOTIFY")
        pcall(function()
            C4:SendDataToUI("<fan_state><current_speed>"..idx.."</current_speed><is_reversed>"..
                ((FAN.lastDir=="reverse") and "true" or "false").."</is_reversed></fan_state>")
        end)
    end
    if st.direction ~= nil then
        local dir = (tonumber(st.direction) == -1) and "reverse" or "forward"
        if FAN.lastDir ~= dir then
            FAN.lastDir = dir
            C4:SendToProxy(PROXY, "SET_DIRECTION", { DIRECTION = dir }, "NOTIFY")
        end
    end
    dbg("state power="..power.." speed="..speed)
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand == "LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    if strCommand == "Refresh Device List" then toGateway("GET_DEVICE_LIST", {})
    elseif strCommand == "Breeze On" then FAN.action("BreezeOn")
    elseif strCommand == "Breeze Off" then FAN.action("BreezeOff") end
end

function OnPropertyChanged(strName)
    print("[BondFan] prop "..tostring(strName).." = "..tostring(Properties[strName]))
    if strName=="Bond Device" then
        local sel = Properties["Bond Device"]
        if sel=="-- select --" then if bondId()~="" then C4:UpdateProperty("Bond Device ID","") end; return end
        local id = FAN.map[sel]
        if id and id ~= bondId() then C4:UpdateProperty("Bond Device ID", id) end
    elseif strName=="Bond Device ID" then
        if bondId()~="" then FAN.register(); FAN.armRegWatch() end
    end
end

function OnBindingChanged(idBinding, class, bIsBound)
    print("[BondFan] binding "..tostring(idBinding).." class="..tostring(class).." bound="..tostring(bIsBound))
    if bIsBound then
        toGateway("GET_DEVICE_LIST", {})
        if bondId()~="" then FAN.register(); FAN.armRegWatch() end
    end
end

function OnDriverLateInit()
    print("[BondFan] LateInit bondId="..bondId())
    toGateway("GET_DEVICE_LIST", {})
    if bondId()~="" then FAN.register(); FAN.armRegWatch() end
end
