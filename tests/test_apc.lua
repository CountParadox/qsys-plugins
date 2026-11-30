local Q = dofile("tests/qsys_mock.lua")
local PLUGIN = "plugins/APC-Rack-PDU.qplug"
local pass = 0
local function ok(cond, msg) assert(cond, msg); pass = pass + 1 end

local names = { "Core", "Switch", "BGM Amplifier", "Rack: Fan", "Outlet 5", "Outlet 6", "Outlet 7", "Outlet 8" }
local function outlets(states)
  local t = {}
  for i = 1, 8 do t[i] = i .. ": " .. names[i] .. ": " .. (states[i] or "On") end
  return table.concat(t, "\r\n") .. "\r\n"
end
local function last() return Q.ssh().sent[#Q.ssh().sent] end
-- Reply to the command in progress, echoing it as a terminal does.
local function reply(body, result)
  Q.sshRecv(last() .. "\n" .. (result or "E000: Success") .. "\r\n" .. (body or "") .. "\r\napc>")
end
local function start(props)
  for _, t in ipairs(Q.timers) do t:Stop() end -- the previous instance is gone
  Q.load(PLUGIN, props)
  Controls.IPAddress.String = "192.0.2.10"
  Controls.Username.String = "user"
  Controls.Password.String = "secret"
  Controls.Outlet1On.Boolean = true -- a saved state from the design
  Q.run(PLUGIN)
end
local function login()
  Q.ssh().Connected(Q.ssh())
  Q.sshRecv("\27[2J\r\nSchneider Electric\r\n\r\nap")
  ok(#Q.ssh().sent == 0, "waits for the whole prompt")
  Q.sshRecv("c>")
  reply(outlets({ [4] = "Off" }))
  reply("1: 2.6 A\r\n")
  reply("AOS 7.1.2\r\nModel: AP7920B\r\n")
end

-- Nothing is attempted without credentials.
Q.load(PLUGIN); Q.run(PLUGIN)
ok(#Q.sshSessions == 0 and Controls.Status.Value == 3, "asks for details")

-- Login and polling.
start()
local s = Q.ssh()
ok(s.host == "192.0.2.10" and s.port == 22 and s.user == "user" and s.password == "secret", "connects over SSH")
ok(s.IsInteractive and s.ReconnectTimeout == 0, "interactive, with built-in reconnect off")
login()
ok(s.sent[1] == "olStatus all\r" and s.sent[2] == "phReading 1 current\r" and s.sent[3] == "prodInfo\r" and #s.sent == 3,
  "only reads at startup, whatever the saved states")
ok(Controls.Status.Value == 0 and Controls.Online.Boolean, "online")
ok(Controls.Outlet3On.Boolean and not Controls.Outlet4On.Boolean, "outlet states")
ok(Controls.Outlet3Name.String == "BGM Amplifier" and Controls.Outlet4Name.String == "Rack: Fan", "names, including colons")
ok(Controls.Current.Value == 2.6 and Controls.Model.String == "AP7920B", "load and model")

-- A command sent during a poll goes next; the older poll reply does not undo the toggle.
Q.advance(5)
ok(last() == "olStatus all\r", "polls")
Q.set("Outlet3On", "Boolean", false)
ok(last() == "olStatus all\r", "one command at a time")
reply(outlets({}))
ok(Controls.Outlet3On.Boolean == false, "stale poll ignored for the pending outlet")
ok(last() == "olOff 3\r", "outlet command jumps the queue")
Q.sshRecv("\r\napc>")
ok(last() == "olOff 3\r", "a stray prompt does not complete the command")
Q.sshRecv("olOff 3\r\nE000: Suc"); Q.sshRecv("cess\r\n\r\napc>")
reply("1: 2.4 A\r\n")
ok(last() == "olStatus all\r", "reads back after switching")
reply(outlets({ [3] = "Off" }))
ok(Controls.Outlet3On.Boolean == false and Controls.LastError.String == "", "confirmed off")

-- An error is shown and the toggle goes back to the real state.
Q.set("Outlet3On", "Boolean", true)
reply("", "E102: Parameter Error")
ok(Controls.LastError.String:find("E102", 1, true), "error shown")
reply(outlets({ [3] = "Off" }))
ok(Controls.Outlet3On.Boolean == false, "toggle reverted")

Q.press("Outlet3Reboot")
ok(last() == "olReboot 3\r", "reboot")

-- A missing reply drops the session; the command is not repeated after reconnecting.
Q.advance(10)
ok(s.closed and Controls.Status.Value == 4 and not Controls.Online.Boolean, "no reply: offline")
Q.set("Outlet3On", "Boolean", true)
ok(Controls.Outlet3On.Boolean == false and Controls.LastError.String:find("offline", 1, true), "refused while offline")
Q.advance(10)
ok(Q.ssh() ~= s, "reconnects")
local count = #Q.sshSessions
s.Closed(s)
ok(#Q.sshSessions == count and Controls.Status.Value == 5, "old session's events ignored")
login()
for _, c in ipairs(Q.ssh().sent) do ok(not c:match("^ol[OR]"), "nothing replayed") end

-- A rejected login is not retried, even when the socket then closes.
start()
s = Q.ssh(); count = #Q.sshSessions
s.LoginFailed(s); s.Closed(s); s.Error(s, "auth")
Q.advance(300)
ok(#Q.sshSessions == count and Controls.Status.Value == 2, "login failure is not retried")
Q.press("Reconnect")
ok(#Q.sshSessions == count + 1, "Reconnect tries again")

-- Outlet lock.
start({ ["Controllable Outlets"] = "3" })
login()
count = #Q.ssh().sent
Q.set("Outlet1On", "Boolean", false)
Q.press("Outlet2Reboot")
ok(#Q.ssh().sent == count and Controls.Outlet1On.Boolean, "other outlets locked")
Q.set("Outlet3On", "Boolean", false)
ok(last() == "olOff 3\r", "outlet 3 allowed")

start({ ["Controllable Outlets"] = 3 }) -- a lone number may not arrive as text
login()
Q.set("Outlet3On", "Boolean", false)
ok(last() == "olOff 3" .. string.char(13), "numeric property value")

for _, bad in ipairs({ "", "3,", "0", "9", "5-2", "three" }) do
  start({ ["Controllable Outlets"] = bad })
  login()
  Q.set("Outlet3On", "Boolean", false)
  ok(last() == "prodInfo\r" and Controls.Outlet3On.Boolean, "invalid list locks all: '" .. bad .. "'")
end

print("APC tests passed: " .. pass)
