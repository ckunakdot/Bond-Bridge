print("[BondKeypad] driver.lua LOADED v26")

KP = KP or {}
KP.map  = {}
KP.keys = 8
PROXY = 5002
LINK  = 999

local function dbg(...)
    local m = Properties and Properties["Debug Mode"] or "Off"; if m=="Off" then return end
    local p={}; for _,v in ipairs({...}) do p[#p+1]=tostring(v) end
    local s="[BondKeypad] "..table.concat(p," ")
    if m=="Print" or m=="Print and Log" then print(s) end
    if m=="Log" or m=="Print and Log" then C4:DebugLog(s) end
end
local function kpId() return Properties["Keypad ID"] or "" end
local function toGateway(cmd,t) C4:SendToProxy(LINK, cmd, t or {}, "COMMAND") end

function KP.registerButtons(n)
    n = tonumber(n) or KP.keys or 8
    for b = 1, n do
        C4:SendToProxy(PROXY, "NEW_KEYPAD_BUTTON",
            { BUTTON_ID = b, NAME = "Button "..b, SLOTS = 1 }, "NOTIFY")
    end
    dbg("registered "..n.." keypad buttons")
end

function KP.register()
    if kpId() ~= "" then toGateway("REGISTER_KEYPAD", { kp_id = kpId() }); dbg("registered with gateway", kpId()) end
end

KP.holdTimers = KP.holdTimers or {}
KP.HOLD_SAFETY_MS = 4000
function KP.cancelHoldSafety(b)
    if KP.holdTimers[b] then KP.holdTimers[b]:Cancel(); KP.holdTimers[b] = nil end
end
function KP.armHoldSafety(b)
    KP.cancelHoldSafety(b)
    KP.holdTimers[b] = C4:SetTimer(KP.HOLD_SAFETY_MS, function()
        KP.holdTimers[b] = nil
        C4:SendToProxy(PROXY, "KEYPAD_BUTTON_ACTION", { BUTTON_ID = b, ACTION = 0 }, "NOTIFY")
        C4:SendToProxy(199 + b, "DO_RELEASE", {}, "NOTIFY")
        dbg("button "..b.." hold safety release (HOLD_END not received)")
    end, false)
end

function KP.press(button, event)
    local b = tonumber(button)
    if not (b and b >= 1 and b <= 8) then dbg("ignored button="..tostring(button)); return end
    local e = tostring(event):lower()
    local function action(a) C4:SendToProxy(PROXY, "KEYPAD_BUTTON_ACTION", { BUTTON_ID = b, ACTION = a }, "NOTIFY") end
    local function link(id, cmd) C4:SendToProxy(id, cmd, {}, "NOTIFY") end
    if e == "tap" or e == "single_tap" then
        action(1)
        link(209 + b, "DO_PUSH"); link(209 + b, "DO_CLICK")
        C4:SetTimer(150, function() action(0); link(209 + b, "DO_RELEASE") end)
        C4:UpdateProperty("Last Event", b.." - TAP")
        dbg("button "..b.." tap")
    elseif e == "hold_start" then
        action(1)
        link(199 + b, "DO_PUSH")
        KP.armHoldSafety(b)
        C4:UpdateProperty("Last Event", b.." - HOLD_START")
        dbg("button "..b.." hold start")
    elseif e == "hold" then
        KP.armHoldSafety(b)
    elseif e == "hold_end" or e == "release" then
        KP.cancelHoldSafety(b)
        action(0)
        link(199 + b, "DO_RELEASE")
        C4:UpdateProperty("Last Event", b.." - HOLD_END")
        dbg("button "..b.." hold end")
    elseif e == "double_tap" or e == "doubletap" then
        C4:SendToProxy(PROXY, "CLICK_COUNT", { BUTTON_ID = b, COUNT = 2 }, "NOTIFY")
        link(219 + b, "DO_PUSH"); link(219 + b, "DO_CLICK")
        C4:SetTimer(150, function() link(219 + b, "DO_RELEASE") end)
        C4:UpdateProperty("Last Event", b.." - DOUBLE_TAP")
        dbg("button "..b.." double tap")
    else
        dbg("ignored button="..b.." event="..tostring(event))
    end
end

function KP.populate(str)
    local FS, RS = string.char(31), string.char(30)
    KP.map = {}; local items = { "-- select --" }
    for rec in string.gmatch(str or "", "[^"..RS.."]+") do
        local f = {}
        for fld in string.gmatch(rec..FS, "([^"..FS.."]*)"..FS) do f[#f+1] = fld end
        local id, name = f[1], f[2]
        if id then
            local label = ((name or id).."  ["..id.."]"):gsub(",", " ")
            KP.map[label] = id; items[#items+1] = label
        end
    end
    C4:UpdatePropertyList("Bond Keypad", table.concat(items, ","))
    dbg("keypad list: "..(#items-1).." keypad(s)")
end

local GATEWAY_MSG = { KEYPAD_LIST=true, KEYPAD_META=true, KEYPAD_EVENT=true }

KP.regOK = false
KP.regForId = nil
function KP.armRegWatch()

    if KP.regOK and KP.regForId == kpId() then return end
    KP.regOK = false
    if KP.regTimer then KP.regTimer:Cancel() end
    KP.regTimer = C4:SetTimer(8000, function()
        if KP.regOK then KP.regTimer = nil; return end
        if kpId() ~= "" then
            toGateway("REGISTER_KEYPAD", { kp_id = kpId() })
            toGateway("GET_KEYPAD_LIST", {})
        end
        KP.armRegWatch()
    end, false)
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}
    if GATEWAY_MSG[strCommand] then
        if strCommand == "KEYPAD_META" or strCommand == "KEYPAD_EVENT" then
            KP.regOK = true; KP.regForId = kpId()
            if KP.regTimer then KP.regTimer:Cancel(); KP.regTimer=nil end
        end
        if strCommand == "KEYPAD_LIST" then
            KP.populate(tParams.list or "")
        elseif strCommand == "KEYPAD_META" then
            KP.keys = tonumber(tParams.keys) or 8
            C4:UpdateProperty("Number of Keys", tostring(KP.keys))
            C4:UpdateProperty("Keypad Info", tParams.name or "?")
            if tParams.battery ~= nil and tParams.battery ~= "" then C4:UpdateProperty("Battery Level", tParams.battery) end
            if tParams.signal  ~= nil and tParams.signal  ~= "" then C4:UpdateProperty("Signal Strength", tParams.signal) end

            if KP.buttonsFor ~= KP.keys then KP.registerButtons(KP.keys); KP.buttonsFor = KP.keys end
        elseif strCommand == "KEYPAD_EVENT" then
            local raw = tParams.raw or ("button="..tostring(tParams.button).." action="..tostring(tParams.action))
            C4:UpdateProperty("Last Event", raw)
            dbg("KEYPAD_EVENT", raw)
            KP.press(tParams.button, tParams.action)
        end
        return
    end

    if strCommand=="STATE" or strCommand=="META" or strCommand=="DEVICE_LIST" then return end
    dbg("proxy cmd:", strCommand)
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand=="LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    if strCommand=="Refresh Keypad List" then toGateway("GET_KEYPAD_LIST", {})
    elseif strCommand=="Register With Gateway" then KP.register(); KP.armRegWatch(); toGateway("GET_KEYPAD_LIST", {})
    elseif strCommand=="Recreate Buttons" then KP.registerButtons(KP.keys) end
end

function OnPropertyChanged(strName)
    dbg("prop "..tostring(strName))
    if strName=="Bond Keypad" then
        local sel = Properties["Bond Keypad"]
        if sel=="-- select --" then
            if kpId()~="" then C4:UpdateProperty("Keypad ID","") end
            return
        end
        local id = KP.map[sel]
        if id and id ~= kpId() then C4:UpdateProperty("Keypad ID", id) end
    elseif strName=="Keypad ID" then
        if kpId()~="" then KP.register(); KP.armRegWatch() end
    end
end

function OnBindingChanged(idBinding, class, bIsBound)
    dbg("binding", idBinding, class, tostring(bIsBound))
    if bIsBound and idBinding == PROXY then
        KP.registerButtons(KP.keys)
    elseif bIsBound and idBinding == LINK then
        toGateway("GET_KEYPAD_LIST", {})
        if kpId()~="" then KP.register(); KP.armRegWatch() end
    end
end

function OnDriverLateInit()
    dbg("LateInit kpId="..kpId())
    KP.registerButtons(KP.keys)
    toGateway("GET_KEYPAD_LIST", {})
    if kpId()~="" then KP.register(); KP.armRegWatch() end
end
