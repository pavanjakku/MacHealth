# Mac Health

Menu bar CPU, memory and temperature warnings for macOS, built only with Apple's own frameworks. Same look as NetSpeed.

- **Hidden normally.** Appears in the menu bar only while something runs high, showing just that reading (e.g. `CPU95%` or `91°`), then goes away when it's back to normal
- Shows when (readings every 2 s, must last a few seconds so short spikes are ignored):
  - **CPU** above 80% for 30 s (ignores app launches and short bursts); hides after 6 s below 60%
  - **Memory** when macOS reports memory pressure (or 90%+ used) for 4 s; hides after 6 s calm
  - **Temperature** at 76°C+ on the hottest CPU core, or macOS says the Mac is Hot, for 6 s; hides after 10 s below 72°C
- **Flashes** (fades in and out) for 10 s when it appears or when another reading becomes high; keeps flashing only while macOS says memory is critical or the Mac is hot
- Click it (while showing): all three readings (the high one in red), the **top 3 apps** using CPU and memory (helper and web-page processes grouped under their app, like Activity Monitor), plus **Appear When High** switches for each
- **Turn Off Mac Health** in its menu. Turn it back on from **NetSpeed's menu → Mac Health Alerts**, or `./enable.sh`
- Runs as a background service (LaunchAgent): starts at login, restarts if it crashes, stays off if you turn it off
- Levels can be changed without rebuilding: `defaults write local.machealth.menubar tempHigh -float 90` (keys: cpuHigh, cpuCalm, tempHigh, tempCalm, memUsedHigh, memUsedCalm); `defaults delete …` restores the default. `MacHealth --test-trigger` prints how the CPU rule reacts

Temperature comes from the M4's CPU die sensors through an undocumented Apple interface (IOHIDEventSystem). If a macOS update removes it, Mac Health shows the thermal state (Normal / Warm / Hot / Critical) instead.

After sleep it reconnects to the temperature sensors and starts the CPU count fresh, so one long gap can't cause a false alert. Numbers are padded so the item keeps the same width as they change.

Memory "used" is counted like Activity Monitor: app memory + wired + compressed (not file cache).

## At a glance

- **What it is:** a menu bar warning that appears only when your Mac is struggling (CPU, memory or temperature) and disappears when it's fine again.
- **Calm:** short spikes are ignored; each reading must stay high for a while before it shows.
- **Click it** for the current CPU, memory and temperature, and switches for what to watch.
- **Intel Macs:** the temperature sensors it reads exist only on Apple chips, so on Intel it shows macOS's own Normal / Warm / Hot reading instead of degrees.
- Built only with Apple's frameworks, one source file, same look as NetSpeed.

## Requirements

- A Mac with **macOS 26 Tahoe or later**: Apple chip (M1 and newer) or Intel. One universal app runs on both.
- Apple's free **Command Line Tools**, to build it (no full Xcode needed). Check with `xcode-select -p`; if that prints an error, install them with `xcode-select --install` and click Install.
- Nothing else: no Homebrew, no third-party code. Everything is built from the source in this repository on your own Mac.

## Install, step by step

1. Open **Terminal** (Applications → Utilities → Terminal).
2. Make sure the Command Line Tools are there (see Requirements):
   ```bash
   xcode-select -p || xcode-select --install
   ```
3. Download this project:
   ```bash
   git clone https://github.com/pavanjakku/MacHealth.git
   cd MacHealth
   ```
   (No git? On this repository's GitHub page click **Code → Download ZIP**, double-click the zip, then `cd` into the unzipped folder.)
4. Build and install it:
   ```bash
   ./build.sh
   ```
   This compiles `main.swift` for Apple chips and Intel, copies the app to `~/Library/Application Support/MacHealth.noindex/`, and installs a background service (`~/Library/LaunchAgents/local.machealth.menubar.plist`) that starts it now and at every login, and restarts it if it ever quits. It ends with `Installed and started local.machealth.menubar`.
5. Nothing appears yet, on purpose: Mac Health only shows in the menu bar while the CPU, memory or temperature runs high, then hides again.

That's it. There is no Dock icon and nothing in Applications or Launchpad: it runs like a built-in part of macOS.

### Turn it off or on (nothing deleted)

```bash
./disable.sh   # off now and at login
./enable.sh    # back on
```

### Update to a newer version

```bash
cd MacHealth
git pull
./build.sh
```

### Remove it

```bash
./uninstall.sh
```

---

**Everything below is the full detail: how each part behaves, why, and how it was tested.**

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
```

Installed copy: `~/Library/Application Support/MacHealth.noindex/MacHealth.app` (`.noindex` keeps it out of Spotlight, like a system component)
Service: `~/Library/LaunchAgents/local.machealth.menubar.plist`

## Signing

Built with the self-signed **Claude Projects Code Signing** certificate (login keychain), so the app's identity stays the same across rebuilds and macOS keeps its permissions. Without the certificate, `build.sh` falls back to ad-hoc signing.

## Every Mac

One universal app for Apple chips and Intel, macOS 26 Tahoe or later (`build.sh` builds both and joins them with `lipo`; `MIN` there must match `LSMinimumSystemVersion` in Info.plist). On Intel Macs the temperature sensors it reads are not there, so it shows macOS's own Normal / Warm / Hot reading instead of degrees.
