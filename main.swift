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

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let temps = TemperatureReader()
    private var lastTicks: CPUTicks?

    private var cpuPercent = 0.0, cpuUser = 0.0, cpuSystem = 0.0
    private var memory: MemoryInfo?
    private var temp: (avg: Double, max: Double)?

    private let menu = NSMenu()
    private var cpuItem: NSMenuItem!, memItem: NSMenuItem!, swapItem: NSMenuItem!, tempItem: NSMenuItem!
    private var showCPUItem: NSMenuItem!, showMemItem: NSMenuItem!, showTempItem: NSMenuItem!
    private var isMenuOpen = false

    private let barFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private let labelFont = NSFont.systemFont(ofSize: 9, weight: .medium)
    private let defaults = UserDefaults.standard

    private var showCPU: Bool { defaults.object(forKey: "showCPU") as? Bool ?? true }
    private var showMem: Bool { defaults.object(forKey: "showMemory") as? Bool ?? true }
    private var showTemp: Bool { defaults.object(forKey: "showTemperature") as? Bool ?? true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        buildMenu()
        statusItem.menu = menu

        lastTicks = readCPUTicks()
        tick()
        let timer = Timer(timeInterval: 2.0, target: self, selector: #selector(tick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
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
        temp = temps.readTemps()
        updateTitle()
        if isMenuOpen { refreshMenu() }
    }

    // MARK: Menu bar title

    private func updateTitle() {
        let title = NSMutableAttributedString()
        func add(label: String?, value: String) {
            if title.length > 0 { title.append(NSAttributedString(string: "  ", attributes: [.font: barFont])) }
            if let label {
                title.append(NSAttributedString(string: label, attributes: [.font: labelFont]))
            }
            title.append(NSAttributedString(string: value, attributes: [.font: barFont]))
        }
        if showCPU { add(label: "CPU", value: String(format: "%.0f%%", cpuPercent)) }
        if showMem, let m = memory {
            add(label: "MEM", value: String(format: "%.0f%%", m.used / m.total * 100))
        }
        if showTemp {
            if let t = temp { add(label: nil, value: String(format: "%.0f°", t.max)) }
            else { add(label: "TEMP", value: thermalStateText()) }
        }

        let button = statusItem.button
        if title.length == 0 {
            // Everything hidden: keep a small icon so the menu (and the switches) stay reachable.
            button?.attributedTitle = NSAttributedString(string: "")
            button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent",
                                    accessibilityDescription: "Mac Health")
        } else {
            button?.image = nil
            button?.attributedTitle = title
        }
    }

    // MARK: Click menu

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

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.attributedTitle = NSAttributedString(
            string: "Mac Health", attributes: [.font: barFont, .foregroundColor: NSColor.secondaryLabelColor])
        menu.addItem(header)

        cpuItem = row()
        memItem = row()
        swapItem = row()
        tempItem = row()

        menu.addItem(.separator())
        let showHeader = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        showHeader.isEnabled = false
        showHeader.attributedTitle = NSAttributedString(
            string: "Show in Menu Bar", attributes: [.font: barFont, .foregroundColor: NSColor.secondaryLabelColor])
        menu.addItem(showHeader)
        showCPUItem = toggle("CPU", #selector(toggleCPU))
        showMemItem = toggle("Memory", #selector(toggleMem))
        showTempItem = toggle("Temperature", #selector(toggleTemp))

        menu.addItem(.separator())
        _ = toggle("Turn Off Mac Health", #selector(turnOff))
    }

    private func line(_ label: String, _ value: String, _ detail: String = "") -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: 110),
                         NSTextTab(textAlignment: .left, location: 200)]
        let s = NSMutableAttributedString(string: "\(label)\t\(value)",
                                          attributes: [.font: barFont, .paragraphStyle: para])
        if !detail.isEmpty {
            s.append(NSAttributedString(string: "\t\(detail)", attributes: [
                .font: barFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]))
        }
        return s
    }

    private func refreshMenu() {
        cpuItem.attributedTitle = line("CPU", String(format: "%.0f%%", cpuPercent),
                                       String(format: "user %.0f%% · system %.0f%%", cpuUser, cpuSystem))
        if let m = memory {
            memItem.attributedTitle = line("Memory", String(format: "%.0f%%", m.used / m.total * 100),
                                           "\(gb(m.used)) of \(gb(m.total)) GB")
            swapItem.attributedTitle = line("Swap", "\(gb(m.swapUsed)) GB")
        }
        if let t = temp {
            tempItem.attributedTitle = line("Temperature", String(format: "%.0f°C", t.max),
                                            String(format: "avg %.0f° · %@", t.avg, thermalStateText()))
        } else {
            tempItem.attributedTitle = line("Temperature", thermalStateText())
        }
        showCPUItem.state = showCPU ? .on : .off
        showMemItem.state = showMem ? .on : .off
        showTempItem.state = showTemp ? .on : .off
    }

    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true; refreshMenu() }
    func menuDidClose(_ menu: NSMenu) { isMenuOpen = false }

    @objc private func toggleCPU() { defaults.set(!showCPU, forKey: "showCPU"); updateTitle(); refreshMenu() }
    @objc private func toggleMem() { defaults.set(!showMem, forKey: "showMemory"); updateTitle(); refreshMenu() }
    @objc private func toggleTemp() { defaults.set(!showTemp, forKey: "showTemperature"); updateTitle(); refreshMenu() }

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

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only: no Dock icon, no app menu
app.run()
