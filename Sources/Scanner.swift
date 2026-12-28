// IP Switcher – Netz-Scan: welche Geräte antworten im aktuellen Subnetz?

import Foundation

struct ScanHost: Identifiable, Hashable {
    var id: String { ip }
    var ip: String
    var mac = ""
    var vendor = ""
    var ping = false
    var isSelf = false
    var isRouter = false

    var note: String {
        var parts: [String] = []
        if isSelf { parts.append("Dieser Mac") }
        if isRouter { parts.append("Router") }
        if !ping && !isSelf { parts.append("antwortet nicht auf Ping") }
        return parts.joined(separator: " · ")
    }
}

final class Scanner: ObservableObject {
    @Published var hosts: [ScanHost] = []
    @Published var running = false
    @Published var progress = 0.0
    @Published var info = ""
    private var cancelled = false

    func cancel() { cancelled = true }

    func scan(service: String, model: AppModel) {
        guard !running else { return }
        let st = model.states[service] ?? NetState()
        guard Net.isIPv4(st.ip) else {
            info = "»\(service)« hat gerade keine IP-Adresse."
            return
        }
        let dev = model.devices[service] ?? ""
        let mask = Net.prefixLength(st.subnet) != nil ? st.subnet : "255.255.255.0"
        let ownMAC = model.links[dev]?.mac ?? ""
        let router = st.router
        running = true
        cancelled = false
        progress = 0
        hosts = []
        info = "Suche läuft …"

        DispatchQueue.global(qos: .userInitiated).async {
            Vendors.shared.ensureLoaded()
            let range = Net.hostRange(st.ip, mask: mask)
            let total = Double(max(range.hosts.count, 1))
            let alive = Net.sweep(range.hosts, shouldStop: { [weak self] in self?.cancelled ?? true }) { done in
                DispatchQueue.main.async { self.progress = Double(done) / total }
            }
            let arp = Net.arpTable()

            var found: [String: ScanHost] = [:]
            for ip in alive { found[ip] = ScanHost(ip: ip, ping: true) }
            for (ip, e) in arp where (dev.isEmpty || e.device == dev)
                && Net.sameSubnet(ip, st.ip, mask: mask) && !Net.isMulticastMAC(e.mac) {
                var h = found[ip] ?? ScanHost(ip: ip)
                h.mac = e.mac
                found[ip] = h
            }
            var me = found[st.ip] ?? ScanHost(ip: st.ip, ping: true)
            me.mac = ownMAC
            me.isSelf = true
            found[st.ip] = me

            var list = Array(found.values)
            for i in list.indices {
                if !list[i].mac.isEmpty { list[i].vendor = Vendors.shared.lookup(list[i].mac) ?? "" }
                list[i].isRouter = !router.isEmpty && list[i].ip == router
            }
            list.sort { (Net.toUInt($0.ip) ?? 0) < (Net.toUInt($1.ip) ?? 0) }

            var notes: [String] = []
            if range.limited, let first = range.hosts.first, let last = range.hosts.last {
                let pre = Net.prefixLength(mask).map { "/\($0)" } ?? ""
                notes.append("Großes Netz (\(pre)): gepingt wurde \(first) – \(last). Andere Geräte erscheinen, sobald sie sich im Netz gemeldet haben.")
            }
            if !Vendors.shared.loaded { notes.append("Herstellerliste nicht verfügbar – sie wird geladen, sobald der Mac Internet hat.") }

            DispatchQueue.main.async {
                self.hosts = list
                self.running = false
                self.progress = 1
                self.info = notes.joined(separator: "  ")
            }
        }
    }
}
