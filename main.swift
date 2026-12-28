// Display Warmth — a menu bar app that sets the white point (colour temperature)
// of external displays by generating and applying ICC profiles.
// Brightness control is in Brightness.swift.
//
// For each external display it reads the factory (EDID) profile macOS made,
// builds a gamma-2.2 profile whose 'vcgt' gamma table moves the white point to
// the chosen temperature, writes it to ~/Library/ColorSync/Profiles, and makes
// it the display's custom profile through ColorSync.

import AppKit
import ColorSync
import CoreGraphics
import ServiceManagement

// MARK: - Colour math

typealias Mat = [[Double]]
typealias Vec = [Double]

let D50: Vec = [0.9642, 1.0, 0.8249]
let BRAD: Mat = [[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]]
let GAMMA = 2.2

func mm(_ a: Mat, _ b: Mat) -> Mat {
    (0..<3).map { i in (0..<3).map { j in (0..<3).reduce(0) { $0 + a[i][$1] * b[$1][j] } } }
}
func mv(_ a: Mat, _ v: Vec) -> Vec {
    (0..<3).map { i in (0..<3).reduce(0) { $0 + a[i][$1] * v[$1] } }
}
func inv(_ m: Mat) -> Mat {
    let (a, b, c) = (m[0][0], m[0][1], m[0][2])
    let (d, e, f) = (m[1][0], m[1][1], m[1][2])
    let (g, h, i) = (m[2][0], m[2][1], m[2][2])
    let det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    return [[(e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det],
            [(f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det],
            [(d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det]]
}
func bradford(_ src: Vec, _ dst: Vec) -> Mat {
    let s = mv(BRAD, src), d = mv(BRAD, dst)
    let diag: Mat = [[d[0] / s[0], 0, 0], [0, d[1] / s[1], 0], [0, 0, d[2] / s[2]]]
    return mm(inv(BRAD), mm(diag, BRAD))
}
/// CIE daylight-locus white point (valid 4000–25000 K), Y = 1.
func daylightXYZ(_ cct: Double) -> Vec {
    let t = cct
    let x = t <= 7000
        ? -4.6070e9 / pow(t, 3) + 2.9678e6 / pow(t, 2) + 0.09911e3 / t + 0.244063
        : -2.0064e9 / pow(t, 3) + 1.9018e6 / pow(t, 2) + 0.24748e3 / t + 0.237040
    let y = -3.0 * x * x + 2.87 * x - 0.275
    return [x / y, 1.0, (1 - x - y) / y]
}

// MARK: - ICC reading / writing

func readXYZTags(_ data: Data) -> [String: Vec]? {
    let b = [UInt8](data)
    guard b.count > 132 else { return nil }
    func u32(_ o: Int) -> UInt32 { UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3]) }
    func s15(_ o: Int) -> Double { Double(Int32(bitPattern: u32(o))) / 65536 }
    var out: [String: Vec] = [:]
    let n = Int(u32(128))
    for i in 0..<n {
        let p = 132 + 12 * i
        guard p + 12 <= b.count else { break }
        let sig = String(bytes: b[p..<p + 4], encoding: .ascii) ?? ""
        let off = Int(u32(p + 4))
        guard off + 20 <= b.count else { continue }
        let type = String(bytes: b[off..<off + 4], encoding: .ascii)
        if type == "XYZ " {
            out[sig] = [s15(off + 8), s15(off + 12), s15(off + 16)]
        } else if type == "sf32", sig == "chad", off + 44 <= b.count {
            out[sig] = (0..<9).map { s15(off + 8 + 4 * $0) }   // row-major 3x3
        }
    }
    return out
}

struct ICCWriter {
    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
    static func s15(_ v: Double) -> [UInt8] { be32(UInt32(bitPattern: Int32((v * 65536).rounded()))) }
    static func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    static func xyz(_ v: Vec) -> [UInt8] { ascii("XYZ ") + [0, 0, 0, 0] + v.flatMap(s15) }
    static func curv(_ g: Double) -> [UInt8] { ascii("curv") + [0, 0, 0, 0] + be32(1) + be16(UInt16((g * 256).rounded())) + [0, 0] }
    static func text(_ s: String) -> [UInt8] { ascii("text") + [0, 0, 0, 0] + ascii(s) + [0] }
    static func desc(_ s: String) -> [UInt8] {
        let a = Array(s.utf8.map { $0 < 128 ? $0 : UInt8(ascii: "?") }) + [0]
        return ascii("desc") + [0, 0, 0, 0] + be32(UInt32(a.count)) + a + be32(0) + be32(0) + be16(0) + [0] + [UInt8](repeating: 0, count: 67)
    }
    static func sf32(_ m: Mat) -> [UInt8] { ascii("sf32") + [0, 0, 0, 0] + m.flatMap { $0.flatMap(s15) } }
    static func vcgt(_ maxes: Vec) -> [UInt8] {
        ascii("vcgt") + [0, 0, 0, 0] + be32(1) + maxes.flatMap { s15(1.0) + s15(0.0) + s15($0) }
    }

    static func build(_ tags: [(String, [UInt8])]) -> Data {
        let n = tags.count
        let base = 128 + 4 + 12 * n
        var table: [UInt8] = [], body: [UInt8] = []
        for (sig, blob) in tags {
            while (base + body.count) % 4 != 0 { body.append(0) }
            table += ascii(sig) + be32(UInt32(base + body.count)) + be32(UInt32(blob.count))
            body += blob
        }
        while body.count % 4 != 0 { body.append(0) }
        let size = 128 + 4 + table.count + body.count
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        var header: [UInt8] = be32(UInt32(size)) + ascii("appl") + [2, 0x10, 0, 0] + ascii("mntr") + ascii("RGB ") + ascii("XYZ ")
        for v in [c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!] { header += be16(UInt16(v)) }
        header += ascii("acsp") + ascii("APPL") + [UInt8](repeating: 0, count: 4 + 4 + 4 + 8 + 4)
        header += D50.flatMap(s15)
        header += [UInt8](repeating: 0, count: 128 - header.count)
        return Data(header + be32(UInt32(n)) + table + body)
    }
}

/// Builds a profile with the display's EDID primaries and the given white point.
func makeProfile(fromFactory factory: Data, cct: Int, name: String) -> Data? {
    guard let t = readXYZTags(factory), let r = t["rXYZ"], let g = t["gXYZ"], let b = t["bXYZ"] else { return nil }
    let A: Mat = (0..<3).map { i in [r[i], g[i], b[i]] }
    // Undo the adaptation to D50 to get the display's absolute primaries.
    // v4-style profiles store wtpt = D50 and put the real white in 'chad';
    // v2-style profiles (like macOS's usual EDID ones) store the real white in wtpt.
    let P: Mat
    if let c = t["chad"], c.count == 9 {
        P = mm(inv([[c[0], c[1], c[2]], [c[3], c[4], c[5]], [c[6], c[7], c[8]]]), A)
    } else if let w0 = t["wtpt"] {
        P = mm(bradford(D50, w0), A)
    } else {
        return nil
    }
    var k = mv(inv(P), daylightXYZ(Double(cct)))
    let kmax = k.max()!
    k = k.map { $0 / kmax }                              // linear channel gains
    let kEnc = k.map { pow(max($0, 0), 1 / GAMMA) }      // gamma-table maxima
    var Pn: Mat = (0..<3).map { i in (0..<3).map { j in P[i][j] * k[j] } }
    var w = (0..<3).map { i in Pn[i].reduce(0, +) }
    let wy = w[1]
    Pn = Pn.map { $0.map { $0 / wy } }
    w = w.map { $0 / wy }
    let chad = bradford(w, D50)
    let An = mm(chad, Pn)
    return ICCWriter.build([
        ("desc", ICCWriter.desc(name)),
        ("cprt", ICCWriter.text("Generated by Display Warmth from EDID primaries")),
        ("wtpt", ICCWriter.xyz(w)),
        ("rXYZ", ICCWriter.xyz((0..<3).map { An[$0][0] })),
        ("gXYZ", ICCWriter.xyz((0..<3).map { An[$0][1] })),
        ("bXYZ", ICCWriter.xyz((0..<3).map { An[$0][2] })),
        ("rTRC", ICCWriter.curv(GAMMA)),
        ("gTRC", ICCWriter.curv(GAMMA)),
        ("bTRC", ICCWriter.curv(GAMMA)),
        ("chad", ICCWriter.sf32(chad)),
        ("vcgt", ICCWriter.vcgt(kEnc)),
    ])
}

// MARK: - Displays

struct ExternalDisplay {
    let id: CGDirectDisplayID
    let uuid: CFUUID
    let name: String
    let factoryURL: URL
    let customURL: URL?

    var uuidShort: String { String((CFUUIDCreateString(nil, uuid) as String).prefix(6)) }

    /// Temperature of the active profile when it was made by this app (or the earlier work profiles).
    var activeCCT: Int? {
        guard let u = customURL, u != factoryURL else { return nil }
        let n = u.deletingPathExtension().lastPathComponent
        guard let r = n.range(of: #"(\d{4,5})K"#, options: .regularExpression) else { return nil }
        return Int(n[r].dropLast())
    }
    var isFactory: Bool { customURL == nil || customURL == factoryURL }
}

func cs(_ u: Unmanaged<CFString>) -> String { u.takeUnretainedValue() as String }

func externalDisplays() -> [ExternalDisplay] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var n: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &n)
    return ids.prefix(Int(n)).compactMap { id in
        guard CGDisplayIsBuiltin(id) == 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let info = ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass.takeUnretainedValue(), uuid)?.takeRetainedValue() as NSDictionary?,
              let factory = info[cs(kColorSyncFactoryProfiles)] as? NSDictionary
        else { return nil }
        let defID = factory[cs(kColorSyncDeviceDefaultProfileID)].map { "\($0)" } ?? "1"
        let entry = (factory[defID] as? NSDictionary)
            ?? factory.allValues.compactMap { $0 as? NSDictionary }.first
        guard let factoryURL = entry?[cs(kColorSyncDeviceProfileURL)] as? URL else { return nil }
        let custom = (info[cs(kColorSyncCustomProfiles)] as? NSDictionary)?
            .allValues.compactMap { $0 as? URL }.first
        let name = info[cs(kColorSyncDeviceDescription)] as? String
            ?? NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }?.localizedName
            ?? "Display \(id)"
        return ExternalDisplay(id: id, uuid: uuid, name: name, factoryURL: factoryURL, customURL: custom)
    }
}

func setProfile(_ url: URL, on d: ExternalDisplay) -> Bool {
    let dict: NSDictionary = [
        cs(kColorSyncDeviceDefaultProfileID): url,
        cs(kColorSyncProfileUserScope): kCFPreferencesCurrentUser,
    ]
    return ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass.takeUnretainedValue(), d.uuid, dict)
}

func applyTemperature(_ cct: Int, to d: ExternalDisplay) throws {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/ColorSync/Profiles")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = "\(d.name) - Work \(cct)K"
    let url = dir.appendingPathComponent("\(name) (\(d.uuidShort)).icc")
    let factory = try Data(contentsOf: d.factoryURL)
    guard let icc = makeProfile(fromFactory: factory, cct: cct, name: name) else {
        throw NSError(domain: "DisplayWarmth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not read the display's factory profile."])
    }
    try icc.write(to: url, options: .atomic)
    // Re-applying the same path may not reload the gamma table: hop via factory first.
    if d.customURL == url { _ = setProfile(d.factoryURL, on: d) }
    guard setProfile(url, on: d) else {
        throw NSError(domain: "DisplayWarmth", code: 2, userInfo: [NSLocalizedDescriptionKey: "ColorSync refused the profile."])
    }
}

// MARK: - Menu bar UI

let PRESETS: [(Int, String)] = [
    (6500, "Neutral — design & colour checks"),
    (6000, "Comfort — all-day work"),
    (5500, "Warm — long sessions"),
    (5000, "Warmer — late afternoon"),
    (4500, "Evening — low light"),
]

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    let menu = NSMenu()
    let brightness = BrightnessController()
    let keys = BrightnessKeys()
    lazy var hud = BrightnessHUD()
    var sliders: [String: BrightnessRow] = [:]
    var warmthRows: [WarmthRow] = []
    var warmthItems: [[(cct: Int?, item: NSMenuItem)]] = []      // cct nil = original profile

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "thermometer.sun", accessibilityDescription: "Display Warmth")
        menu.delegate = self
        item.menu = menu
        refreshTooltip()

        brightness.onUpdate = { [weak self] key, state in self?.show(state, in: self?.sliders[key]) }
        brightness.refresh()
        let changed: (Notification) -> Void = { [weak self] _ in
            // Give the monitor time to come up before talking to it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self?.brightness.refresh()
                self?.brightness.reapplySoftware()
                self?.refreshTooltip()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: changed)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: changed)

        keys.handler = { [weak self] in self?.brightnessKey($0) ?? false }
        if UserDefaults.standard.bool(forKey: "brightnessKeys") { keys.start(prompt: false) }
    }

    func show(_ s: BrightnessController.State, in view: BrightnessRow?) {
        switch s.method {
        case .checking: view?.show(level: s.level, enabled: false)
        case .hardware: view?.show(level: s.level)
        case .software: view?.show(level: s.level, note: "Software · ")
        }
    }

    /// Changes the external monitor under the pointer. On the built-in display macOS keeps the key.
    func brightnessKey(_ direction: Int) -> Bool {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }),
              let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              CGDisplayIsBuiltin(id) == 0,
              let d = externalDisplays().first(where: { $0.id == id }) else { return false }
        if direction != 0 {
            let step = (brightness.state(d).level * 16).rounded() + Double(direction)
            brightness.set(step / 16, for: d)
            hud.show(brightness.state(d).level, on: screen)
        }
        return true
    }

    func refreshTooltip() {
        let parts = externalDisplays().map { d in "\(d.name): " + (d.activeCCT.map { "\($0)K" } ?? (d.isFactory ? "Original" : "Other profile")) }
        item.button?.toolTip = parts.isEmpty ? "No external display" : parts.joined(separator: "\n")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        sliders = [:]
        warmthRows = []
        warmthItems = []
        if let id = BuiltIn.id, let level = BuiltIn.get(id) {
            let row = BrightnessRow("Built-in Display")
            row.show(level: level)
            row.onChange = { BuiltIn.set(id, $0) }
            menu.addItem(row.menuItem)
            menu.addItem(.separator())
        }
        let displays = externalDisplays()
        if displays.isEmpty {
            menu.addItem(withTitle: "No external display connected", action: nil, keyEquivalent: "")
        }
        for (i, d) in displays.enumerated() {
            if i > 0 { menu.addItem(.separator()) }
            let row = BrightnessRow(d.name)
            row.onChange = { [weak self] in self?.brightness.set($0, for: d) }
            sliders[d.key] = row
            show(brightness.state(d), in: row)
            menu.addItem(row.menuItem)

            let warmth = WarmthRow()
            warmth.onCommit = { [weak self] in self?.apply($0, displayIndex: i) }
            warmthRows.append(warmth)
            menu.addItem(warmth.menuItem)

            var items: [(cct: Int?, item: NSMenuItem)] = []
            for (cct, label) in PRESETS {
                let it = NSMenuItem(title: "\(cct)K   \(label)", action: #selector(pickPreset(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = [i, cct]
                items.append((cct, it))
            }
            let orig = NSMenuItem(title: "Original (monitor default)", action: #selector(pickOriginal(_:)), keyEquivalent: "")
            orig.target = self
            orig.representedObject = i
            items.append((nil, orig))
            items.forEach { menu.addItem($0.item) }
            warmthItems.append(items)

            let soft = NSMenuItem(title: "Use Software Dimming", action: #selector(toggleSoftware(_:)), keyEquivalent: "")
            soft.target = self
            soft.representedObject = i
            soft.state = brightness.forcesSoftware(d) ? .on : .off
            menu.addItem(.separator())
            menu.addItem(soft)
        }
        showWarmth(displays)
        menu.addItem(.separator())
        let k = NSMenuItem(title: "Use Brightness Keys on External Monitor", action: #selector(toggleKeys(_:)), keyEquivalent: "")
        k.target = self
        k.state = !UserDefaults.standard.bool(forKey: "brightnessKeys") ? .off : keys.isRunning ? .on : .mixed
        menu.addItem(k)
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(withTitle: "Quit Display Warmth", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        SliderRow.left = menu.items.contains { $0.state != .off } ? 30 : 16
        brightness.refresh()
    }

    /// Updates the warmth sliders and check marks, also while the menu is open.
    func showWarmth(_ displays: [ExternalDisplay]) {
        guard displays.count == warmthRows.count else { return }
        for (i, d) in displays.enumerated() {
            warmthRows[i].show(d)
            for (cct, item) in warmthItems[i] {
                item.state = (cct == nil ? d.isFactory : d.activeCCT == cct) ? .on : .off
            }
        }
    }

    @objc func toggleSoftware(_ s: NSMenuItem) {
        let ds = externalDisplays()
        guard let i = s.representedObject as? Int, i < ds.count else { return }
        brightness.setForcesSoftware(!brightness.forcesSoftware(ds[i]), for: ds[i])
    }

    @objc func toggleKeys(_ s: NSMenuItem) {
        let on = !UserDefaults.standard.bool(forKey: "brightnessKeys")
        UserDefaults.standard.set(on, forKey: "brightnessKeys")
        if on { keys.start(prompt: true) } else { keys.stop() }
    }

    func apply(_ cct: Int, displayIndex i: Int) {
        let ds = externalDisplays()
        guard i < ds.count else { return }
        do { try applyTemperature(cct, to: ds[i]) } catch { alert(error.localizedDescription) }
        showWarmth(externalDisplays())
        brightness.reapplySoftware()
        refreshTooltip()
    }

    @objc func pickPreset(_ s: NSMenuItem) {
        guard let v = s.representedObject as? [Int] else { return }
        apply(v[1], displayIndex: v[0])
    }

    @objc func pickOriginal(_ s: NSMenuItem) {
        let ds = externalDisplays()
        guard let i = s.representedObject as? Int, i < ds.count else { return }
        if !setProfile(ds[i].factoryURL, on: ds[i]) { alert("ColorSync refused the original profile.") }
        brightness.reapplySoftware()
        refreshTooltip()
    }

    @objc func toggleLogin(_ s: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            alert("Could not change Open at Login: \(error.localizedDescription)\n\nYou can add Display Warmth in System Settings → General → Login Items instead.")
        }
    }

    func alert(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Display Warmth"
        a.informativeText = text
        a.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
