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
