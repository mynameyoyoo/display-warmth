// Brightness control for external monitors and the built-in display.
//
// External monitors use one of two methods:
//  - hardware: DDC/CI commands over the display cable (changes the real backlight)
//  - software: scales the display's gamma table, on top of the active warmth profile
// The built-in display uses the same system call as the brightness keys.

import AppKit
import ColorSync
import CoreGraphics
import IOKit

private func symbol<T>(_ name: String, in library: String? = nil, as type: T.Type) -> T? {
    let handle = library.map { dlopen($0, RTLD_LAZY) } ?? UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    guard let handle, let p = dlsym(handle, name) else { return nil }
    return unsafeBitCast(p, to: type)
}

// MARK: - DDC/CI (Apple silicon)

enum DDC {
    typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias I2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias InfoFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    static let create = symbol("IOAVServiceCreateWithService", as: CreateFn.self)
    static let readI2C = symbol("IOAVServiceReadI2C", as: I2CFn.self)
    static let writeI2C = symbol("IOAVServiceWriteI2C", as: I2CFn.self)
    static let displayInfo = symbol("CoreDisplay_DisplayCreateInfoDictionary",
                                    in: "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", as: InfoFn.self)

    static let brightness: UInt8 = 0x10

    /// Registry path of the framebuffer that drives a display.
    static func framebufferPath(_ id: CGDirectDisplayID) -> String? {
        (displayInfo?(id)?.takeRetainedValue() as NSDictionary?)?["IODisplayLocation"] as? String
    }

    /// (framebuffer path, location, service) for every display connection. In the registry,
    /// each connection's AV service comes after the framebuffer it belongs to.
    static func connections() -> [(path: String, location: String, entry: io_service_t)] {
        var it: io_iterator_t = 0
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [(String, String, io_service_t)] = []
        var path = ""
        while case let e = IOIteratorNext(it), e != 0 {
            var buf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(e, &buf)
            let name = String(cString: buf)
            if name == "AppleCLCD2" || name == "IOMobileFramebufferShim" {
                path = IORegistryEntryCopyPath(e, kIOServicePlane)?.takeRetainedValue() as String? ?? ""
            } else if name == "DCPAVServiceProxy" {
                let loc = IORegistryEntryCreateCFProperty(e, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String ?? ""
                out.append((path, loc, e))
                continue                                    // released by the caller
            }
            IOObjectRelease(e)
        }
        return out
    }

    static func service(for id: CGDirectDisplayID) -> CFTypeRef? {
        let all = connections()
        defer { all.forEach { IOObjectRelease($0.entry) } }
        guard let create, let path = framebufferPath(id),
              let match = all.first(where: { $0.location == "External" && $0.path == path }) else { return nil }
        return create(kCFAllocatorDefault, match.entry)?.takeRetainedValue()
    }

    static func packet(_ body: [UInt8], seed: UInt8) -> [UInt8] {
        let p = [0x80 | UInt8(body.count + 1), UInt8(body.count)] + body
        return p + [p.reduce(seed, ^)]
    }

    static func parse(_ r: [UInt8], code: UInt8) -> (current: Int, max: Int)? {
        guard r.count == 11, r[2] == 0x02, r[3] == 0, r[4] == code,
              r[0..<10].reduce(0x50, ^) == r[10] else { return nil }
        let max = Int(r[6]) << 8 | Int(r[7])
        return max > 0 ? (Int(r[8]) << 8 | Int(r[9]), max) : nil
    }

    static func read(_ s: CFTypeRef, _ code: UInt8) -> (current: Int, max: Int)? {
        guard let readI2C, let writeI2C else { return nil }
        for attempt in 0..<6 {
            // 0x3F is the checksum seed in the standard; some monitors want 0x6E.
            var req = packet([code], seed: attempt % 2 == 0 ? 0x3F : 0x6E)
            usleep(10_000)
            guard writeI2C(s, 0x37, 0x51, &req, UInt32(req.count)) == KERN_SUCCESS else { continue }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            guard readI2C(s, 0x37, 0, &reply, UInt32(reply.count)) == KERN_SUCCESS else { continue }
            if let v = parse(reply, code: code) { return v }
        }
        return nil
    }

    @discardableResult
    static func write(_ s: CFTypeRef, _ code: UInt8, _ value: Int) -> Bool {
        guard let writeI2C else { return false }
        var p = packet([code, UInt8(value >> 8 & 0xff), UInt8(value & 0xff)], seed: 0x3F)
        var ok = false
        for _ in 0..<2 {
            usleep(10_000)
            if writeI2C(s, 0x37, 0x51, &p, UInt32(p.count)) == KERN_SUCCESS { ok = true }
        }
        return ok
    }
}

// MARK: - Software dimming

enum Gamma {
    /// At 0 % the picture is only just visible, never fully black.
    static func factor(_ level: Double) -> Double { 0.07 + 0.93 * min(max(level, 0), 1) }

    /// Loads the gamma table of `profile`, scaled to `level`, so dimming keeps the warmth.
    @discardableResult
    static func apply(level: Double, profile url: URL, to id: CGDirectDisplayID) -> Bool {
        let f = Float(factor(level))
        let profile = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue()
        var r: (Float, Float, Float) = (0, 1, 1), g = r, b = r      // min, max, gamma
        if let profile {
            if !ColorSyncProfileGetDisplayTransferFormulaFromVCGT(profile, &r.0, &r.1, &r.2, &g.0, &g.1, &g.2, &b.0, &b.1, &b.2) {
                r = (0, 1, 1); g = r; b = r
                var n = 256
                if let t = ColorSyncProfileCreateDisplayTransferTablesFromVCGT(profile, &n)?.takeRetainedValue() as? [Data], t.count == 3, n > 0 {
                    let c = t.map { d in d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }.map { $0 * f } }
                    if c.allSatisfy({ $0.count >= n }) {
                        return CGSetDisplayTransferByTable(id, UInt32(n), c[0], c[1], c[2]) == .success
                    }
                }
            }
        }
        return CGSetDisplayTransferByFormula(id, r.0 * f, r.1 * f, r.2, g.0 * f, g.1 * f, g.2, b.0 * f, b.1 * f, b.2) == .success
    }
}

extension Gamma {
    /// The brightest red, green and blue output of the display's current gamma table.
    static func top(_ id: CGDirectDisplayID) -> [Float]? {
        var r = [CGGammaValue](repeating: 0, count: 256), g = r, b = r, n: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, 256, &r, &g, &b, &n) == .success, n > 0 else { return nil }
        let i = Int(n) - 1
        return [r[i], g[i], b[i]]
    }

    /// True when the current table is the plain profile again, so the dimming was wiped.
    /// Any other table was set by another app on purpose and is left alone.
    static func wasReset(current: [Float], dimmed: [Float], factor: Float) -> Bool {
        func near(_ a: [Float], _ b: [Float]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) < 0.02 } }
        return !near(current, dimmed) && near(current, dimmed.map { $0 / factor })
    }
}

// MARK: - Built-in display

enum BuiltIn {
    typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    static let lib = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    static let getFn = symbol("DisplayServicesGetBrightness", in: lib, as: GetFn.self)
    static let setFn = symbol("DisplayServicesSetBrightness", in: lib, as: SetFn.self)

    static var id: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }
    static func get(_ id: CGDirectDisplayID) -> Double? {
        var v: Float = 0
        guard let getFn, getFn(id, &v) == 0 else { return nil }
        return Double(v)
    }
    static func set(_ id: CGDirectDisplayID, _ v: Double) { _ = setFn?(id, Float(min(max(v, 0), 1))) }
}

// MARK: - Controller

extension ExternalDisplay {
    var key: String { CFUUIDCreateString(nil, uuid) as String }
    var profileURL: URL { customURL ?? factoryURL }
}

/// Use from the main thread. Slow DDC traffic runs on its own queue.
final class BrightnessController {
    enum Method { case checking, hardware(max: Int), software }
    struct State { var method: Method; var level: Double }

    private(set) var states: [String: State] = [:]
    private var services: [String: CFTypeRef] = [:]
    private struct Dimmed { let display: ExternalDisplay; let level: Double; let top: [Float] }
    private var dimmed: [String: Dimmed] = [:]
    private var watch: Timer?
    private var restores: [Date] = []
    private var lastSet: [String: Date] = [:]
    private let queue = DispatchQueue(label: "displaywarmth.ddc", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: [String: Int] = [:]
    var onUpdate: ((String, State) -> Void)?

    private let defaults = UserDefaults.standard
    func forcesSoftware(_ d: ExternalDisplay) -> Bool { defaults.bool(forKey: "software-\(d.key)") }
    private func savedLevel(_ d: ExternalDisplay) -> Double { defaults.object(forKey: "level-\(d.key)") as? Double ?? 1 }

    func state(_ d: ExternalDisplay) -> State { states[d.key] ?? State(method: .checking, level: savedLevel(d)) }

    private func update(_ key: String, _ s: State) {
        states[key] = s
        onUpdate?(key, s)
    }

    /// Finds the method for each monitor and reads its current brightness.
    func refresh() {
        for d in externalDisplays() {
            if forcesSoftware(d) { useSoftware(d); continue }
            let started = Date()
            queue.async {
                let service = DDC.service(for: d.id)
                let v = service.flatMap { DDC.read($0, DDC.brightness) }
                DispatchQueue.main.async {
                    // Ignore a reading that is older than the user's last change or choice.
                    if self.forcesSoftware(d) || (self.lastSet[d.key] ?? .distantPast) > started { return }
                    if let service, let v {
                        self.services[d.key] = service
                        self.update(d.key, State(method: .hardware(max: v.max), level: Double(v.current) / Double(v.max)))
                    } else if case .hardware = self.states[d.key]?.method, service != nil {
                        return                              // one failed read; keep hardware control
                    } else {
                        self.useSoftware(d)
                    }
                }
            }
        }
    }

    private func useSoftware(_ d: ExternalDisplay) {
        let level = savedLevel(d)
        update(d.key, State(method: .software, level: level))
        applySoftware(level, d)
    }

    private func applySoftware(_ level: Double, _ d: ExternalDisplay) {
        // At 100 % leave the system's own table alone unless we changed it.
        guard level < 1 || dimmed[d.key] != nil else { return }
        let ok = Gamma.apply(level: level, profile: d.profileURL, to: d.id)
        if level < 1, ok, let top = Gamma.top(d.id) {
            dimmed[d.key] = Dimmed(display: d, level: level, top: top)
        } else {
            dimmed[d.key] = nil
        }
        watchDimming()
    }

    /// macOS resets the gamma table of every display when any app that changed it quits,
    /// and sends no notification. Checks once a second, only while a monitor is dimmed.
    private func watchDimming() {
        guard !dimmed.isEmpty else {
            watch?.invalidate()
            watch = nil
            return
        }
        guard watch == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.restoreDimming() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        watch = t
    }

    private func restoreDimming() {
        for x in Array(dimmed.values) {
            let d = x.display
            // The ID can belong to another monitor after a reconnect.
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(d.id)?.takeRetainedValue(), CFEqual(uuid, d.uuid),
                  let now = Gamma.top(d.id),
                  Gamma.wasReset(current: now, dimmed: x.top, factor: Float(Gamma.factor(x.level))) else { continue }
            // Do not flicker against an app that resets the table all the time.
            restores.removeAll { $0.timeIntervalSinceNow < -60 }
            guard restores.count < 10 else { return }
            restores.append(Date())
            applySoftware(x.level, d)
        }
    }

    /// macOS reloads the plain gamma table after a profile change, wake or reconnect.
    func reapplySoftware() {
        for delay in [0.2, 1.0, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                for d in externalDisplays() {
                    if let s = self.states[d.key], case .software = s.method { self.applySoftware(s.level, d) }
                }
            }
        }
    }

    func set(_ value: Double, for d: ExternalDisplay) {
        let level = min(max(value, 0), 1)
        var s = state(d)
        s.level = level
        lastSet[d.key] = Date()
        switch s.method {
        case .checking: return
        case .software:
            defaults.set(level, forKey: "level-\(d.key)")
            applySoftware(level, d)
        case .hardware(let max):
            guard let service = services[d.key] else { return }
            send(Int((level * Double(max)).rounded()), key: d.key, service: service)
        }
        update(d.key, s)
    }

    /// Sends only the newest value, so fast slider moves do not queue up.
    private func send(_ value: Int, key: String, service: CFTypeRef) {
        lock.lock()
        let scheduled = pending[key] != nil
        pending[key] = value
        lock.unlock()
        if scheduled { return }
        queue.async {
            self.lock.lock()
            let v = self.pending.removeValue(forKey: key)
            self.lock.unlock()
            if let v { DDC.write(service, DDC.brightness, v) }
        }
    }

    func setForcesSoftware(_ on: Bool, for d: ExternalDisplay) {
        defaults.set(on, forKey: "software-\(d.key)")
        if !on {
            applySoftware(1, d)
            states[d.key] = nil
        }
        refresh()
    }
}

// MARK: - On-screen indicator

final class BrightnessHUD {
    private let panel: NSPanel
    private let bar = NSLevelIndicator()
    private var hide: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 48), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 48))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 14
        bg.layer?.masksToBounds = true
        let icon = NSImageView(frame: NSRect(x: 14, y: 13, width: 22, height: 22))
        icon.image = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: "Brightness")
        bar.frame = NSRect(x: 46, y: 16, width: 178, height: 16)
        bar.levelIndicatorStyle = .continuousCapacity
        bar.minValue = 0
        bar.maxValue = 1
        bar.warningValue = 2
        bar.criticalValue = 2
        bar.fillColor = .controlAccentColor
        bg.addSubview(icon)
        bg.addSubview(bar)
        panel.contentView = bg
    }

    func show(_ level: Double, on screen: NSScreen) {
        bar.doubleValue = level
        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.midX - 120, y: f.maxY - 72))
        panel.orderFrontRegardless()
        hide?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }
}

// MARK: - Brightness keys

/// Catches the brightness keys. `handler` gets +1 or -1 and returns true when it used the key;
/// otherwise macOS handles it as usual. Needs the Accessibility permission.
final class BrightnessKeys {
    var handler: ((Int) -> Bool)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retry: Timer?
    var isRunning: Bool { tap != nil }

    func start(prompt: Bool) {
        guard tap == nil else { return }
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
        if trusted, install() { return }
        retry?.invalidate()
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            if AXIsProcessTrusted(), self.install() { t.invalidate() }
        }
    }

    func stop() {
        retry?.invalidate()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    private func install() -> Bool {
        let mask: CGEventMask = 1 << 14 | 1 << CGEventType.keyDown.rawValue     // 14 = system-defined (media keys)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, ref in
            let me = Unmanaged<BrightnessKeys>.fromOpaque(ref!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return me.consume(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    /// +1 / -1 for a brightness key press, 0 for its release, nil for any other key.
    static func direction(type: CGEventType, event: CGEvent) -> Int? {
        if type == .keyDown {
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 144: return 1
            case 145: return -1
            default: return nil
            }
        }
        guard type.rawValue == 14, let e = NSEvent(cgEvent: event), e.subtype.rawValue == 8 else { return nil }
        let code = (e.data1 >> 16) & 0xffff, down = (e.data1 >> 8) & 0xff == 0x0a
        switch code {
        case 2: return down ? 1 : 0         // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: return down ? -1 : 0        // NX_KEYTYPE_BRIGHTNESS_DOWN
        default: return nil
        }
    }

    private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard let d = Self.direction(type: type, event: event) else { return false }
        return handler?(d) ?? false
    }
}
