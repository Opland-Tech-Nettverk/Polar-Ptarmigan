<p align="center">
  <img src="assets/brand/ptarmigan-banner.svg" alt="Polar Ptarmigan" width="100%">
</p>

<p align="center">
  <strong>An unofficial iPhone companion for 20 L compressor car coolers that speak the "SZ_SNM" Bluetooth protocol.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-PolyForm%20Strict%201.0.0-5ab2ff?style=flat-square" alt="Licence: PolyForm Strict 1.0.0"></a>
  <img src="https://img.shields.io/badge/platform-iOS%2026%2B-0b0f15?style=flat-square" alt="Platform: iOS 26+">
  <img src="https://img.shields.io/badge/status-in%20development-3ddc97?style=flat-square" alt="Status: in development">
</p>

Polar Ptarmigan reads your cooler's status over Bluetooth Low Energy and lets you set the temperature, cooling mode and battery protection from a calm, native iOS app. It talks to the cooler directly: no cloud, no account, no tracking.

> **Status:** version 1.0, pre-release. A TestFlight beta is coming; until then the app is not on the App Store or TestFlight, and the licence does not allow redistributing it, so you build it yourself and install it on your own iPhone; see [Install on your own iPhone](#install-on-your-own-iphone). It has been tried on one real T3-01; see [Tested so far](#tested-so-far).

## What it does

- **Find and choose your cooler.** The app scans for coolers that advertise a `SZ_SNM…` name and lists them with their signal strength. Pick yours once.
- **Keep more than one cooler.** The app asks for a name when you add a cooler (you can skip it). The app connects to whichever saved cooler is nearby (the one used last if several are), and you can switch by tapping the name on the main screen or add another from the same menu. Settings list the coolers, with rename and forget for each. Alerts, the widget and the Live Activity follow the connected cooler and mention its name when more than one is saved. If one cooler is lost while cooling and the app then connects to another on its own, you still get the lost-contact alert for the first one unless it answers again within 5 minutes.
- **Reconnect on its own.** The app reconnects to the saved cooler automatically, also in the background. If the cooler is busy (it accepts only one connection), Bluetooth is off or permission is missing, the app says so instead of waiting forever.
- **See the cooler at a glance.** A ring shows the current temperature, with the target and a status line: cooling down, above target or holding the temperature.
- **Set the temperature** from −22 °C to +10 °C with − / + or one tap on a quick pick (Drinks 6 °C, Chill 2 °C and Freeze −18 °C by default; the quick picks are editable in Settings).
- **Switch cooling mode** between ECO (quieter, uses less power) and MAX (cools fastest).
- **Choose battery protection** (Low, Medium or High) so the cooler switches off before the car battery runs too low.
- **Confirm every change.** A command only counts once the cooler reports the new value within 5 seconds; otherwise the app retries once and then tells you. If a first command is never confirmed, the controls switch to read-only with an explanation.
- **Get useful alerts, not noise.** Three local notifications, each of which can be switched off in Settings:
  - **Too warm:** the cooler has been at least 3 °C above its target for 10 minutes.
  - **Target reached:** the cooler reached the temperature you just asked for.
  - **Lost contact:** the cooler was cooling when the connection dropped and has been out of reach for more than 5 minutes.
- **Widget.** A home screen widget (small) and Lock Screen widgets (circular, rectangular and inline) show the last known temperature and target. The home screen and rectangular widgets also say how old the reading is.
- **Live Activity while it cools down.** When you change the temperature or mode in the app and the cooler is more than 1 °C above the target, a Live Activity follows the cool-down on the Lock Screen and in the Dynamic Island. It shows an estimate of the time left once the fall is steady enough to estimate (at least three readings over four minutes). It ends when the target is reached, after 8 hours, or when the cooler has been out of reach for more than 5 minutes. It can be switched off in Settings.
- **Hidden diagnostics.** See [Diagnostics](#diagnostics).
- **Private by design.** No network access, no analytics and no third-party libraries. See [Privacy](#privacy).

The interface is available in Norwegian Bokmål and English. The app follows the system language, and other languages fall back to English. Text lives in String Catalogs, so more languages can be added.

## Screenshots

Taken automatically from the app running in demo mode, with made-up coolers and readings (see [Building](docs/building.md#screenshots)).

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/images/screenshots/en/01-main.png" alt="Main screen: current 6 °C, target 4 °C, quick picks, ECO / MAX and battery protection" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/screenshots/en/02-switch-cooler.png" alt="The cooler menu with two saved coolers and a way to add one" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/screenshots/en/03-choose-cooler.png" alt="Find your cooler: a cooler found nearby, and a hint about single connections" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/screenshots/en/04-settings.png" alt="Settings: alerts, Live Activity, quick picks and coolers" width="200"></td>
  </tr>
  <tr>
    <td align="center"><sub><b>Main screen</b><br>Temperature, quick picks, mode, protection</sub></td>
    <td align="center"><sub><b>Switch cooler</b><br>Tap the name to switch or add</sub></td>
    <td align="center"><sub><b>Find your cooler</b><br>Scan and pick</sub></td>
    <td align="center"><sub><b>Settings</b><br>Alerts, quick picks, coolers</sub></td>
  </tr>
</table>

<details>
<summary>Norsk (Norwegian)</summary>

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/images/screenshots/nb/01-main.png" alt="Hovedskjermen: nå 6 °C, mål 4 °C, hurtigvalg, ECO / MAX og batterivern" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/screenshots/nb/02-switch-cooler.png" alt="Kjøleboksmenyen med to lagrede kjølebokser og en måte å legge til en ny" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/screenshots/nb/03-choose-cooler.png" alt="Finn kjøleboksen: en kjøleboks funnet i nærheten og et tips om at boksen bare tar én tilkobling" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/screenshots/nb/04-settings.png" alt="Innstillinger: varsler, Live Activity, hurtigvalg og kjølebokser" width="200"></td>
  </tr>
  <tr>
    <td align="center"><sub><b>Hovedskjerm</b><br>Temperatur, hurtigvalg, modus, batterivern</sub></td>
    <td align="center"><sub><b>Bytt kjøleboks</b><br>Trykk på navnet for å bytte eller legge til</sub></td>
    <td align="center"><sub><b>Finn kjøleboksen</b><br>Søk og velg</sub></td>
    <td align="center"><sub><b>Innstillinger</b><br>Varsler, hurtigvalg, kjølebokser</sub></td>
  </tr>
</table>

</details>

The Lock Screen widget and the Live Activity are not part of the automated screenshots. This is a design mock-up of them, not a screenshot of the running app:

<p align="center"><img src="docs/images/lockscreen.png" alt="Design mock-up: Lock Screen widget, Live Activity and a too-warm alert" width="200"></p>

## Supported coolers

| Cooler | Support |
|---|---|
| T3-01, 20 L compressor cooler advertising as `SZ_SNM…` (protocol version 1, 13-byte status frame) | **Supported.** The only model the app has been tried on. |
| Other coolers in the same `SZ_SNM` family (other protocol versions) | **Experimental.** The app recognises that the protocol version differs and reads the temperatures, but not mode or battery protection. Control of such a box is untested. |
| Coolers with other Bluetooth protocols | Not supported. |

Known limitations:

- **No remote power on or off.** Protocol version 1 has no power command; the T3-01 is switched on and off on the box itself.
- **No firmware updates.** The app never updates or touches the cooler's firmware.
- **One connection at a time.** The cooler accepts a single Bluetooth connection, so other apps connected to it must be closed first.
- **Whole degrees only.** The cooler reports and accepts whole degrees.
- **The time estimate is a rough guide.** It is a straight-line estimate, and a real cooler slows down as it nears the target.
- **Live Activities start only while the app is open.** This is an iOS rule: a cool-down that begins while the app is closed is not followed.

## Install on your own iPhone

Nothing is distributed as a ready-made app. You build it from source (see [Building from source](#building-from-source)) with your own Apple developer team and run it from Xcode on your iPhone. You need:

- A Mac with **Xcode 26** and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- An iPhone on **iOS 26** or later with Developer Mode switched on. Bluetooth does not work in the Simulator.
- An Apple developer team that Xcode can sign with. The app and its widget share an App Group, so the team must be able to register one; [docs/building.md](docs/building.md) explains how to use your own bundle ID prefix.

On first launch the app asks for Bluetooth permission (needed to talk to the cooler) and for permission to send the alerts. Stand near the cooler with its power on, close any other app connected to it, and pick it from the list.

## Diagnostics

Diagnostics is a hidden page for checking that a cooler works with the app and for sending a useful report when it does not. Open Settings and tap the model line (for example "T3-01 · protocol v1") five times quickly. VoiceOver users get a "Diagnostics" action on the same line.

<p align="center">
  <img src="docs/images/screenshots/en/05-diagnostics.png" alt="Diagnostics: state, test control and the log" width="220">
  <img src="docs/images/screenshots/nb/05-diagnostics.png" alt="Diagnostikk: tilstand, test av styring og loggen" width="220">
</p>

The page shows:

- **State:** connection, the cooler in use, protocol version, whether control is confirmed, and the app version.
- **Test control:** the cooler's address is derived from its advertised name, and commands only work if that derivation is right. The test switches to the opposite cooling mode, waits for the cooler to report it, and switches back. If the cooler follows, control is confirmed. The test only ever sends the cooling-mode command (`05`).
- **Log:** the most recent frames in both directions, with times and hex bytes, plus connection events.
- **Share log:** exports the log as plain text. The page itself shows everything, including the full address; only the shared log is masked. By default the shared log keeps only the last four hex digits of the cooler's address, and in outgoing command frames it hides the first four address bytes and the checksum. The "Include Full Address" switch on the page lifts the masking; use it only for a private report.

## Safety

The cooler's Bluetooth module also exposes a vendor service for firmware updates (the "SampleAppDemo" service; its UUID starts with `53616D70`, which spells "Samp…" in ASCII). The app never writes to it. Writing the wrong bytes there could damage the box, so Polar Ptarmigan is built with hard limits:

- It only ever writes to the single command characteristic of the cooler service.
- It only ever sends three commands: **set temperature** (`03`), **battery protection** (`04`) and **cooling mode** (`05`). The command type has no case for anything else, and the Bluetooth layer accepts commands, never raw bytes.
- It never reads from or writes to the module's firmware service; services with that prefix are refused.
- Temperatures are clamped to −22 … +10 °C before they are encoded.
- If a first command is never confirmed by a status change, the app stays read-only instead of retrying forever.

## Privacy

- The app has no network code. It makes no requests, has no account and no analytics, and uses no third-party libraries.
- What it stores stays on your iPhone, in the app's storage and in the App Group shared with its widget: the saved coolers (their names and addresses), your quick picks, settings and the last reading for the widget.
- A diagnostics log leaves the app only when you tap Share log, and it masks the cooler's address unless you choose otherwise.
- Bluetooth is used only to talk to the cooler. The app looks for names starting with `SZ_SNM` and ignores other devices.
- The "GitHub" link in Settings opens this repository in Safari, and only when you tap it.

## Tested so far

- **Automated:** the protocol code, alert rules, cool-down estimator, Bluetooth connection logic (against a fake Bluetooth central), main screen logic, quick picks, settings and the Live Activity rules have unit tests. See [Testing](#testing).
- **On a real cooler:** on one T3-01, temperature, ECO/MAX, battery protection, notifications, the home screen and Lock Screen widgets and the Live Activity have been confirmed to work (2026-12-13). This also confirmed that the address taken from the advertised name is right. The cooler menu and adding a cooler were also checked on the device (2026-12-13). The only thing not yet exercised on a real cooler is exporting the diagnostics log.

## How the protocol works

This is our own description of the protocol, based on observing the cooler's Bluetooth traffic. Everything below uses a made-up device (`SZ_SNM0A1B2C3D4E5F`); no real device data appears in this repository.

### Bluetooth

| Role | UUID |
|---|---|
| Cooler service | `00001920-0000-1000-8000-00805f9b34fb` |
| Read status | `0000ab12-0000-1000-8000-00805f9b34fb` |
| Write command | `00000000-0000-0000-0000-000000abcd12` |
| Status notifications | `00000000-0000-0000-0000-000000cdab12` |

The cooler advertises a name that starts with `SZ_SNM`, which is how the app finds it.

### Frames

Every message, in both directions, is one frame:

```
68 | LEN | payload (LEN bytes) | SUM | 16
```

- `68` marks the start and `16` the end.
- `LEN` is the number of payload bytes.
- `SUM` is the sum of every byte from the `68` up to and including the last payload byte, modulo 256.

A frame with a wrong checksum, a wrong length or a missing end byte is ignored. Bluetooth may split one frame across two notifications or pack two frames into one, so the app reassembles frames from the byte stream before decoding them.

### Status (protocol version 1)

A version 1 status frame is 13 bytes long. Counting from the `68` as byte 0:

| Byte | Meaning |
|---|---|
| 2 | Message type: `01` = reply to a read, `02` = notification |
| 3 | Battery step reported by the cooler |
| 4 | Current temperature, signed byte |
| 6 | Battery protection: `0` = low, `1` = medium, `2` = high |
| 7 | Target temperature, signed byte |
| 9 | Unit: `0` = °C, `1` = °F (the app converts to °C) |
| 10 | Cooling mode: `3` = MAX, `4` = ECO (older firmware: `0` = MAX, `1` = ECO) |

Example (synthetic): `68 09 01 00 01 00 01 02 00 00 04 7A 16` reads as current 1 °C, target 2 °C, battery protection medium, °C, ECO.

Frames of other lengths come from other protocol versions; there, the byte before the checksum carries the version number and the field layout differs.

### Commands

A command frame carries the command byte, its value bytes, and then the cooler's 6-byte device address with every byte XOR-ed with the command byte:

```
68 | LEN | CMD | VALUE… | ADDR[0]^CMD … ADDR[5]^CMD | SUM | 16
```

| Command | Value | Meaning |
|---|---|---|
| `03` | `TT 00 00` | Set target temperature `TT` (signed byte, °C; the two `00` bytes are the unused second zone and the unit, °C) |
| `04` | `00` / `01` / `02` | Battery protection low / medium / high |
| `05` | `03` / `04` | Cooling mode MAX / ECO (older firmware: `00` / `01`, i.e. `05 00` and `05 01`) |

On older firmware, which the cooler reveals through the `00` / `01` mode values in its status, the app first sends `05 00` (switch to MAX) before a temperature change while the cooler is in ECO.

The device address is taken from the advertised name: the 12 hex digits after `SZ_SNM`. iOS does not reveal Bluetooth addresses, so the app relies on this. It held on the one T3-01 tried so far, and the diagnostics page can check it on yours with a harmless mode command.

**Worked example.** For `SZ_SNM0A1B2C3D4E5F` the address is `0A 1B 2C 3D 4E 5F`. Setting the mode to MAX (`05 03`) XORs each address byte with `05`, giving `0F 1E 29 38 4B 5A`. The payload is 8 bytes, and the checksum is `68 + 08 + 05 + 03 + 0F + 1E + 29 + 38 + 4B + 5A = 0x1AB`, so `AB`:

```
68 08 05 03 0F 1E 29 38 4B 5A AB 16
```

## Building from source

You need a Mac with **Xcode 26**, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an iPhone on **iOS 26** or later.

1. Clone the repository.
2. Create `Config/Local.xcconfig` (git ignores it) with your own team ID and, if the default is taken, your own bundle ID prefix:

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   PTARMIGAN_BUNDLE_PREFIX = com.example.ptarmigan
   ```

3. Generate the Xcode project from `project.yml`: `brew install xcodegen`, then `xcodegen generate`.
4. Open `Ptarmigan.xcodeproj` and run the `Ptarmigan` scheme on your iPhone.

See [docs/building.md](docs/building.md) for the details. The repository holds no team ID; the default bundle ID prefix can be overridden in `Config/Local.xcconfig`.

## Testing

The protocol, alert and Bluetooth logic lives in the Swift package `FridgeKit`, with its own tests:

```sh
cd FridgeKit
swift test
```

All FridgeKit tests, including the Bluetooth connection logic (which runs against a fake central), also run on Linux: `scripts/docker-test.sh` runs them in a container. Only the CoreBluetooth adapter is Apple-only. The app's own tests run with `xcodebuild test` on the `Ptarmigan` scheme against an iPhone simulator, without Bluetooth.

CI runs the protocol tests on Linux, and the Bluetooth tests and the rest of the package on macOS, plus an iOS build and the app tests, on every pull request.

## Roadmap

- [x] Frame codec, status parsing and commands
- [x] Bluetooth connection, automatic reconnect and confirmed commands
- [x] Connect screen and main screen
- [x] Alerts and settings
- [x] Diagnostics and the on-device control test
- [x] Widget and Live Activity
- [x] English translation
- [x] Support for several coolers in one app
- [x] Real screenshots in this README
- [ ] Exercise the diagnostics log export on a real cooler

## Brand

The logo, a rock ptarmigan in winter plumage with a thin black eye line and a small frost-blue comb, and the app icons (light, dark and tinted) are in [`assets/brand`](assets/brand). The wordmark is set in Space Grotesk (SIL Open Font License). The artwork is covered by the same licence as the code.

<p>
  <img src="assets/brand/app-icon-dark-1024.png" alt="Dark app icon" width="96">
  &nbsp;
  <img src="assets/brand/app-icon-light-1024.png" alt="Light app icon" width="96">
  &nbsp;
  <img src="assets/brand/app-icon-tinted-1024.png" alt="Tinted app icon" width="96">
</p>

## Licence

Polar Ptarmigan is **source available, not open source**. It is published under the [PolyForm Strict License 1.0.0](LICENSE).

Required Notice: Copyright 2026 Opland Tech & Nettverk

In plain words:

- You **may** read the code, and build and run the app for your own personal, non-commercial use.
- You **may not** redistribute it, publish modified versions or work based on it, or use it commercially.

The [LICENSE](LICENSE) text is what applies; this summary is only a guide.

## Issues and contributions

Issues are welcome: bug reports, questions and observations from other cooler versions all help. Please leave out your cooler's serial number and Bluetooth name, or replace them with placeholders; the diagnostics log masks the address by default for the same reason.

Pull requests are not accepted.

## Disclaimer

Polar Ptarmigan is an independent project. It is not affiliated with, endorsed by or connected to any car manufacturer, any cooler manufacturer or the makers of any official cooler app. All product names and trademarks belong to their respective holders. Use the app at your own risk.
