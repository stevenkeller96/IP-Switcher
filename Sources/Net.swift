// IP Switcher – Netzwerk lesen, planen, prüfen

import Foundation

struct PlanError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

struct ArpEntry: Equatable {
    var mac: String
    var device: String
}

enum Net {
    static let tool = "/usr/sbin/networksetup"

    // MARK: Prozesse

    @discardableResult
    static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func lines(_ s: String) -> [String] {
        s.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func splitList(_ s: String) -> [String] {
        s.components(separatedBy: CharacterSet(charactersIn: " ,;\t\n")).filter { !$0.isEmpty }
    }

    private static func value(_ line: String, _ key: String) -> String? {
        guard line.hasPrefix(key) else { return nil }
        let v = String(line.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
        return (v == "none" || v == "(null)") ? "" : v
    }

    // MARK: Dienste

    static func services() -> [String] {
        Array(lines(run(tool, ["-listallnetworkservices"]).output).dropFirst())
            .map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 }
    }

    /// Dienste in der Reihenfolge der Systemeinstellungen
    static func serviceOrder() -> [String] {
        lines(run(tool, ["-listnetworkserviceorder"]).output).compactMap { line in
            guard line.hasPrefix("("), !line.hasPrefix("(Hardware"), let close = line.firstIndex(of: ")") else { return nil }
            let name = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
    }

    /// Dienst → Schnittstelle (z.B. "Ethernet" → "en5")
    static func devices() -> [String: String] {
        var map: [String: String] = [:]
        var current: String?
        for line in lines(run(tool, ["-listnetworkserviceorder"]).output) {
            if line.hasPrefix("(Hardware") {
                if let cur = current, let r = line.range(of: "Device: ") {
                    let dev = line[r.upperBound...].prefix { $0 != ")" && $0 != "," && $0 != " " }
                    if !dev.isEmpty { map[cur] = String(dev) }
                }
            } else if line.hasPrefix("("), let close = line.firstIndex(of: ")") {
                current = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return map
    }

    static func state(of service: String) -> NetState {
        var s = NetState()
        for line in lines(run(tool, ["-getinfo", service]).output) {
            if line.hasPrefix("DHCP Configuration") { s.mode = .dhcp }
            else if line.hasPrefix("Manual") { s.mode = .manual }
            else if s.ip.isEmpty, let v = value(line, "IP address:") { s.ip = v }
            else if s.subnet.isEmpty, let v = value(line, "Subnet mask:") { s.subnet = v }
            else if s.router.isEmpty, let v = value(line, "Router:") { s.router = v }
        }
        let dns = run(tool, ["-getdnsservers", service]).output
        if !dns.contains("aren't any") && !dns.contains("Error") { s.dns = lines(dns) }
        let search = run(tool, ["-getsearchdomains", service]).output
        if !search.contains("aren't any") && !search.contains("Error") { s.search = lines(search) }
        return s
    }

    /// Dienst, über den gerade die Standardroute (Internet) läuft
    static func primaryService(devices: [String: String], order: [String]) -> String? {
        let route = lines(run("/sbin/route", ["-n", "get", "default"]).output)
        guard let dev = route.compactMap({ value($0, "interface:") }).first, !dev.isEmpty else { return nil }
        return order.first { devices[$0] == dev && aliasInfo($0) == nil } ?? order.first { devices[$0] == dev }
    }

    /// Schnittstelle → Verbindungsstatus (aus ifconfig)
    static func links() -> [String: LinkInfo] {
        var out: [String: LinkInfo] = [:]
        var cur: LinkInfo?
        func push() { if let c = cur { out[c.device] = c } }
        for raw in run("/sbin/ifconfig", ["-a"]).output.components(separatedBy: "\n") {
            if let first = raw.first, !first.isWhitespace, raw.contains("flags="), let colon = raw.firstIndex(of: ":") {
                push()
                cur = LinkInfo(device: String(raw[..<colon]), exists: true, active: raw.contains("RUNNING"))
                continue
            }
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("status:") {
                cur?.active = (line == "status: active")
            } else if line.hasPrefix("media:") {
                cur?.media = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("ether ") {
                cur?.mac = normalizeMAC(String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)) ?? ""
            }
        }
        push()
        return out
    }

    // MARK: Namen für VLAN- und Zusatz-IP-Dienste

    static func vlanName(_ parent: String, _ tag: Int) -> String { "\(parent) VLAN \(tag)" }

    static let aliasMarker = " (IP Switcher #"

    static func aliasName(_ base: String, _ n: Int) -> String { "\(base)\(aliasMarker)\(n))" }

    static func aliasInfo(_ name: String) -> (base: String, number: Int)? {
        guard name.hasSuffix(")"), let r = name.range(of: aliasMarker, options: .backwards) else { return nil }
        let num = name[r.upperBound..<name.index(before: name.endIndex)]
        guard let n = Int(num) else { return nil }
        return (String(name[..<r.lowerBound]), n)
    }

    // MARK: Adressen

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            part.count >= 1 && part.count <= 3
                && part.allSatisfy { $0.isASCII && $0.isNumber }
                && (Int(part) ?? 999) <= 255
        }
    }

    static func isIP(_ s: String) -> Bool {
        if isIPv4(s) { return true }
        return s.contains(":") && s.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == "." || $0 == "%" || $0.isLetter || $0.isNumber) }
    }

    static func toUInt(_ ip: String) -> UInt32? {
        guard isIPv4(ip) else { return nil }
        var v: UInt32 = 0
        for part in ip.split(separator: ".") {
            guard let b = UInt32(part) else { return nil }
            v = (v << 8) | b
        }
        return v
    }

    static func fromUInt(_ v: UInt32) -> String {
        "\((v >> 24) & 255).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)"
    }

    static func maskFromPrefix(_ n: Int) -> String {
        guard n > 0 else { return "0.0.0.0" }
        guard n < 32 else { return "255.255.255.255" }
        return fromUInt(UInt32.max << UInt32(32 - n))
    }

    /// Präfixlänge einer Maske (255.255.255.0 → 24); nil, wenn keine gültige Maske
    static func prefixLength(_ mask: String) -> Int? {
        guard let v = toUInt(mask) else { return nil }
        let ones = (~v).leadingZeroBitCount
        let expected: UInt32 = ones == 0 ? 0 : (ones >= 32 ? UInt32.max : UInt32.max << UInt32(32 - ones))
        return v == expected ? ones : nil
    }

    /// "/16", "16" oder "255.255.0.0" → "255.255.0.0"; leer → 255.255.255.0
    static func normalizeMask(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "255.255.255.0" }
        if t.hasPrefix("/") { t.removeFirst() }
        if let n = Int(t), (0...32).contains(n) { return maskFromPrefix(n) }
        return t
    }

    /// "10.0.0.5/16" → ("10.0.0.5", "255.255.0.0")
    static func splitCIDR(_ s: String) -> (ip: String, mask: String?) {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let slash = t.firstIndex(of: "/") else { return (t, nil) }
        let ip = String(t[..<slash])
        let pre = String(t[t.index(after: slash)...])
        if let n = Int(pre), (0...32).contains(n) { return (ip, maskFromPrefix(n)) }
        return (ip, nil)
    }

    static func sameSubnet(_ a: String, _ b: String, mask: String) -> Bool {
        guard let x = toUInt(a), let y = toUInt(b), let m = toUInt(mask) else { return false }
        return (x & m) == (y & m)
    }

    /// Alle Hostadressen eines Netzes; bei sehr großen Netzen nur das /24 um die eigene Adresse
    static func hostRange(_ ip: String, mask: String, limit: Int = 1024) -> (hosts: [String], limited: Bool) {
        guard let a = toUInt(ip), let m = toUInt(mask) else { return ([], false) }
        let net = a & m
        let bc = net | ~m
        guard bc > net, bc - net > 1 else { return ([], false) }
        var lo = net + 1
        var hi = bc - 1
        var limited = false
        if hi - lo + 1 > UInt32(limit) {
            limited = true
            let base = a & 0xFFFF_FF00
            lo = base + 1
            hi = base + 254
        }
        return ((lo...hi).map(fromUInt), limited)
    }

    static func normalizeMAC(_ s: String) -> String? {
        let parts = s.split(separator: ":")
        guard parts.count == 6 else { return nil }
        var out: [String] = []
        for p in parts {
            guard p.count <= 2, let v = UInt8(p, radix: 16) else { return nil }
            out.append(String(format: "%02X", v))
        }
        return out.joined(separator: ":")
    }

    static func isMulticastMAC(_ mac: String) -> Bool {
        guard let b = UInt8(mac.prefix(2), radix: 16) else { return false }
        return b & 1 == 1
    }

    // MARK: Erreichbarkeit

    static func ping(_ ip: String, timeoutMs: Int = 700) -> Bool {
        run("/sbin/ping", ["-c", "1", "-n", "-q", "-t", "2", "-W", String(timeoutMs), ip]).status == 0
    }

    static func arpTable() -> [String: ArpEntry] {
        var r: [String: ArpEntry] = [:]
        for line in lines(run("/usr/sbin/arp", ["-an"]).output) {
            // ? (192.168.1.20) at 0:1d:c1:a:b:c on en5 ifscope [ethernet]
            guard let o = line.firstIndex(of: "("), let cl = line.firstIndex(of: ")"), o < cl else { continue }
            let ip = String(line[line.index(after: o)..<cl])
            let parts = line.split(separator: " ").map(String.init)
            guard let atI = parts.firstIndex(of: "at"), atI + 1 < parts.count else { continue }
            guard let mac = normalizeMAC(parts[atI + 1]), mac != "FF:FF:FF:FF:FF:FF" else { continue }
            var dev = ""
            if let onI = parts.firstIndex(of: "on"), onI + 1 < parts.count { dev = parts[onI + 1] }
            r[ip] = ArpEntry(mac: mac, device: dev)
        }
        return r
    }

    /// Viele Adressen parallel anpingen; gibt die antwortenden zurück
    static func sweep(_ ips: [String], concurrency: Int = 48,
                      shouldStop: @escaping () -> Bool = { false },
                      progress: ((Int) -> Void)? = nil) -> Set<String> {
        let lock = NSLock()
        var alive = Set<String>()
        var done = 0
        let queue = DispatchQueue(label: "ipswitcher.sweep", attributes: .concurrent)
        let sem = DispatchSemaphore(value: concurrency)
        let group = DispatchGroup()
        for ip in ips {
            if shouldStop() { break }
            sem.wait()
            group.enter()
            queue.async {
                let ok = shouldStop() ? false : ping(ip, timeoutMs: 600)
                lock.lock()
                if ok { alive.insert(ip) }
                done += 1
                let d = done
                lock.unlock()
                progress?(d)
                sem.signal()
                group.leave()
            }
        }
        group.wait()
        return alive
    }

    /// IPs des Profils, die schon von einem anderen Gerät benutzt werden
    static func conflicts(for p: Profile, ownIPs: Set<String>) -> [String] {
        var ips: [String] = []
        for n in p.networks {
            if n.mode == .manual { ips.append(n.ipValue) }
            ips += n.aliases.map(\.ipValue)
        }
        var out: [String] = []
        for ip in ips where isIPv4(ip) && !ownIPs.contains(ip) {
            let alive = ping(ip, timeoutMs: 800)
            let mac = arpTable()[ip]?.mac
            if alive || mac != nil {
                var s = ip
                if let m = mac {
                    s += "  –  \(m)"
                    if let v = Vendors.shared.lookup(m) { s += " (\(v))" }
                }
                out.append(s)
            }
        }
        return out
    }

    // MARK: Profil → Befehle

    static func makeConfig(service: String, state s: NetState, aliases: [NetState]) -> NetConfig {
        var n = NetConfig(service: service, mode: s.mode ?? .dhcp)
        if n.mode == .manual {
            if s.ip.isEmpty {
                n.mode = .dhcp
            } else {
                n.ip = s.ip
                n.subnet = s.subnet.isEmpty ? "255.255.255.0" : s.subnet
                n.router = s.router
            }
        }
        n.dns = s.dns.joined(separator: " ")
        n.searchDomains = s.search.joined(separator: " ")
        n.aliases = aliases.compactMap { a in
            a.ip.isEmpty ? nil : IPAlias(ip: a.ip, subnet: a.subnet.isEmpty ? "255.255.255.0" : a.subnet)
        }
        return n
    }

    /// Zusatz-IP-Dienste eines Dienstes, sortiert nach Nummer
    static func aliasServices(of base: String, in services: [String]) -> [String] {
        services.compactMap { name -> (Int, String)? in
            guard let info = aliasInfo(name), info.base == base else { return nil }
            return (info.number, name)
        }
        .sorted { $0.0 < $1.0 }
        .map { $0.1 }
    }

    /// Aktuelle Einstellung der Dienste, die ein Profil ändert – für »Zurück«
    static func snapshot(for p: Profile, services: [String], primary: String?) -> Profile {
        var nets: [NetConfig] = []
        var seen = Set<String>()
        for n in p.networks where !seen.contains(n.target) {
            seen.insert(n.target)
            guard services.contains(n.target) else { continue }   // neues VLAN: nichts zurückzusetzen
            let aliasStates = aliasServices(of: n.target, in: services).map { state(of: $0) }
            nets.append(makeConfig(service: n.target, state: state(of: n.target), aliases: aliasStates))
        }
        var snap = Profile(name: "Vorherige Einstellung", networks: nets)
        if !p.internetVia.isEmpty, let prim = primary { snap.internetVia = prim }
        return snap
    }

    /// Schnittstellen, auf denen macOS VLANs anlegen kann
    static func vlanCapableDevices() -> Set<String> {
        let out = run(tool, ["-listdevicesthatsupportVLAN"]).output
        let words = out.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return Set(words)
    }

    /// Alle networksetup-Aufrufe, die ein Profil braucht
    static func plan(_ p: Profile, services: [String], order: [String], devices: [String: String],
                     vlanDevices: Set<String>? = nil) throws -> [[String]] {
        var c: [[String]] = []
        var created: [String] = []
        var removed = Set<String>()
        var known = Set(services)

        for n in p.networks {
            let t = n.target

            if n.vlan > 0 && !known.contains(t) {
                guard let dev = devices[n.service], !dev.isEmpty else {
                    throw PlanError("Für »\(n.service)« wurde keine Schnittstelle gefunden – ist der Adapter eingesteckt?")
                }
                if let capable = vlanDevices, !capable.contains(dev) {
                    throw PlanError("»\(n.service)« (\(dev)) unterstützt laut macOS keine VLANs. Manche USB- und Thunderbolt-Adapter können das nicht – bitte einen anderen Anschluss wählen.")
                }
                c.append(["-createVLAN", t, dev, String(n.vlan)])
                created.append(t)
                known.insert(t)
            }

            switch n.mode {
            case .dhcp:
                c.append(["-setdhcp", t])
            case .manual:
                var a = ["-setmanual", t, n.ipValue, n.maskValue]
                if !n.router.isEmpty { a.append(n.router) }
                c.append(a)
            }
            c.append(["-setdnsservers", t] + (n.dnsList.isEmpty ? ["Empty"] : n.dnsList))
            c.append(["-setsearchdomains", t] + (n.searchList.isEmpty ? ["Empty"] : n.searchList))

            for (i, a) in n.aliases.enumerated() {
                let name = aliasName(t, i + 2)
                if !known.contains(name) {
                    c.append(["-duplicatenetworkservice", t, name])
                    created.append(name)
                    known.insert(name)
                }
                c.append(["-setnetworkserviceenabled", name, "on"])
                c.append(["-setmanual", name, a.ipValue, a.maskValue])
                c.append(["-setdnsservers", name, "Empty"])
            }
            for s in services {
                if let info = aliasInfo(s), info.base == t, info.number > n.aliases.count + 1 {
                    c.append(["-removenetworkservice", s])
                    removed.insert(s)
                }
            }
        }

        if !p.internetVia.isEmpty {
            var o = order.filter { !removed.contains($0) }
            for s in created where !o.contains(s) { o.append(s) }
            if let i = o.firstIndex(of: p.internetVia) {
                o.remove(at: i)
                o.insert(p.internetVia, at: 0)
                c.append(["-ordernetworkservices"] + o)
            }
        }
        return c
    }

    static func fetchPublicIP(_ done: @escaping (String?) -> Void) {
        guard let url = URL(string: "https://api.ipify.org") else { return done(nil) }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let ip = data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            DispatchQueue.main.async { done((ip ?? "").isEmpty ? nil : ip) }
        }.resume()
    }
}
