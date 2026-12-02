print("[BondLight] driver.lua LOADED v6")

LT = LT or {}
LT.map = {}
LT.hasBrightness = false
LT.hasColorTemp  = false
PROXY = 5001
_lastLevel = nil
LINK  = 999

local function dbg(...)
    local m = Properties and Properties["Debug Mode"] or "Off"; if m=="Off" then return end
    local p={}; for _,v in ipairs({...}) do p[#p+1]=tostring(v) end
    local s="[BondLight] "..table.concat(p," ")
    if m=="Print" or m=="Print and Log" then print(s) end
    if m=="Log" or m=="Print and Log" then C4:DebugLog(s) end
end
local function jdecode(s) local ok,t=pcall(function() return C4:JsonDecode(s) end); if ok then return t end end
local function bondId() return Properties["Bond Device ID"] or "" end
local function toGateway(cmd,t) C4:SendToProxy(LINK, cmd, t or {}, "COMMAND") end

function LT.register()
    _lastLevel = nil
    if bondId() ~= "" then toGateway("REGISTER", {bond_id=bondId()}); toGateway("GET_STATE", {bond_id=bondId()}); dbg("registered", bondId()) end
end
function LT.action(name, argument)
    if bondId() == "" then return end
    local t = { bond_id = bondId(), action = name }
    if argument ~= nil then t.argument = tostring(argument) end
    toGateway("ACTION", t)
end

function LT.populate(str)
    local FS, RS = string.char(31), string.char(30)
    LT.map = {}; local items = { "-- select --" }
    for rec in string.gmatch(str or "", "[^"..RS.."]+") do
        local f = {}
        for fld in string.gmatch(rec..FS, "([^"..FS.."]*)"..FS) do f[#f+1] = fld end
        local id, name, typ, subtype, acts = f[1], f[2], f[3], f[4], f[5] or ""
        local keep = (typ=="LT") or acts:find("TurnLightOn") or acts:find("ToggleLight") or acts:find("SetBrightness") or acts:find("TurnOn")
        if id and keep then
            local label = ((name or id) .. "  [" .. id .. "]"):gsub(",", " ")
            LT.map[label] = id; items[#items+1] = label
        end
    end
    C4:UpdatePropertyList("Bond Device", table.concat(items, ","))
    dbg("device list: " .. (#items-1) .. " match(es)")
end

local GATEWAY_MSG = { DEVICE_LIST=true, META=true, STATE=true }

LT.regOK = false
LT.regForId = nil
function LT.armRegWatch()
    if LT.regOK and LT.regForId == bondId() then return end
    LT.regOK = false
    if LT.regTimer then LT.regTimer:Cancel() end
    LT.regTimer = C4:SetTimer(8000, function()
        if LT.regOK then LT.regTimer = nil; return end
        if bondId() ~= "" then
            toGateway("REGISTER", { bond_id = bondId() })
            toGateway("GET_STATE", { bond_id = bondId() })
            toGateway("GET_DEVICE_LIST", {})
        end
        LT.armRegWatch()
    end, false)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}

    if strCommand:find("^KEYPAD_") or strCommand=="MATCH_LED_STATE" or strCommand=="NEW_KEYPAD_BUTTON" then return end
    if GATEWAY_MSG[strCommand] then
        if (strCommand=="META" or strCommand=="STATE") and tParams.__id and tostring(tParams.__id) ~= bondId() then return end
        if strCommand=="META" or strCommand=="STATE" then LT.regOK=true; LT.regForId=bondId(); if LT.regTimer then LT.regTimer:Cancel(); LT.regTimer=nil end end
        if strCommand=="DEVICE_LIST" then LT.populate(tParams.list or "")
        elseif strCommand=="META" then
            local acts = tParams.actions or ""
            LT.hasBrightness = acts:find("SetBrightness") ~= nil
            LT.hasColorTemp  = acts:find("SetColorTemp") ~= nil
            C4:UpdateProperty("Device Info", (tParams.name or "?").."  ["..(tParams.type or "?").."]")
        elseif strCommand=="STATE" then LT.reflect(tParams) end
        return
    end

    dbg("proxy ->", strCommand)
    if strCommand=="GET_LIGHT_LEVEL" then
        LT.notifyLevel(_lastLevel or 0)
    elseif strCommand=="GET_CONNECTED_STATE" then
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", "True", "NOTIFY")
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
    elseif strCommand=="ON" then
        LT.action("TurnLightOn"); _lastLevel = 100; LT.notifyLevel(100)
    elseif strCommand=="OFF" then
        LT.action("TurnLightOff"); _lastLevel = 0; LT.notifyLevel(0)
    elseif strCommand=="TOGGLE" or strCommand=="CLICK_TOGGLE_BUTTON" or strCommand=="TOGGLE_PRESET" then
        if (_lastLevel or 0) > 0 then LT.action("TurnLightOff"); _lastLevel = 0; LT.notifyLevel(0)
        else LT.action("TurnLightOn"); _lastLevel = 100; LT.notifyLevel(100) end
    elseif strCommand=="SET_LEVEL" or strCommand=="RAMP_TO_LEVEL" then
        local lvl = tonumber(tParams.LEVEL) or 0
        if lvl <= 0 then LT.action("TurnLightOff"); _lastLevel = 0; LT.notifyLevel(0)
        elseif LT.hasBrightness then LT.action("SetBrightness", lvl); _lastLevel = lvl; LT.notifyLevel(lvl)
        else LT.action("TurnLightOn"); _lastLevel = 100; LT.notifyLevel(100) end
    elseif strCommand=="SET_COLOR_TEMPERATURE" or strCommand=="SET_COLOR_TARGET_TEMPERATURE" then
        local k = tonumber(tParams.COLOR_TARGET_TEMPERATURE or tParams.TEMPERATURE or tParams.KELVIN)
        if k and LT.hasColorTemp then LT.action("SetColorTemp", k) end
    else
        dbg("unhandled proxy cmd:", strCommand)
    end
end

function LT.notifyLevel(level)
    C4:SendToProxy(PROXY, "LIGHT_LEVEL_CHANGED", tostring(level), "NOTIFY")
    C4:SendToProxy(PROXY, "LIGHT_LEVEL", level, "NOTIFY")
end
function LT.reflect(st)
    local on = (tonumber(st.light) == 1) or (tonumber(st.power) == 1)
    local level
    if LT.hasBrightness then
        level = on and (tonumber(st.brightness) or 100) or 0
    else
        level = on and 100 or 0
    end
    if _lastLevel ~= level then
        _lastLevel = level
        LT.notifyLevel(level)
    end
    dbg("state on="..tostring(on).." level="..level)
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand=="LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    if strCommand=="Register With Gateway" then LT.register(); LT.armRegWatch(); toGateway("GET_DEVICE_LIST", {})
    elseif strCommand=="Refresh Device List" then toGateway("GET_DEVICE_LIST", {}) end
end

function OnPropertyChanged(strName)
    print("[BondLight] prop "..tostring(strName).." = "..tostring(Properties[strName]))
    if strName=="Bond Device" then
        local sel = Properties["Bond Device"]
        if sel=="-- select --" then if bondId()~="" then C4:UpdateProperty("Bond Device ID","") end; return end
        local id = LT.map[sel]
        if id and id ~= bondId() then C4:UpdateProperty("Bond Device ID", id) end
    elseif strName=="Bond Device ID" then
        if bondId()~="" then LT.register(); LT.armRegWatch() end
    end
end
function OnBindingChanged(idBinding, class, bIsBound)
    print("[BondLight] binding "..tostring(idBinding).." class="..tostring(class).." bound="..tostring(bIsBound))
    if bIsBound then
        toGateway("GET_DEVICE_LIST", {})
        if bondId()~="" then LT.register(); LT.armRegWatch() end
    end
end
function OnDriverLateInit()
    print("[BondLight] LateInit bondId="..bondId())
    toGateway("GET_DEVICE_LIST", {})
    if bondId()~="" then LT.register(); LT.armRegWatch() end
end
