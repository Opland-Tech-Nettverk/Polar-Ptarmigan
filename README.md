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

> **Status:** in development. Nothing is released yet, and the features below describe what the first version is planned to do.

## What it will do

- **See the cooler at a glance.** Current temperature, target temperature and whether the box is cooling down, holding or above target.
- **Set the temperature** from −22 °C to +10 °C with − / + or one tap on a preset (Drinks 6 °C, Chill 2 °C, Freeze −18 °C; presets are editable).
- **Switch cooling mode** between ECO (quieter, uses less power) and MAX (cools fastest).
- **Choose battery protection** (Low, Medium or High) so the box switches off before the car battery runs too low.
- **Connect automatically.** Pick your cooler once; the app reconnects on its own, also in the background.
- **Keep more than one cooler.** Give each a name of your choice. The app connects to whichever one is nearby (the one you used last if several are), you can switch by tapping the name on the main screen, and alerts, the widget and the Live Activity follow the cooler that is connected.
- **Get useful alerts, not noise:** too warm (3 °C above target for 10 minutes), target reached, and connection lost while the box was cooling. Each can be turned off.
- **Lock Screen widget and Live Activity** with the current temperature and, when it is trustworthy, an estimate of the time left to reach the target.
- **Confirm every change.** A command only counts once the cooler reports the new value; otherwise the app retries once and then tells you.
- **Diagnostics.** A hidden page shows the raw frames with timestamps, so new box versions can be checked safely.
- **Private by design.** No network access, no analytics and no third-party libraries.

The interface is written in Norwegian Bokmål first, using a String Catalog so more languages can follow.

## Design mock-ups

These are design mock-ups, not screenshots of the running app. They will be replaced with real screenshots once the app runs on a device.

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/images/connect.png" alt="Find your cooler: scanning, a cooler found nearby, and a hint about single connections" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/main.png" alt="Main screen: current 1 °C, target 2 °C, presets, ECO / MAX and battery protection" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/settings.png" alt="Settings: alerts, presets and cooler details" width="200"></td>
    <td align="center" width="25%"><img src="docs/images/lockscreen.png" alt="Lock Screen widget, Live Activity and a too-warm alert" width="200"></td>
  </tr>
  <tr>
    <td align="center"><sub><b>Find your cooler</b><br>First run only</sub></td>
    <td align="center"><sub><b>Main screen</b><br>Temperature, presets, mode, protection</sub></td>
    <td align="center"><sub><b>Settings</b><br>Alerts, presets, cooler info</sub></td>
    <td align="center"><sub><b>Lock Screen</b><br>Widget, Live Activity, alert</sub></td>
  </tr>
</table>

## Supported coolers

| Cooler | Support |
|---|---|
| T3-01, 20 L compressor cooler advertising as `SZ_SNM…` (protocol version 1, 13-byte status frame) | **Primary target.** Will be fully supported in the first version. |
| Other coolers in the same `SZ_SNM` family (other protocol versions) | **Experimental.** The app will recognise the protocol version, show what it can read and mark the box as experimental. |
| Coolers with other Bluetooth protocols | Not supported. |

What the T3-01 cannot do, and so neither will the app:

- **No remote power on or off.** Protocol version 1 has no power command; the box is switched on and off on the box itself.
- **No firmware updates.** The app will never update or touch the cooler's firmware.
- **One connection at a time.** The cooler accepts a single Bluetooth connection, so other apps connected to it must be closed first.

## Safety

The cooler's Bluetooth module also exposes a vendor service for firmware updates. Writing the wrong bytes there could damage the box, so Polar Ptarmigan is built with hard limits:

- It only ever writes to the single command characteristic of the cooler service.
- It only ever sends three commands: **set temperature** (`03`), **battery protection** (`04`) and **cooling mode** (`05`). Every other command byte is refused before it reaches Bluetooth.
- It never reads from or writes to the module's firmware service.
- Control stays off until a first command has been confirmed by a status change. If the cooler does not respond as expected, the app stays read-only.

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
| 4 | Current temperature, signed byte, °C |
| 6 | Battery protection: `0` = low, `1` = medium, `2` = high |
| 7 | Target temperature, signed byte, °C |
| 9 | Unit: `0` = °C |
| 10 | Cooling mode: `3` = MAX, `4` = ECO |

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
| `05` | `03` / `04` | Cooling mode MAX / ECO |

The device address is taken from the advertised name: the 12 hex digits after `SZ_SNM`. iOS does not reveal Bluetooth addresses, so this is the working assumption until it is confirmed on hardware; the app's diagnostics will check it with a first, harmless mode command.

**Worked example.** For `SZ_SNM0A1B2C3D4E5F` the address is `0A 1B 2C 3D 4E 5F`. Setting the mode to MAX (`05 03`) XORs each address byte with `05`, giving `0F 1E 29 38 4B 5A`. The payload is 8 bytes, and the checksum is `68 + 08 + 05 + 03 + 0F + 1E + 29 + 38 + 4B + 5A = 0x1AB`, so `AB`:

```
68 08 05 03 0F 1E 29 38 4B 5A AB 16
```

## Building from source

You need a Mac with **Xcode 26** and an iPhone on **iOS 26** or later (Bluetooth does not work in the Simulator).

1. Clone the repository.
2. Put your development team in `Config/Local.xcconfig` (git ignores it).
3. Generate the Xcode project from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`, then `xcodegen generate`.
4. Open `Ptarmigan.xcodeproj` and run the `Ptarmigan` scheme on your iPhone.

See [docs/building.md](docs/building.md) for the details, including how to use your own bundle ID prefix.

The protocol and Bluetooth code lives in the Swift package `FridgeKit`. Its tests run on macOS or Linux:

```sh
cd FridgeKit
swift test
```

## Roadmap

- [x] Frame codec and reassembly
- [x] Status parsing and protocol versions
- [x] Commands and device address
- [ ] Bluetooth connection, automatic reconnect and confirmed commands
- [ ] App shell and the "find your cooler" screen *(in progress)*
- [ ] Main screen
- [ ] Alerts and settings
- [ ] Diagnostics and the on-device control check
- [ ] Lock Screen widget and Live Activity
- [ ] Final polish, documentation and a test drive with a real cooler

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

In plain words:

- You **may** read the code, and build and run the app for your own personal, non-commercial use.
- You **may not** redistribute it, publish modified versions or work based on it, or use it commercially.

The [LICENSE](LICENSE) text is what applies; this summary is only a guide.

## Issues and contributions

Issues are welcome: bug reports, questions and observations from other cooler versions all help. Please leave out your cooler's serial number and Bluetooth name, or replace them with placeholders.

Pull requests are not accepted.

## Disclaimer

Polar Ptarmigan is an independent project. It is not affiliated with, endorsed by or connected to any car manufacturer, any cooler manufacturer or the makers of any official cooler app. All product names and trademarks belong to their respective holders. Use the app at your own risk.
