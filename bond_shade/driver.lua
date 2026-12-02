print("[BondShade] driver.lua LOADED v20")

SH = SH or {}
SH.map = {}
SH.hasPosition = false
SH.level  = nil
SH.moving = false
PROXY = 5001
LINK  = 999
LEVEL_UNKNOWN = 50

local function dbg(...)
    local m = Properties and Properties["Debug Mode"] or "Off"; if m=="Off" then return end
    local p={}; for _,v in ipairs({...}) do p[#p+1]=tostring(v) end
    local s="[BondShade] "..table.concat(p," ")
    if m=="Print" or m=="Print and Log" then print(s) end
    if m=="Log" or m=="Print and Log" then C4:DebugLog(s) end
end
local function dumpParams(t)
    local o = {}
    for k,v in pairs(t or {}) do o[#o+1] = tostring(k).."="..tostring(v) end
    table.sort(o)
    return "{"..table.concat(o," ").."}"
end
local function bondId() return Properties["Bond Device ID"] or "" end
local function invert() return (Properties["Invert Position"] == "Yes") end
local function travelMs()
    local s = tonumber(Properties["Travel Time (s)"]) or 15
    if s < 1 then s = 1 elseif s > 300 then s = 300 end
    return math.floor(s * 1000)
end
local function toGateway(cmd,t) C4:SendToProxy(LINK, cmd, t or {}, "COMMAND") end

local function c4ToBondPos(level) local p = invert() and level or (100 - level); if p<0 then p=0 elseif p>100 then p=100 end return p end
local function bondToC4Level(pos)  local l = invert() and pos   or (100 - pos);  if l<0 then l=0 elseif l>100 then l=100 end return l end

function SH.register()
    if bondId()=="" then return end
    SH.level, SH.moving = nil, false
    toGateway("REGISTER",{bond_id=bondId()})
    toGateway("GET_STATE",{bond_id=bondId()})
end
SH.pendingRepeats = SH.pendingRepeats or {}
SH.IDLE_WAKE_S = 600
function SH.action(name, argument)
    if bondId()=="" then return end
    for _, t in ipairs(SH.pendingRepeats) do pcall(function() t:Cancel() end) end
    SH.pendingRepeats = {}
    local now = os.time()
    local wasIdle = (not SH.lastCmdAt) or (now - SH.lastCmdAt > SH.IDLE_WAKE_S)
    SH.lastCmdAt = now
    local function send()
        local t = { bond_id=bondId(), action=name }
        if argument~=nil then t.argument=tostring(argument) end
        toGateway("ACTION", t)
    end
    send()

    local reps = tonumber(Properties["Action Repeat Count"]) or 0
    if wasIdle then reps = math.max(reps, 6); dbg("idle wake: sending "..(reps+1).."x over ~6s") end
    for i = 1, reps do
        SH.pendingRepeats[#SH.pendingRepeats+1] = C4:SetTimer(1000 * i, function() send() end, false)
    end
end

function SH.settle(level)
    if level < 0 then level = 0 elseif level > 100 then level = 100 end
    if SH.settleTimer then SH.settleTimer:Cancel(); SH.settleTimer = nil end
    C4:SendToProxy(PROXY, "MOVING", { LEVEL_TARGET = level, RAMP_RATE = 0 }, "NOTIFY")
    SH.settleTimer = C4:SetTimer(300, function()
        SH.settleTimer = nil
        SH.level = level
        C4:SendToProxy(PROXY, "STOPPED", { LEVEL = level }, "NOTIFY")
        dbg("stopped ->", level)
    end, false)
end

function SH.populate(str)
    local FS, RS = string.char(31), string.char(30)
    SH.map = {}; local items = { "-- select --" }
    for rec in string.gmatch(str or "", "[^"..RS.."]+") do
        local f = {}
        for fld in string.gmatch(rec..FS, "([^"..FS.."]*)"..FS) do f[#f+1] = fld end
        local id, name, typ, subtype, acts = f[1], f[2], f[3], f[4], f[5] or ""
        local keep = (typ=="MS") or acts:find("Open") or acts:find("Close") or acts:find("SetPosition")
        if id and keep then
            local label = ((name or id) .. "  [" .. id .. "]"):gsub(",", " ")
            SH.map[label] = id; items[#items+1] = label
        end
    end
    C4:UpdatePropertyList("Bond Device", table.concat(items, ","))
    dbg("device list: " .. (#items-1) .. " match(es)")
end

local GATEWAY_MSG = { DEVICE_LIST=true, META=true, STATE=true }

SH.regOK = false
SH.regForId = nil
function SH.armRegWatch()
    if SH.regOK and SH.regForId == bondId() then return end
    SH.regOK = false
    if SH.regTimer then SH.regTimer:Cancel() end
    SH.regTimer = C4:SetTimer(8000, function()
        if SH.regOK then SH.regTimer = nil; return end
        if bondId() ~= "" then
            toGateway("REGISTER", { bond_id = bondId() })
            toGateway("GET_STATE", { bond_id = bondId() })
            toGateway("GET_DEVICE_LIST", {})
        end
        SH.armRegWatch()
    end, false)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}

    if strCommand:find("^KEYPAD_") or strCommand=="MATCH_LED_STATE" or strCommand=="NEW_KEYPAD_BUTTON" then return end
    if GATEWAY_MSG[strCommand] then
        if (strCommand=="META" or strCommand=="STATE") and tParams.__id and tostring(tParams.__id) ~= bondId() then return end
        if strCommand=="META" or strCommand=="STATE" then SH.regOK=true; SH.regForId=bondId(); if SH.regTimer then SH.regTimer:Cancel(); SH.regTimer=nil end end
        if strCommand=="DEVICE_LIST" then SH.populate(tParams.list or "")
        elseif strCommand=="META" then
            SH.hasPosition = (tParams.actions or ""):find("SetPosition") ~= nil
            C4:UpdateProperty("Device Info", (tParams.name or "?").."  ["..(tParams.type or "?")..
                (tParams.subtype~="" and ("/"..(tParams.subtype or "")) or "").."]")
        elseif strCommand=="STATE" then SH.reflect(tParams) end
        return
    end

    dbg("proxy ->", strCommand, dumpParams(tParams))

    if strCommand=="OPEN" or strCommand=="UP" then
        SH.action(invert() and "Close" or "Open"); SH.settle(100)
    elseif strCommand=="CLOSE" or strCommand=="DOWN" then
        SH.action(invert() and "Open" or "Close"); SH.settle(0)
    elseif strCommand=="STOP" then
        SH.action("Hold")
        if SH.hasPosition then toGateway("GET_STATE",{bond_id=bondId()})
        else C4:SendToProxy(PROXY, "STOPPED", { LEVEL = LEVEL_UNKNOWN }, "NOTIFY") end
    elseif strCommand=="SET_LEVEL_TARGET" or strCommand=="SET_LEVEL" then
        local lvl = tonumber(tParams.LEVEL_TARGET or tParams.LEVEL or tParams.TARGET_LEVEL or tParams.TARGET)
        if lvl == nil then
            for _, v in pairs(tParams) do
                local n = tonumber(v)
                if n and n >= 0 and n <= 100 then lvl = n; break end
            end
        end
        if lvl == nil then dbg("no level in", dumpParams(tParams), "- ignoring"); return end
        if SH.hasPosition then SH.action("SetPosition", c4ToBondPos(lvl))
        elseif lvl >= 50 then SH.action(invert() and "Close" or "Open")
        else SH.action(invert() and "Open" or "Close") end
        SH.settle(lvl)
    elseif strCommand=="TOGGLE" then
        SH.action("ToggleOpen")
    elseif strCommand=="CURRENT_STATE" then

        local st = tonumber(tParams.STATE)
        if st == 0 then C4:SendToProxy(PROXY, "STOPPED", { LEVEL = 0 }, "NOTIFY"); SH.level = 0
        elseif st == 1 then C4:SendToProxy(PROXY, "STOPPED", { LEVEL = 100 }, "NOTIFY"); SH.level = 100 end
    elseif strCommand=="GET_GROUP_BLINDS" then
    elseif strCommand=="SET_MOVEMENT" or strCommand=="SET_TYPE" then
    else dbg("unhandled proxy cmd:", strCommand) end
end

function SH.reflect(st)
    local lvl
    if SH.hasPosition and st.position ~= nil then
        lvl = bondToC4Level(tonumber(st.position) or 0)
    elseif st.open ~= nil then
        local isOpen = (tonumber(st.open) == 1)
        if invert() then isOpen = not isOpen end
        lvl = isOpen and 100 or 0
    end
    if lvl == nil then return end
    if lvl < 0 then lvl = 0 elseif lvl > 100 then lvl = 100 end

    if SH.lastCmdAt and (os.time() - SH.lastCmdAt) <= 3 then return end
    if SH.level == lvl then return end
    SH.level = lvl
    C4:SendToProxy(PROXY, "STOPPED", { LEVEL = lvl }, "NOTIFY")
    dbg("external change -> level="..lvl.." (open="..tostring(st.open)..")")
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand=="LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    if strCommand=="Register With Gateway" then SH.register(); SH.armRegWatch(); toGateway("GET_DEVICE_LIST", {})
    elseif strCommand=="Refresh Device List" then toGateway("GET_DEVICE_LIST", {})
    elseif strCommand=="Preset" then SH.action("Preset") end
end

function OnPropertyChanged(strName)
    dbg("prop "..tostring(strName).." = "..tostring(Properties[strName]))
    if strName=="Bond Device" then
        local sel = Properties["Bond Device"]
        if sel=="-- select --" then if bondId()~="" then C4:UpdateProperty("Bond Device ID","") end; return end
        local id = SH.map[sel]
        if id and id ~= bondId() then C4:UpdateProperty("Bond Device ID", id) end
    elseif strName=="Bond Device ID" then
        if bondId()~="" then SH.register(); SH.armRegWatch() end
    end
end
function OnBindingChanged(idBinding, class, bIsBound)
    dbg("binding "..tostring(idBinding).." class="..tostring(class).." bound="..tostring(bIsBound))
    if bIsBound then
        toGateway("GET_DEVICE_LIST", {})
        if bondId()~="" then SH.register(); SH.armRegWatch() end
    end
end
function OnDriverLateInit()
    dbg("LateInit bondId="..bondId())
    toGateway("GET_DEVICE_LIST", {})
    if bondId()~="" then SH.register(); SH.armRegWatch() end
end
