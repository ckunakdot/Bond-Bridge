print("[BondFireplace] driver.lua LOADED v3")

FP = FP or {}
FP.map = {}
FP.hasFlame = false
PROXY = 5001
_lastLevel = nil
LINK  = 999

local function dbg(...)
    local m = Properties and Properties["Debug Mode"] or "Off"; if m=="Off" then return end
    local p={}; for _,v in ipairs({...}) do p[#p+1]=tostring(v) end
    local s="[BondFireplace] "..table.concat(p," ")
    if m=="Print" or m=="Print and Log" then print(s) end
    if m=="Log" or m=="Print and Log" then C4:DebugLog(s) end
end
local function bondId() return Properties["Bond Device ID"] or "" end
local function toGateway(cmd,t) C4:SendToProxy(LINK, cmd, t or {}, "COMMAND") end

function FP.register()
    _lastLevel = nil
    if bondId() ~= "" then toGateway("REGISTER", {bond_id=bondId()}); toGateway("GET_STATE", {bond_id=bondId()}); dbg("registered", bondId()) end
end
function FP.action(name, argument)
    if bondId() == "" then return end
    local t = { bond_id = bondId(), action = name }
    if argument ~= nil then t.argument = tostring(argument) end
    toGateway("ACTION", t)
end

function FP.populate(str)
    local FS, RS = string.char(31), string.char(30)
    FP.map = {}; local items = { "-- select --" }
    for rec in string.gmatch(str or "", "[^"..RS.."]+") do
        local f = {}
        for fld in string.gmatch(rec..FS, "([^"..FS.."]*)"..FS) do f[#f+1] = fld end
        local id, name, typ, subtype, acts = f[1], f[2], f[3], f[4], f[5] or ""
        local keep = (typ=="FP") or acts:find("SetFlame") or acts:find("IncreaseFlame")
        if id and keep then
            local label = ((name or id).."  ["..id.."]"):gsub(",", " ")
            FP.map[label] = id; items[#items+1] = label
        end
    end
    C4:UpdatePropertyList("Bond Device", table.concat(items, ","))
    dbg("device list: "..(#items-1).." match(es)")
end

local GATEWAY_MSG = { DEVICE_LIST=true, META=true, STATE=true }

FP.regOK = false
FP.regForId = nil
function FP.armRegWatch()
    if FP.regOK and FP.regForId == bondId() then return end
    FP.regOK = false
    if FP.regTimer then FP.regTimer:Cancel() end
    FP.regTimer = C4:SetTimer(8000, function()
        if FP.regOK then FP.regTimer = nil; return end
        if bondId() ~= "" then
            toGateway("REGISTER", { bond_id = bondId() })
            toGateway("GET_STATE", { bond_id = bondId() })
            toGateway("GET_DEVICE_LIST", {})
        end
        FP.armRegWatch()
    end, false)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}

    if strCommand:find("^KEYPAD_") or strCommand=="MATCH_LED_STATE" or strCommand=="NEW_KEYPAD_BUTTON" then return end
    if GATEWAY_MSG[strCommand] then
        if (strCommand=="META" or strCommand=="STATE") and tParams.__id and tostring(tParams.__id) ~= bondId() then return end
        if strCommand=="META" or strCommand=="STATE" then FP.regOK=true; FP.regForId=bondId(); if FP.regTimer then FP.regTimer:Cancel(); FP.regTimer=nil end end
        if strCommand=="DEVICE_LIST" then FP.populate(tParams.list or "")
        elseif strCommand=="META" then
            local acts = tParams.actions or ""
            FP.hasFlame = acts:find("SetFlame") ~= nil
            C4:UpdateProperty("Device Info", (tParams.name or "?").."  ["..(tParams.type or "?").."]")
        elseif strCommand=="STATE" then FP.reflect(tParams) end
        return
    end
    dbg("proxy ->", strCommand)
    if strCommand=="GET_LIGHT_LEVEL" then FP.notifyLevel(_lastLevel or 0)
    elseif strCommand=="GET_CONNECTED_STATE" then
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", "True", "NOTIFY")
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
    elseif strCommand=="ON" then FP.action("TurnOn"); _lastLevel=100; FP.notifyLevel(100); pcall(function() C4:FireEvent("Fireplace Turned On") end)
    elseif strCommand=="OFF" then FP.action("TurnOff"); _lastLevel=0; FP.notifyLevel(0); pcall(function() C4:FireEvent("Fireplace Turned Off") end)
    elseif strCommand=="TOGGLE" then FP.action("TogglePower")
    elseif strCommand=="SET_LEVEL" or strCommand=="RAMP_TO_LEVEL" then
        local lvl = tonumber(tParams.LEVEL) or 0
        if lvl <= 0 then FP.action("TurnOff")
        elseif FP.hasFlame then FP.action("SetFlame", lvl)
        else FP.action("TurnOn") end
    else dbg("unhandled proxy cmd:", strCommand) end
end

function FP.notifyLevel(level)
    C4:SendToProxy(PROXY, "LIGHT_LEVEL_CHANGED", tostring(level), "NOTIFY")
    C4:SendToProxy(PROXY, "LIGHT_LEVEL", level, "NOTIFY")
end
function FP.reflect(st)
    local on = tonumber(st.power) == 1
    local level
    if FP.hasFlame then level = on and (tonumber(st.flame) or 100) or 0
    else level = on and 100 or 0 end

    if _lastLevel ~= level then
        _lastLevel = level
        FP.notifyLevel(level)
    end
    dbg("state on="..tostring(on).." flame="..tostring(st.flame).." level="..level)
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand=="LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    if strCommand=="Register With Gateway" then FP.register(); FP.armRegWatch(); toGateway("GET_DEVICE_LIST", {})
    elseif strCommand=="Refresh Device List" then toGateway("GET_DEVICE_LIST", {}) end
end

function OnPropertyChanged(strName)
    dbg("prop "..tostring(strName))
    if strName=="Bond Device" then
        local sel = Properties["Bond Device"]
        if sel=="-- select --" then if bondId()~="" then C4:UpdateProperty("Bond Device ID","") end; return end
        local id = FP.map[sel]; if id then C4:UpdateProperty("Bond Device ID", id) end
    elseif strName=="Bond Device ID" then
        if bondId()~="" then FP.register(); FP.armRegWatch() end
    end
end
function OnBindingChanged(idBinding, class, bIsBound)
    dbg("binding", idBinding, class, tostring(bIsBound))
    if bIsBound then toGateway("GET_DEVICE_LIST", {}); if bondId()~="" then FP.register(); FP.armRegWatch() end end
end
function OnDriverLateInit()
    dbg("LateInit bondId="..bondId())
    toGateway("GET_DEVICE_LIST", {}); if bondId()~="" then FP.register(); FP.armRegWatch() end
end
