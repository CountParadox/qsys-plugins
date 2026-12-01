# Q-SYS building control plugins

Q-SYS plugins and scripts that move building control (Shelly relays and switches, DALI lighting) off Home Assistant and onto the Q-SYS Core.

| Path | What it is |
|---|---|
| `plugins/Shelly-Gen2.qplug` | Shelly Gen2/Gen3/Gen4/Pro device: switches, inputs (push, double, triple, long, hold), dimmer channels, covers, power and energy, Presence Gen4 occupancy and illuminance |
| `plugins/Lunatone-DALI2-IoT.qplug` | Lunatone DALI-2 IoT gateway, or anything speaking its WebSocket protocol (e.g. the Atios SmartCore): DT6 LED, DT7 relays and DT8 colour (Tc, RGBW) by group, single fitting or broadcast; scenes; fault reporting |
| `plugins/APC-Rack-PDU.qplug` | APC switched Rack PDU (`rpdu2g` firmware, written for the AP7920B): outlet on/off and reboot, outlet names, load in amps |
| `plugins/Atios-SmartCore-DALI.qplug` | Atios SmartCore: DALI group on/off, level, raise/lower, scenes, colour temperature (DT8), broadcast, built-in inputs 1-12, bus-scan detection |
| `plugins/Zigbee2MQTT-Blinds.qplug` | Zigbee2MQTT blinds, directly over MQTT: open/stop/close, position, feedback, discovery, all-blinds control |
| `plugins/Music-Assistant.qplug` | [Music Assistant](https://music-assistant.io) player: now playing with album art, play/pause/stop/next/previous, seek, shuffle, repeat, volume, and starting playlists, radio, albums, artists and tracks from the library, from presets, or from a touch-screen page of cover-art tiles |
| `examples/meeting-room.lua` | Room logic linking a Shelly wall switch to a DALI group (press = toggle, hold = dim, double = scene) |
| `shelly-scripts/qsys-dali-fallback.js` | Runs on the Shelly: if Q-SYS stops sending heartbeats, the switch controls DALI on the SmartCore directly |
| `docs/meeting-room-pilot.md` | Pilot setup for the actual room, using the Lunatone plugin |
| `docs/smartcore-pilot.md` | Pilot setup using the Atios SmartCore plugin, including the Shelly fallback |
| `tests/` | Offline tests against a mock Q-SYS runtime and a fake SmartCore (`tests/run.sh`) |

## How it works

```
Wall switch ─► Shelly input (Detached) ══ WebSocket ws://shelly/rpc ══╗
                                                                     ║
UCI touch panels ◄──────────────────────────────────────────►  Q-SYS Core (logic)
                                                                     ║
DALI fittings ◄── DALI bus ◄── Atios SmartCore ◄═ ws://sc/ + HTTP ═══╝
```

### Shelly
The plugin keeps one WebSocket open to each Shelly. The Shelly pushes status changes and button events down it immediately. Every 10 s the plugin re-reads the full status, and it reconnects if the device has been silent for 35 s. If the WebSocket is down, commands are sent over HTTP instead. Nothing needs configuring on the Shelly except the input mode.

### Atios SmartCore
The plugin uses the same interface as Atios's own [Home Assistant integration](https://github.com/Atios-AG/homeassistant-smartcore):

- **Commands** are raw DALI-2 frames: arc power for levels, plus OFF, GO TO LAST ACTIVE LEVEL, UP/DOWN, GO TO SCENE and the DT8 colour-temperature commands. They are sent as `daliFrame` on the DALI IP Interface socket `ws://<ip>/`, or as `POST /api/dali/iface` when the socket is down.
- **Feedback.** The SmartCore echoes every frame on the bus as `daliMonitor`. That includes our own frames, the SmartCore's own accessories and other masters. The plugin applies each frame to a mirror of every fitting's level, using the same rules as the SmartCore firmware. Levels are read with QUERY ACTUAL LEVEL at start-up, after a reconnect, and after commands whose result the frame alone doesn't tell (a scene without a stored level, for example). A group's level is the highest level among its fittings.
- **Names, groups and scenes** come from the SmartCore's device model (`GET /api/dali/nvm`), so they match what you set up in its DALI Configurator.
- **Built-in inputs 1-12** come from `ws://<ip>/ws`, with a lease renewed every 10 s. This needs firmware 3.2.64 or newer and **no web password**.
- **Bus scans.** While a scan is running, the SmartCore holds DALI-2 devices in quiescent mode. The plugin detects this, lights **Bus Scan** and pauses its commands.

#### SmartCore requirements
- **System → DALI → DALI IP Interface: ON.** Without it, control still works but there is no live feedback, so the plugin polls levels every 30 s. Status shows amber and says so.
- **Q-SYS must be the only DALI IP Interface client.** The socket serves one client, and the newest connection takes it over. Don't run Home Assistant's Atios integration, DALI Cockpit, `tools/monitor.py`, or a second copy of this plugin against the same SmartCore. If something does take the socket over, the plugin notices within 15 s and reconnects. That kicks the other client off again, so the two will keep taking the socket from each other.
- **Avoid firmware 3.2.2.** On that version the socket never streams; Status reports "firmware sends no DALI IP events".

### Lunatone DALI-2 IoT plugin
This is the other way to control a SmartCore. **Don't run it and the Atios plugin against the same SmartCore**, including in Emulate mode: they use the same single-client socket. The notes for the two plugins differ on whether the SmartCore reports other clients' changes. This still needs checking on site.

- **DALI:** the plugin sends raw DALI frames over the gateway WebSocket (`ws://<gateway>/`, `daliFrame` messages): DAPC for levels, OFF, GO TO SCENE, and DT8 Tc for colour temperature, addressed to the group. On connect it scans short addresses 0-63 and reads each fitting's groups. It then reads back the level of every fitting in the configured groups every 5 s, plus 0.4 s and 2.5 s after each command. Group state is derived from the fittings (on if any is on, level = the highest). Polling is needed because the gateway only reports a client's own traffic: changes made from DALI Cockpit or Home Assistant are never pushed. The SmartCore has no Lunatone REST API (`/info`, `/devices` and `/group/{n}/control` return 404).
- **Presence Gen4:** occupancy is in dynamic `presencezone:<id>` components that `Shelly.GetStatus` omits, so the plugin reads them with `Shelly.GetComponents` on connect and every 10 s, and also applies NotifyStatus updates.
- **Addressing, groups and scenes** are set up in DALI Cockpit or the gateway's web UI. Q-SYS only calls groups and scenes.

## Installing the plugins

Copy the `.qplug` files to `Documents\QSC\Q-Sys Designer\Plugins` and restart Designer. They appear under **Plugins** in the Schematic Library. Requires Designer 9.8 or newer, for Lua WebSocket support. Developed for 10.5 on a Core 510i.

### Shelly Gen2+ properties
| Property | Use |
|---|---|
| Switches | Relay channels (1PM = 1, 2PM = 2, Pro 4PM = 4) |
| Inputs | SW inputs to expose (1 or 2 on 1PM/2PM, 4 on Pro 4PM/i4) |
| Lights | Dimmer channels (Plus RGBW PM in light mode, Dimmer 2) |
| Covers | Set to 1 for a 2PM in cover mode (e.g. the projector screen) |
| Presence Zones | Presence Gen4: zones to expose (Occupied, People, Name). Zone 1 is the sensor's main zone |
| Illuminance | Presence Gen4: illuminance text (dark / twilight / bright, plus lux if the firmware reports it) |
| Power Metering | Expose W and kWh per switch |

Shelly authentication must be **off**. Keep these devices on a controlled VLAN instead.

### Atios SmartCore DALI properties
| Property | Use |
|---|---|
| Group Rows | How many group rows to show. Each row has a **DALI Group** number (0-15). The name is read from the SmartCore |
| Tunable White | Adds a colour-temperature fader per row (DT8 Tc) |
| Built-in Inputs | Adds LEDs for SmartCore inputs 1-12 |

Status colours: green means live; amber means it's working but something is degraded (the message says what); red means the SmartCore isn't responding.

### Lunatone DALI-2 IoT properties
| Property | Use |
|---|---|
| Rows | How many control rows to show. Each row's **Address** is set on the plugin: `G0`-`G15` (or just `0`-`15`) for a group, `A0`-`A63` for one fitting (e.g. a relay), `BC` for broadcast |
| Colour Control | None, Tunable White (Kelvin fader per row), RGBW (R, G, B, W faders per row), or both |
| Kelvin Min / Max | Range of the Kelvin faders (default 2700-6500 K) |
| Port | Gateway WebSocket port (80) |

### APC Rack PDU properties
| Property | Use |
|---|---|
| Outlets | Number of switched outlets (AP7920B = 8) |
| Controllable Outlets | Outlets Q-SYS may switch: `all`, or a list such as `3` or `1,3,5-8`. The rest are read-only. An invalid list locks every outlet. **Lock any outlet feeding the Core or its network switch** |
| Poll Interval | Seconds between status reads |

- Enter the IP address, username and password on the plugin. APC's default login is username `apc`, password `apc`; change it on the PDU. The details are saved in the design, and the password is shown as plain text, so ideally use a separate PDU account limited to what Q-SYS needs. It needs to read the phase load as well as switch outlets (Device User or above).
- The plugin keeps one SSH session open and sends one command at a time. Nothing is switched at startup or on reconnect, and commands are never retried or held while offline. After switching, the state is read back from the PDU.
- A rejected login is not retried until the details change or **Reconnect** is pressed.
- **Reboot** uses the PDU's own reboot duration for that outlet. **Online** stays lit if the PDU answers with an error or too few outlets; **Status** then shows why.
- Power (kW) is not shown: the AP7920B on site reports 0.00 kW at 2.6 A.

### Device types
| DALI device type | Support |
|---|---|
| DT6 LED (incl. D4i) | On/off, level, raise/lower, scenes, lamp/gear failure. Tested on site (23 D4i drivers) |
| DT7 relay / switching | On/off (DAPC 254 / OFF), state from the actual level. Offline tests only: no relays on site |
| DT8 colour, Tc | Colour temperature (SET TEMPORARY COLOUR TEMPERATURE + ACTIVATE) with read-back via QUERY COLOUR VALUE. Offline tests only |
| DT8 colour, RGB/RGBW | R, G, B, W levels (SET TEMPORARY RGB / WAF DIMLEVEL + ACTIVATE) with read-back. Offline tests only |
| Other types | On/off, level and scenes (IEC 62386-102 commands) |

Each row shows its fittings' **Types** (e.g. `3x DT6`, `1x Relay`, `2x DT8 Tc`) and a **Fault** LED with detail (lamp failure, gear failure, or a fitting that has stopped answering). The bus scan on connect reads every fitting's groups, device types (including multi-type DALI-2 gear) and DT8 colour features; on site it takes about 25 s. Commands still go out during a scan. Failure status is re-read every 60 s, colour every 30 s.

### Zigbee2MQTT Blinds properties
| Property | Use |
|---|---|
| Blind Count | Number of blinds (1-32) |
| Base Topic | Zigbee2MQTT base topic (default `zigbee2mqtt`) |
| Debug Print | Prints MQTT topics and payloads for troubleshooting |

Enter the broker details on the plugin's Setup page, turn on **Enable**, then pick or type each blind's Zigbee2MQTT friendly name. Position 100 is open. **In Emulate mode, Enable can move real blinds.**

- The plugin has its own MQTT 3.1.1 client (QoS 0). It has no TLS, so the login crosses the network unencrypted. The password is visible on the Setup page and may be saved in the design file. Use a separate broker account and a trusted network.
- Commands sent while offline are dropped, not queued.
- For position feedback straight after connecting, turn on `retain` for each blind in Zigbee2MQTT. For per-blind online status, turn on availability.
- Version 1.0.0 has only been tested offline. It has not yet been tested in Designer, on a Core or with a live broker.

### Music Assistant properties
| Property | Use |
|---|---|
| Tiles | Cover-art tiles on the **Touch Screen** page (0-100, default 9). They show the first items of the chosen list, and each plays its item when touched |
| Tile Columns | Tiles per row on that page (default 3, giving a 3 x 3 grid). The tiles share the page width, so fewer columns means bigger tiles |
| Presets | Preset rows (0-16). Each has a name, a media URI and a **Play** button that replaces the queue with it. **Store** copies the item selected in the library list into the preset |
| Library Items | Most items listed at once (default 100). Use **Search** to narrow the list |
| Art Size (px) | Album art size asked from the server: 80, 160, 256 (default), 512 or 1024, the sizes the server offers. Off stops the download; the **Art URL** text is still filled in |
| Port | Server port (8095) |

One plugin block controls one player. Add a block per player or zone.

Setup: enter the server address, then an **access token**. Music Assistant 2.7 and newer need one: create a long-lived token in the Music Assistant web interface (in the settings, under your user profile) and paste it in. Older servers work without one. Then pick the **Player**. The token is saved in the design file, so treat the design as you would a password.

- **Now playing:** title, artist, album, state, position and duration (as text, in seconds and as a 0-100 % **Progress** fader that seeks when moved), and the album art on the **Album Art** button. Copy that button to a UCI to show the art there.
- **Control:** Play, Pause, Play/Pause, Stop, Next, Previous, Shuffle, Repeat (Off / One / All), Power, Volume (0-100), Mute, Volume up/down.
- **Library:** choose Recently Played, Albums, Artists, Playlists, Tracks or Radio, optionally search or show favourites only, select an item and press **Play Selected**. **Play Mode** chooses between replacing the queue, playing now, playing next and adding to the queue.
- **Play URI:** a text pin that plays whatever media URI it is given (e.g. `library://playlist/3`), for scripts and schedules. The URI of the selected library item is shown in **Selected URI**.

#### Touch Screen page
The plugin has a second page, **Touch Screen**, laid out for a portrait touch panel: album art with title, artist and album, a progress bar with elapsed and total time, Shuffle / Previous / Play-Pause / Next, a row of tabs (Recent, Albums, Artists, Playlists, Songs, Radio) and a grid of cover-art tiles with their names. Touching a tile plays it, using the **Play Mode** from the Control page (replace the queue by default). There is no paging: the tiles show the first items of the chosen list (the most recent, for Recently Played), so raise **Tiles** to show more.

The page is for choosing and controlling background music, so it has no volume, mute, search or repeat: set levels in the Q-SYS design. Those controls are still on the Control page and as pins if you want them.

To use it on a UCI, select everything on that page, copy it to the UCI and scale or rearrange it there. The tiles, tabs and transport are ordinary plugin controls, so they keep working wherever they are placed. The page is white with green highlights; colours, fonts and sizes can be changed on the UCI copies. Every button has a grey face and a 2 px border and stands clear of its neighbours, so it is plain what can be touched: the transport buttons are 127 x 64, the tabs 83 x 52 and the tiles 169 x 169 on the 556-wide page. Scale the whole page up to fit the panel. Button legends are plain text ("Play / Pause", "Next  >|"): swap in icons on the UCI if you want them. Tile pictures are fetched at the smallest size that covers a tile (256 px for the default grid), four at a time, and kept in memory so going back to a tab is instant.

Nothing is sent to the server from saved control states when the design starts, and commands are not held while the server is unreachable.

## Status and limits
- Music Assistant plugin 0.4.0: reading has been tested from a PC against a real server (2.10.14, API 65): token sign-in, player list, now playing, the library lists, recently played and the tile grid. The art URLs the plugin builds were fetched from that server by hand; the image proxy there needs no token and only offers the sizes in the **Art Size** property. **No playback command has been sent to a real server yet**: play, volume, seek and the rest have only been tested against a simulated server whose messages follow the [Music Assistant client and models](https://github.com/music-assistant) source. **Not yet opened in Designer or run on a Core**, so how the pictures draw on buttons, and the look of the Touch Screen page (colours, corner radius, hidden empty tiles), are still to be checked there. Ten pictures are held as button images at once with the default 9 tiles; if you raise **Tiles**, watch the Core's memory and UCI load time. The library list shows library items only; it does not search streaming providers.
- Shelly plugin 0.2.0 and DALI plugin 0.3.0 have been run against the real devices from a PC (`tests/live/bridge.py`, below): SmartCore scan (23 fittings, groups 2-5), group 4 level and readback, Presence Gen4 zone and illuminance, Shelly 1 Gen3 status. Not yet run on the Core.
- APC plugin 0.1.0 has only been tested offline against simulated replies based on the AP89xx manual. It has **not** logged in to the real AP7920B (AOS 7.1.2, rpdu2g 7.1.3) or run on a Core. The PDU offers only an `ssh-rsa` host key, with `aes-ctr` and `hmac-sha2-256`; check that the Core's SSH client accepts that.
- DT7 relays and DT8 colour are implemented to IEC 62386-208/-209 and tested against a simulated bus only: every fitting on site is DT6. Test them on real gear before relying on them.
- Atios SmartCore plugin 0.2.0 has been tested offline only, against a mock Q-SYS runtime and a fake SmartCore. The first run on the Core is the meeting-room pilot.
- **Not yet supported:** Shelly authentication, RGBW colour mode on Shelly devices, Pro 3EM / Pro EM-50 meters, DALI zones, and (Atios plugin only) single-address rows and named DALI-2 push-button events

## Tests
```
./tests/run.sh
```
Needs Lua 5.3 (the Q-SYS Lua version) and node. On Windows: `scoop bucket add versions; scoop install versions/lua53`. lua-cjson is used if installed, otherwise the pure-Lua `tests/json.lua`.

### Against real devices, without a Core
`tests/live/bridge.py` runs a plugin on the offline mock runtime and relays its WebSocket traffic to a real device (Python 3 standard library only). Examples:
```
python tests/live/bridge.py 40 plugins/Lunatone-DALI2-IoT.qplug 192.168.1.60 Rows=1 @Group1Address=G4
python tests/live/bridge.py 15 plugins/Shelly-Gen2.qplug 192.168.1.20 Switches=0 Inputs=0 "Presence Zones=1" Illuminance=true
```
`Prop=value` sets a property, `@Control=value` sets a control before start, `--at SECONDS "SET Control Field Value"` / `--at SECONDS "PRESS Control"` acts while running, and `--log` prints every frame. The controls are printed at the end. Only add `--at` actions you mean to send to the real device.

The Music Assistant plugin takes its token as a control. Without `--at` this only reads (album art is not downloaded on this path):
```
python tests/live/bridge.py 10 plugins/Music-Assistant.qplug 192.168.1.80 "@Token=<access token>" "@Player=Lounge"
```

The IP addresses in these examples are placeholders: use your own device's address.

`tests/live/apc.py` does the same for the APC plugin over SSH. It uses the system's `ssh`, which asks for the password itself. It does not test the Core's own SSH client. The first command only reads; the second switches outlet 3, waits 8 s, then switches it back:
```
python tests/live/apc.py 192.168.1.50 apc
python tests/live/apc.py 192.168.1.50 apc --switch 3
```
