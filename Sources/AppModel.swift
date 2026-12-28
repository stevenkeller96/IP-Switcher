// IP Switcher – App-Zustand, Umschalten, Automatik, Import/Export

import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import UniformTypeIdentifiers

extension Notification.Name {
    static let openWindowRequest = Notification.Name("IPSwitcherOpenWindow")
}

enum ApplySource {
    case user, undo, auto(String)
    var isUndo: Bool { if case .undo = self { return true }; return false }
    var autoReason: String? { if case .auto(let r) = self { return r }; return nil }
    var isAuto: Bool { autoReason != nil }
}

// MARK: - Import aus dem Terminal-Tool "ipswitch"

enum ConfigImport {
    static func fromIpswitch() -> [Profile] {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/ipswitch/profiles.conf")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }

        var result: [Profile] = []
        var cur: [String: String] = [:]
        var name: String?
        let auto: Set<String> = ["auto", "empty", "dhcp"]

        func flush() {
            guard let n = name, let svc = cur["service"], !svc.isEmpty else { return }
            let m = (cur["mode"] ?? (cur["ip"] != nil ? "manual" : "dhcp")).lowercased()
            let manual = ["manual", "static", "manuell", "fest"].contains(m)
            var net = NetConfig(service: svc, mode: manual ? .manual : .dhcp)
            net.ip = cur["ip"] ?? ""
            net.subnet = cur["subnet"] ?? "255.255.255.0"
            net.router = cur["router"] ?? ""
            if let d = cur["dns"], !auto.contains(d.lowercased()) { net.dns = d }
            if let s = cur["search"], !auto.contains(s.lowercased()) { net.searchDomains = s }
            result.append(Profile(name: n, networks: [net]))
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                flush()
                name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                cur = [:]
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.count > 1 && val.hasPrefix("\"") && val.hasSuffix("\"") { val = String(val.dropFirst().dropLast()) }
            cur[key] = val
        }
        flush()
        return result
    }
}

// MARK: - App-Zustand

final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var profiles: [Profile] = [] { didSet { if loaded { save() } } }
    @Published var selectedID: UUID?
    @Published var services: [String] = []
    @Published var devices: [String: String] = [:]
    @Published var links: [String: LinkInfo] = [:]
    @Published var primary = ""
    @Published var states: [String: NetState] = [:]
    @Published var ssid: String?
    @Published var publicIP: String?
    @Published var busy = false
    @Published var findingFreeIP = false
    @Published var passwordless = Privileged.passwordlessInstalled
    @Published var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @Published var lastSnapshot: Snapshot? = AppModel.loadSnapshot() { didSet { saveSnapshot() } }
    @Published var autoSwitch: Bool = (UserDefaults.standard.object(forKey: "autoSwitch") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(autoSwitch, forKey: "autoSwitch") }
    }

    private var loaded = false
    private var statesLoaded = false
    private var fullTimer: Timer?
    private var linkTimer: Timer?
    private var lastPrimaryIP: String?
    private var prevActive: [String: Bool]?
    private var ssidSeen = false
    private var lastSSID: String?

    static let storeURL = AppPaths.support.appendingPathComponent("profiles.json")

    init() {
        _ = WiFi.shared   // CLLocationManager auf dem Hauptthread anlegen
        load()
        refresh()
        fullTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in self?.refresh() }
        linkTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.linkTick() }
    }

    // MARK: Speichern / Laden

    private func load() {
        if let data = try? Data(contentsOf: Self.storeURL),
           let stored = try? JSONDecoder().decode([Profile].self, from: data) {
            profiles = stored
            loaded = true
            return
        }
        let imported = ConfigImport.fromIpswitch()
        profiles = imported.isEmpty ? [Profile(name: "DHCP WLAN", networks: [NetConfig(service: "Wi-Fi")])] : imported
        loaded = true
        save()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(profiles) { try? data.write(to: Self.storeURL, options: .atomic) }
    }

    private static func loadSnapshot() -> Snapshot? {
        guard let d = UserDefaults.standard.data(forKey: "lastSnapshot") else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: d)
    }

    private func saveSnapshot() {
        if let s = lastSnapshot, let d = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(d, forKey: "lastSnapshot")
        } else {
            UserDefaults.standard.removeObject(forKey: "lastSnapshot")
        }
    }

    // MARK: Abgeleitete Werte

    /// Dienste ohne die von IP Switcher angelegten Zusatz-IP-Dienste
    var userServices: [String] { services.filter { Net.aliasInfo($0) == nil } }

    var groups: [String] {
        let names = Set(profiles.map(\.group))
        return names.sorted { a, b in
            if a.isEmpty != b.isEmpty { return a.isEmpty }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    var primaryState: NetState { states[primary] ?? NetState() }

    var activeProfile: Profile? {
        profiles.first { isActive($0) && $0.networks.contains { $0.target == primary } }
            ?? profiles.first { isActive($0) }
    }

    func link(for service: String) -> LinkInfo? {
        guard let d = devices[service] else { return nil }
        return links[d] ?? LinkInfo(device: d)
    }

    // MARK: Status lesen

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let svcs = Net.services()
            let order = Net.serviceOrder()
            let devs = Net.devices()
            let prim = Net.primaryService(devices: devs, order: order) ?? svcs.first ?? ""
            var st: [String: NetState] = [:]
            for s in svcs { st[s] = Net.state(of: s) }
            let lk = Net.links()
            DispatchQueue.main.async {
                if self.services != svcs { self.services = svcs }
                if self.devices != devs { self.devices = devs }
                if self.primary != prim { self.primary = prim }
                if self.states != st { self.states = st }
                if self.links != lk { self.links = lk }
                self.statesLoaded = true
                let ip = st[prim]?.ip ?? ""
                if ip != self.lastPrimaryIP {
                    self.lastPrimaryIP = ip
                    self.publicIP = nil
                    Net.fetchPublicIP { self.publicIP = $0 }
                }
                self.evaluateAuto()
            }
        }
    }

    func refreshSoon() {
        for delay in [0.5, 2.0, 5.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.refresh() }
        }
    }

    private func linkTick() {
        DispatchQueue.global(qos: .utility).async {
            let lk = Net.links()
            let ss = WiFi.shared.currentSSID()
            DispatchQueue.main.async {
                let changed = lk != self.links || ss != self.ssid
                if lk != self.links { self.links = lk }
                if ss != self.ssid { self.ssid = ss }
                self.evaluateAuto()
                if changed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refresh() }
                }
            }
        }
    }

    func isActive(_ n: NetConfig) -> Bool {
        guard let s = states[n.target], s.mode == n.mode else { return false }
        if n.mode == .manual {
            guard s.ip == n.ipValue else { return false }
            if s.subnet != n.maskValue { return false }
            if !n.router.isEmpty && s.router != n.router { return false }
        }
        guard s.dns == n.dnsList else { return false }
        for (i, a) in n.aliases.enumerated() {
            guard states[Net.aliasName(n.target, i + 2)]?.ip == a.ipValue else { return false }
        }
        return true
    }

    func isActive(_ p: Profile) -> Bool {
        !p.networks.isEmpty && p.networks.allSatisfy { isActive($0) }
    }

    // MARK: Prüfen

    func problems(_ n: NetConfig) -> String? {
        let known = userServices
        if n.service.isEmpty { return "Bitte einen Anschluss wählen." }
        if !known.isEmpty && !known.contains(n.service) && !services.contains(n.target) {
            return "Den Anschluss »\(n.service)« gibt es auf diesem Mac nicht."
        }
        if n.vlan < 0 || n.vlan > 4094 { return "VLAN-Tag muss zwischen 1 und 4094 liegen." }
        if n.mode == .manual {
            if !Net.isIPv4(n.ipValue) {
                return n.ip.isEmpty ? "IP-Adresse fehlt." : "»\(n.ip)« ist keine gültige IP-Adresse."
            }
            if Net.prefixLength(n.maskValue) == nil { return "Die Subnetzmaske »\(n.subnet)« ist ungültig." }
            if !n.router.isEmpty && !Net.isIPv4(n.router) { return "Die Router-Adresse ist ungültig." }
            if !n.router.isEmpty && !Net.sameSubnet(n.ipValue, n.router, mask: n.maskValue) {
                return "Der Router \(n.router) liegt nicht im Netz der IP-Adresse."
            }
        }
        if let bad = n.dnsList.first(where: { !Net.isIP($0) }) { return "»\(bad)« ist kein gültiger DNS-Server." }
        var seen: Set<String> = n.mode == .manual ? [n.ipValue] : []
        for a in n.aliases {
            if !Net.isIPv4(a.ipValue) {
                return a.ip.isEmpty ? "Bei einer zusätzlichen IP fehlt die Adresse." : "»\(a.ip)« ist keine gültige IP-Adresse."
            }
            if Net.prefixLength(a.maskValue) == nil { return "Die Maske der zusätzlichen IP \(a.ipValue) ist ungültig." }
            if seen.contains(a.ipValue) { return "Die IP \(a.ipValue) kommt doppelt vor." }
            seen.insert(a.ipValue)
        }
        return nil
    }

    func problems(_ p: Profile) -> String? {
        if p.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Das Profil braucht einen Namen." }
        if p.networks.isEmpty { return "Das Profil braucht mindestens ein Netzwerk." }
        let targets = p.networks.map(\.target)
        if Set(targets).count != targets.count { return "Jeder Anschluss darf pro Profil nur einmal vorkommen." }
        for n in p.networks {
            if let e = problems(n) { return p.networks.count > 1 ? "\(n.target): \(e)" : e }
        }
        if !p.internetVia.isEmpty && !targets.contains(p.internetVia) {
            return "»Internet über« muss eines der Netzwerke im Profil sein."
        }
        return nil
    }

    // MARK: Umschalten

    func apply(_ p: Profile, source: ApplySource = .user) {
        if !source.isUndo, let problem = problems(p) {
            report(source, "»\(p.name)« kann nicht aktiviert werden", problem)
            return
        }
        guard !busy else { return }
        busy = true
        let own = Set(states.values.map(\.ip).filter { !$0.isEmpty })

        DispatchQueue.global(qos: .userInitiated).async {
            let svcs = Net.services()
            let order = Net.serviceOrder()
            let devs = Net.devices()
            let before = Net.snapshot(for: p, services: svcs, primary: Net.primaryService(devices: devs, order: order))
            let conflicts = source.isUndo ? [] : Net.conflicts(for: p, ownIPs: own)
            let needsVLAN = p.networks.contains { $0.vlan > 0 && !svcs.contains($0.target) }
            let vlanDevs = needsVLAN ? Net.vlanCapableDevices() : nil
            let plan = Result<[[String]], Error>(catching: {
                try Net.plan(p, services: svcs, order: order, devices: devs, vlanDevices: vlanDevs)
            })

            DispatchQueue.main.async {
                let cmds: [[String]]
                switch plan {
                case .failure(let e):
                    self.busy = false
                    self.report(source, "»\(p.name)« kann nicht aktiviert werden", e.localizedDescription)
                    return
                case .success(let c):
                    cmds = c
                }
                if !conflicts.isEmpty {
                    if source.isAuto {
                        self.busy = false
                        self.notify("Nicht automatisch umgeschaltet",
                                    "Möglicher IP-Konflikt bei »\(p.name)«: " + conflicts.joined(separator: ", "))
                        return
                    }
                    if !self.confirmConflicts(conflicts) {
                        self.busy = false
                        return
                    }
                }
                Privileged.apply(cmds, reason: source.autoReason) { result in
                    self.busy = false
                    switch result {
                    case .success:
                        self.lastSnapshot = Snapshot(profile: before, date: Date(),
                                                     label: source.isUndo ? "vor dem Zurücksetzen" : "vor »\(p.name)«")
                        if let r = source.autoReason { self.notify("»\(p.name)« aktiviert", r) }
                        self.refreshSoon()
                    case .failure(.cancelled):
                        break
                    case .failure(.failed(let msg)):
                        self.report(source, "Umschalten fehlgeschlagen", msg)
                    }
                }
            }
        }
    }

    func undo() {
        guard let s = lastSnapshot else { return }
        apply(s.profile, source: .undo)
    }

    func setDHCP(_ service: String) {
        apply(Profile(name: "DHCP auf \(service)", networks: [NetConfig(service: service)]))
    }

    private func confirmConflicts(_ list: [String]) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Adresse schon belegt?"
        a.informativeText = "Diese Adressen antworten bereits im Netz:\n\n" + list.joined(separator: "\n")
            + "\n\nWenn du trotzdem umschaltest, gibt es wahrscheinlich einen IP-Konflikt."
        a.alertStyle = .warning
        a.addButton(withTitle: "Abbrechen")
        a.addButton(withTitle: "Trotzdem umschalten")
        return a.runModal() == .alertSecondButtonReturn
    }

    private func report(_ source: ApplySource, _ title: String, _ text: String) {
        if source.isAuto { notify(title, text) } else { alert(title, text) }
    }

    // MARK: Automatisch umschalten

    private func evaluateAuto() {
        guard statesLoaded else { return }
        var active: [String: Bool] = [:]
        for s in userServices { active[s] = link(for: s)?.active ?? false }
        let previous = prevActive
        let ssidChanged = !ssidSeen || ssid != lastSSID
        prevActive = active
        lastSSID = ssid
        ssidSeen = true

        if profiles.contains(where: { !$0.autoSSID.isEmpty }) { WiFi.shared.requestAuthorization() }
        guard autoSwitch, !busy else { return }

        // 1. Kabel oder Adapter wurde verbunden
        if let previous = previous {
            for s in userServices where active[s] == true && previous[s] != true {
                if let p = profiles.first(where: { $0.autoOnLink == s }), !isActive(p) {
                    apply(p, source: .auto("Kabel an »\(s)« verbunden"))
                    return
                }
            }
        }
        // 2. WLAN gewechselt (auch beim Start der App)
        if ssidChanged, let s = ssid,
           let p = profiles.first(where: { !$0.autoSSID.isEmpty && $0.autoSSID.caseInsensitiveCompare(s) == .orderedSame }),
           !isActive(p) {
            apply(p, source: .auto("WLAN »\(s)«"))
        }
    }

    // MARK: Freie IP suchen

    func suggestFreeIP(for n: NetConfig, completion: @escaping (String?) -> Void) {
        let ref = Net.isIPv4(n.ipValue) ? n.ipValue : n.router
        let mask = n.maskValue
        guard Net.isIPv4(ref) else {
            alert("Freie IP suchen", "Trag zuerst eine Adresse aus dem gewünschten Netz ein (IP oder Router), z.B. 192.168.1.1.")
            return completion(nil)
        }
        guard let prefix = Net.prefixLength(mask) else {
            alert("Freie IP suchen", "Die Subnetzmaske ist ungültig.")
            return completion(nil)
        }
        let own = states.values.filter { !$0.ip.isEmpty }
        let ownIPs = Set(own.map(\.ip))
        let reachable = own.contains { Net.sameSubnet($0.ip, ref, mask: mask) }
        let router = n.router
        findingFreeIP = true

        DispatchQueue.global(qos: .userInitiated).async {
            let all = Net.hostRange(ref, mask: mask).hosts.filter { $0 != router && !ownIPs.contains($0) }
            // bevorzugt ab .10, damit typische Geräteadressen (.1 – .9) frei bleiben
            let candidates = all.filter { (Net.toUInt($0) ?? 0) & 255 >= 10 } + all.filter { (Net.toUInt($0) ?? 0) & 255 < 10 }
            var result: String?
            var checked = reachable
            if reachable {
                var i = 0
                while i < candidates.count && result == nil && i < 512 {
                    let batch = Array(candidates[i..<min(i + 32, candidates.count)])
                    let alive = Net.sweep(batch)
                    let arp = Net.arpTable()
                    result = batch.first { !alive.contains($0) && arp[$0] == nil }
                    i += 32
                }
            } else {
                result = candidates.first
                checked = false
            }
            DispatchQueue.main.async {
                self.findingFreeIP = false
                if result == nil {
                    self.alert("Keine freie IP gefunden", "In diesem Netz scheint alles belegt zu sein.")
                } else if !checked {
                    let net = Net.fromUInt((Net.toUInt(ref) ?? 0) & (Net.toUInt(mask) ?? 0))
                    self.alert("Vorschlag nicht geprüft",
                               "Dein Mac ist gerade nicht im Netz \(net)/\(prefix), deshalb konnte IP Switcher nicht prüfen, ob \(result!) frei ist. Die Konfliktprüfung beim Aktivieren warnt dich, falls die Adresse belegt ist.")
                }
                completion(result)
            }
        }
    }

    // MARK: Profile anlegen

    func profileFromCurrent() -> Profile {
        let svc = primary.isEmpty ? (userServices.first ?? "Wi-Fi") : primary
        let aliasStates = Net.aliasServices(of: svc, in: services).compactMap { states[$0] }
        let n = Net.makeConfig(service: svc, state: states[svc] ?? NetState(), aliases: aliasStates)
        return Profile(name: "Neues Profil", networks: [n])
    }

    func newProfile(group: String = "") -> Profile {
        let svc = primary.isEmpty ? (userServices.first ?? "Wi-Fi") : primary
        return Profile(name: "Neues Profil", networks: [NetConfig(service: svc)], group: group)
    }

    func addProfile(_ p: Profile) {
        profiles.append(p)
        selectedID = p.id
    }

    func duplicate(_ p: Profile) {
        var c = p
        c.id = UUID()
        c.name += " Kopie"
        c.autoOnLink = ""
        c.autoSSID = ""
        addProfile(c)
    }

    func delete(_ id: UUID) {
        if selectedID == id { selectedID = nil }
        profiles.removeAll { $0.id == id }
    }

    // MARK: Import / Export

    func exportProfiles(group: String?) {
        let list = group == nil ? profiles : profiles.filter { $0.group == group }
        guard !list.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.title = "Profile exportieren"
        panel.allowedContentTypes = [ProfileFile.type]
        let base = (group?.isEmpty == false ? group! : "IP-Switcher Profile")
        panel.nameFieldStringValue = base.replacingOccurrences(of: "/", with: "-") + ".ipswitcher"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ProfileFile.encode(list).write(to: url, options: .atomic)
        } catch {
            alert("Export fehlgeschlagen", error.localizedDescription)
        }
    }

    func importWithPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Profile importieren"
        panel.allowedContentTypes = [ProfileFile.type, .json]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    func importFiles(_ urls: [URL]) {
        var added = 0
        var updated = 0
        var missing = Set<String>()
        let known = userServices
        for url in urls {
            guard let data = try? Data(contentsOf: url), let list = ProfileFile.decode(data) else {
                alert("Import fehlgeschlagen", "»\(url.lastPathComponent)« ist keine IP-Switcher-Datei.")
                continue
            }
            for var p in list {
                if !known.isEmpty {
                    for n in p.networks where !known.contains(n.service) { missing.insert(n.service) }
                }
                if let i = profiles.firstIndex(where: { $0.name == p.name && $0.group == p.group }) {
                    p.id = profiles[i].id
                    profiles[i] = p
                    updated += 1
                } else {
                    if profiles.contains(where: { $0.id == p.id }) { p.id = UUID() }
                    profiles.append(p)
                    added += 1
                }
            }
        }
        guard added + updated > 0 else { return }
        var text = "\(added) neu, \(updated) aktualisiert."
        if !missing.isEmpty {
            text += "\n\nDiese Anschlüsse gibt es auf diesem Mac nicht: " + missing.sorted().joined(separator: ", ")
                + ".\nBitte in den betroffenen Profilen den passenden Anschluss wählen."
        }
        NotificationCenter.default.post(name: .openWindowRequest, object: "manager")
        info("Profile importiert", text)
    }

    // MARK: Einstellungen

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            alert("Autostart konnte nicht geändert werden", error.localizedDescription)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setPasswordless(_ on: Bool) {
        if on {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Ohne Passwort umschalten?"
            a.informativeText = "IP Switcher legt dafür einmalig eine Regel in /etc/sudoers.d an. Danach darf dein Benutzer die Netzwerkeinstellungen ohne Passwort ändern – das gilt auch für andere Programme, die unter deinem Benutzer laufen. Du kannst das hier jederzeit wieder ausschalten."
            a.addButton(withTitle: "Einschalten")
            a.addButton(withTitle: "Abbrechen")
            guard a.runModal() == .alertFirstButtonReturn else {
                passwordless = Privileged.passwordlessInstalled
                return
            }
        }
        switch Privileged.setPasswordless(on) {
        case .success, .failure(.cancelled):
            break
        case .failure(.failed(let msg)):
            alert("Einstellung konnte nicht geändert werden", msg)
        }
        passwordless = Privileged.passwordlessInstalled
    }

    // MARK: Meldungen

    func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        a.runModal()
    }

    func info(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .informational
        a.runModal()
    }

    func notify(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
