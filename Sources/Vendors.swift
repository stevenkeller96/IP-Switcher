// IP Switcher – Hersteller zu MAC-Adressen (Herstellerliste von Wireshark bzw. IEEE)

import Foundation

final class Vendors {
    static let shared = Vendors()

    private var map24: [String: String] = [:]
    private var map28: [String: String] = [:]
    private var map36: [String: String] = [:]
    private let lock = NSLock()
    private(set) var loaded = false

    private let cacheURL = AppPaths.support.appendingPathComponent("hersteller.txt")
    private let sources = [
        "https://www.wireshark.org/download/automated/data/manuf",
        "https://standards-oui.ieee.org/oui/oui.csv",
    ]

    /// Lädt die Liste (Cache, sonst Download). Im Hintergrund aufrufen.
    func ensureLoaded() {
        lock.lock()
        let done = loaded
        lock.unlock()
        if done { return }

        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: cacheURL.path)
        let age = (attrs?[.modificationDate] as? Date).map { Date().timeIntervalSince($0) } ?? .infinity
        if age < 90 * 24 * 3600, let text = try? String(contentsOf: cacheURL, encoding: .utf8) {
            parse(text)
            return
        }
        for src in sources {
            if let text = download(src), text.count > 10_000 {
                try? text.write(to: cacheURL, atomically: true, encoding: .utf8)
                parse(text)
                return
            }
        }
        // offline: alter Cache ist besser als nichts
        if let text = try? String(contentsOf: cacheURL, encoding: .utf8) { parse(text) }
    }

    private func download(_ s: String) -> String? {
        guard let url = URL(string: s) else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var result: String?
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("IP Switcher", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let data = data, (resp as? HTTPURLResponse)?.statusCode == 200 {
                result = String(decoding: data, as: UTF8.self)
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 25)
        return result
    }

    private func parse(_ text: String) {
        var m24: [String: String] = [:]
        var m28: [String: String] = [:]
        var m36: [String: String] = [:]
        let isCSV = text.hasPrefix("Registry,")
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("#") || line.isEmpty { continue }
            if isCSV {
                // MA-L,001DC1,"Audinate Pty L",Adresse
                let cols = csvColumns(line)
                guard cols.count >= 3, cols[1].count == 6 else { continue }
                m24[cols[1].uppercased()] = cols[2]
                continue
            }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 2 else { continue }
            let name = cols.count >= 3 && !cols[2].isEmpty ? cols[2] : cols[1]
            var key = cols[0]
            var bits = 24
            if let slash = key.firstIndex(of: "/") {
                bits = Int(key[key.index(after: slash)...]) ?? 24
                key = String(key[..<slash])
            }
            let hex = key.replacingOccurrences(of: ":", with: "")
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: ".", with: "")
                .uppercased()
            switch bits {
            case 28: m28[String(hex.prefix(7))] = name
            case 36: m36[String(hex.prefix(9))] = name
            default: if hex.count >= 6 { m24[String(hex.prefix(6))] = name }
            }
        }
        lock.lock()
        map24 = m24
        map28 = m28
        map36 = m36
        loaded = !m24.isEmpty
        lock.unlock()
    }

    private func csvColumns(_ line: String) -> [String] {
        var cols: [String] = []
        var cur = ""
        var quoted = false
        for ch in line {
            if ch == "\"" { quoted.toggle() }
            else if ch == "," && !quoted { cols.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        cols.append(cur)
        return cols.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    func lookup(_ mac: String) -> String? {
        let hex = mac.replacingOccurrences(of: ":", with: "").uppercased()
        guard hex.count >= 6 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let v = map36[String(hex.prefix(9))] { return v }
        if let v = map28[String(hex.prefix(7))] { return v }
        if let v = map24[String(hex.prefix(6))] { return v }
        if let b = UInt8(hex.prefix(2), radix: 16), b & 2 == 2 { return "zufällige / private Adresse" }
        return nil
    }
}
