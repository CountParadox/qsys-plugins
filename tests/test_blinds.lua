io.stdout:setvbuf("no")
local PLUG = "plugins/Zigbee2MQTT-Blinds.qplug"
package.path, package.cpath = "", ""
-- Stand-in for rapidjson: null decodes to userdata, bad input returns nil, err
package.preload.rapidjson = function()
  local null = io.stdout
  local value
  local function ws(s, i) return s:match("^%s*()", i) end
  local function str(s, i)
    local e = assert(s:find('"', i + 1, true), "string")
    return s:sub(i + 1, e - 1), e + 1
  end
  function value(s, i)
    i = ws(s, i)
    local c = s:sub(i, i)
    if c == '"' then return str(s, i) end
    if c == "{" or c == "[" then
      local close, t = c == "{" and "}" or "]", {}
      i = ws(s, i + 1)
      if s:sub(i, i) == close then return t, i + 1 end
      while true do
        local k, v
        if c == "{" then
          k, i = str(s, ws(s, i))
          i = assert(s:match("^%s*:()", i), "colon")
        else
          k = #t + 1
        end
        v, i = value(s, i)
        t[k] = v
        i = ws(s, i)
        local sep = s:sub(i, i)
        i = i + 1
        if sep == close then return t, i end
        assert(sep == ",", "separator")
      end
    end
    for w, v in pairs { ["true"] = true, ["false"] = false, ["null"] = null } do
      if s:sub(i, i + #w - 1) == w then return v, i + #w end
    end
    local n, e = s:match("^(-?%d+%.?%d*)()", i)
    return assert(tonumber(n), "value"), e
  end
  return { decode = function(s)
    local ok, v, i = pcall(value, s, 1)
    if not ok then return nil, v end
    if ws(s, i) <= #s then return nil, "trailing data" end
    return v
  end }
end
local passed = 0
local function check(c, m)
  if not c then error("FAIL: " .. m, 2) end
  passed = passed + 1
  print("ok   " .. m)
end
local function chunk() return assert(loadfile(PLUG)) end

-- Design time: layout keys and controls must match, for several counts
for _, n in ipairs { 1, 2, 6, 32 } do
  Controls = nil
  chunk()()
  local props = { ["Blind Count"] = { Value = n }, page_index = { Value = 1 } }
  local valid, placed = {}, {}
  for _, c in ipairs(GetControls(props)) do
    if c.Count == 1 then valid[c.Name] = true
    else for i = 1, c.Count do valid[c.Name .. " " .. i] = true end end
  end
  for p = 1, #GetPages(props) do
    props.page_index.Value = p
    for k, v in pairs((GetControlLayout(props))) do
      assert(valid[k], "unknown layout key " .. k)
      assert(v.Position and v.Size, k)
      placed[k] = true
    end
  end
  for k in pairs(valid) do assert(placed[k], "control not placed: " .. k) end
  check(true, "layout matches controls, count=" .. n)
end

-- Runtime mocks
local socks = {}
Timer = { New = function()
  local t = { on = false }
  function t:Start(s) self.on = true; self.s = s end
  function t:Stop() self.on = false end
  return t
end }
TcpSocket = { Events = { Connected = 1, Reconnect = 2, Data = 3, Closed = 4, Error = 5, Timeout = 6 } }
function TcpSocket.New()
  local s = { IsConnected = false, BufferLength = 0, buf = "", out = {} }
  function s:Connect(h, p) self.host, self.port = h, p end
  function s:Disconnect()
    self.IsConnected = false
    self.EventHandler(self, TcpSocket.Events.Closed, "")
  end
  function s:Write(d)
    assert(self.IsConnected, "not connected")
    self.out[#self.out + 1] = d
  end
  function s:Read(n)
    local r = self.buf:sub(1, n)
    self.buf = self.buf:sub(n + 1)
    self.BufferLength = #self.buf
    return r
  end
  socks[#socks + 1] = s
  return s
end

local function rx(s, d)
  s.buf = s.buf .. d
  s.BufferLength = #s.buf
  s.EventHandler(s, TcpSocket.Events.Data, "")
end
local function enc(h, b)
  local l, e = #b, ""
  repeat
    local x = l % 128
    l = l // 128
    if l > 0 then x = x | 128 end
    e = e .. string.char(x)
  until l == 0
  return string.char(h) .. e .. b
end
local function pub(t, p, h)
  return enc(h or 0x31, string.pack(">s2", t) .. (h == 0x32 and "\0\7" or "") .. p)
end
-- Independent parser for what the plugin sends
local function decode(pk)
  local l, m, i = 0, 1, 2
  repeat
    local x = pk:byte(i)
    l = l + (x & 127) * m
    m = m * 128
    i = i + 1
  until x < 128
  assert(#pk == i - 1 + l, "bad remaining length")
  local b, k = pk:sub(i), pk:byte(1)
  if k == 0x30 then
    local t, n = string.unpack(">s2", b)
    return "PUB", t, b:sub(n)
  elseif k == 0x82 then
    local id, t, q, n = string.unpack(">I2s2B", b)
    assert(id > 0 and n == #b + 1)
    return "SUB", t, q
  elseif k == 0xA2 then
    local _, t = string.unpack(">I2s2", b)
    return "UNSUB", t
  end
  return k, b
end
local function drain(s)
  local r = {}
  for _, p in ipairs(s.out) do
    local a, b, c = decode(p)
    r[#r + 1] = tostring(a) .. " " .. tostring(b) .. (c and (" " .. c) or "")
  end
  s.out = {}
  return r
end
local function has(list, x)
  for _, v in ipairs(list) do if v == x then return true end end
  return false
end
local function fire(c) c.EventHandler(c) end
local function setup(n, names)
  socks = {}
  Controls = nil
  chunk()()
  Properties = {
    ["Blind Count"] = { Value = n },
    ["Base Topic"] = { Value = " zigbee2mqtt/ " },
    ["Debug Print"] = { Value = "Off" },
  }
  local C = {}
  for _, c in ipairs(GetControls(Properties)) do
    local function mk() return { String = "", Value = c.DefaultValue or 0, Boolean = false } end
    if c.Count == 1 then C[c.Name] = mk()
    else
      C[c.Name] = {}
      for i = 1, c.Count do C[c.Name][i] = mk() end
    end
  end
  for i, v in ipairs(names) do
    local ctl = n > 1 and C.BlindName[i] or C.BlindName
    ctl.String = v
  end
  C.BrokerAddress.String = "broker.test"
  Controls = C
  chunk()()
  return C
end
local function up(s, code)
  s.IsConnected = true
  s.EventHandler(s, TcpSocket.Events.Connected, "")
  local o = s.out
  s.out = {}
  rx(s, "\32\2\0" .. string.char(code or 0))
  return o
end

local L, M = "Left Blackout Blind", "Mid Sheer Blind"
local ZL, ZM = "zigbee2mqtt/" .. L, "zigbee2mqtt/" .. M
local d
local C = setup(3, { L, M, "" })
check(#socks == 0 and C.Status.Value == 3, "disabled by default, no connection")
C.Username.String = "u"
C.Password.String = "p"
C.Enable.Boolean = true
fire(C.Enable)
local s = socks[1]
check(s.host == "broker.test" and s.port == 1883, "connects to address and port")
fire(C.Open[1])
check(#s.out == 0, "command while offline is dropped")
local _, body = decode(up(s)[1])
local proto, lvl, fl, ka, cid, u, p = string.unpack(">s2BBI2s2s2s2", body)
check(proto == "MQTT" and lvl == 4 and fl == 0xC2 and ka == 30 and cid == "" and u == "u" and p == "p", "CONNECT packet")
d = drain(s)
check(has(d, "SUB zigbee2mqtt/bridge/state 0") and has(d, "SUB " .. ZL .. " 0")
  and has(d, "SUB " .. ZM .. "/availability 0"), "subscriptions after CONNACK")
check(#d == 6, "unnamed blind is not subscribed")
check(C.Status.Value == 1, "status flags missing bridge state")
rx(s, pub("zigbee2mqtt/bridge/state", '{"state":"online"}'))
check(C.Status.Value == 0 and C.BridgeOnline.Boolean, "status OK when bridge online")
check(not C.Available[1].Boolean, "not available before being seen")

-- Split and combined packets
local a = pub(ZL, '{"position":100,"state":"OPEN"}') .. pub(ZM, '{"position":0,"state":"CLOSE"}')
for i = 1, #a do rx(s, a:sub(i, i)) end
check(C.PositionFeedback[1].String == "100%" and C.IsOpen[1].Boolean and C.Position[1].Value == 100, "byte-by-byte feedback, open")
check(C.PositionFeedback[2].String == "0%" and C.IsClosed[2].Boolean and C.Available[2].Boolean, "feedback, closed")
rx(s, a .. pub(ZL, '{"position":55}'))
check(C.Position[1].Value == 55, "three packets in one read")
rx(s, pub(ZL, '{"position":56}', 0x32))
check(C.PositionFeedback[1].String == "56%", "QoS 1 packet parsed")
check(s.out[#s.out] == "\64\2\0\7", "QoS 1 packet acknowledged")
s.out = {}
rx(s, pub(ZL, "not json"))
check(C.PositionFeedback[1].String == "56%", "bad JSON ignored")
rx(s, pub(ZL, '{"position":null,"state":null}'))
check(C.PositionFeedback[1].String == "56%", "JSON null position ignored")
rx(s, pub(ZL .. "/availability", '{"state":"offline"}'))
check(not C.Available[1].Boolean, "availability offline (JSON)")
rx(s, pub(ZL .. "/availability", "online"))
check(C.Available[1].Boolean, "availability online (plain)")

-- Discovery, with a large payload in TCP-sized pieces
local dev = '[{"friendly_name":"Coordinator","definition":null},'
  .. '{"friendly_name":"Lamp","definition":{"exposes":[{"type":"light"}]}},'
  .. '{"friendly_name":"' .. M .. '","definition":{"description":"' .. string.rep("x", 300000)
  .. '","exposes":[{"type":"cover","features":[{"name":"position","access":3}]}]}},'
  .. '{"friendly_name":"' .. L .. '","definition":{"exposes":[{"type":"cover","features":[{"name":"position","access":7}]}]}}]'
local big = pub("zigbee2mqtt/bridge/devices", dev)
for i = 1, #big, 1400 do rx(s, big:sub(i, i + 1399)) end
check(table.concat(C.Discovered[1].Choices or {}, ",") == L .. "," .. M, "discovers only covers (300 KB list)")
d = drain(s)
check(#d == 1 and d[1] == "PUB " .. ZL .. '/get {"position":""}', "polls only devices that support get")

-- Commands
fire(C.Open[1])
fire(C.Stop[1])
fire(C.Close[2])
d = drain(s)
check(d[1] == "PUB " .. ZL .. '/set {"state":"OPEN"}' and d[2] == "PUB " .. ZL .. '/set {"state":"STOP"}'
  and d[3] == "PUB " .. ZM .. '/set {"state":"CLOSE"}', "open, stop and close")
fire(C.AllClose)
check(#drain(s) == 2, "All Close sends to named blinds only")
C.Position[1].Value = 30.0
fire(C.Position[1])
C.Position[1].Value = 25.0
fire(C.Position[1])
check(#s.out == 0 and Blinds[1].debounce.on, "fader drag is debounced")
rx(s, pub(ZL, '{"position":54}'))
check(C.Position[1].Value == 25, "feedback does not move fader mid-drag")
Blinds[1].debounce.EventHandler()
d = drain(s)
check(#d == 1 and d[1] == "PUB " .. ZL .. '/set {"position":25}', "one position command sent")
rx(s, pub(ZL, '{"position":40}'))
check(C.Position[1].Value == 25 and C.PositionFeedback[1].String == "40%", "fader holds target while travelling")
rx(s, pub(ZL, '{"position":26}'))
check(C.Position[1].Value == 26 and not Blinds[1].hold.on, "fader follows on arrival")
C.Position[1].Value = 90
fire(C.Position[1])
fire(C.Stop[1])
check(not Blinds[1].debounce.on, "Stop cancels a pending position move")
s.out = {}

-- Renaming
C.Position[1].Value = 80
fire(C.Position[1])
C.Discovered[3].String = L
fire(C.Discovered[3])
d = drain(s)
check(C.BlindName[3].String == L and has(d, "SUB " .. ZL .. " 0"), "picker sets the name and subscribes")
C.BlindName[1].String = M
fire(C.BlindName[1])
d = drain(s)
check(not Blinds[1].debounce.on and not has(d, "UNSUB " .. ZL), "rename cancels pending move, keeps shared topic")
C.BlindName[3].String = "bad/#"
fire(C.BlindName[3])
d = drain(s)
check(C.BlindName[3].String == "" and has(d, "UNSUB " .. ZL), "wildcard name rejected, unused topic dropped")
fire(C.AllOpen)
check(#drain(s) == 1, "duplicate names get one command")

-- Keepalive, errors, reconnect
PingTimer.EventHandler()
check(s.out[1] == "\xC0\0", "PINGREQ")
s.out = {}
rx(s, "\xD0\0")
check(C.Status.Value == 0, "PINGRESP accepted")
rx(s, "\x90\3\0\1\x80")
check(C.Status.Value == 1, "refused subscription shown")
rx(s, pub("zigbee2mqtt/bridge/state", "offline"))
check(not C.Available[2].Boolean, "bridge offline clears availability")
s.IsConnected = false
s.EventHandler(s, TcpSocket.Events.Timeout, "")
check(C.Status.Value == 2 and not PingTimer.on, "timeout reported, ping stopped")
fire(C.Open[2])
check(#s.out == 0, "command after a drop is not sent")
up(s)
d = drain(s)
check(#d >= 4 and not has(d, "PUB " .. ZM .. '/set {"state":"OPEN"}'), "reconnect resubscribes, no replay")
fire(C.Enable)
local s2 = socks[2]
check(s2 and not s.IsConnected and C.Status.Value == 5, "settings change replaces socket, stale event ignored")
up(s2, 5)
check(C.Status.Value == 2 and C.Status.String:find("Not authorized") and RetryTimer.on and Socket == nil, "bad login reported, slow retry")
RetryTimer.EventHandler()
local s3 = socks[3]
check(s3 ~= nil, "retry opens a new connection")
up(s3)
rx(s3, "\x30\xff\xff\xff\xff\x01")
check(C.Status.Value == 2 and Socket == nil, "invalid length closes connection")
C.Enable.Boolean = false
fire(C.Enable)
check(C.Status.Value == 3 and not RetryTimer.on, "disable stops retries")

-- One blind: controls are not arrays
C = setup(1, { L })
C.Enable.Boolean = true
fire(C.Enable)
up(socks[1])
rx(socks[1], pub(ZL, '{"position":99}'))
check(C.IsOpen.Boolean and C.PositionFeedback.String == "99%", "single-blind feedback works")
socks[1].out = {}
fire(C.Open)
check(#drain(socks[1]) == 1, "single-blind command works")
print(passed .. " checks passed")
