# Ventra

A macOS menu-bar app that shows your Mac's fans and lets you control them:

- **Auto**: the firmware picks the speed (macOS default).
- **Manual**: hold a fixed rpm, set with a slider or a number field.
- **Temp curve**: follow the chip temperature: minimum speed at or below a low
  temperature, maximum at or above a high one, linear in between. The
  temperature is the hottest CPU/GPU sensor, averaged over ~8 s; the fan
  speeds up at once and slows down gradually.

Fans go back to **Auto** when you quit Ventra, when it crashes, and when the
helper is uninstalled.

## Compatibility

> ⚠️ **Tested on one machine only.** Ventra writes to the SMC (System
> Management Controller) directly, and other Apple Silicon Macs may use
> different keys. Check yours first (see below).

| Mac | Model ID | Chip | macOS | Read | Manual | Temp curve | Notes |
|---|---|---|---|---|---|---|---|
| MacBook Pro 13" (2022) | Mac14,7 | M2 | 27.2.1 | ✅ | ✅ | ✅ | Mode key `F0Md`, no `Ftst`; a mode write reads back after ~200 ms |

**Untested:** M1, M3, M4, M5, Mac mini, Mac Studio, Intel Macs.

- Code paths exist for the lowercase `F0md` mode key (reported on M5) and the
  `Ftst` unlock (reported on M3/M4), but neither has run on real hardware.
- Temperature sensors are found by name (`Tp*`, `Te*`, `Tg*`). If your chip
  names them differently, the header shows "Chip –" and the temp curve does
  nothing; Manual still works.
- Fanless Macs (most MacBook Airs) show "0 fans detected".

On a Mac that is not in the table, the app shows a "Not yet tested on this Mac" notice.

### Check your Mac

Build the CLI (`swift build` in `Packages/VentraCore`, see below), then:

```sh
ventra-cli list                 # fans, speeds and mode (no root)
ventra-cli temp                 # chip temperature and sensor count (no root)
sudo ventra-cli probe 0 4000    # step-by-step write test; restores auto at the end
sudo ventra-cli auto-all        # if anything is left in manual
```

Then open a [compatibility report](../../issues/new?template=compatibility.yml)
with the output, so the table can grow.

## Is it safe?

Use at your own risk. In manual mode a target **below** what the load needs
makes the chip slow itself down (throttle): slower, but not dangerous, because
the SoC protects itself. A target **above** auto only adds noise. Ventra
returns every fan to Auto when it quits or crashes; `sudo ventra-cli
auto-all` does it by hand.

## Install

Requires macOS 14 or later.

```sh
brew install xcodegen
xcodegen generate
xcodebuild -scheme Ventra -configuration Release -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Release/Ventra.app
```

The app is ad-hoc signed and **not notarized**. If you copy a build to another
Mac, Gatekeeper blocks it: right-click the app and choose **Open**, or run
`xattr -dr com.apple.quarantine Ventra.app`.

Click the fan icon in the menu bar, then **Install helper** (one admin
password prompt). Reading needs no root, but writing to the SMC does: the
helper is a small LaunchDaemon that only offers "set fan N to rpm" (clamped to
the fan's range) and "set fan N to auto".

Uninstall the helper with `sudo scripts/uninstall-helper.sh`; stopping it puts
every fan back to auto. Its log is `/var/log/dev.andreas.ventra.helper.log`.

## Layout

| Path | What |
|---|---|
| `Packages/VentraCore` | SMC access, fan control, temperature curve, CLI (`swift test` runs the unit tests) |
| `Helper/` | Root LaunchDaemon (XPC: `setTarget`, `setAuto`) |
| `App/` | Menu-bar app (SwiftUI) |
| `scripts/uninstall-helper.sh` | Removes the helper |

## Adding a Mac to the table

1. Confirm `list`, `temp` and `probe` work, and that Manual and Temp curve work in the app.
2. Add a row to the Compatibility table, with anything chip-specific in Notes.
3. Add the model ID to `TestedHardware.models` in
   `Packages/VentraCore/Sources/VentraCore/TestedHardware.swift`.

## License

[MIT](LICENSE)
