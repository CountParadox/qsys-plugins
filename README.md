# Q-SYS building control plugins

Q-SYS plugins and scripts that move building control (Shelly relays and switches, DALI lighting) off Home Assistant and onto the Q-SYS Core.

**Website and downloads:** https://countparadox.github.io/qsys-plugins/ (source in `site/`, deployed by `.github/workflows/pages.yml` on every push to `main`).

| Path | What it is |
|---|---|
| `plugins/Shelly-Gen2.qplug` | Shelly Gen2/Gen3/Gen4/Pro device: switches, inputs (push, double, triple, long, hold), dimmer channels, covers, power and energy, Presence Gen4 occupancy and illuminance |
| `plugins/Lunatone-DALI2-IoT.qplug` | Lunatone DALI-2 IoT gateway, or anything speaking its WebSocket protocol (e.g. the Atios SmartCore): DT6 LED, DT7 relays and DT8 colour (Tc, RGBW) by group, single fitting or broadcast; scenes; fault reporting |
| `plugins/APC-Rack-PDU.qplug` | APC switched Rack PDU (`rpdu2g` firmware, written for the AP7920B): outlet on/off and reboot, outlet names, load in amps |
| `plugins/Atios-SmartCore-DALI.qplug` | Atios SmartCore: DALI group on/off, level, raise/lower, scenes, colour temperature (DT8), broadcast, built-in inputs 1-12, bus-scan detection |
| `plugins/Daikin-AirBase.qplug` | Daikin ducted AC through the AirBase / SkyFi Wi-Fi adapter (BRP15B61): power, mode, set temperature, fan, zones, room temperature, faults |
| `plugins/Zigbee2MQTT-Blinds.qplug` | Zigbee2MQTT blinds, directly over MQTT: open/stop/close, position, feedback, discovery, all-blinds control |
| `plugins/Shure-MXA310-UC-Mute.qplug` | Shure MXA310 / MXA320 table array mics (1-8): mute button presses to a DSP, LED rings driven by the DSP's mute state |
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

### Daikin Ducted AC (AirBase) properties
| Property | Use |
|---|---|
| Zones | Zone rows to show (0-8). Names come from the adapter; zones past the unit's zone count, or named `-` (unconfigured), are disabled |
| Keep One Zone Open | On by default: the plugin refuses to close the last open zone. Turn it off only if the ductwork allows for that |
| Poll Interval | Seconds between status reads. The adapter doesn't push updates, so changes at the wall controller appear at the next read |

Enter the adapter's IP address on the plugin. There is no login, so keep the adapter on a controlled VLAN. To check that an adapter is this type, open `http://192.168.1.70/skyfi/common/basic_info` (with your adapter's address): it should answer `ret=OK`. Other Daikin adapters, without `/skyfi/` in the address, use different mode numbers and won't work.

- Every write carries the unit's whole state, or every zone. The plugin reads the current state just before each write and changes only what was asked for. A change made at the wall controller in the moment between that read and the write can still be overwritten.
- Choosing a mode doesn't turn the unit on (in Home Assistant it does). It brings back the temperature and fan speed saved for that mode, if the adapter reports them. The set temperature is limited to the unit's range and isn't used in Dry or Fan mode.
- **Emulate mode controls the real AC.** Nothing is sent at startup or on reconnect. Commands are never retried or held while offline, and the state is read back after each one. If a write gets no reply, it may still have been applied; the read-back shows the result.
- Only use a temperature while its **Valid** LED is on: without a reading, the value keeps its last number (or 0).
- **Fault** lights for any non-zero error value from the adapter, and **Fault Detail** shows that value. Individual zone temperatures aren't supported, but are left unchanged when zones are switched.

### Shure MXA310 / MXA320 UC Mute
One plugin handles one to eight mics (**Mic Count**). It connects to each mic's command strings on TCP port 2202. It doesn't talk to the DSP or UC engine: wire it to the block that does.

The mics never mute themselves. Each is put in Logic mode, so its button only reports presses. A press on any mic goes to the DSP, which mutes further down the signal path and sends its mute state back. That state sets the LED ring on every mic. The plugin never changes the LED on its own.

| Pin | Use |
|---|---|
| **All Mics~Mute (In)** (`mute`) | The DSP's or UC engine's mute state. Sets every mic's LED ring to the muted or unmuted colour. Takes a toggle, a 0/1 value, or text (`muted`/`unmuted`, `true`/`false`, `on`/`off`) |
| **All Mics~Mute Toggle (Out)** (`mute.toggle`) | Pulses once per press on any mic. Wire to a mute *toggle* trigger |
| **All Mics~Mute Request (Out)** (`mute.request`) | Set to the mute state a press asks for. Wire to a mute *set* control instead of the toggle. It copies Mute (In) whenever that changes, so every press is a change |
| **All Mics~Button Toggle (Out)** (`button`) | Flips high or low on every press on any mic (latched, not a pulse). It copies Mute (In) whenever that changes, so it stays in step with the UC engine |
| **All Mics~Connected** (`connected`) | Lit while every mic is connected |
| **Mic n~Button Pressed** (`mic.n.button`) | Lit while that mic's button is held, to tell which mic was pressed |
| **Mic n~Connected**, **Status**, **Mic Muted**, **LED Shows Muted** | Per-mic connection, status, the mic's own audio mute (`DEVICE_AUDIO_MUTE`) and the LED ring's state |
| **LED~...** (`led.muted.color`, `led.unmuted.color`, `led.muted.on`, `led.muted.flashing`, `led.unmuted.on`, `led.unmuted.flashing`) | The LED look for every mic |

| Property | Use |
|---|---|
| Model | MXA310 or MXA320 (label only; both use the same commands) |
| Mic Count | Number of mics (1-8). Enter each one's IP address on the plugin |
| Lighting Style | Must match the mics' Light Ring *Lighting Style*. Ring uses `DEV_LED_IN_STATE`, Segments uses `CHAN_LED_IN_STATE` 1-4. It can't be set by command, so set it in the mic's web app or Shure Designer |
| Invert LED In | Off by default: LED-in OFF shows the muted colour, as checked on an MXA310. Turn it on if the ring shows the unmuted colour while the DSP is muted |
| Button Reports | Momentary (default): `MUTE_BUTTON_STATUS` goes ON on press and OFF on release. Latching: each change is one press |
| Set Logic Mode | On (default): sets each mic's mute control to Logic on connect, so its button never mutes it. Status goes amber if a mic reports LOCAL |
| Keep LEDs Lit | On (default): the ring always shows the muted or unmuted colour, never nothing. If a mic's muted or unmuted LED is off, on connect or later, the plugin turns it back on, and the LED on/off toggles can't turn it off |

- On connect the plugin sends Logic mode, the DSP's mute state and brightness 3. Each mic keeps its own colours (and, with Keep LEDs Lit off, its LED on/off). Once the DSP (or a user) changes an LED control, that setting is sent to every mic, and again to any mic that reconnects. Until then, the LED controls show mic 1's settings.
- LED controls: muted and unmuted colour (red, green, blue, pink, purple, yellow, orange, white, plus gold, yellow-green, turquoise, powder blue, cyan, sky blue, light purple, violet and orchid on firmware 3.0+), an on/off toggle and a flashing toggle for each mute state. Brightness is fixed at 3 of 5 (60%): there is no dimming control, and the plugin puts it back to 3 if anything else changes it. **Identify** on each mic flashes it so you can find it (it stops after 30 s).
- The LED-in commands only work while a mic's mute control is *Logic Out* (or *Disabled*).
- The mics push every change, so the plugin only sends each mic a keep-alive every 10 s, and reconnects to a mic that has been silent for 25 s. One mic going offline doesn't affect the others.
- 0.4.0 renamed the DSP pins to **All Mics~...** (the control names, and so the wiring, are unchanged) and turned the `button` output from a momentary LED into a latched toggle. Re-wire anything on the old Button Pressed pin.
- 0.3.0 renamed every control to Q-SYS style (`mute`, `mute.toggle`, `mic.1.ip.address` and so on) and removed Local mode, Mic Audio Follows UC and the Mic Mute control. After updating an existing instance, re-enter the IP address and re-wire its pins.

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

## Status and limits
- Shelly plugin 0.2.0 and DALI plugin 0.3.0 have been run against the real devices from a PC (`tests/live/bridge.py`, below): SmartCore scan (23 fittings, groups 2-5), group 4 level and readback, Presence Gen4 zone and illuminance, Shelly 1 Gen3 status. Not yet run on the Core.
- APC plugin 0.1.0 has only been tested offline against simulated replies based on the AP89xx manual. It has **not** logged in to the real AP7920B (AOS 7.1.2, rpdu2g 7.1.3) or run on a Core. The PDU offers only an `ssh-rsa` host key, with `aes-ctr` and `hmac-sha2-256`; check that the Core's SSH client accepts that.
- Daikin plugin 0.1.2: tested from a PC against a real BRP15B61 (firmware 1.3.0, 8 zones) with the live bridge. Reading, changing the set temperature, and opening and closing a zone all work, and the unit's other settings and zone names were unchanged. One of the five writes got no reply and wasn't applied; the cause is unknown, and the same command worked when sent again. The plugin shows this in **Last Error** and doesn't retry, so check the read-back state after a command that matters. These tests used 0.1.1; 0.1.2 only raises the request timeout from 5 s to 10 s, after one reply took 3.2 s. Power, mode and fan commands have only been tested offline (they use the same request as the set temperature), and the fault display has not seen a real fault. The format follows [pydaikin](https://github.com/fredrike/pydaikin), the library Home Assistant's Daikin integration uses. Not yet run in Designer or on a Core. **On the first Core run, check that switching a zone leaves the zone names unchanged:** they must be sent exactly as received, and pydaikin's developers found that re-encoding them can rename every zone.
- DT7 relays and DT8 colour are implemented to IEC 62386-208/-209 and tested against a simulated bus only: every fitting on site is DT6. Test them on real gear before relying on them.
- Atios SmartCore plugin 0.2.0 has been tested offline only, against a mock Q-SYS runtime and a fake SmartCore. The first run on the Core is the meeting-room pilot.
- Shure MXA plugin 0.3.0 (0.4.0 changes tested offline only): tested from a PC against a real MXA310 (firmware 6.6.0.3) with the live bridge. A press is momentary (`MUTE_BUTTON_STATUS` ON, then OFF about 0.5 s later on release), and each press gave one request to the DSP. The mic never muted its own audio. The ring turned red when the DSP muted and green when it unmuted, and an unmuted LED that was set to off was turned on. On this mic, LED-in OFF shows the muted colour. Only one mic was available, so multiple mics are tested offline only. MXA320 command strings weren't available to check; it is assumed to use the same commands. Not yet run in Designer or on a Core.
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

`--http` also relays the plugin's HTTP GETs, which the Daikin plugin needs. It is off by default because some plugins use GETs for commands. Without `--at`, this only reads from the AC:
```
python tests/live/bridge.py 15 plugins/Daikin-AirBase.qplug 192.168.1.70 --http
```
Raw TCP (the Shure plugin) is always relayed. With more than one mic, set the others' addresses with `@`:
```
python tests/live/bridge.py 30 plugins/Shure-MXA310-UC-Mute.qplug 192.168.1.80 "Mic Count=2" @mic.2.ip.address=192.168.1.81
```

The IP addresses in these examples are placeholders: use your own device's address.

`tests/live/apc.py` does the same for the APC plugin over SSH. It uses the system's `ssh`, which asks for the password itself. It does not test the Core's own SSH client. The first command only reads; the second switches outlet 3, waits 8 s, then switches it back:
```
python tests/live/apc.py 192.168.1.50 apc
python tests/live/apc.py 192.168.1.50 apc --switch 3
```
