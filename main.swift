// MacHealth — menu bar CPU, memory and temperature, built only with Apple frameworks.
// Same look as NetSpeed: 13 pt numbers with small 9 pt labels, e.g. "CPU12%  MEM63%  49°".

import Cocoa
import Darwin

// MARK: - CPU

struct CPUTicks { var user: UInt64 = 0, system: UInt64 = 0, idle: UInt64 = 0, nice: UInt64 = 0 }

func readCPUTicks() -> CPUTicks? {
    var count: natural_t = 0
    var info: processor_info_array_t?
    var infoCount: mach_msg_type_number_t = 0
    guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                              &count, &info, &infoCount) == KERN_SUCCESS, let info else { return nil }
    defer {
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                      vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
    }
    var t = CPUTicks()
    for cpu in 0..<Int(count) {
        let base = cpu * Int(CPU_STATE_MAX)
        t.user += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
        t.system += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
        t.idle += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
        t.nice += UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
    }
    return t
}

// MARK: - Memory

struct MemoryInfo { var used: Double; var total: Double; var swapUsed: Double }

/// "Used" the way Activity Monitor counts it: app memory + wired + compressed.
func readMemory() -> MemoryInfo? {
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    let page = Double(vm_kernel_page_size)
    let appPages = Double(stats.internal_page_count) - Double(stats.purgeable_count)
    let used = (appPages + Double(stats.wire_count) + Double(stats.compressor_page_count)) * page

    var swap = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    sysctlbyname("vm.swapusage", &swap, &size, nil, 0)

    return MemoryInfo(used: used, total: Double(ProcessInfo.processInfo.physicalMemory),
                      swapUsed: Double(swap.xsu_used))
}

// MARK: - Temperature (Apple silicon sensors)

/// Reads the CPU die sensors ("tdie") through IOHIDEventSystem. This interface is not
/// documented by Apple, so it's loaded at runtime; if it ever disappears, readTemps() returns nil
/// and the app falls back to macOS's thermal state (Normal / Warm / Hot / Critical).
final class TemperatureReader {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopySvcFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    private let kTemperatureEvent: Int64 = 15
    private var sensors: [AnyObject] = []
    private var copyEvent: CopyEventFn?
    private var getFloat: GetFloatFn?
    private var client: AnyObject?

    init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let c = dlsym(h, "IOHIDEventSystemClientCreate"),
              let m = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let s = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let p = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let e = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let f = dlsym(h, "IOHIDEventGetFloatValue") else { return }
        let create = unsafeBitCast(c, to: CreateFn.self)
        let setMatch = unsafeBitCast(m, to: SetMatchFn.self)
        let copySvc = unsafeBitCast(s, to: CopySvcFn.self)
        let copyProp = unsafeBitCast(p, to: CopyPropFn.self)
        copyEvent = unsafeBitCast(e, to: CopyEventFn.self)
        getFloat = unsafeBitCast(f, to: GetFloatFn.self)

        guard let cl = create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        client = cl
        _ = setMatch(cl, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let all = (copySvc(cl)?.takeRetainedValue() as? [AnyObject]) ?? []
        sensors = all.filter {
            let name = (copyProp($0, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            return name.contains("tdie")       // CPU die sensors
        }
    }

    /// (average, hottest) in °C, or nil if sensors can't be read.
    func readTemps() -> (avg: Double, max: Double)? {
        guard let copyEvent, let getFloat, !sensors.isEmpty else { return nil }
        let field = Int32(kTemperatureEvent << 16)
        let values = sensors.compactMap { s -> Double? in
            guard let ev = copyEvent(s, kTemperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let v = getFloat(ev, field)
            return (v > 0 && v < 130) ? v : nil          // drop unused/bogus sensors
        }
        guard !values.isEmpty else { return nil }
        return (values.reduce(0, +) / Double(values.count), values.max()!)
    }
}

func thermalStateText() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "Normal"
    case .fair: return "Warm"
    case .serious: return "Hot"
    case .critical: return "Critical"
    @unknown default: return "Unknown"
    }
}

func gb(_ bytes: Double) -> String {
    let v = bytes / 1_073_741_824
    return v < 9.95 ? String(format: "%.1f", v) : String(format: "%.0f", v)
}

// MARK: - Memory pressure

/// macOS's own memory pressure: 1 = normal, 2 = warning, 4 = critical.
func readMemoryPressure() -> Int32 {
    var level: Int32 = 1
    var size = MemoryLayout<Int32>.size
    sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
    return level
}

// MARK: - Alert rules

/// Turns a raw "is it high?" check into a steady on/off signal: it must be high for `onAfter`
/// readings in a row to switch on, and calm for `offAfter` readings to switch off. That stops
/// the menu bar item flickering on short spikes.
struct Trigger {
    let onAfter: Int
    let offAfter: Int
    private(set) var isOn = false
    private var streak = 0

    init(onAfter: Int, offAfter: Int) { self.onAfter = onAfter; self.offAfter = offAfter }

    mutating func update(high: Bool, calm: Bool) {
        if isOn {
            streak = calm ? streak + 1 : 0
            if streak >= offAfter { isOn = false; streak = 0 }
        } else {
            streak = high ? streak + 1 : 0
            if streak >= onAfter { isOn = true; streak = 0 }
        }
    }

    mutating func reset() { isOn = false; streak = 0 }
}

// Warning levels (readings every 2 s). Defaults below; each can be changed without rebuilding, e.g.
//   defaults write local.machealth.menubar tempHigh -float 90
// and removed again with `defaults delete local.machealth.menubar tempHigh`.
enum Limits {
    private static func value(_ key: String, _ fallback: Double) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? fallback
    }
    static var cpuHigh: Double { value("cpuHigh", 80) }          // %
    static var cpuCalm: Double { value("cpuCalm", 60) }
    static var tempHigh: Double { value("tempHigh", 76) }        // °C, hottest CPU core
    static var tempCalm: Double { value("tempCalm", 72) }
    static var memUsedHigh: Double { value("memUsedHigh", 90) }  // %, backup to macOS memory pressure
    static var memUsedCalm: Double { value("memUsedCalm", 85) }
}

// MARK: - Top apps (what's using the CPU / memory)

struct AppUsage { let name: String; var cpu: Double; var mem: Double }

/// Real app name for a process; helper processes are folded into their app
/// ("Brave Browser Helper (Renderer)" → "Brave Browser").
/// The app macOS holds responsible for a process (e.g. Safari for its web-page processes).
/// Undocumented but stable libSystem call, loaded at runtime; falls back to the process itself.
private let responsibleFor: (@convention(c) (Int32) -> Int32)? = {
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
    else { return nil }
    return unsafeBitCast(f, to: (@convention(c) (Int32) -> Int32).self)
}()

func appName(pid: Int32) -> String {
    if pid == 0 { return "macOS kernel" }
    if let responsibleFor {
        let owner = responsibleFor(pid)
        if owner > 0 && owner != pid { return processName(pid: owner) }
    }
    return processName(pid: pid)
}

func processName(pid: Int32) -> String {
    var buf = [CChar](repeating: 0, count: 4096)
    if proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 {
        let path = String(cString: buf)
        if let r = path.range(of: ".app/") {
            return (String(path[..<r.lowerBound]) as NSString).lastPathComponent
        }
        return (path as NSString).lastPathComponent
    }
    var name = [CChar](repeating: 0, count: 256)
    proc_name(pid, &name, UInt32(name.count))
    let n = String(cString: name)
    return n.isEmpty ? "pid \(pid)" : n
}

/// "629M" / "5056K+" / "1.2G" → bytes.
func parseTopMemory(_ raw: String) -> Double {
    let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
    guard let unit = t.last, let v = Double(t.dropLast()) else { return Double(t) ?? 0 }
    switch unit {
    case "K": return v * 1024
    case "M": return v * 1_048_576
    case "G": return v * 1_073_741_824
    case "T": return v * 1_099_511_627_776
    default: return Double(t) ?? 0
    }
}

/// Top 3 apps by CPU or by memory, using macOS's `top` (accurate CPU needs two samples 1 s apart).
func topApps(byCPU: Bool) -> [AppUsage] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
    p.arguments = byCPU
        ? ["-l", "2", "-s", "1", "-n", "60", "-o", "cpu", "-stats", "pid,cpu,mem"]
        : ["-l", "1", "-n", "60", "-o", "mem", "-stats", "pid,cpu,mem"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let lines = (String(data: data, encoding: .utf8) ?? "").components(separatedBy: "\n")

    // Use the last sample (after the last "PID" header).
    guard let header = lines.lastIndex(where: { $0.hasPrefix("PID") }) else { return [] }
    var byApp: [String: AppUsage] = [:]
    for line in lines[(header + 1)...] {
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        guard f.count >= 3, let pid = Int32(f[0]), pid != p.processIdentifier,
              let cpu = Double(f[1]) else { continue }
        let name = appName(pid: pid)
        var u = byApp[name] ?? AppUsage(name: name, cpu: 0, mem: 0)
        u.cpu += cpu
        u.mem += parseTopMemory(String(f[2]))
        byApp[name] = u
    }
    let sorted = byApp.values.sorted { byCPU ? $0.cpu > $1.cpu : $0.mem > $1.mem }
    return Array(sorted.prefix(3))
}

func memoryText(_ bytes: Double) -> String {
    bytes >= 1_073_741_824 ? "\(gb(bytes)) GB" : String(format: "%.0f MB", bytes / 1_048_576)
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var temps = TemperatureReader()
    private var tempMisses = 0
    private var lastTicks: CPUTicks?

    private var cpuPercent = 0.0, cpuUser = 0.0, cpuSystem = 0.0
    private var memory: MemoryInfo?
    private var pressure: Int32 = 1
    private var temp: (avg: Double, max: Double)?

    // CPU: 30 s above 80% to show (ignores app launches, indexing bursts), 6 s below 60% to hide.
    private var cpuTrigger = Trigger(onAfter: 15, offAfter: 3)
    // Memory: macOS pressure warning (or 90% used) for 4 s to show, 6 s calm to hide.
    private var memTrigger = Trigger(onAfter: 2, offAfter: 3)
    // Temperature: 6 s at 76°C+ (or macOS says Hot) to show, 10 s below 72°C to hide.
    private var tempTrigger = Trigger(onAfter: 3, offAfter: 5)

    private let menu = NSMenu()
    private var cpuItem: NSMenuItem!, memItem: NSMenuItem!, tempItem: NSMenuItem!
    private var watchCPUItem: NSMenuItem!, watchMemItem: NSMenuItem!, watchTempItem: NSMenuItem!
    private var isMenuOpen = false

    private var cpuAppItems: [NSMenuItem] = [], memAppItems: [NSMenuItem] = []
    private var topCPU: [AppUsage] = [], topMem: [AppUsage] = []
    private var isFetching = false
    private var lastFetch = Date.distantPast

    private var shownReadings: Set<String> = []
    private var flashUntil = Date.distantPast
    private var flashTimer: Timer?
    private var flashDim = false

    private let barFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private let labelFont = NSFont.systemFont(ofSize: 9, weight: .medium)
    private let defaults = UserDefaults.standard

    private var watchCPU: Bool { defaults.object(forKey: "watchCPU") as? Bool ?? true }
    private var watchMem: Bool { defaults.object(forKey: "watchMemory") as? Bool ?? true }
    private var watchTemp: Bool { defaults.object(forKey: "watchTemperature") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = false          // hidden until something runs high
        buildMenu()
        statusItem.menu = menu

        lastTicks = readCPUTicks()
        let timer = Timer(timeInterval: 2.0, target: self, selector: #selector(tick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    /// After sleep: reconnect to the temperature sensors and start the CPU count fresh,
    /// so one long gap can't produce a misleading reading.
    @objc private func didWake() {
        temps = TemperatureReader()
        lastTicks = readCPUTicks()
        cpuTrigger.reset(); memTrigger.reset(); tempTrigger.reset()
    }

    @objc private func tick() {
        if let now = readCPUTicks(), let prev = lastTicks {
            let user = Double(now.user &- prev.user) + Double(now.nice &- prev.nice)
            let system = Double(now.system &- prev.system)
            let idle = Double(now.idle &- prev.idle)
            let total = user + system + idle
            if total > 0 {
                cpuUser = user / total * 100
                cpuSystem = system / total * 100
                cpuPercent = cpuUser + cpuSystem
            }
            lastTicks = now
        }
        memory = readMemory()
        pressure = readMemoryPressure()
        temp = temps.readTemps()
        if temp == nil {
            tempMisses += 1
            if tempMisses % 15 == 0 { temps = TemperatureReader() }   // retry every ~30 s
        } else { tempMisses = 0 }

        updateTriggers()
        updateStatusItem()
        if isMenuOpen {
            if Date().timeIntervalSince(lastFetch) > 4 { fetchTopApps() }
            refreshMenu()
        }
    }

    /// Runs `top` in the background so the menu bar never stalls.
    private func fetchTopApps() {
        guard !isFetching else { return }
        isFetching = true
        DispatchQueue.global(qos: .utility).async {
            let cpu = topApps(byCPU: true)
            let mem = topApps(byCPU: false)
            DispatchQueue.main.async {
                self.topCPU = cpu
                self.topMem = mem
                self.isFetching = false
                self.lastFetch = Date()
                if self.isMenuOpen { self.refreshMenu() }
            }
        }
    }

    /// Serious = macOS itself says memory is critical or the Mac is hot: keep flashing.
    private var isSerious: Bool {
        (memTrigger.isOn && pressure >= 4) || (tempTrigger.isOn && thermalIsHot)
    }

    private var memUsedPercent: Double {
        guard let m = memory, m.total > 0 else { return 0 }
        return m.used / m.total * 100
    }

    private var thermalIsHot: Bool {
        let s = ProcessInfo.processInfo.thermalState
        return s == .serious || s == .critical
    }

    private func updateTriggers() {
        if watchCPU {
            cpuTrigger.update(high: cpuPercent >= Limits.cpuHigh, calm: cpuPercent < Limits.cpuCalm)
        } else { cpuTrigger.reset() }

        if watchMem {
            memTrigger.update(high: pressure >= 2 || memUsedPercent >= Limits.memUsedHigh,
                              calm: pressure < 2 && memUsedPercent < Limits.memUsedCalm)
        } else { memTrigger.reset() }

        if watchTemp {
            let hottest = temp?.max ?? 0
            tempTrigger.update(high: hottest >= Limits.tempHigh || thermalIsHot,
                               calm: hottest < Limits.tempCalm && !thermalIsHot)
        } else { tempTrigger.reset() }
    }

    // MARK: Menu bar item: only the readings that are high

    private func updateStatusItem() {
        let title = NSMutableAttributedString()
        func add(label: String?, value: String) {
            if title.length > 0 { title.append(NSAttributedString(string: "  ", attributes: [.font: barFont])) }
            if let label { title.append(NSAttributedString(string: label, attributes: [.font: labelFont])) }
            title.append(NSAttributedString(string: value, attributes: [.font: barFont]))
        }
        if cpuTrigger.isOn { add(label: "CPU", value: padded(cpuPercent) + "%") }
        if memTrigger.isOn { add(label: "MEM", value: padded(memUsedPercent) + "%") }
        if tempTrigger.isOn {
            if let t = temp { add(label: nil, value: String(format: "%.0f°", t.max)) }
            else { add(label: "TEMP", value: thermalStateText()) }
        }

        var shown: Set<String> = []
        if cpuTrigger.isOn { shown.insert("cpu") }
        if memTrigger.isOn { shown.insert("mem") }
        if tempTrigger.isOn { shown.insert("temp") }
        if !shown.subtracting(shownReadings).isEmpty {
            flashUntil = Date().addingTimeInterval(10)   // something new is high: flash for 10 s
            startFlashing()
            fetchTopApps()                                // have the culprits ready for the menu
        }
        shownReadings = shown

        if title.length > 0 {
            statusItem.button?.attributedTitle = title
            statusItem.isVisible = true
            if isSerious { startFlashing() }
        } else if !isMenuOpen {
            statusItem.isVisible = false      // all back to normal: go away
            stopFlashing()
        }
    }

    /// Whole number padded to 3 digits with figure spaces (same width as a digit), so the
    /// item keeps its width as numbers change.
    private func padded(_ v: Double) -> String {
        let n = String(format: "%.0f", min(max(v, 0), 999))
        return String(repeating: "\u{2007}", count: max(0, 3 - n.count)) + n
    }

    // MARK: Flashing (fades the item in and out; no colour change)

    private func startFlashing() {
        guard flashTimer == nil else { return }
        let t = Timer(timeInterval: 0.5, target: self, selector: #selector(flashStep),
                      userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        flashTimer = t
    }

    private func stopFlashing() {
        flashTimer?.invalidate()
        flashTimer = nil
        flashDim = false
        statusItem.button?.alphaValue = 1
    }

    @objc private func flashStep() {
        guard statusItem.isVisible, !isMenuOpen, Date() < flashUntil || isSerious else {
            stopFlashing()
            return
        }
        flashDim.toggle()
        statusItem.button?.alphaValue = flashDim ? 0.2 : 1
    }

    // MARK: Click menu (reachable while the item is showing)

    private func row() -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.isEnabled = true
        menu.addItem(item)
        return item
    }

    private func toggle(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func heading(_ text: String) {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(
            string: text, attributes: [.font: barFont, .foregroundColor: NSColor.secondaryLabelColor])
        menu.addItem(item)
    }

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        heading("Mac Health")
        cpuItem = row()
        cpuAppItems = (0..<3).map { _ in let r = row(); r.isHidden = true; return r }
        memItem = row()
        memAppItems = (0..<3).map { _ in let r = row(); r.isHidden = true; return r }
        tempItem = row()

        menu.addItem(.separator())
        heading("Appear When High")
        watchCPUItem = toggle("CPU", #selector(toggleCPU))
        watchMemItem = toggle("Memory", #selector(toggleMem))
        watchTempItem = toggle("Temperature", #selector(toggleTemp))

        menu.addItem(.separator())
        _ = toggle("Turn Off Mac Health", #selector(turnOff))
    }

    private func line(_ label: String, _ value: String, _ detail: String, high: Bool) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: 110),
                         NSTextTab(textAlignment: .left, location: 200)]
        let s = NSMutableAttributedString(string: "\(label)\t", attributes: [.font: barFont, .paragraphStyle: para])
        s.append(NSAttributedString(string: value, attributes: [
            .font: barFont, .paragraphStyle: para,
            .foregroundColor: high ? NSColor.systemRed : NSColor.labelColor]))
        s.append(NSAttributedString(string: "\t\(detail)", attributes: [
            .font: barFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]))
        return s
    }

    private func pressureText() -> String {
        switch pressure {
        case 4: return "critical pressure"
        case 2: return "pressure warning"
        default: return "normal pressure"
        }
    }

    private func refreshMenu() {
        cpuItem.attributedTitle = line("CPU", String(format: "%.0f%%", cpuPercent),
                                       String(format: "user %.0f%% · system %.0f%%", cpuUser, cpuSystem),
                                       high: cpuTrigger.isOn)
        if let m = memory {
            var detail = "\(gb(m.used)) of \(gb(m.total)) GB · \(pressureText())"
            if m.swapUsed > 0 { detail += " · swap \(gb(m.swapUsed)) GB" }
            memItem.attributedTitle = line("Memory", String(format: "%.0f%%", memUsedPercent), detail,
                                           high: memTrigger.isOn)
        }
        if let t = temp {
            tempItem.attributedTitle = line("Temperature", String(format: "%.0f°C", t.max),
                                            String(format: "avg %.0f° · %@", t.avg, thermalStateText()),
                                            high: tempTrigger.isOn)
        } else {
            tempItem.attributedTitle = line("Temperature", thermalStateText(), "", high: tempTrigger.isOn)
        }
        fill(cpuAppItems, topCPU) { String(format: "%.0f%%", $0.cpu) }
        fill(memAppItems, topMem) { memoryText($0.mem) }
        watchCPUItem.title = String(format: "CPU above %.0f%%", Limits.cpuHigh)
        watchMemItem.title = "Memory under pressure"
        watchTempItem.title = String(format: "Temperature above %.0f°C", Limits.tempHigh)
        watchCPUItem.state = watchCPU ? .on : .off
        watchMemItem.state = watchMem ? .on : .off
        watchTempItem.state = watchTemp ? .on : .off
    }

    /// Indented rows under CPU / Memory: "   Brave Browser   180%".
    private func fill(_ items: [NSMenuItem], _ apps: [AppUsage], _ value: (AppUsage) -> String) {
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: 200)]
        para.firstLineHeadIndent = 14
        para.lineBreakMode = .byTruncatingTail
        for (i, item) in items.enumerated() {
            guard i < apps.count else { item.isHidden = true; continue }
            let name = apps[i].name.count > 22 ? String(apps[i].name.prefix(21)) + "…" : apps[i].name
            item.attributedTitle = NSAttributedString(string: "\(name)\t\(value(apps[i]))", attributes: [
                .font: barFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
            item.isHidden = false
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        statusItem.button?.alphaValue = 1   // no flashing while you're reading the menu
        if Date().timeIntervalSince(lastFetch) > 4 { fetchTopApps() }
        refreshMenu()
    }
    func menuDidClose(_ menu: NSMenu) { isMenuOpen = false; updateStatusItem() }

    @objc private func toggleCPU() { defaults.set(!watchCPU, forKey: "watchCPU"); applyNow() }
    @objc private func toggleMem() { defaults.set(!watchMem, forKey: "watchMemory"); applyNow() }
    @objc private func toggleTemp() { defaults.set(!watchTemp, forKey: "watchTemperature"); applyNow() }

    private func applyNow() {
        updateTriggers()
        updateStatusItem()
        refreshMenu()
    }

    /// Turns Mac Health off, including at future logins. Turn it back on from NetSpeed's menu
    /// or with ./enable.sh.
    @objc private func turnOff() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["disable", "gui/\(getuid())/local.machealth.menubar"]
        try? p.run()
        p.waitUntilExit()
        exit(0)   // clean exit: launchd won't restart it (KeepAlive only on crash)
    }
}

signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler { exit(0) }
termSource.resume()

// Test hook: `MacHealth --test-trigger` prints how the alert rules react, then exits.
if CommandLine.arguments.contains("--test-trigger") {
    var t = Trigger(onAfter: 3, offAfter: 3)
    let cpu: [Double] = [50, 90, 95, 92, 85, 70, 55, 50, 40, 30]
    for v in cpu {
        t.update(high: v >= Limits.cpuHigh, calm: v < Limits.cpuCalm)
        print(String(format: "CPU %3.0f%% → %@", v, t.isOn ? "SHOW" : "hidden"))
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only: no Dock icon, no app menu
app.run()
