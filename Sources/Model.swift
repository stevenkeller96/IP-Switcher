// IP Switcher – Datenmodell

import Foundation
import UniformTypeIdentifiers

enum IPMode: String, Codable, CaseIterable, Identifiable {
    case dhcp, manual
    var id: String { rawValue }
    var label: String { self == .dhcp ? "DHCP" : "Manuell" }
}

/// Zusätzliche IP auf demselben Anschluss (wird als duplizierter Netzwerkdienst angelegt)
struct IPAlias: Codable, Identifiable, Hashable {
    var id = UUID()
    var ip = ""
    var subnet = "255.255.255.0"

    init(ip: String = "", subnet: String = "255.255.255.0") {
        self.ip = ip
        self.subnet = subnet
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        ip = (try? c.decode(String.self, forKey: .ip)) ?? ""
        subnet = (try? c.decode(String.self, forKey: .subnet)) ?? "255.255.255.0"
    }

    var ipValue: String { Net.splitCIDR(ip).ip }
    var maskValue: String { Net.splitCIDR(ip).mask ?? Net.normalizeMask(subnet) }
}

/// Einstellung für einen Netzwerkdienst (Anschluss) innerhalb eines Profils
struct NetConfig: Codable, Identifiable, Hashable {
    var id = UUID()
    var service: String              // Netzwerkdienst; bei VLAN der Anschluss, auf dem das VLAN liegt
    var vlan: Int = 0                // 0 = kein VLAN
    var mode: IPMode = .dhcp
    var ip = ""
    var subnet = "255.255.255.0"
    var router = ""
    var dns = ""                     // leer = automatisch
    var searchDomains = ""           // leer = automatisch
    var aliases: [IPAlias] = []

    init(service: String, mode: IPMode = .dhcp) {
        self.service = service
        self.mode = mode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        service = (try? c.decode(String.self, forKey: .service)) ?? ""
        vlan = (try? c.decode(Int.self, forKey: .vlan)) ?? 0
        mode = (try? c.decode(IPMode.self, forKey: .mode)) ?? .dhcp
        ip = (try? c.decode(String.self, forKey: .ip)) ?? ""
        subnet = (try? c.decode(String.self, forKey: .subnet)) ?? "255.255.255.0"
        router = (try? c.decode(String.self, forKey: .router)) ?? ""
        dns = (try? c.decode(String.self, forKey: .dns)) ?? ""
        searchDomains = (try? c.decode(String.self, forKey: .searchDomains)) ?? ""
        aliases = (try? c.decode([IPAlias].self, forKey: .aliases)) ?? []
    }

    /// Name des Netzwerkdienstes, der tatsächlich eingestellt wird
    var target: String { vlan > 0 ? Net.vlanName(service, vlan) : service }
    var ipValue: String { Net.splitCIDR(ip).ip }
    var maskValue: String { Net.splitCIDR(ip).mask ?? Net.normalizeMask(subnet) }
    var dnsList: [String] { Net.splitList(dns) }
    var searchList: [String] { Net.splitList(searchDomains) }

    var summary: String {
        var s = vlan > 0 ? "\(service) VLAN \(vlan)" : service
        switch mode {
        case .dhcp:
            s += " · DHCP"
        case .manual:
            s += " · \(ipValue.isEmpty ? "–" : ipValue)"
            if let p = Net.prefixLength(maskValue) { s += "/\(p)" }
            if !router.isEmpty { s += " → \(router)" }
        }
        if !aliases.isEmpty { s += " +\(aliases.count) IP" }
        return s
    }
}

struct Profile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var group = ""
    var networks: [NetConfig]
    var internetVia = ""     // Dienst, der in der Reihenfolge nach oben kommt; leer = nicht ändern
    var autoOnLink = ""      // Dienst: wenn dort ein Kabel verbunden wird → Profil aktivieren
    var autoSSID = ""        // WLAN-Name: wenn verbunden → Profil aktivieren

    init(name: String, networks: [NetConfig], group: String = "") {
        self.name = name
        self.networks = networks
        self.group = group
    }

    enum CodingKeys: String, CodingKey {
        case id, name, group, networks, internetVia, autoOnLink, autoSSID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Profil"
        group = (try? c.decode(String.self, forKey: .group)) ?? ""
        internetVia = (try? c.decode(String.self, forKey: .internetVia)) ?? ""
        autoOnLink = (try? c.decode(String.self, forKey: .autoOnLink)) ?? ""
        autoSSID = (try? c.decode(String.self, forKey: .autoSSID)) ?? ""
        if let nets = try? c.decode([NetConfig].self, forKey: .networks) {
            networks = nets
        } else {
            // Format von Version 1: ein Netzwerk direkt im Profil
            networks = [try NetConfig(from: decoder)]
        }
    }

    var summary: String { networks.map(\.summary).joined(separator: "  +  ") }
    var hasAutoRule: Bool { !autoOnLink.isEmpty || !autoSSID.isEmpty }
}

/// Zustand vor dem letzten Umschalten (für »Zurück«)
struct Snapshot: Codable {
    var profile: Profile
    var date: Date
    var label: String
}

/// Datei zum Teilen von Profilen (.ipswitcher)
struct ProfileFile: Codable {
    var app = "IP Switcher"
    var format = 2
    var profiles: [Profile]

    static let type = UTType(exportedAs: "local.ipswitcher.profiles", conformingTo: .json)

    static func encode(_ list: [Profile]) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(ProfileFile(profiles: list))
    }

    static func decode(_ data: Data) -> [Profile]? {
        if let f = try? JSONDecoder().decode(ProfileFile.self, from: data) { return f.profiles }
        return try? JSONDecoder().decode([Profile].self, from: data)
    }
}

/// Aktueller Zustand eines Netzwerkdienstes
struct NetState: Equatable {
    var mode: IPMode? = nil
    var ip = ""
    var subnet = ""
    var router = ""
    var dns: [String] = []      // leer = automatisch
    var search: [String] = []   // leer = automatisch
}

/// Verbindungsstatus einer Schnittstelle (en0, en5 …)
struct LinkInfo: Equatable {
    var device = ""
    var exists = false
    var active = false
    var media = ""
    var mac = ""

    var speedText: String {
        guard let open = media.firstIndex(of: "("), let close = media.lastIndex(of: ")"), open < close else { return "" }
        let inner = String(media[media.index(after: open)..<close])
        let digits = String(inner.prefix { $0.isNumber || $0 == "." })
        guard var value = Double(digits) else { return "" }
        let rest = inner.dropFirst(digits.count)
        if rest.hasPrefix("G") || rest.hasPrefix("g") { value *= 1000 }
        func fmt(_ v: Double) -> String {
            v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
        }
        var s = value >= 1000 ? "\(fmt(value / 1000)) Gbit/s" : "\(fmt(value)) Mbit/s"
        if inner.contains("full-duplex") { s += ", Vollduplex" } else if inner.contains("half-duplex") { s += ", Halbduplex" }
        return s
    }

    var statusText: String {
        if !exists { return "nicht vorhanden (Adapter ausgesteckt?)" }
        if !active { return "nicht verbunden" }
        let sp = speedText
        return sp.isEmpty ? "verbunden" : "verbunden · \(sp)"
    }
}

enum AppPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("IP Switcher", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
}
