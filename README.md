# Wattchdog ⚡️👀🐕

A macOS menu bar app that shows how much power your Mac is drawing and which apps are using it.

<p align="center">
  <img src="docs/images/panel.gif" width="520" alt="The Wattchdog panel open below its menu bar reading: system power with a sparkline, CPU and memory graphs, battery and accessory levels, then the 10 apps drawing the most power with their busiest processes">
</p>

- **Menu bar:** live system power in watts.
- **Panel:** a sparkline of system power and the SoC share, CPU load and memory pressure graphs (like
  the ones in Activity Monitor), battery detail (time left, temperature, health, cycles, energy used
  this session) and Bluetooth accessory batteries. Below that are the 10 apps drawing the most power,
  with a sparkline each and a breakdown into their busiest processes.
- **Steady ranking:** app and process watts are ~1-minute moving averages, weighted by time so every
  sample rate smooths the same. A new app joins the top 10 only once it beats #10 by 15% or 0.05 W,
  whichever is larger,
  so apps at the cutoff don't swap places every sample. Sparklines still show the raw readings.
- **Widget:** small, medium and large desktop or Notification Center widgets with the same view.
- **CLI:** `wattchdog probe` samples every data source once and prints the rates.

<p align="center">
  <img src="docs/images/widgets.png" width="766" alt="Large, medium and small Wattchdog widgets showing the same power readings">
</p>

Wattchdog reads per-app energy from the kernel's coalition accounting, and SoC power from IOReport,
the battery gauge and the SMC. It does not need root.

## Requirements

- macOS 26 or later
- Apple silicon (developed and tested on an M4 Pro)

## Install

Download `Wattchdog.zip` from the [latest release](../../releases/latest), unzip it, and move
`Wattchdog.app` to `/Applications` or `~/Applications`.

Release builds are ad-hoc signed and **not notarized**, so macOS blocks the first launch. To allow it,
do one of the following:

- Open `Wattchdog.app` once, dismiss the warning, then go to **System Settings → Privacy & Security** and
  click **Open Anyway**.
- Or remove the download quarantine flag:

  ```sh
  xattr -dr com.apple.quarantine /Applications/Wattchdog.app
  ```

Do this only for a copy you downloaded from this repository's Releases page.

## Build from source

Requires Xcode (built with Xcode 27.1) and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is
generated, not checked in.

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project Wattchdog.xcodeproj -scheme Wattchdog -configuration Release \
  -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Release/Wattchdog.app
```

Run the CLI and the tests from the core package:

```sh
cd Packages/WattchdogCore
swift run wattchdog probe --seconds 5 --top 12
swift test
```

## Privacy

Everything stays on your Mac. Wattchdog makes no network connections.

- To name the processes inside each app, it reads executable paths, and the command lines of your own
  processes. It shows only a short name, such as a script or module name. Inline code
  (`python -c`, `node -e` and similar) shows as `(inline)`. Apart from one plain word after
  `python -m module` (as in `http.server 8000`), arguments are never shown.
- It writes the current snapshot to `~/Library/Application Support/Wattchdog/snapshot.json` so the
  widget can read it. The snapshot holds app and process names with their power figures, battery
  details and the names of your Bluetooth accessories.
- It asks for notification permission at launch. Alerts are not implemented yet.

## Why it isn't sandboxed

Reading other processes' energy use isn't possible from the App Sandbox, so the app runs unsandboxed.
The widget is sandboxed and can read only Wattchdog's own folder in Application Support.

## License

[MIT](LICENSE)
