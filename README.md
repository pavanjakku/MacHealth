# Mac Health

Menu bar CPU, memory and temperature for macOS, built only with Apple's own frameworks. Same look as NetSpeed.

- Menu bar: `CPU12%  MEM63%  49°` (small labels, 13 pt numbers), updated every 2 seconds
- Click: CPU (user/system), memory used of total, swap, temperature (hottest + average) and macOS thermal state
- **Show in Menu Bar** switches for CPU, Memory, Temperature; if all are off, a small gauge icon stays so the menu is reachable
- **Turn Off Mac Health** in its menu. Turn it back on from **NetSpeed's menu → Mac Health**, or `./enable.sh`
- Runs as a background service (LaunchAgent): starts at login, restarts if it crashes, stays off if you turn it off

Temperature comes from the M4's CPU die sensors through an undocumented Apple interface (IOHIDEventSystem). If a macOS update removes it, Mac Health shows the thermal state (Normal / Warm / Hot / Critical) instead.

Memory "used" is counted like Activity Monitor: app memory + wired + compressed (not file cache).

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
```

Installed copy: `~/Library/Application Support/MacHealth/MacHealth.app`
Service: `~/Library/LaunchAgents/local.machealth.menubar.plist`
