local Q = dofile("tests/qsys_mock.lua")
local PLUGIN = "plugins/Shure-MXA310-UC-Mute.qplug"
local pass = 0
local function ok(cond, msg) assert(cond, msg); pass = pass + 1 end

local socks = {} -- mic number -> its current mock socket
local function has(i, cmd)
  for _, s in ipairs(socks[i].sent) do if s == "< " .. cmd .. " >" then return true end end
  return false
end
local function sets(i)
  local n = 0
  for _, s in ipairs(socks[i].sent) do if s:find("^< SET ") then n = n + 1 end end
  return n
end
local function clear() for _, s in pairs(socks) do s.sent = {} end end
local function rep(i, s) Q.tcpRecv("< REP " .. s .. " >", socks[i]) end
local function C(name) return Controls[name] end
local function M(i, name) return Controls["mic." .. i .. "." .. name] end

-- Starts the plugin with every mic connected. Returns the number of mics.
local function start(props, muted, ips)
  for _, t in ipairs(Q.timers) do t:Stop() end -- the previous instance is gone
  Q.load(PLUGIN, props)
  local n = (props or {})["Mic Count"] or 1
  for i = 1, n do M(i, "ip.address").String = (ips or {})[i] or ("192.0.2." .. (20 + i)) end
  C("mute").Boolean = muted or false
  local first = #Q.tcpSockets + 1
  Q.run(PLUGIN)
  socks = {}
  for k = first, #Q.tcpSockets do
    local s = Q.tcpSockets[k]
    for i = 1, n do if s.host == M(i, "ip.address").String then socks[i] = s end end
  end
  for i = 1, n do if socks[i] then Q.tcpEvent("Connected", nil, socks[i]) end end
  return n
end

-- Nothing is attempted without an address.
Q.load(PLUGIN); Q.run(PLUGIN)
ok(#Q.tcpSockets == 0 and M(1, "status").Value == 3, "asks for the IP address")

---------------------------------------------------------------------------
-- One mic
---------------------------------------------------------------------------
start()
ok(socks[1].host == "192.0.2.21" and socks[1].port == 2202, "connects to TCP 2202")
ok(M(1, "connected").Boolean and M(1, "status").Value == 0 and C("connected").Boolean, "connected")
ok(has(1, "SET MUTE_CONTROL_FUNC LOGIC"), "puts the button in logic mode")
ok(has(1, "SET DEV_LED_IN_STATE ON"), "LED follows the DSP (unmuted = LED-in ON)")
ok(sets(1) == 3 and has(1, "SET LED_BRIGHTNESS 3"), "on connect only Logic mode, brightness 3 and LED-in are set: colours are left alone")
ok(not has(1, "SET DEVICE_AUDIO_MUTE ON") and not has(1, "SET DEVICE_AUDIO_MUTE OFF"), "mic audio never muted")
ok(has(1, "GET DEVICE_AUDIO_MUTE") and has(1, "GET MODEL"), "reads status")

-- Real replies captured from an MXA310 on firmware 6.6.0.3.
rep(1, "MODEL {MXA310                          }")
rep(1, "FW_VER {6.6.0.3                 }")
rep(1, "DEVICE_ID {MXA310-50b9bd                  }")
rep(1, "MUTE_CONTROL_FUNC LOGIC")
rep(1, "DEVICE_AUDIO_MUTE OFF")
rep(1, "LED_COLOR_MUTED RED"); rep(1, "LED_COLOR_UNMUTED GREEN")
clear()
rep(1, "LED_STATE_MUTED ON"); rep(1, "LED_STATE_UNMUTED OFF"); rep(1, "LED_BRIGHTNESS 5")
ok(has(1, "SET LED_STATE_UNMUTED ON"), "keep lit: an unmuted LED that is off is turned on (the lab mic's setting)")
ok(not has(1, "SET LED_STATE_MUTED ON"), "a lit LED is left alone")
ok(has(1, "SET LED_BRIGHTNESS 3"), "brightness put back to 3")
clear()
rep(1, "LED_BRIGHTNESS 3")
ok(#socks[1].sent == 0, "brightness 3 is left alone")
ok(M(1, "model").String == "MXA310" and M(1, "firmware").String == "6.6.0.3", "padded values trimmed")
ok(M(1, "device.id").String == "MXA310-50b9bd" and M(1, "mute.control").String == "LOGIC", "device ID, mute control")
ok(C("led.muted.color").String == "RED" and C("led.muted.on").Boolean and C("led.unmuted.on").Boolean and C("led.brightness") == nil,
  "LED controls show the mic's own settings")
ok(not M(1, "muted").Boolean, "mic audio not muted")

-- Button press -> DSP request.
local trig = C("mute.toggle").triggers
rep(1, "MUTE_BUTTON_STATUS ON")
ok(M(1, "button").Boolean and C("button").Boolean, "button pressed shown")
ok(C("mute.toggle").triggers == trig + 1 and C("mute.request").Boolean == true, "press asks the DSP to mute")
rep(1, "MUTE_BUTTON_STATUS OFF")
ok(C("mute.toggle").triggers == trig + 1 and C("button").Boolean and not M(1, "button").Boolean,
  "release is not a second press; Button Toggle stays high")
clear()
ok(#socks[1].sent == 0, "a press sends nothing to the mic: the LED waits for the DSP")

-- DSP confirms -> LED goes to muted.
Q.set("mute", "Boolean", true)
ok(has(1, "SET DEV_LED_IN_STATE OFF"), "LED shows muted when the DSP mutes (LED-in OFF)")
rep(1, "DEV_MUTE_STATUS_LED_STATE ON")
ok(M(1, "led.muted").Boolean, "LED state shown")
rep(1, "MUTE_BUTTON_STATUS ON"); rep(1, "MUTE_BUTTON_STATUS OFF")
ok(C("mute.request").Boolean == false and C("mute.toggle").triggers == trig + 2, "second press asks to unmute")
ok(not C("button").Boolean, "Button Toggle goes low on the second press")

-- DSP unmuted elsewhere: request follows, so the next press is a change.
Q.set("mute", "Boolean", false)
ok(C("mute.request").Boolean == false and not C("button").Boolean, "request and Button Toggle mirror the DSP state")
rep(1, "MUTE_BUTTON_STATUS ON"); rep(1, "MUTE_BUTTON_STATUS OFF")
ok(C("mute.request").Boolean == true, "press after a DSP-side change mutes")

-- Split frames and several frames per packet.
Q.tcpRecv("< REP DEVICE_AUDIO_MU", socks[1])
Q.tcpRecv("TE ON >< REP MUTE_CONTROL_FUNC LOCAL >", socks[1])
ok(M(1, "muted").Boolean, "frames split across packets")
ok(M(1, "status").Value == 1 and M(1, "status").String:find("LOCAL"), "warns if the mic mutes itself")
rep(1, "MUTE_CONTROL_FUNC LOGIC")
ok(M(1, "status").Value == 0, "warning clears")

-- LED look changed in Q-SYS is sent.
clear()
Q.set("led.unmuted.color", "String", "cyan")
ok(has(1, "SET LED_COLOR_UNMUTED CYAN"), "colour sent")
Q.set("led.unmuted.color", "String", "TARTAN")
ok(#socks[1].sent == 1 and M(1, "last.error").String:find("not a valid"), "invalid colour rejected")
rep(1, "LED_COLOR_UNMUTED GREEN")
ok(C("led.unmuted.color").String == "TARTAN", "a changed control is not overwritten by mic reports")
Q.set("led.unmuted.on", "Boolean", true)
ok(has(1, "SET LED_STATE_UNMUTED ON"), "unmuted LED turned on")
Q.set("led.unmuted.flashing", "Boolean", true)
ok(has(1, "SET LED_STATE_UNMUTED FLASHING"), "flashing")
clear()
Q.set("led.unmuted.on", "Boolean", false)
ok(has(1, "SET LED_STATE_UNMUTED FLASHING") and not has(1, "SET LED_STATE_UNMUTED OFF") and C("led.unmuted.on").Boolean,
  "keep lit: turning the LED off is refused")
rep(1, "LED_STATE_MUTED FLASHING")
ok(C("led.muted.on").Boolean and C("led.muted.flashing").Boolean, "flashing reported as on + flashing")
Q.set("mic.1.identify", "Boolean", true)
ok(has(1, "SET FLASH ON"), "identify flash")
rep(1, "ERR")
ok(M(1, "last.error").String:find("ERR"), "ERR shown")

-- Keep-alive and silence detection.
clear()
Q.advance(10)
ok(has(1, "GET DEVICE_AUDIO_MUTE"), "keep-alive")
Q.advance(20)
ok(M(1, "status").Value == 4 and not M(1, "connected").Boolean and not C("connected").Boolean, "silent mic reported")
local before = #Q.tcpSockets
Q.advance(5)
ok(#Q.tcpSockets == before + 1, "reconnects")
local old = socks[1]
socks[1] = Q.tcp()
Q.tcpEvent("Connected", nil, socks[1])
ok(M(1, "connected").Boolean, "back online")
ok(has(1, "SET LED_COLOR_UNMUTED CYAN"), "changed LED settings are re-sent on reconnect")
ok(has(1, "SET LED_STATE_UNMUTED FLASHING") and not has(1, "SET LED_COLOR_MUTED RED"), "untouched LED settings are not")
local n0 = 0
for _, x in ipairs(socks[1].sent) do if x:find("SET LED_STATE_UNMUTED") then n0 = n0 + 1 end end
ok(n0 == 1, "an LED state is sent once, not once per toggle")

-- Closed socket; events from an old socket are ignored.
Q.tcpEvent("Closed", nil, socks[1])
ok(M(1, "status").Value == 4 and socks[1].closed, "closed handled")
Q.tcpRecv("< REP MUTE_BUTTON_STATUS ON >", old)
ok(not M(1, "button").Boolean, "stale socket ignored")

---------------------------------------------------------------------------
-- Two mics
---------------------------------------------------------------------------
local n = start({ ["Mic Count"] = 2 }, true, { "192.168.100.202", "192.168.100.203" })
ok(n == 2 and socks[1] and socks[2] and socks[1] ~= socks[2], "one connection per mic")
ok(has(1, "SET DEV_LED_IN_STATE OFF") and has(2, "SET DEV_LED_IN_STATE OFF"), "both LEDs follow the DSP at start")
ok(C("connected").Boolean, "all connected")

trig = C("mute.toggle").triggers
rep(2, "MUTE_BUTTON_STATUS ON")
ok(M(2, "button").Boolean and not M(1, "button").Boolean, "which mic was pressed")
ok(not C("button").Boolean, "Button Toggle started high (muted) and flipped low")
ok(C("mute.toggle").triggers == trig + 1 and C("mute.request").Boolean == false, "mic 2 press asks to unmute")
rep(2, "MUTE_BUTTON_STATUS OFF")
clear()
Q.set("mute", "Boolean", false)
ok(has(1, "SET DEV_LED_IN_STATE ON") and has(2, "SET DEV_LED_IN_STATE ON"), "DSP state goes to every mic")
rep(1, "MUTE_BUTTON_STATUS ON")
ok(C("mute.toggle").triggers == trig + 2 and C("mute.request").Boolean == true, "mic 1 press asks to mute")
rep(1, "MUTE_BUTTON_STATUS OFF")

clear()
Q.set("led.muted.color", "String", "BLUE")
ok(has(1, "SET LED_COLOR_MUTED BLUE") and has(2, "SET LED_COLOR_MUTED BLUE"), "colour set on every mic")

-- Only mic 1's reports fill the shared LED controls.
start({ ["Mic Count"] = 2 })
rep(2, "LED_COLOR_MUTED PINK")
rep(1, "LED_COLOR_MUTED RED")
ok(C("led.muted.color").String == "RED", "shared LED controls show mic 1")

-- One mic offline: the other still works.
Q.tcpEvent("Closed", nil, socks[2])
ok(M(1, "connected").Boolean and not M(2, "connected").Boolean and not C("connected").Boolean, "per-mic online")
trig = C("mute.toggle").triggers
rep(1, "MUTE_BUTTON_STATUS ON")
ok(C("mute.toggle").triggers == trig + 1, "press still reaches the DSP")

---------------------------------------------------------------------------
-- Button Toggle without any Mute (In) feedback: flips on every press
---------------------------------------------------------------------------
start()
local seen = {}
for k = 1, 4 do
  rep(1, "MUTE_BUTTON_STATUS ON"); rep(1, "MUTE_BUTTON_STATUS OFF")
  seen[k] = C("button").Boolean
end
ok(seen[1] and not seen[2] and seen[3] and not seen[4], "Button Toggle: high, low, high, low")

---------------------------------------------------------------------------
-- Mute (In) wired from a text or value pin
---------------------------------------------------------------------------
start()
clear()
Q.set("mute", "String", "Muted")
ok(has(1, "SET DEV_LED_IN_STATE OFF") and C("mute.request").Boolean, "text Muted sets the LED to muted")
clear()
Q.set("mute", "String", "unmuted")
ok(has(1, "SET DEV_LED_IN_STATE ON") and not C("mute.request").Boolean, "text unmuted sets the LED to unmuted")
clear()
Q.set("mute", "Value", 1)
ok(has(1, "SET DEV_LED_IN_STATE OFF"), "value 1 sets the LED to muted")
clear()
Q.set("mute", "Value", 0)
ok(has(1, "SET DEV_LED_IN_STATE ON"), "value 0 sets the LED to unmuted")

---------------------------------------------------------------------------
-- Options
---------------------------------------------------------------------------
start({ ["Invert LED In"] = true, ["Lighting Style"] = "Segments" }, true)
ok(has(1, "SET 1 CHAN_LED_IN_STATE ON") and has(1, "SET 4 CHAN_LED_IN_STATE ON"), "segments, inverted")
rep(1, "1 CHAN_MUTE_STATUS_LED_STATE ON")
ok(M(1, "led.muted").Boolean, "segment mute LED shown")

start({ ["Set Logic Mode"] = false })
ok(sets(1) == 2 and not has(1, "SET MUTE_CONTROL_FUNC LOGIC"), "Set Logic Mode off: mute control left alone")

start({ ["Button Reports"] = "Latching" })
trig = C("mute.toggle").triggers
rep(1, "MUTE_BUTTON_STATUS OFF")
ok(C("mute.toggle").triggers == trig, "no change, no press")
rep(1, "MUTE_BUTTON_STATUS ON"); rep(1, "MUTE_BUTTON_STATUS OFF")
ok(C("mute.toggle").triggers == trig + 2, "latching: each change is a press")

-- Keep LEDs Lit off: LEDs may be turned off.
start({ ["Keep LEDs Lit"] = false })
clear()
rep(1, "LED_STATE_UNMUTED OFF")
ok(#socks[1].sent == 0 and not C("led.unmuted.on").Boolean, "keep lit off: an off LED is left off")
Q.set("led.muted.on", "Boolean", false)
ok(has(1, "SET LED_STATE_MUTED OFF"), "keep lit off: LED can be turned off")

print(string.format("test_shure_mxa: %d checks passed", pass))
