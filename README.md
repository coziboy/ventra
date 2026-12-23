# Ventra

[![CI](https://github.com/coziboy/ventra/actions/workflows/ci.yml/badge.svg)](https://github.com/coziboy/ventra/actions/workflows/ci.yml)

A macOS menu-bar app that shows your Mac's fans and lets you control them:

- **Auto**: the firmware picks the speed (macOS default).
- **Manual**: hold a fixed rpm, set with a slider or a number field.
- **Temp curve**: follow the chip temperature: minimum speed at or below a low
  temperature, maximum at or above a high one, linear in between. The
  temperature is the hottest CPU/GPU sensor, averaged over ~8 s; the fan
  speeds up at once and slows down gradually.

<table>
  <tr>
    <th>Auto</th>
    <th>Manual</th>
    <th>Temp curve</th>
  </tr>
  <tr valign="top">
    <td><img src="docs/screenshot-auto.png" width="260" alt="Ventra in Auto mode: one fan at 1,272 rpm, chip at 57 °C"></td>
    <td><img src="docs/screenshot-manual.png" width="260" alt="Ventra in Manual mode: slider and number field set to 1700 rpm"></td>
    <td><img src="docs/screenshot-curve.png" width="260" alt="Ventra in Temp curve mode: minimum speed at or below 60 °C, maximum at or above 90 °C, following 59 °C"></td>
  </tr>
</table>

Fans go back to **Auto** when you quit Ventra, when it crashes, and when the
helper is uninstalled. Ventra remembers your settings and applies them again
the next time it opens.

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

Use the CLI inside the app (`/Applications/Ventra.app/Contents/Helpers/ventra-cli`)
or build it with `swift build` in `Packages/VentraCore`, then:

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

### Download

1. Download `Ventra-<version>.zip` from the
   [latest release](../../releases/latest) and unzip it.
2. Move **Ventra.app** to **Applications**.
3. Open it. Ventra is not signed with an Apple Developer ID or notarized
   (that needs a paid Apple account), so macOS blocks it the first time with
   *"Apple could not verify Ventra is free of malware"*. Allow it once, either way:

   **System Settings** (macOS 15 and later; right-click → Open no longer works there)
   1. Click **Done** in the warning.
   2. Open **System Settings → Privacy & Security** and scroll to **Security**.
   3. Next to *"Ventra" was blocked to protect your Mac*, click **Open Anyway**,
      then confirm with your password or Touch ID.

   On macOS 14 you can instead right-click Ventra.app → **Open** → **Open**.

   **Terminal** (any version): remove the download quarantine flag, then open it normally.
   ```sh
   xattr -dr com.apple.quarantine /Applications/Ventra.app
   ```

macOS remembers the choice; later launches open normally. The CLI ships
inside the app: `/Applications/Ventra.app/Contents/Helpers/ventra-cli`.

Why trust it? The source is all here, and every release is built from a
tagged commit by the [Release workflow](.github/workflows/release.yml), which
prints the zip's SHA-256 in the release notes. Or build it yourself:

### Build from source

```sh
brew install xcodegen
xcodegen generate
xcodebuild -scheme Ventra -configuration Release -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Release/Ventra.app
```

A build you make yourself is not quarantined, so it opens without the steps above.

### Set up

Click the fan icon in the menu bar, then **Install helper** (one admin
password prompt). Reading needs no root, but writing to the SMC does: the
helper is a small LaunchDaemon that only offers "set fan N to rpm" (clamped to
the fan's range) and "set fan N to auto".

Tick **Start at login** to open Ventra automatically after you boot and log in.
Move the app to **Applications** first, so macOS registers the right copy. If
macOS asks for approval, allow Ventra in **System Settings → General → Login
Items**.

Ventra remembers each fan's mode, its manual speed and the temperature curve,
and applies them again the next time it opens.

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
