print("[BondHeater] driver.lua LOADED v3")

HT = HT or {}
HT.map = {}
HT.hasHeat = false
PROXY = 5001
_lastLevel = nil
LINK  = 999

local function dbg(...)
    local m = Properties and Properties["Debug Mode"] or "Off"; if m=="Off" then return end
    local p={}; for _,v in ipairs({...}) do p[#p+1]=tostring(v) end
    local s="[BondHeater] "..table.concat(p," ")
    if m=="Print" or m=="Print and Log" then print(s) end
    if m=="Log" or m=="Print and Log" then C4:DebugLog(s) end
end
local function bondId() return Properties["Bond Device ID"] or "" end
local function toGateway(cmd,t) C4:SendToProxy(LINK, cmd, t or {}, "COMMAND") end

function HT.register()
    _lastLevel = nil
    if bondId() ~= "" then toGateway("REGISTER", {bond_id=bondId()}); toGateway("GET_STATE", {bond_id=bondId()}); dbg("registered", bondId()) end
end
function HT.action(name, argument)
    if bondId() == "" then return end
    local t = { bond_id = bondId(), action = name }
    if argument ~= nil then t.argument = tostring(argument) end
    toGateway("ACTION", t)
end

function HT.populate(str)
    local FS, RS = string.char(31), string.char(30)
    HT.map = {}; local items = { "-- select --" }
    for rec in string.gmatch(str or "", "[^"..RS.."]+") do
        local f = {}
        for fld in string.gmatch(rec..FS, "([^"..FS.."]*)"..FS) do f[#f+1] = fld end
        local id, name, typ, subtype, acts = f[1], f[2], f[3], f[4], f[5] or ""
        local keep = (typ=="HT") or acts:find("SetHeat") or acts:find("IncreaseHeat")
        if id and keep then
            local label = ((name or id).."  ["..id.."]"):gsub(",", " ")
            HT.map[label] = id; items[#items+1] = label
        end
    end
    C4:UpdatePropertyList("Bond Device", table.concat(items, ","))
    dbg("device list: "..(#items-1).." match(es)")
end

local GATEWAY_MSG = { DEVICE_LIST=true, META=true, STATE=true }

HT.regOK = false
HT.regForId = nil
function HT.armRegWatch()
    if HT.regOK and HT.regForId == bondId() then return end
    HT.regOK = false
    if HT.regTimer then HT.regTimer:Cancel() end
    HT.regTimer = C4:SetTimer(8000, function()
        if HT.regOK then HT.regTimer = nil; return end
        if bondId() ~= "" then
            toGateway("REGISTER", { bond_id = bondId() })
            toGateway("GET_STATE", { bond_id = bondId() })
            toGateway("GET_DEVICE_LIST", {})
        end
        HT.armRegWatch()
    end, false)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}

    if strCommand:find("^KEYPAD_") or strCommand=="MATCH_LED_STATE" or strCommand=="NEW_KEYPAD_BUTTON" then return end
    if GATEWAY_MSG[strCommand] then
        if (strCommand=="META" or strCommand=="STATE") and tParams.__id and tostring(tParams.__id) ~= bondId() then return end
        if strCommand=="META" or strCommand=="STATE" then HT.regOK=true; HT.regForId=bondId(); if HT.regTimer then HT.regTimer:Cancel(); HT.regTimer=nil end end
        if strCommand=="DEVICE_LIST" then HT.populate(tParams.list or "")
        elseif strCommand=="META" then
            local acts = tParams.actions or ""
            HT.hasHeat = acts:find("SetHeat") ~= nil
            C4:UpdateProperty("Device Info", (tParams.name or "?").."  ["..(tParams.type or "?").."]")
        elseif strCommand=="STATE" then HT.reflect(tParams) end
        return
    end
    dbg("proxy ->", strCommand)
    if strCommand=="GET_LIGHT_LEVEL" then HT.notifyLevel(_lastLevel or 0)
    elseif strCommand=="GET_CONNECTED_STATE" then
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", "True", "NOTIFY")
        C4:SendToProxy(PROXY, "ONLINE_CHANGED", { STATE = true }, "NOTIFY")
    elseif strCommand=="ON" then HT.action("TurnOn"); _lastLevel=100; HT.notifyLevel(100)
    elseif strCommand=="OFF" then HT.action("TurnOff"); _lastLevel=0; HT.notifyLevel(0)
    elseif strCommand=="TOGGLE" then HT.action("TogglePower")
    elseif strCommand=="SET_LEVEL" or strCommand=="RAMP_TO_LEVEL" then
        local lvl = tonumber(tParams.LEVEL) or 0
        if lvl <= 0 then HT.action("TurnOff")
        elseif HT.hasHeat then HT.action("SetHeat", lvl)
        else HT.action("TurnOn") end
    else dbg("unhandled proxy cmd:", strCommand) end
end

function HT.notifyLevel(level)
    C4:SendToProxy(PROXY, "LIGHT_LEVEL_CHANGED", tostring(level), "NOTIFY")
    C4:SendToProxy(PROXY, "LIGHT_LEVEL", level, "NOTIFY")
end
function HT.reflect(st)
    local on = tonumber(st.power) == 1
    local level
    if HT.hasHeat then level = on and (tonumber(st.heat) or 100) or 0
    else level = on and 100 or 0 end

    if _lastLevel ~= level then
        _lastLevel = level
        HT.notifyLevel(level)
    end
    if st.timer ~= nil then
        local mins = math.floor((tonumber(st.timer) or 0) / 60 + 0.5)
        C4:UpdateProperty("Timer Remaining", tostring(mins).." min")
    end
    dbg("state on="..tostring(on).." heat="..tostring(st.heat).." level="..level)
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand=="LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    if strCommand=="Register With Gateway" then HT.register(); HT.armRegWatch(); toGateway("GET_DEVICE_LIST", {})
    elseif strCommand=="Refresh Device List" then toGateway("GET_DEVICE_LIST", {})
    elseif strCommand=="Timer30" then HT.action("SetTimer", 1800)
    elseif strCommand=="Timer60" then HT.action("SetTimer", 3600)
    elseif strCommand=="Timer0"  then HT.action("SetTimer", 0) end
end

function OnPropertyChanged(strName)
    dbg("prop "..tostring(strName))
    if strName=="Bond Device" then
        local sel = Properties["Bond Device"]
        if sel=="-- select --" then if bondId()~="" then C4:UpdateProperty("Bond Device ID","") end; return end
        local id = HT.map[sel]; if id then C4:UpdateProperty("Bond Device ID", id) end
    elseif strName=="Bond Device ID" then
        if bondId()~="" then HT.register(); HT.armRegWatch() end
    end
end
function OnBindingChanged(idBinding, class, bIsBound)
    dbg("binding", idBinding, class, tostring(bIsBound))
    if bIsBound then toGateway("GET_DEVICE_LIST", {}); if bondId()~="" then HT.register(); HT.armRegWatch() end end
end
function OnDriverLateInit()
    dbg("LateInit bondId="..bondId())
    toGateway("GET_DEVICE_LIST", {}); if bondId()~="" then HT.register(); HT.armRegWatch() end
end
