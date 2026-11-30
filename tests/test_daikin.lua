local Q = dofile("tests/qsys_mock.lua")
local PLUGIN = "plugins/Daikin-AirBase.qplug"
local pass = 0
local function ok(cond, msg) assert(cond, msg); pass = pass + 1 end

-- A fake adapter, with replies in the format of a real BRP15B61 (firmware 1.3.0).
local NAMES = "%20%20%4c%6f%75%6e%67%65%3b%20%20%42%61%72%3b%5a%6f%6e%65%33%3b%5a%6f%6e%65%34"
local ac, writes
local function reset()
  ac = {
    control = { pow = "1", mode = "2", operate = "2", stemp = "22", dt1 = "17", dt2 = "22", f_rate = "5",
      dfr1 = "1", dfr2 = "5", f_airside = "0", f_auto = "0", auto1 = "1", auto2 = "0", f_dir = "0", filter_sign_info = "0" },
    zones = { zone_name = NAMES, zone_onoff = "1%3b1%3b0%3b0" },
    sensor = { err = "0", htemp = "21", otemp = "-" },
    basic = { ver = "1_3_0", name = "%41%43", err = "0", err_type = "0", err_code = "0", pw = "hunter2" },
    model = { en_auto = "1", en_dry = "1", en_frate = "1", frate_steps = "3", en_frate_auto = "1",
      en_temp_setting = "1", cool_l = "16", cool_h = "32", heat_l = "16", heat_h = "30" },
  }
  writes = {}
end
local PAGES = { ["aircon/get_control_info"] = "control", ["aircon/get_zone_setting"] = "zones",
  ["aircon/get_sensor_info"] = "sensor", ["common/basic_info"] = "basic", ["aircon/get_model_info"] = "model" }

local function nextUrl() return Q.http[1] and Q.http[1].Url end
-- Answer one request. Writes change the fake adapter's state.
local function step(code, body)
  ok(#Q.http == 1, "one request at a time")
  local r = table.remove(Q.http, 1)
  local path, query = r.Url:match("^http://192%.0%.2%.10/skyfi/([^?]+)%??(.*)$")
  ok(path, "URL " .. r.Url)
  if not code then
    code = 200
    if path:find("/set_") then
      writes[#writes + 1] = path .. "?" .. query
      local page = path:find("zone") and ac.zones or ac.control
      for k, v in query:gmatch("([^&=]+)=([^&]*)") do page[k] = v end
      body = "ret=OK"
    else
      local page = ac[PAGES[path]]
      if not page then code, body = 404, "ret=PARAM NG,msg=404 Not Found"
      else
        local t = { "ret=OK" }
        for k, v in pairs(page) do t[#t + 1] = k .. "=" .. v end
        body = table.concat(t, ",")
      end
    end
  end
  r.EventHandler(r, code, body, code == 0 and "timed out" or "", {})
end
local function drain() while #Q.http > 0 do step() end end
local function start(props)
  for _, t in ipairs(Q.timers) do t:Stop() end
  Q.http = {}
  reset()
  Q.load(PLUGIN, props)
  Controls.IPAddress.String = "192.0.2.10"
  Controls.Power.Boolean = true -- saved states from the design
  Controls.Zone3On.Boolean = true
  Controls.ModeHeat.Boolean = true
  Q.run(PLUGIN)
end
local function connect(props) start(props); drain() end
local function query(n) return writes[n or #writes]:match("%?(.*)$") end

-- No address.
Q.load(PLUGIN); Q.run(PLUGIN)
Q.advance(60)
ok(#Q.http == 0 and Controls.Status.Value == 3, "asks for the address")
Q.load(PLUGIN, { Zones = 0 }); Q.run(PLUGIN)
ok(not Controls.Zone1On, "no zone controls")

-- Startup only reads, whatever the saved states.
start()
ok(not Controls.Power.Boolean and not Controls.Zone3On.Boolean, "saved states cleared")
Q.set("Power", "Boolean", true)
ok(not Controls.Power.Boolean and #Q.http == 1 and Controls.LastError.String:find("offline", 1, true), "refused before the first read")
drain()
ok(#writes == 0, "only reads at startup")
ok(Controls.Status.Value == 0 and Controls.Online.Boolean, "online")
ok(Controls.Power.Boolean and Controls.ModeCool.Boolean and not Controls.ModeHeat.Boolean, "power and mode")
ok(Controls.State.String == "Cool" and Controls.Setpoint.Value == 22 and Controls.FanHigh.Boolean, "state")
ok(Controls.RoomTemp.Value == 21 and Controls.RoomTempValid.Boolean, "room temperature")
ok(not Controls.OutsideTempValid.Boolean, "no outside sensor")
ok(Controls.Adapter.String == "AC (firmware 1.3.0)", "adapter")
ok(Controls.Zone1Name.String == "Lounge" and Controls.Zone2Name.String == "Bar", "zone names decoded and trimmed")
ok(Controls.Zone2On.Boolean and not Controls.Zone3On.Boolean, "zone states")
ok(Controls.Zone5On.IsDisabled and not Controls.Zone4On.IsDisabled, "missing zones disabled")

-- A write keeps changes made at the wall controller since the last poll.
ac.control.stemp = "25"
Q.set("Power", "Boolean", false)
drain()
ok(query() == "f_airside=0&f_auto=0&f_dir=0&f_rate=5&lpw=&mode=2&pow=0&shum=--&stemp=25", "full write: " .. query())
Q.advance(1); drain()
ok(Controls.State.String == "Off" and not Controls.Power.Boolean and Controls.Setpoint.Value == 25, "read back")

-- Mode change restores that mode's temperature and fan, without turning the unit on.
Q.set("ModeHeat", "Boolean", true)
ok(Controls.ModeHeat.Boolean and not Controls.ModeCool.Boolean, "radio buttons")
drain()
ok(query():find("f_auto=1&f_dir=0&f_rate=1&lpw=&mode=1&pow=0&shum=%-%-&stemp=17"), "heat values: " .. query())
Q.advance(1); drain()
ok(Controls.FanLowAuto.Boolean and not Controls.FanLow.Boolean, "low/auto shown")
local n = #writes
Q.set("ModeHeat", "Boolean", false)
ok(Controls.ModeHeat.Boolean and #Q.http == 0 and #writes == n, "lit mode cannot be turned off")
Q.set("FanLowAuto", "Boolean", false)
ok(Controls.FanLowAuto.Boolean and #Q.http == 0, "lit fan speed cannot be turned off")
Q.set("FanMid", "Boolean", true); drain()
ok(query():find("f_auto=0&f_dir=0&f_rate=3&", 1, true), "fan mid")

-- The set temperature is sent once the control settles, and limited per mode.
n = #writes
for t = 20, 32 do Q.set("Setpoint", "Value", t); Q.advance(0.1) end
ok(#writes == n, "waits while moving")
Q.advance(0.5); drain()
ok(#writes == n + 1 and query():find("stemp=30$"), "one write, limited to the heating maximum")
Q.advance(1); drain()
ok(Controls.Setpoint.Value == 30, "limited value shown")

-- A waiting set temperature goes before a later mode change, so it applies to the old mode.
n = #writes
Q.set("Setpoint", "Value", 19)
Q.set("ModeCool", "Boolean", true)
drain()
ok(#writes == n + 2 and query(n + 1):find("mode=1&pow=0&shum=%-%-&stemp=19") and query(n + 2):find("mode=2&"), "in order")
Q.advance(1); drain()

Q.set("ModeFan", "Boolean", true); drain(); Q.advance(1); drain()
n = #writes
Q.set("Setpoint", "Value", 24); Q.advance(0.5); drain()
ok(#writes == n and Controls.LastError.String:find("not used in Fan", 1, true), "no set temperature in Fan mode")

ac.control.mode, ac.control.operate, ac.control.pow = "3", "1", "1"
Q.advance(10); drain()
ok(Controls.State.String == "Auto (Heat)", "auto shows what it is doing: " .. Controls.State.String)

-- Zones: every zone is written, names untouched, wall controller changes kept.
connect()
ac.zones.zone_onoff = "1%3b1%3b0%3b1"
Q.set("Zone3On", "Boolean", true); Q.set("Zone1On", "Boolean", false)
drain()
ok(#writes == 2 and writes[1] == "aircon/set_zone_setting?zone_name=" .. NAMES .. "&zone_onoff=1%3b1%3b1%3b1", "zone write")
ok(query(2):find("zone_onoff=0%3b1%3b1%3b1", 1, true), "second zone builds on the first")
Q.advance(1); drain()
ok(not Controls.Zone1On.Boolean and Controls.Zone3On.Boolean and Controls.Zone4On.Boolean, "zones read back")
Q.set("Zone6On", "Boolean", true); drain()
ok(#writes == 2 and Controls.LastError.String:find("not in use", 1, true), "missing zone")
ac.zones.lztemp_c, ac.zones.lztemp_h = "20%3b20%3b20%3b20", "21%3b21%3b21%3b21"
Q.set("Zone1On", "Boolean", true); drain()
ok(query():find("&lztemp_c=20%3b20%3b20%3b20&lztemp_h=21%3b21%3b21%3b21", 1, true), "zone temperatures kept")

-- The last open zone.
connect()
ac.zones.zone_onoff = "1%3b0%3b0%3b0"
Q.set("Zone1On", "Boolean", false); drain()
ok(#writes == 0 and Controls.LastError.String:find("last open zone", 1, true), "last zone stays open")
Q.advance(1); drain()
ok(Controls.Zone1On.Boolean, "toggle reverted")
connect({ ["Keep One Zone Open"] = false })
ac.zones.zone_onoff = "1%3b0%3b0%3b0"
Q.set("Zone1On", "Boolean", false); drain()
ok(query():find("zone_onoff=0%3b0%3b0%3b0", 1, true), "allowed when the property is off")

-- Zones named "-" or past the unit's zone count are not in use, and do not count as open.
start()
ac.zones.zone_name = "%41%3b%2d%3b%43%3b%44"
ac.zones.zone_onoff = "1%3b1%3b0%3b1"
ac.model.en_zone = "3"
drain()
ok(Controls.Zone1On.Boolean and not Controls.Zone1On.IsDisabled, "zone in use")
for _, name in ipairs({ "Zone2On", "Zone4On" }) do
  ok(Controls[name].IsDisabled and not Controls[name].Boolean, name .. " not in use")
  Q.set(name, "Boolean", true); drain()
  ok(#writes == 0 and Controls.LastError.String:find("not in use", 1, true), name .. " refused")
end
Q.set("Zone1On", "Boolean", false); drain()
ok(#writes == 0 and Controls.LastError.String:find("last open zone", 1, true), "unused zones do not count as open")
Q.set("Zone3On", "Boolean", true); drain()
ok(query():find("zone_onoff=1%3b1%3b1%3b1", 1, true), "unused zones written back unchanged")

-- A command made during a poll: the older reply does not undo it, and it goes next.
connect()
Q.advance(10)
ok(nextUrl():find("get_control_info"), "polling")
Q.set("Power", "Boolean", false)
step()
ok(not Controls.Power.Boolean, "older poll reply ignored")
step(); ok(nextUrl():find("set_control_info"), "command goes before the rest of the poll")
drain()
ok(#Q.http == 0, "old poll abandoned")
Q.advance(0.5); ok(#Q.http == 0, "waits before reading back")
Q.advance(0.5); drain()
ok(not Controls.Power.Boolean and Controls.LastError.String == "", "confirmed")

-- A rejected write is shown and undone.
connect()
Q.set("Power", "Boolean", false)
step(); step(200, "ret=PARAM NG")
ok(Controls.LastError.String == "Power: PARAM NG", "rejected: " .. Controls.LastError.String)
Q.advance(1); drain()
ok(Controls.Power.Boolean and Controls.Online.Boolean, "reverted, still online")

-- Incomplete state: nothing is written.
ac.control.stemp = nil
Q.set("Power", "Boolean", false); drain()
ok(#writes == 0 and Controls.LastError.String:find("did not report stemp", 1, true), "no partial write")

-- Lost write: not retried, later commands dropped, unconfirmed changes undone.
connect()
Q.set("Power", "Boolean", false)
Q.set("Zone1On", "Boolean", false)
step(); step(0)
ok(Controls.LastError.String:find("later commands dropped", 1, true), "backlog dropped")
ok(#Q.http == 0, "nothing retried")
Q.advance(1); step(0)
ok(Controls.Online.Boolean and Controls.Power.Boolean and Controls.Zone1On.Boolean, "one miss: still online, changes undone")
Q.advance(10)
Q.set("Power", "Boolean", false) -- queued while the failing poll is in progress
step(0)
ok(not Controls.Online.Boolean and Controls.Status.Value == 4 and not Controls.RoomTempValid.Boolean, "offline after two misses")
ok(#Q.http == 0 and Controls.Power.Boolean, "queued command dropped")
Q.set("Zone1On", "Boolean", false)
ok(Controls.Zone1On.Boolean and #Q.http == 0, "refused while offline")
Q.set("Setpoint", "Value", 30); Q.advance(1)
ok(Controls.Setpoint.Value == 22, "set temperature refused while offline")
Q.advance(10); drain()
ok(Controls.Online.Boolean and Controls.Status.Value == 0 and #writes == 0, "recovers without sending anything")

-- Faults, filter and partial failures are amber.
ac.basic.err_code, ac.control.filter_sign_info = "%55%34", "1"
Q.advance(10); drain()
ok(Controls.Fault.Boolean and Controls.FaultDetail.String == "err_code=U4" and Controls.Status.Value == 1, "fault")
ok(Controls.FilterSign.Boolean, "filter")
ac.basic.err_code, ac.zones = "0000", nil
Q.advance(10); drain()
ok(not Controls.Fault.Boolean and Controls.Status.Value == 1 and Controls.Status.String:find("Zones unavailable", 1, true), "zones unavailable")

-- Unsupported features are refused.
start()
ac.model = { en_auto = "0", en_dry = "0", en_frate = "1", frate_steps = "2", en_frate_auto = "0", en_temp_setting = "0" }
drain()
for _, name in ipairs({ "ModeAuto", "ModeDry", "FanAuto", "FanMid", "FanLowAuto" }) do
  Q.set(name, "Boolean", true)
  ok(Controls[name].IsDisabled and not Controls[name].Boolean and #Q.http == 0, name .. " unsupported")
end
ok(Controls.ModeCool.Boolean and Controls.FanHigh.Boolean, "current choices still lit")
ok(not Controls.FanLow.IsDisabled and not Controls.ModeHeat.IsDisabled, "others available")
Q.set("Setpoint", "Value", 25); Q.advance(0.5); drain()
ok(#writes == 0, "set temperature unsupported")

-- Changing the address ignores the old device's replies, including half-finished commands.
connect()
Q.set("Power", "Boolean", false)
local old = table.remove(Q.http, 1)
Q.set("IPAddress", "String", " 192.0.2.11 ")
ok(#Q.http == 1 and nextUrl() == "http://192.0.2.11/skyfi/aircon/get_control_info", "new address")
old.EventHandler(old, 200, "ret=OK,pow=1,mode=2,stemp=22,f_rate=5", "", {})
ok(#Q.http == 1 and not Controls.Online.Boolean, "stale reply ignored, nothing written")

-- Debug never prints adapter details.
Q.printed = {}
local realPrint = print
local lines = {}
print = function(...) for _, v in ipairs({ ... }) do lines[#lines + 1] = tostring(v) end end
connect({ Debug = true })
print = realPrint
local log = table.concat(lines, " ")
ok(log:find("get_control_info", 1, true) and not log:find("hunter2", 1, true), "debug hides basic_info")

print("daikin: " .. pass .. " checks passed")
