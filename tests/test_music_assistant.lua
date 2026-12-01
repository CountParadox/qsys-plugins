local Q = dofile("tests/qsys_mock.lua")
local PLUGIN = "plugins/Music-Assistant.qplug"
local pass = 0
local function ok(cond, msg) assert(cond, msg); pass = pass + 1 end
local null = Q.json.null

-- A fake Music Assistant server. Shapes follow music-assistant/models.
local function player(id, name, extra)
  local p = { player_id = id, name = name, display_name = name, available = true, enabled = true, powered = true,
    playback_state = "idle", state = "idle", volume_level = 30, volume_muted = false, active_source = id,
    current_media = null }
  for k, v in pairs(extra or {}) do p[k] = v end
  return p
end
local TRACK = { queue_item_id = "qi1", name = "Daft Punk - One More Time", duration = 320,
  image = { type = "thumb", path = "/art/discovery cover.jpg", provider = "filesystem_local", remotely_accessible = false },
  media_item = { name = "One More Time", uri = "library://track/7", artists = { { name = "Daft Punk" }, { name = "Romanthony" } },
    album = { name = "Discovery" } } }
local function queue(id, extra)
  local q = { queue_id = id, active = true, display_name = id, available = true, items = 0, shuffle_enabled = false,
    repeat_mode = "off", elapsed_time = 0, elapsed_time_last_updated = 5000, state = "idle", current_item = null }
  for k, v in pairs(extra or {}) do q[k] = v end
  return q
end

local s
local function sent(n) return Q.json.decode(s.sent[n or #s.sent]) end
-- The first message with this command.
local function find(command)
  for i = 1, #s.sent do
    local m = Q.json.decode(s.sent[i])
    if m.command == command or (command == "library" and m.command:find("library_items")) then return m end
  end
end
local function reply(m, result, partial) Q.recv({ message_id = m.message_id, result = result, partial = partial }, s) end
local function fail(m, details) Q.recv({ message_id = m.message_id, error_code = 999, details = details }, s) end
local function event(name, id, data) Q.recv({ event = name, object_id = id, data = data }, s) end

local function start(props, opts)
  opts = opts or {}
  for _, t in ipairs(Q.timers) do t:Stop() end
  Q.http, Q.sockets = {}, {}
  Q.load(PLUGIN, props)
  Controls.Host.String = "192.0.2.20"
  Controls.Token.String = opts.token or "secret-token"
  Controls.Player.String = opts.player or "Lounge"
  Controls.Volume.Value = 80 -- saved states from the design
  Controls.Power.Boolean = true
  Q.run(PLUGIN)
  s = Q.socket()
end
local PLAYLISTS = { { name = "Morning", uri = "library://playlist/1" }, { name = "Evening", uri = "library://playlist/2" } }
local function signIn(schema)
  s.Connected(s)
  Q.recv({ server_id = "abc", server_version = "2.7.0", schema_version = schema or 28, min_supported_schema_version = 24 }, s)
end
local function ready(opts)
  opts = opts or {}
  signIn(opts.schema)
  reply(find("auth"), { authenticated = true })
  reply(find("player_queues/all"), opts.queues or { queue("lounge"), queue("bar") })
  reply(find("players/all"), opts.players or { player("lounge", "Lounge"), player("bar", "Bar") })
  reply(find("library"), PLAYLISTS)
end

-- Connecting and signing in -------------------------------------------------
start()
ok(s.proto == "ws" and s.host == "192.0.2.20" and s.path == "/ws" and s.port == 8095, "connects to ws://host:8095/ws")
ok(Controls.Status.Value == 5 and #s.sent == 0, "initialising, nothing sent before the server says hello")
signIn()
local auth = sent()
ok(#s.sent == 1 and auth.command == "auth" and auth.args.token == "secret-token", "signs in with the token first")
ok(Controls.Server.String == "Music Assistant 2.7.0 (API 28)", "server version shown")
ok(not Controls.Online.Boolean, "not online until signed in")
reply(auth, { authenticated = true })
local all, q = find("players/all"), find("player_queues/all")
ok(all and q and find("music/playlists/library_items"), "asks for players, queues and the library")
ok(all.args == nil, "no args on a bare command")
reply(q, { queue("lounge"), queue("bar") })
-- A long list arrives in parts.
reply(all, { player("lounge", "Lounge") }, true)
ok(Controls.Status.Value == 5, "still waiting for the rest of the list")
reply(all, { player("bar", "Bar"), player("off", "Hidden", { enabled = false }) })
ok(Controls.Player.Choices[1] == "Bar" and Controls.Player.Choices[2] == "Lounge" and #Controls.Player.Choices == 2,
  "player list sorted, disabled players left out")
ok(Controls.Status.Value == 0 and Controls.Online.Boolean and Controls.PlayerAvailable.Boolean, "OK with the saved player")
ok(Controls.Volume.Value == 30, "volume from the player, not the saved value")
ok(#s.sent == 4 and #Q.http == 0, "nothing sent from saved control states")
ok(Controls.State.String == "Idle" and Controls.Title.String == "" and Controls.AlbumArt.Legend == "", "idle, no art")
reply(find("music/playlists/library_items"), PLAYLISTS)

-- Now playing ---------------------------------------------------------------
event("queue_updated", "lounge", queue("lounge", { state = "playing", current_item = TRACK, elapsed_time = 10, items = 12 }))
event("player_updated", "lounge", player("lounge", "Lounge", { playback_state = "playing", state = "playing" }))
ok(Controls.Title.String == "One More Time" and Controls.Artist.String == "Daft Punk, Romanthony"
  and Controls.Album.String == "Discovery", "title, artists and album from the queue item")
ok(Controls.Playing.Boolean and Controls.State.String == "Playing", "playing")
ok(Controls.Duration.Value == 320 and Controls.Position.Value == 10 and Controls.PositionText.String == "0:10 / 5:20", "position")
Q.advance(5)
ok(Controls.Position.Value == 15 and Controls.PositionText.String == "0:15 / 5:20", "position counts up while playing")
ok(math.abs(Controls.Progress.Value - 15 / 320 * 100) < 1e-9, "progress in percent")
event("player_updated", "lounge", player("lounge", "Lounge", { playback_state = "playing", volume_level = 35 }))
ok(Controls.Position.Value == 15 and Controls.Volume.Value == 35, "an unrelated update does not rewind the position")
event("queue_time_updated", "lounge", 100)
ok(Controls.Position.Value == 100, "time update from the server")
event("queue_time_updated", "bar", 7)
ok(Controls.Position.Value == 100, "another queue's time is ignored")

-- Album art
ok(#Q.http == 1, "one art download")
local art = Q.http[1]
ok(art.Url == "http://192.0.2.20:8095/imageproxy?path=%252Fart%252Fdiscovery%2520cover.jpg&provider=filesystem_local&size=256",
  "image proxy URL, path encoded twice: " .. art.Url)
ok(art.Headers.Authorization == "Bearer secret-token", "token sent to the server's own image proxy")
Q.httpReply("imageproxy", 200, "JPEGDATA")
local legend = Q.json.decode(Controls.AlbumArt.Legend)
ok(legend.IconData == "SlBFR0RBVEE=" and legend.DrawChrome == false, "art shown on the button as base64")
ok(Controls.ArtURL.String == art.Url, "art URL shown")
event("queue_time_updated", "lounge", 101)
ok(#Q.http == 0, "art is not fetched again for the same track")

-- Radio: text and art from the player's current media, art straight from the web.
event("player_updated", "lounge", player("lounge", "Lounge", { playback_state = "playing", current_media = {
  uri = "x", title = "Song on air", artist = "Some Band", album = "Radio One", image_url = "https://img.example/logo.png" } }))
event("queue_updated", "lounge", queue("lounge", { state = "playing", elapsed_time = 3,
  current_item = { queue_item_id = "qi2", name = "Radio One", duration = null, media_item = { name = "Radio One", uri = "library://radio/3" } } }))
ok(Controls.Title.String == "Song on air" and Controls.Artist.String == "Some Band", "current media wins for text")
ok(Controls.Duration.Value == 0 and Controls.PositionText.String == "0:03" and Controls.Progress.Value == 0, "no duration on radio")
ok(#Q.http == 1 and Q.http[1].Url == "https://img.example/logo.png", "art from the media's own URL")
ok(Q.http[1].Headers.Authorization == nil, "token never sent to another host")
local old = table.remove(Q.http, 1)
-- The track changes before the download ends: the old picture must not be shown.
event("player_updated", "lounge", player("lounge", "Lounge", { playback_state = "playing" }))
event("queue_updated", "lounge", queue("lounge", { state = "playing", current_item = TRACK, elapsed_time = 0 }))
old.EventHandler(old, 200, "OLDPICTURE", "", {})
ok(Controls.AlbumArt.Legend:find("OLDPICTURE", 1, true) == nil and not Controls.AlbumArt.Legend:find("T0xE", 1, true),
  "a late download for the previous track is ignored")
while #Q.http > 0 do Q.httpReply("", 404, "") end
ok(Controls.AlbumArt.Legend == "", "art cleared when it cannot be fetched")

-- Stopped: the position goes back to the start, whatever the server still holds.
event("queue_updated", "lounge", queue("lounge", { state = "idle", current_item = TRACK, elapsed_time = 85342 }))
event("player_updated", "lounge", player("lounge", "Lounge"))
ok(Controls.Position.Value == 0 and Controls.PositionText.String == "0:00 / 5:20" and Controls.Title.String == "One More Time",
  "stopped shows the start of the track")
event("player_updated", "lounge", player("lounge", "Lounge", { playback_state = "playing" }))
while #Q.http > 0 do Q.httpReply("", 404, "") end

-- Transport, volume and queue commands --------------------------------------
local function pressed(name, command, check)
  local n = #s.sent
  Q.press(name)
  local m = sent()
  ok(#s.sent == n + 1 and m.command == command and (m.args.player_id == "lounge" or m.args.queue_id == "lounge" or check)
    and (not check or check(m.args)), name .. " sends " .. command)
  reply(m, null)
end
pressed("Play", "players/cmd/play")
pressed("Pause", "players/cmd/pause")
pressed("PlayPause", "players/cmd/play_pause")
pressed("Stop", "players/cmd/stop")
pressed("Next", "players/cmd/next")
pressed("Previous", "players/cmd/previous")
pressed("VolumeUp", "players/cmd/volume_up")
pressed("VolumeDown", "players/cmd/volume_down")

Q.set("Mute", "Boolean", true)
ok(sent().command == "players/cmd/volume_mute" and sent().args.muted == true, "mute")
event("player_updated", "lounge", player("lounge", "Lounge", { playback_state = "playing", volume_muted = false }))
ok(Controls.Mute.Boolean, "a stale update does not undo a change just made")
Q.advance(2.5)
ok(not Controls.Mute.Boolean, "but the server's state wins once things settle")
Q.set("Power", "Boolean", false)
ok(sent().command == "players/cmd/power" and sent().args.powered == false, "power")
Q.advance(2.5)

local n = #s.sent
Q.set("Volume", "Value", 40)
Q.set("Volume", "Value", 44)
Q.set("Volume", "Value", 47.6)
ok(#s.sent == n + 1 and sent().args.volume_level == 40, "first fader move sent at once")
Q.advance(0.2)
ok(#s.sent == n + 2 and sent().command == "players/cmd/volume_set" and sent().args.volume_level == 48, "then only the last level")
Q.advance(1)
ok(#s.sent == n + 2, "nothing more once the fader stops")
Q.advance(2)

Q.set("Shuffle", "Boolean", true)
ok(sent().command == "player_queues/shuffle" and sent().args.shuffle_enabled == true and sent().args.queue_id == "lounge", "shuffle")
Q.set("Repeat", "String", "All")
ok(sent().command == "player_queues/repeat" and sent().args.repeat_mode == "all", "repeat")
event("queue_updated", "lounge", queue("lounge", { state = "playing", current_item = TRACK, elapsed_time = 0,
  elapsed_time_last_updated = 6000, shuffle_enabled = true, repeat_mode = "one" }))
Q.advance(2.5)
ok(Controls.Shuffle.Boolean and Controls.Repeat.String == "One", "shuffle and repeat feedback")
while #Q.http > 0 do Q.httpReply("", 200, "JPEGDATA") end

Q.set("Progress", "Value", 50)
ok(sent().command == "players/cmd/seek" and sent().args.position == 160 and Controls.Position.Value == 160, "seek by percent")
Q.advance(2.5)

-- A failed command is reported and the control goes back.
Q.set("Mute", "Boolean", true)
fail(sent(), "Player does not support muting")
ok(Controls.LastError.String == "Mute: Player does not support muting" and not Controls.Mute.Boolean, "error shown, control reverted")
pressed("Play", "players/cmd/play")
ok(Controls.LastError.String == "", "error cleared by the next success")

-- Library -------------------------------------------------------------------
ok(Controls.MediaType.String == "Playlists" and Controls.Items.Choices[2] == "Evening", "playlists listed by default")
local lib = find("music/playlists/library_items")
ok(lib.args.limit == 100 and lib.args.offset == 0 and lib.args.search == nil and lib.args.favorite == nil, "library query")
Q.set("Items", "String", "Evening")
ok(Controls.SelectedURI.String == "library://playlist/2", "selecting an item shows its URI")
n = #s.sent
Q.press("PlaySelected")
local m = sent()
ok(#s.sent == n + 1 and m.command == "player_queues/play_media" and m.args.queue_id == "lounge"
  and m.args.media == "library://playlist/2" and m.args.option == "replace", "play selected replaces the queue by default")
Q.set("PlayMode", "String", "Add to Queue")
Q.press("PlaySelected")
ok(sent().args.option == "add", "play mode add")
Q.set("PlayMode", "String", "Replace Queue")

Controls.Search.String = " jazz "
Controls.FavouritesOnly.Boolean = true
Q.set("MediaType", "String", "Radio")
m = sent()
ok(m.command == "music/radios/library_items" and m.args.search == "jazz" and m.args.favorite == true, "radio search, favourites only")
reply(m, { { name = "Jazz FM", uri = "library://radio/9" }, { name = "Jazz FM", uri = "tunein://radio/s1" }, { name = "No URI" } })
ok(#Controls.Items.Choices == 2 and Controls.Items.Choices[2] == "Jazz FM (2)", "same names kept apart, items without a URI dropped")
ok(Controls.Items.String == "" and Controls.SelectedURI.String == "", "old selection cleared")
Controls.Search.String = ""
Q.set("MediaType", "String", "Albums")
local stale = sent()
Q.set("MediaType", "String", "Tracks")
reply(sent(), { { name = "One More Time", uri = "library://track/7", artists = { { name = "Daft Punk" } } } })
reply(stale, { { name = "Discovery", uri = "library://album/1" } })
ok(#Controls.Items.Choices == 1 and Controls.Items.Choices[1] == "One More Time - Daft Punk", "tracks show the artist; a late reply is ignored")
n = #s.sent
Q.press("PlaySelected")
ok(#s.sent == n and Controls.LastError.String == "Play selected: nothing to play", "nothing selected, nothing sent")

-- Presets and Play URI
Q.set("Items", "String", "One More Time - Daft Punk")
Q.press("Preset2Store")
ok(Controls.Preset2URI.String == "library://track/7" and Controls.Preset2Name.String == "One More Time - Daft Punk", "preset stored")
Q.set("PlayMode", "String", "Play Next")
Q.press("Preset2Play")
m = sent()
ok(m.command == "player_queues/play_media" and m.args.media == "library://track/7" and m.args.option == "replace",
  "a preset always replaces the queue")
n = #s.sent
Q.press("Preset1Play")
ok(#s.sent == n and Controls.LastError.String == "Preset 1: nothing to play", "empty preset sends nothing")
Q.set("PlayURI", "String", "spotify://playlist/abc")
ok(sent().args.media == "spotify://playlist/abc" and sent().args.option == "next", "play URI uses the play mode")

-- Players coming, going and changing ----------------------------------------
Q.set("Player", "String", "Bar")
ok(Controls.Title.String == "" and Controls.Volume.Value == 30 and not Controls.Playing.Boolean, "other player shown")
pressed("Play", "players/cmd/play", function(a) return a.player_id == "bar" end)
event("player_updated", "bar", player("bar", "Bar", { available = false }))
ok(Controls.Status.Value == 1 and Controls.Status.String == "Player unavailable", "unavailable player")
event("player_removed", "bar", null)
ok(Controls.Status.Value == 2 and Controls.Status.String == 'Player "Bar" not found' and #Controls.Player.Choices == 1, "removed player")
n = #s.sent
Q.press("Play")
ok(#s.sent == n and Controls.LastError.String == "Play: no player selected", "no player, nothing sent")
event("player_added", "bar", player("bar", "Bar"))
ok(Controls.Status.Value == 0, "player back")
-- A group: queue commands go to the active queue.
event("queue_added", "group1", queue("group1", { shuffle_enabled = true }))
event("player_updated", "bar", player("bar", "Bar", { active_source = "group1" }))
ok(Controls.Shuffle.Boolean, "state from the active queue")
Q.set("Shuffle", "Boolean", false)
ok(sent().args.queue_id == "group1", "queue command to the active queue")

-- Losing the connection -----------------------------------------------------
local before = #Q.sockets
s.Closed(s)
ok(Controls.Status.Value == 4 and not Controls.Online.Boolean and Controls.Title.String == "", "disconnected")
n = #s.sent
Q.press("Play")
ok(#s.sent == n and Controls.LastError.String == "Play: not connected", "offline, nothing sent or queued")
Q.advance(5)
ok(#Q.sockets == before + 1, "reconnects after 5 s")
s = Q.socket()
ready()
ok(Controls.Status.Value == 0 and #s.sent == 4, "back online, nothing replayed")
Q.advance(30)
ok(s.pinged == 1, "keeps the connection alive")

-- Sign-in problems ----------------------------------------------------------
start(nil, { token = "" })
Controls.Token.String = ""
Q.press("Token")
s = Q.socket()
signIn(28)
ok(#s.sent == 0 and Controls.Status.Value == 2 and Controls.Status.String:find("access token"), "token needed from API 28")
Q.press("Reconnect")
s = Q.socket()
signIn(27)
ok(find("players/all") and not find("auth"), "older servers need no token")
start()
signIn()
fail(sent(), "Invalid token")
ok(Controls.Status.Value == 2 and Controls.Status.String == "Access token not accepted: Invalid token" and #s.sent == 1, "bad token")
Q.advance(60)
ok(#Q.sockets == 1, "no reconnect loop on a bad token")
Controls.Token.String = "new"
Q.press("Token")
ok(#Q.sockets == 2, "a new token reconnects")

start()
Controls.Player.String = ""
ready({ players = { player("only", "Kitchen") }, queues = {} })
ok(Controls.Player.String == "Kitchen" and Controls.Status.Value == 0, "a lone player is selected automatically")
start()
Controls.Player.String = ""
ready()
ok(Controls.Status.Value == 3 and Controls.Status.String == "Select a player", "asks for a player when there are several")

-- Newer servers: image proxy by id; art off ----------------------------------
start()
ready({ schema = 31 })
local img = { type = "thumb", path = "https://cdn.example/a.jpg", provider = "spotify", remotely_accessible = true, proxy_id = "abc123" }
event("queue_updated", "lounge", queue("lounge", { current_item = { name = "X", duration = 60, image = img } }))
ok(Q.http[1].Url == "http://192.0.2.20:8095/imageproxy/abc123?size=256", "image proxy by id")
Q.httpReply("imageproxy/abc123", 404, "")
ok(Q.http[1].Url:find("imageproxy?path=https%253A%252F%252Fcdn.example%252Fa.jpg&provider=spotify", 1, true), "then by path")
Q.httpReply("imageproxy%?path", 0, "")
ok(Q.http[1].Url == "https://cdn.example/a.jpg" and Q.http[1].Headers.Authorization == nil, "then straight from the source")
Q.httpReply("cdn.example", 200, "PNG")
ok(Q.json.decode(Controls.AlbumArt.Legend).IconData == "UE5H" and Controls.ArtURL.String == "https://cdn.example/a.jpg", "fallback art shown")

start({ ["Art Size (px)"] = "Off", ["Presets"] = 0, ["Port"] = 8096 })
ok(s.port == 8096 and Controls.Preset1Play == nil, "port and preset count from properties")
ready()
event("queue_updated", "lounge", queue("lounge", { current_item = TRACK }))
ok(#Q.http == 0 and Controls.ArtURL.String:find("imageproxy") and Controls.AlbumArt.Legend == "", "art off: URL only")

start()
Controls.Host.String = ""
Q.press("Host")
ok(Controls.Status.Value == 3 and #Q.sockets == 1, "no address, no connection")

print(pass .. " checks passed")
