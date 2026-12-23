local Q = dofile("tests/qsys_mock.lua")
local PLUGIN = "plugins/Shure-MXA310-UC-Mute.qplug"
local pass = 0
local function ok(cond, msg) assert(cond, msg); pass = pass + 1 end

local function sent() return Q.tcp().sent end
local function has(cmd)
  for _, s in ipairs(sent()) do if s == "< " .. cmd .. " >" then return true end end
  return false
end
local function count(cmd)
  local n = 0
  for _, s in ipairs(sent()) do if s == "< " .. cmd .. " >" then n = n + 1 end end
  return n
end
local function clear() Q.tcp().sent = {} end
local function rep(s) Q.tcpRecv("< REP " .. s .. " >") end

local function start(props, ucMuted)
  for _, t in ipairs(Q.timers) do t:Stop() end -- the previous instance is gone
  Q.load(PLUGIN, props)
  Controls.IPAddress.String = "192.0.2.20"
  Controls.UCMuted.Boolean = ucMuted or false
  Q.run(PLUGIN)
  Q.tcpEvent("Connected")
end

-- Nothing is attempted without an address.
Q.load(PLUGIN); Q.run(PLUGIN)
ok(#Q.tcpSockets == 0 and Controls.Status.Value == 3, "asks for the IP address")

---------------------------------------------------------------------------
-- Logic mode (default)
---------------------------------------------------------------------------
start()
local s = Q.tcp()
ok(s.host == "192.0.2.20" and s.port == 2202, "connects to TCP 2202")
ok(Controls.Online.Boolean and Controls.Status.Value == 0, "online")
ok(has("SET MUTE_CONTROL_FUNC LOGIC"), "puts the button in logic mode")
ok(has("SET LED_COLOR_MUTED RED") and has("SET LED_COLOR_UNMUTED GREEN"), "default colours")
ok(has("SET LED_STATE_MUTED ON") and has("SET LED_STATE_UNMUTED ON") and has("SET LED_BRIGHTNESS 5"), "default LED state and brightness")
ok(Controls.MutedLed.Boolean and Controls.UnmutedLed.Boolean and Controls.LedInit.String == "1", "new instance: both LEDs on")
ok(has("GET DEVICE_AUDIO_MUTE") and has("GET MODEL"), "reads status")
ok(has("SET DEV_LED_IN_STATE OFF"), "LED shows unmuted when UC is unmuted")
ok(not has("SET DEVICE_AUDIO_MUTE ON") and not has("SET DEVICE_AUDIO_MUTE OFF"), "mic audio left alone")

rep("MODEL {MXA310                          }")
rep("FW_VER {4.7.13            }")
rep("DEVICE_ID {Boardroom Table            }")
ok(Controls.DeviceModel.String == "MXA310" and Controls.Firmware.String == "4.7.13", "padded values trimmed")
ok(Controls.DeviceID.String == "Boardroom Table", "device ID with spaces")
rep("MUTE_CONTROL_FUNC LOGIC")
ok(Controls.Status.Value == 0 and Controls.MuteControlFunc.String == "LOGIC", "mute control reported")
rep("DEVICE_AUDIO_MUTE OFF")
ok(not Controls.MicMuted.Boolean, "mic unmuted")

-- Button press -> UC request.
local trig = Controls.UCMuteToggle.triggers
rep("MUTE_BUTTON_STATUS ON")
ok(Controls.ButtonPressed.Boolean, "button pressed shown")
ok(Controls.UCMuteToggle.triggers == trig + 1, "press pulses UC Mute Toggle")
ok(Controls.UCMuteRequest.Boolean == true, "press requests UC mute")
rep("MUTE_BUTTON_STATUS OFF")
ok(Controls.UCMuteToggle.triggers == trig + 1, "release is not a second press")
ok(not Controls.ButtonPressed.Boolean, "button released")

-- UC engine confirms -> LED goes to muted colour.
clear()
Q.set("UCMuted", "Boolean", true)
ok(has("SET DEV_LED_IN_STATE ON"), "LED shows muted when UC mutes")
rep("DEV_LED_IN_STATE ON")
ok(Controls.LedMuted.Boolean, "LED state shown")

-- Next press asks to unmute.
rep("MUTE_BUTTON_STATUS ON"); rep("MUTE_BUTTON_STATUS OFF")
ok(Controls.UCMuteRequest.Boolean == false and Controls.UCMuteToggle.triggers == trig + 2, "second press requests unmute")

-- UC unmuted from the far end (e.g. Teams): request output follows so the next press is a change.
Q.set("UCMuted", "Boolean", false)
ok(Controls.UCMuteRequest.Boolean == false, "request mirrors UC state")
rep("MUTE_BUTTON_STATUS ON")
ok(Controls.UCMuteRequest.Boolean == true, "press after far-end change mutes")
rep("MUTE_BUTTON_STATUS OFF")

-- Split frames and several frames per packet.
Q.tcpRecv("< REP LED_COLOR_MU")
Q.tcpRecv("TED BLUE >< REP LED_BRIGHTNESS 3 >")
ok(Controls.MutedColour.String == "BLUE" and Controls.Brightness.Value == 3, "frames split across packets")

-- LED settings changed in Q-SYS are sent.
clear()
Q.set("UnmutedColour", "String", "cyan")
ok(has("SET LED_COLOR_UNMUTED CYAN"), "colour sent")
Q.set("UnmutedColour", "String", "TARTAN")
ok(#sent() == 1 and Controls.LastError.String:find("not a valid"), "invalid colour rejected")
-- Muted and Unmuted LED are on/off toggles (a toggle wired to the pin works too).
clear()
Q.set("MutedLed", "Boolean", false)
ok(has("SET LED_STATE_MUTED OFF") and #sent() == 1, "muted LED off sent")
Q.set("MutedLed", "Boolean", true)
ok(has("SET LED_STATE_MUTED ON"), "muted LED on sent")
Q.set("UnmutedLed", "Boolean", false)
ok(has("SET LED_STATE_UNMUTED OFF"), "unmuted LED off sent")
Q.set("UnmutedLed", "Boolean", true)
ok(has("SET LED_STATE_UNMUTED ON"), "unmuted LED on sent")
for _, m in ipairs(sent()) do ok(not m:find("true") and not m:find("false"), "no true/false sent to the mic") end
clear()
Q.set("MutedFlashing", "Boolean", true)
ok(has("SET LED_STATE_MUTED FLASHING"), "flashing sent")
Q.set("MutedLed", "Boolean", false)
ok(has("SET LED_STATE_MUTED OFF"), "off wins over flashing")
Q.set("MutedLed", "Boolean", true)
ok(count("SET LED_STATE_MUTED FLASHING") == 2, "back on, still flashing")
-- The mic's reports update the toggles.
rep("LED_STATE_UNMUTED OFF")
ok(not Controls.UnmutedLed.Boolean, "mic OFF shown")
rep("LED_STATE_UNMUTED FLASHING")
ok(Controls.UnmutedLed.Boolean and Controls.UnmutedFlashing.Boolean, "mic FLASHING shown")
rep("LED_STATE_UNMUTED ON")
ok(Controls.UnmutedLed.Boolean and not Controls.UnmutedFlashing.Boolean, "mic ON shown")
Q.set("Flash", "Boolean", true)
ok(has("SET FLASH ON"), "identify flash")

-- Mic mute control.
clear()
Q.set("MicMute", "Boolean", true)
ok(has("SET DEVICE_AUDIO_MUTE ON"), "mic mute sent")
rep("DEVICE_AUDIO_MUTE ON")
ok(Controls.MicMuted.Boolean, "mic muted shown")
ok(Controls.UCMuteToggle.triggers == trig + 3, "logic mode: mic mute does not go to UC")

-- Mic set to the wrong mute control mode.
rep("MUTE_CONTROL_FUNC LOCAL")
ok(Controls.Status.Value == 1 and Controls.Status.String:find("LOGIC"), "warns about wrong mode")

-- REP ERR.
rep("ERR")
ok(Controls.LastError.String:find("ERR"), "ERR shown")

-- Keep-alive and silence detection.
clear()
Q.advance(10)
ok(has("GET DEVICE_AUDIO_MUTE"), "keep-alive")
Q.advance(20)
ok(Controls.Status.Value == 4 and not Controls.Online.Boolean, "silent mic reported")
local before = #Q.tcpSockets
Q.advance(5)
ok(#Q.tcpSockets == before + 1, "reconnects")
Q.tcpEvent("Connected")
ok(Controls.Online.Boolean, "back online")

-- Closed socket.
Q.tcpEvent("Closed")
ok(Controls.Status.Value == 4 and Q.tcpSockets[#Q.tcpSockets].closed, "closed handled")
Q.tcpEvent("Data", nil, Q.tcpSockets[#Q.tcpSockets]) -- stale event from old socket ignored
Q.advance(5)
Q.tcpEvent("Connected")
ok(Controls.Online.Boolean, "reconnected after close")

---------------------------------------------------------------------------
-- Logic mode, UC muted at start, mic audio follows, inverted LED, segments
---------------------------------------------------------------------------
start({ ["Mic Audio Follows UC"] = true, ["Invert LED In"] = true, ["Lighting Style"] = "Segments" }, true)
ok(has("SET 1 CHAN_LED_IN_STATE OFF") and has("SET 4 CHAN_LED_IN_STATE OFF"), "segments, inverted")
ok(has("SET DEVICE_AUDIO_MUTE ON"), "mic audio follows UC at start")
rep("DEVICE_AUDIO_MUTE OFF") -- answer to the GET, before our SET
rep("DEVICE_AUDIO_MUTE ON")
ok(Controls.MicMuted.Boolean, "mic muted")
clear()
Q.set("UCMuted", "Boolean", false)
ok(has("SET DEVICE_AUDIO_MUTE OFF") and has("SET 2 CHAN_LED_IN_STATE ON"), "mic and LED follow unmute")

---------------------------------------------------------------------------
-- Latching button reports
---------------------------------------------------------------------------
start({ ["Button Reports"] = "Latching" })
local t0 = Controls.UCMuteToggle.triggers
rep("MUTE_BUTTON_STATUS OFF")
ok(Controls.UCMuteToggle.triggers == t0, "no change, no press")
rep("MUTE_BUTTON_STATUS ON")
rep("MUTE_BUTTON_STATUS OFF")
ok(Controls.UCMuteToggle.triggers == t0 + 2, "each change is a press")

---------------------------------------------------------------------------
-- Local mode
---------------------------------------------------------------------------
start({ ["Button Mode"] = "Local", ["Configure Mic"] = false }, false)
ok(not has("SET MUTE_CONTROL_FUNC LOCAL") and not has("SET LED_COLOR_MUTED RED"), "configure off: nothing configured")
ok(has("SET DEVICE_AUDIO_MUTE OFF") and not has("SET DEV_LED_IN_STATE OFF"), "local: mic follows UC at start")
local t1 = Controls.UCMuteToggle.triggers
rep("DEVICE_AUDIO_MUTE ON")  -- reply to the GET: mic was muted before we connected
rep("DEVICE_AUDIO_MUTE OFF") -- reply to our SET
ok(Controls.UCMuteToggle.triggers == t1 and not Controls.MicMuted.Boolean, "start-up sync is not a press")
rep("MUTE_CONTROL_FUNC LOCAL")
ok(Controls.Status.Value == 0, "local mode matches")

-- Button pressed at the mic.
rep("DEVICE_AUDIO_MUTE ON")
ok(Controls.UCMuteToggle.triggers == t1 + 1 and Controls.UCMuteRequest.Boolean, "mic mute goes to UC")
rep("MUTE_BUTTON_STATUS ON")
ok(Controls.UCMuteToggle.triggers == t1 + 1, "local mode ignores MUTE_BUTTON_STATUS")
clear()
Q.set("UCMuted", "Boolean", true)
ok(#sent() == 0, "UC confirms: mic already matches, nothing sent")

-- Far end unmutes.
Q.set("UCMuted", "Boolean", false)
ok(has("SET DEVICE_AUDIO_MUTE OFF"), "UC unmute unmutes mic")
rep("DEVICE_AUDIO_MUTE OFF")
ok(Controls.UCMuteToggle.triggers == t1 + 1, "our own change is not sent back to UC")

-- Mic never confirms.
clear()
Q.set("UCMuted", "Boolean", true)
Q.advance(3)
ok(Controls.LastError.String:find("confirm") and has("GET DEVICE_AUDIO_MUTE"), "unconfirmed change reported")

---------------------------------------------------------------------------
-- Saved design with an LED turned off: stays off on the next run
---------------------------------------------------------------------------
for _, t in ipairs(Q.timers) do t:Stop() end
Q.load(PLUGIN)
Controls.IPAddress.String = "192.0.2.20"
Controls.LedInit.String = "1"
Controls.MutedLed.Boolean = false
Controls.UnmutedLed.Boolean = true
Controls.UnmutedFlashing.Boolean = true
Q.run(PLUGIN)
Q.tcpEvent("Connected")
ok(has("SET LED_STATE_MUTED OFF") and has("SET LED_STATE_UNMUTED FLASHING"), "saved LED states sent on connect")

print(string.format("test_shure_mxa: %d checks passed", pass))
