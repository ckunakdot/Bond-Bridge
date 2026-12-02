BOND = BOND or {}
BOND.devices  = {}
BOND.order    = {}
BOND.children = {}
BOND.childBindings = {}
BOND.bpupOnline = false
BOND.lastRx = 0
BOND.connected = false
BOND.keypads  = {}
BOND.kpOrder  = {}
BOND.kpChildren = {}
BOND.deviceToKeys = {}
BOND.bpupBuf = ""
BPUP_BINDING = 6001
BOND.pollTimer = nil
LINK = 1

local function dbg(...)
    local mode = Properties and Properties["Debug Mode"] or "Off"
    if mode == "Off" then return end
    local parts = {}
    for _, v in ipairs({...}) do parts[#parts+1] = tostring(v) end
    local msg = "[Bond] " .. table.concat(parts, " ")
    if mode == "Print" or mode == "Print and Log" then print(msg) end
    if mode == "Log"   or mode == "Print and Log" then C4:DebugLog(msg) end
end

local function jdecode(s) local ok,t = pcall(function() return C4:JsonDecode(s) end); if ok then return t end end
local function jencode(t) local ok,s = pcall(function() return C4:JsonEncode(t) end); if ok then return s end return "{}" end

function BOND.buildBody(body)
    if not body or body.argument == nil then return "{}" end
    local a = body.argument
    if type(a) == "number" then return '{"argument":' .. a .. '}'
    elseif type(a) == "table" then
        local p = {}
        for _, v in ipairs(a) do p[#p+1] = tostring(v) end
        return '{"argument":[' .. table.concat(p, ",") .. ']}'
    else
        return '{"argument":"' .. tostring(a) .. '"}'
    end
end

function BOND.deviceListString()
    local FS, RS = string.char(31), string.char(30)
    local function clean(x) x = tostring(x or ""); x = x:gsub(FS," "):gsub(RS," "); return x end
    local recs = {}
    for _, id in ipairs(BOND.order) do
        local d = BOND.devices[id]
        local acts = {}
        for a in pairs(d.actions) do acts[#acts+1] = a end
        recs[#recs+1] = table.concat({ id, clean(d.name), d.type, d.subtype, table.concat(acts, ",") }, FS)
    end
    return table.concat(recs, RS)
end

function BOND.request(method, path, body, cb)
    local ip = Properties["IP Address"]
    if not ip or ip == "" then if cb then cb(false, 0) end return end
    local url     = "http://" .. ip .. path
    local headers = { ["BOND-Token"] = Properties["Bond Token"] or "" }

    local data = BOND.buildBody(body)
    headers["Content-Type"] = "application/json"
    dbg(method, url, "body="..data)

    local function done(transfer, responses, errCode, errMsg)
        if errCode ~= 0 then dbg("HTTP err", errCode, errMsg); if cb then cb(false, 0) end return end
        local last = responses[#responses] or {}
        local code = last.code or 0
        if cb then cb(code >= 200 and code < 300, code, last.body and jdecode(last.body) or nil, last.body) end
    end

    local b = C4:url():OnDone(done)
    if method == "GET" then b:Get(url, headers) else b:Put(url, data, headers) end
end

function BOND.getVersion()
    BOND.request("GET", "/v2/sys/version", nil, function(ok, code, b)
        if ok and b then
            if BOND.connectRetry then BOND.connectRetry:Cancel(); BOND.connectRetry = nil end
            BOND.connected = true
            C4:UpdateProperty("Firmware Version", b.fw_ver or "?")
            C4:UpdateProperty("Bond ID", b.bondid or "")
            C4:UpdateProperty("Connection Status", "Connected")
            BOND.discover()
            BOND.startBPUP()
        else
            BOND.connected = false
            C4:UpdateProperty("Connection Status", "Unreachable (" .. tostring(code) .. ")")
            BOND.scheduleConnectRetry()
        end
    end)
end

function BOND.scheduleConnectRetry()
    if BOND.connectRetry then return end
    if (Properties["IP Address"] or "") == "" or (Properties["Bond Token"] or "") == "" then return end
    BOND.connectRetry = C4:SetTimer(15000, function()
        BOND.connectRetry = nil
        if not BOND.connected and (Properties["IP Address"] or "") ~= "" then
            dbg("connect retry: probing Bond")
            BOND.getVersion()
        end
    end, false)
end

function BOND.getToken()
    BOND.request("GET", "/v2/token", nil, function(ok, code, b)
        if ok and b and b.token and b.token ~= "" then
            C4:UpdateProperty("Bond Token", b.token); dbg("token acquired"); BOND.getVersion()
        else
            dbg("token grab failed (" .. tostring(code) .. ") -- power-cycle Bond, retry within 10 min, or paste from app")
        end
    end)
end

function BOND.discover()
    BOND.devices, BOND.order = {}, {}
    BOND.request("GET", "/v2/devices", nil, function(ok, code, list)
        if ok and list then
            for id in pairs(list) do
                if id:sub(1,1) ~= "_" then BOND.fetchDevice(id) end
            end
        else dbg("/v2/devices failed", code) end
    end)
    BOND.discoverKeypads()
    BOND.request("GET", "/v2/groups", nil, function(ok, code, list)
        if ok and list then
            for gid in pairs(list) do
                if gid:sub(1,1) ~= "_" then BOND.fetchGroup(gid) end
            end
        end
    end)
end

local function record(id, name, typ, subtype, actionsArr)
    local actions = {}
    for _, a in ipairs(actionsArr or {}) do actions[a] = true end
    if not BOND.devices[id] then BOND.order[#BOND.order+1] = id end
    BOND.devices[id] = { id=id, name=name or id, type=typ or "GX", subtype=subtype or "", actions=actions, state={} }
    C4:UpdateProperty("Discovered Devices", tostring(#BOND.order) .. " found")
    dbg("device", id, "=", name, "("..(typ or "?")..")")
    BOND.broadcastList()
    BOND.refreshState(id)
end

function BOND.fetchDevice(id)
    BOND.request("GET", "/v2/devices/"..id, nil, function(ok, code, d)
        if ok and d then record(id, d.name, d.type, d.subtype, d.actions) end
    end)
end

function BOND.fetchGroup(gid)
    BOND.request("GET", "/v2/groups/"..gid, nil, function(ok, code, g)
        if ok and g then
            local t = (g.types and g.types[1]) or "GX"
            record("group:"..gid, (g.name or gid).." (Group)", t, "GROUP", g.actions)
        end
    end)
end

local function statePath(id)
    if id:sub(1,6) == "group:" then return "/v2/groups/"..id:sub(7).."/state"
    else return "/v2/devices/"..id.."/state" end
end
local function actionPath(id, action)
    if id:sub(1,6) == "group:" then return "/v2/groups/"..id:sub(7).."/actions/"..action
    else return "/v2/devices/"..id.."/actions/"..action end
end

function BOND.refreshState(id)
    BOND.request("GET", statePath(id), nil, function(ok, code, st)
        if ok and st and BOND.devices[id] then
            BOND.devices[id].state = st
            BOND.pushState(id)
        end
    end)
end

function BOND.pushState(id)
    local st = BOND.devices[id] and BOND.devices[id].state
    if not st then return end
    local p = { __id = id }
    for k, v in pairs(st) do p[k] = v end

    for b in pairs(BOND.childBindings) do C4:SendToProxy(b, "STATE", p, "NOTIFY") end
end

function BOND.broadcastList()
    local list = BOND.deviceListString()
    for idBinding in pairs(BOND.children) do
        C4:SendToProxy(idBinding, "DEVICE_LIST", { list = list }, "NOTIFY")
    end
end

function BOND.sendMeta(idBinding, id)
    local d = BOND.devices[id]; if not d then return end
    local acts = {}
    for a in pairs(d.actions) do acts[#acts+1] = a end
    C4:SendToProxy(idBinding, "META",
        { __id=id, name=d.name, type=d.type, subtype=d.subtype, actions=table.concat(acts, ",") }, "NOTIFY")
end

function BOND.discoverKeypads()
    BOND.keypads, BOND.kpOrder, BOND.deviceToKeys = {}, {}, {}
    BOND.request("GET", "/v2/sidekicks", nil, function(ok, code, list)
        if ok and list then
            for id in pairs(list) do
                if id:sub(1,1) ~= "_" then BOND.fetchKeypad(id) end
            end
        end
    end)
end

function BOND.fetchKeypad(id)
    BOND.request("GET", "/v2/sidekicks/"..id, nil, function(ok, code, d)
        if not (ok and d) then return end
        if not BOND.keypads[id] then BOND.kpOrder[#BOND.kpOrder+1] = id end
        BOND.keypads[id] = {
            id = id, name = d.name or id, keys = tonumber(d.keys) or 8,
            battery = d.battery, signal = d.signal, model = d.model or "",
            ksHash = (d.keystream and d.keystream._) or "",
        }
        dbg("keypad", id, "=", d.name, "keys="..tostring(d.keys))

        if type(d.key_links) == "table" then
            for keyStr, arr in pairs(d.key_links) do
                if type(arr) == "table" then
                    for _, l in ipairs(arr) do
                        if type(l) == "table" and l.device then
                            BOND.deviceToKeys[l.device] = BOND.deviceToKeys[l.device] or {}
                            table.insert(BOND.deviceToKeys[l.device],
                                { kp=id, button=keyStr, event=l.event or "TAP", action=l.action })
                            dbg("key-link: button "..keyStr.." -> device "..l.device.." ("..tostring(l.event)..")")
                        end
                    end
                end
            end
        end
        BOND.broadcastKeypadList()
        BOND.pushKeypadMeta(id)
        BOND.startKeypadPolling()

    end)
end

function BOND.keypadListString()
    local FS, RS = string.char(31), string.char(30)
    local function clean(x) x=tostring(x or ""); x=x:gsub(FS," "):gsub(RS," "); return x end
    local recs = {}
    for _, id in ipairs(BOND.kpOrder) do
        local k = BOND.keypads[id]
        recs[#recs+1] = table.concat({ id, clean(k.name), tostring(k.keys) }, FS)
    end
    return table.concat(recs, RS)
end

function BOND.broadcastKeypadList()
    for idBinding in pairs(BOND.kpChildren) do
        C4:SendToProxy(idBinding, "KEYPAD_LIST", { list = BOND.keypadListString() }, "NOTIFY")
    end
end

function BOND.pushKeypadMeta(kpId)
    local k = BOND.keypads[kpId]; if not k then return end
    for idBinding, boundId in pairs(BOND.kpChildren) do
        if boundId == kpId then
            C4:SendToProxy(idBinding, "KEYPAD_META",
                { name=k.name, keys=tostring(k.keys),
                  battery=tostring(k.battery or ""), signal=tostring(k.signal or "") }, "NOTIFY")
        end
    end
end

function BOND.refreshKeypad(kpId)
    BOND.request("GET", "/v2/sidekicks/"..kpId, nil, function(ok, code, d)
        if not (ok and d and BOND.keypads[kpId]) then return end
        local k = BOND.keypads[kpId]
        k.battery, k.signal = d.battery, d.signal
        BOND.pushKeypadMeta(kpId)
    end)
end

BOND.ksRunning = BOND.ksRunning or {}
function BOND.startKeystream(kpId)
    if BOND.ksRunning[kpId] then return end
    BOND.ksRunning[kpId] = true
    BOND.keystreamLoop(kpId)
end

function BOND.keystreamLoop(kpId)
    if not BOND.keypads[kpId] then BOND.ksRunning[kpId] = nil; return end

    if BOND.keystreamViaBpup then BOND.ksRunning[kpId] = nil; dbg("keystream: BPUP active, stopping HTTP poll for "..kpId); return end
    BOND.request("GET", "/v2/sidekicks/"..kpId.."/keystream", nil, function(ok, code, ev, raw)
        if ok and code ~= 204 then
            print("[Bond] KEYSTREAM "..kpId.." HTTP "..tostring(code).." raw="..tostring(raw))
            if type(ev) == "table" then
                local function dump(v) if type(v)~="table" then return tostring(v) end
                    local p={}; for kk,vv in pairs(v) do p[#p+1]=tostring(kk).."="..dump(vv) end
                    return "{"..table.concat(p,", ").."}" end
                for idBinding, boundId in pairs(BOND.kpChildren) do
                    if boundId == kpId then
                        C4:SendToProxy(idBinding, "KEYPAD_EVENT", {
                            button = tostring(ev.key or ev.k or ev.button or ev.n or ""),
                            action = tostring(ev.event or ev.e or ev.action or ev.type or ""),
                            raw = dump(ev)
                        }, "NOTIFY")
                    end
                end
            end
        end

        if BOND.keypads[kpId] and not BOND.keystreamViaBpup then
            C4:SetTimer(800, function() BOND.keystreamLoop(kpId) end)
        else
            BOND.ksRunning[kpId] = nil
        end
    end)
end

function BOND.startBPUP()
    local ip = Properties["IP Address"]
    if not ip or ip == "" then return end
    if BOND.bpupStarted then return end
    BOND.bpupStarted = true
    pcall(function() C4:CreateNetworkConnection(BPUP_BINDING, ip) end)
    pcall(function() C4:NetConnect(BPUP_BINDING, 30007, "UDP") end)
    dbg("BPUP connecting", ip..":30007")
end

function BOND.bpupKeepAlive()
    if BOND.bpupTimer then BOND.bpupTimer:Cancel() end
    C4:SendToNetwork(BPUP_BINDING, 30007, "\n")
    BOND.bpupTimer = C4:SetTimer(55000, function()
        pcall(function() C4:SendToNetwork(BPUP_BINDING, 30007, "\n") end)
    end, true)
end

function OnConnectionStatusChanged(idBinding, nPort, strStatus)
    dbg("net status", idBinding, nPort, strStatus)
    if idBinding == BPUP_BINDING and strStatus == "ONLINE" then
        BOND.bpupKeepAlive()
        BOND.startBpupWatch()
    end
end

function BOND.startBpupWatch()
    if BOND.bpupWatchTimer then return end
    BOND.bpupWatchTimer = C4:SetTimer(60000, function()
        if (Properties["IP Address"] or "") == "" then return end
        if BOND.lastRx and (os.time() - BOND.lastRx) > 120 then
            pcall(function() C4:SendToNetwork(BPUP_BINDING, 30007, "\n") end)
            BOND.lastRx = os.time()
            dbg("bpup watch: re-subscribed after silence")
        end
    end, true)
end

function OnNetworkBindingChanged(idBinding, bIsBound)
    dbg("net binding", idBinding, tostring(bIsBound))
end

function ReceivedFromNetwork(idBinding, nPort, strData)
    if idBinding ~= BPUP_BINDING then return end
    BOND.lastRx = os.time()
    BOND.bpupBuf = BOND.bpupBuf .. (strData or "")
    while true do
        local nl = BOND.bpupBuf:find("\n", 1, true)
        if not nl then break end
        local line = BOND.bpupBuf:sub(1, nl-1)
        BOND.bpupBuf = BOND.bpupBuf:sub(nl+1)
        if line ~= "" then BOND.handleBpup(line) end
    end
end

function BOND.handleBpup(line)
    local msg = jdecode(line)
    if not msg or not msg.t then return end
    local body, src = msg.b, msg.x
    dbg("BPUP", msg.t, "x="..tostring(src), "m="..tostring(msg.m))

    local skId = msg.t:match("^sidekicks/(.+)/keystream$")
    if skId and type(body) == "table" then
        BOND.keystreamViaBpup = true
        local button = tostring(body.key or body.k or body.button or "")
        local event  = tostring(body.event or body.e or "")
        dbg("keystream event: kp", skId, "key", button, event)
        local function norm(s) return (tostring(s):upper():gsub("^0+", "")) end
        local nsk = norm(skId)
        local matched = false
        for idBinding, boundId in pairs(BOND.kpChildren) do
            local nb = norm(boundId)
            if nb == nsk or nsk:find(nb.."$") or nb:find(nsk.."$") then
                matched = true
                C4:SendToProxy(idBinding, "KEYPAD_EVENT",
                    { button = button, action = event,
                      raw = "key="..button.." event="..event }, "NOTIFY")
            end
        end
        if not matched then dbg("keystream: NO keypad child matched skId="..skId.." (bound:"..(function() local t={} for _,v in pairs(BOND.kpChildren) do t[#t+1]=v end return table.concat(t,",") end)()..")") end
        BOND.lastKeystreamAt = os.time()
        return
    end

    local devId = msg.t:match("^devices/(.+)/state$")
    local grpId = msg.t:match("^groups/(.+)/state$")
    if devId and BOND.devices[devId] then

        if src == "bond" and BOND.lastKeystreamAt and (os.time() - BOND.lastKeystreamAt) <= 8 then
            print("[Bond] *** DUAL-LINK: device "..devId.." changed "..(os.time()-BOND.lastKeystreamAt)..
                  "s after a keypad press -> this button is linked to "..devId..
                  " in the Bond app AND in Control4. Unlink it in the Bond app. ***")
        end

        if type(body) == "table" and next(body) ~= nil and BOND.hasStateField(body) then
            BOND.devices[devId].state = body
            BOND.pushState(devId)
        else
            BOND.debouncedRefresh(devId)
        end
        if src and src ~= "http" and not BOND.keystreamViaBpup then BOND.inferKeypad(devId, src) end
    elseif grpId then
        local id = "group:"..grpId
        if BOND.devices[id] then
            if type(body) == "table" and next(body) ~= nil and BOND.hasStateField(body) then
                BOND.devices[id].state = body; BOND.pushState(id)
            else
                BOND.debouncedRefresh(id)
            end
        end
    end
end

function BOND.hasStateField(body)
    for k in pairs(body) do
        if type(k) == "string" and k:sub(1,1) ~= "_" then return true end
    end
    return false
end

BOND.refreshPending = BOND.refreshPending or {}
function BOND.debouncedRefresh(id)
    if BOND.refreshPending[id] then return end
    BOND.refreshPending[id] = true
    C4:SetTimer(120, function()
        BOND.refreshPending[id] = nil
        BOND.refreshState(id)
    end, false)
end

function BOND.inferKeypad(deviceId, src)
    local links = BOND.deviceToKeys[deviceId]
    if not links then return end
    for _, l in ipairs(links) do
        dbg("keypad press inferred: device", deviceId, "src="..tostring(src),
            "-> kp "..l.kp.." button "..l.button.." "..tostring(l.event))
        for idBinding, boundId in pairs(BOND.kpChildren) do
            if boundId == l.kp then
                C4:SendToProxy(idBinding, "KEYPAD_EVENT",
                    { button = tostring(l.button), action = tostring(l.event),
                      raw = "inferred device="..deviceId.." src="..tostring(src) }, "NOTIFY")
            end
        end
    end
end

function BOND.startPolling()
    if BOND.pollTimer then BOND.pollTimer:Cancel(); BOND.pollTimer = nil end
    local secs = tonumber(Properties["Poll Interval (s)"]) or 5
    if secs <= 0 then return end

    BOND.pollTimer = C4:SetTimer(secs*1000, function()
        for _, id in ipairs(BOND.order) do BOND.refreshState(id) end
    end, true)
    dbg("device poll every "..secs.."s")
end

function BOND.startKeypadPolling()
    if BOND.kpTimer then BOND.kpTimer:Cancel(); BOND.kpTimer = nil end
    if #BOND.kpOrder == 0 then return end
    BOND.kpTimer = C4:SetTimer(300000, function()
        for _, kid in ipairs(BOND.kpOrder) do BOND.refreshKeypad(kid) end
    end, true)
    dbg("keypad poll every 300s")
end

function ReceivedFromProxy(idBinding, strCommand, tParams)
    tParams = tParams or {}
    dbg("child["..tostring(idBinding).."] ->", strCommand)

    if strCommand == "GET_DEVICE_LIST" then
        C4:SendToProxy(idBinding, "DEVICE_LIST", { list = BOND.deviceListString() }, "NOTIFY")

    elseif strCommand == "REGISTER" then
        local id = tostring(tParams.bond_id or "")
        if id ~= "" then
            BOND.children[idBinding] = id
            BOND.childBindings[idBinding] = true
            dbg("registered", idBinding, "->", id)
            C4:SendToProxy(idBinding, "DEVICE_LIST", { list = BOND.deviceListString() }, "NOTIFY")
            if BOND.devices[id] then BOND.sendMeta(idBinding, id); BOND.pushState(id) end
        end

    elseif strCommand == "ACTION" then
        local id = tostring(tParams.bond_id or "")
        local action = tostring(tParams.action or "")
        if id == "" or action == "" then return end
        local body
        if tParams.argument ~= nil then
            local n = tonumber(tParams.argument)
            if n ~= nil then body = { argument = n }
            else local dec = jdecode(tostring(tParams.argument)); body = { argument = (dec ~= nil) and dec or tParams.argument } end
        end
        BOND.request("PUT", actionPath(id, action), body, function(ok, code)
            dbg("action", action, "on", id, ok and "ok" or ("FAIL "..tostring(code)))
            if ok then BOND.refreshState(id) end
        end)

    elseif strCommand == "GET_STATE" then
        local id = tostring(tParams.bond_id or "")
        if id ~= "" then BOND.refreshState(id) end

    elseif strCommand == "GET_KEYPAD_LIST" then
        C4:SendToProxy(idBinding, "KEYPAD_LIST", { list = BOND.keypadListString() }, "NOTIFY")

    elseif strCommand == "REGISTER_KEYPAD" then
        local kpId = tostring(tParams.kp_id or "")
        if kpId ~= "" then
            BOND.kpChildren[idBinding] = kpId
            BOND.childBindings[idBinding] = true
            dbg("registered keypad child", idBinding, "->", kpId)
            BOND.pushKeypadMeta(kpId)
        end
    end
end

function OnBindingChanged(idBinding, class, bIsBound)
    dbg("binding", idBinding, class, tostring(bIsBound))
    if bIsBound then

        C4:SendToProxy(idBinding, "DEVICE_LIST", { list = BOND.deviceListString() }, "NOTIFY")
    else
        BOND.children[idBinding] = nil
    end
end

local function dump(v)
    if type(v) ~= "table" then return tostring(v) end
    local parts = {}
    for k, val in pairs(v) do parts[#parts+1] = tostring(k).."="..dump(val) end
    return "{"..table.concat(parts, ", ").."}"
end

function BOND.probeKeypads()
    local paths = { "/v2/sidekick", "/v2/sidekicks", "/v2/vrc", "/v2/keystream",
                    "/v2/bridge", "/v2/_/keystream", "/v2/sys/keystream" }
    print("=== Bond keypad probe ===")
    for _, p in ipairs(paths) do
        BOND.request("GET", p, nil, function(ok, code, body)
            print(string.format("  %-22s -> HTTP %s  %s", p, tostring(code), ok and dump(body) or "(no/err)"))
            if ok and type(body)=="table" and (p=="/v2/sidekick" or p=="/v2/sidekicks") then
                for id in pairs(body) do
                    if id:sub(1,1) ~= "_" then
                        BOND.request("GET", p.."/"..id, nil, function(o2,c2,b2)
                            print(string.format("     %s/%s -> HTTP %s  %s", p, id, tostring(c2), dump(b2)))
                        end)
                    end
                end
            end
        end)
    end
end

function ExecuteCommand(strCommand, tParams)
    tParams = tParams or {}
    if strCommand == "LUA_ACTION" and tParams.ACTION then strCommand = tParams.ACTION end
    dbg("ExecuteCommand", strCommand)

    if strCommand == "Get Token" then BOND.getToken()
    elseif strCommand == "Discover Devices" then BOND.getVersion()
    elseif strCommand == "Probe Keypads" then BOND.probeKeypads()
    elseif strCommand == "Discover Keypads" then BOND.discoverKeypads()
    elseif strCommand == "Print Device Table" then
        print("=== Bond devices ===")
        for _, id in ipairs(BOND.order) do
            local d = BOND.devices[id]
            local acts = {}; for a in pairs(d.actions) do acts[#acts+1]=a end
            print(string.format("  %-22s %-26s %-6s\n     actions: %s",
                id, d.name, d.type, table.concat(acts, ", ")))
        end

    elseif strCommand == "Dump Raw Devices" then

        for _, id in ipairs(BOND.order) do
            if not id:find("^group:") then
                BOND.request("GET", "/v2/devices/"..id, nil, function(ok, code, _, raw)
                    print("=== RAW device "..id.." (http "..tostring(code)..") ===")
                    print(raw or "(no body)")
                    BOND.request("GET", "/v2/devices/"..id.."/actions", nil, function(ok2, code2, _, raw2)
                        print("--- /actions for "..id.." (http "..tostring(code2)..") ---")
                        print(raw2 or "(no body)")
                    end)
                end)
            end
        end

    elseif strCommand == "Test Open" or strCommand == "Test Close"
        or strCommand == "Test ToggleOpen" or strCommand == "Test Hold"
        or strCommand == "Test PresetPosition" then

        local action = strCommand:gsub("^Test ", "")
        local target
        for _, id in ipairs(BOND.order) do
            local d = BOND.devices[id]
            if d and (d.type == "MS" or d.actions["Open"] or d.actions["Close"] or d.actions["ToggleOpen"]) then
                target = id; break
            end
        end
        if not target then print("[Test] no shade found"); return end
        print("[Test] firing '"..action.."' at "..target.." (supported="..tostring(BOND.devices[target].actions[action] ~= nil)..")")
        BOND.request("PUT", "/v2/devices/"..target.."/actions/"..action, nil, function(ok, code, _, raw)
            print("[Test] "..action.." -> http "..tostring(code).."  "..(raw or ""))
        end)
    end
end

function OnPropertyChanged(strName)
    if strName == "IP Address" or strName == "Bond Token" then
        if BOND.connectRetry then BOND.connectRetry:Cancel(); BOND.connectRetry = nil end
        BOND.connected=false; BOND.bpupStarted=false; BOND.getVersion(); BOND.startBPUP()
    elseif strName == "Poll Interval (s)" then BOND.startPolling() end
end

function OnDriverLateInit()
    if (Properties["IP Address"] or "") ~= "" and (Properties["Bond Token"] or "") ~= "" then
        BOND.getVersion()
    end
    BOND.startPolling()
    BOND.startBPUP()
end

function OnDriverDestroyed()
    if BOND.pollTimer then BOND.pollTimer:Cancel() end
    if BOND.bpupTimer then BOND.bpupTimer:Cancel() end
    if BOND.connectRetry then BOND.connectRetry:Cancel(); BOND.connectRetry = nil end
    if BOND.bpupWatchTimer then BOND.bpupWatchTimer:Cancel(); BOND.bpupWatchTimer = nil end
    pcall(function() C4:NetDisconnect(BPUP_BINDING, 30007) end)
end
