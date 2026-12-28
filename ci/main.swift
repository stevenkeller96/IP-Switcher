// Selbsttest auf dem GitHub-Mac: echte macOS-Ausgaben parsen und Umschalt-Befehle ausprobieren
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "OK   \(what)" : "FAIL \(what)")
    if !ok { failures += 1 }
}

// --- Rechenhilfen
check(Net.normalizeMask("/16") == "255.255.0.0", "normalizeMask /16")
check(Net.normalizeMask("24") == "255.255.255.0", "normalizeMask 24")
check(Net.normalizeMask("") == "255.255.255.0", "normalizeMask leer")
check(Net.prefixLength("255.255.255.0") == 24, "prefixLength /24")
check(Net.prefixLength("255.255.0.0") == 16, "prefixLength /16")
check(Net.prefixLength("255.0.255.0") == nil, "prefixLength ungültig")
check(Net.prefixLength("255.255.255.255") == 32, "prefixLength /32")
check(Net.splitCIDR("10.0.0.5/16").ip == "10.0.0.5" && Net.splitCIDR("10.0.0.5/16").mask == "255.255.0.0", "splitCIDR")
check(Net.hostRange("192.168.1.77", mask: "255.255.255.0").hosts.count == 254, "hostRange /24")
let big = Net.hostRange("169.254.3.9", mask: "255.255.0.0")
check(big.limited && big.hosts.first == "169.254.3.1" && big.hosts.count == 254, "hostRange /16 begrenzt")
check(Net.sameSubnet("10.0.1.5", "10.0.200.1", mask: "255.255.0.0"), "sameSubnet")
if let a = Net.aliasInfo(Net.aliasName("USB 10/100/1000 LAN", 3)) {
    check(a.base == "USB 10/100/1000 LAN" && a.number == 3, "aliasInfo")
} else { check(false, "aliasInfo") }
check(Net.aliasInfo("Ethernet") == nil, "aliasInfo normaler Dienst")
check(Net.normalizeMAC("0:1d:c1:a:b:c") == "00:1D:C1:0A:0B:0C", "normalizeMAC")
var li = LinkInfo(device: "en5", exists: true, active: true, media: "autoselect (1000baseT <full-duplex>)")
check(li.speedText == "1 Gbit/s, Vollduplex", "speedText 1G: \(li.speedText)")
li.media = "autoselect (2500Base-T <full-duplex>)"
check(li.speedText == "2.5 Gbit/s, Vollduplex", "speedText 2.5G: \(li.speedText)")
li.media = "autoselect (100baseTX <half-duplex>)"
check(li.speedText == "100 Mbit/s, Halbduplex", "speedText 100M: \(li.speedText)")

// --- altes Profilformat (Version 1)
let legacy = """
[{"id":"6F7C0C1E-1111-4C1B-9A4E-0123456789AB","name":"Büro","service":"Ethernet","mode":"manual","ip":"192.168.10.50","subnet":"255.255.255.0","router":"192.168.10.1","dns":"1.1.1.1","searchDomains":""}]
"""
if let old = try? JSONDecoder().decode([Profile].self, from: Data(legacy.utf8)), let p = old.first {
    check(p.networks.count == 1 && p.networks[0].ip == "192.168.10.50" && p.networks[0].router == "192.168.10.1", "altes Format übernommen")
    let round = try! ProfileFile.encode(old)
    check(ProfileFile.decode(round)?.first?.name == "Büro", "Export/Import Rundlauf")
} else { check(false, "altes Format lesbar") }

// --- echte Ausgaben dieses Macs
let svcs = Net.services()
let order = Net.serviceOrder()
let devs = Net.devices()
print("Dienste:", svcs)
print("Reihenfolge:", order)
print("Geräte:", devs)
check(!svcs.isEmpty, "Dienste gelesen")
check(Set(order) == Set(svcs), "Reihenfolge enthält alle Dienste")
let prim = Net.primaryService(devices: devs, order: order)
print("Primär:", prim ?? "nil")
check(prim != nil, "Primärdienst erkannt")
for s in svcs { print("Zustand \(s):", Net.state(of: s)) }
let links = Net.links()
for (d, l) in links.sorted(by: { $0.key < $1.key }) {
    print("Link \(d): aktiv=\(l.active) media=\(l.media) speed=\(l.speedText) mac=\(l.mac)")
}
if let p = prim, let d = devs[p] { check(links[d]?.active == true, "Link des Primärdienstes aktiv") }
print("ARP:", Net.arpTable())

// --- Netz-Scan / Hersteller
Vendors.shared.ensureLoaded()
check(Vendors.shared.loaded, "Herstellerliste geladen")
print("Hersteller 00:1D:C1 →", Vendors.shared.lookup("00:1D:C1:12:34:56") ?? "nil")
print("Hersteller 00:0E:DD →", Vendors.shared.lookup("00:0E:DD:12:34:56") ?? "nil")
if let p = prim {
    let st = Net.state(of: p)
    if Net.isIPv4(st.ip) {
        let t0 = Date()
        let r = Net.hostRange(st.ip, mask: Net.prefixLength(st.subnet) != nil ? st.subnet : "255.255.255.0")
        let alive = Net.sweep(Array(r.hosts.prefix(254)))
        print("Sweep: \(alive.count) antworten von \(min(r.hosts.count, 254)) in \(Int(Date().timeIntervalSince(t0))) s:", alive.sorted())
        check(true, "Sweep lief")
    }
}

// --- Umschalten: Zusatz-IP und VLAN auf dem Primärdienst (ohne die Hauptverbindung anzufassen)
func sudoRun(_ cmds: [[String]]) {
    for c in cmds {
        let r = Net.run("/usr/bin/sudo", ["-n", Net.tool] + c)
        print("$ networksetup \(c.joined(separator: " ")) → \(r.status) \(r.output.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}
func onlyExtras(_ cmds: [[String]], keep base: String) -> [[String]] {
    cmds.filter { c in
        guard c.count >= 2 else { return false }
        if c[0] == "-ordernetworkservices" { return false }
        if c[0] == "-duplicatenetworkservice" { return true }
        return c[1] != base   // Befehle für den Hauptdienst weglassen
    }
}
if let base = prim, CommandLine.arguments.contains("--write") {
    var n = NetConfig(service: base)
    n.aliases = [IPAlias(ip: "10.77.0.5", subnet: "/24")]
    var v = NetConfig(service: base, mode: .manual)
    v.vlan = 77
    v.ip = "10.78.0.5/24"
    let vlanDevs = Net.vlanCapableDevices()
    print("VLAN-fähig:", Net.run(Net.tool, ["-listdevicesthatsupportVLAN"]).output, vlanDevs)
    let vlanOK = devs[base].map { vlanDevs.contains($0) } ?? false
    if !vlanOK {
        do {
            _ = try Net.plan(Profile(name: "V", networks: [v]), services: svcs, order: order, devices: devs, vlanDevices: vlanDevs)
            check(false, "VLAN auf nicht fähigem Anschluss wird abgelehnt")
        } catch {
            check(error.localizedDescription.contains("unterstützt laut macOS keine VLANs"), "VLAN sauber abgelehnt: \(error.localizedDescription)")
        }
    }
    let prof = Profile(name: "CI", networks: vlanOK ? [n, v] : [n])
    do {
        let cmds = try Net.plan(prof, services: svcs, order: order, devices: devs, vlanDevices: vlanDevs)
        print("Plan:"); cmds.forEach { print("  ", $0) }
        sudoRun(onlyExtras(cmds, keep: base))
        let after = Net.services()
        print("Dienste danach:", after)
        let aliasSvc = Net.aliasName(base, 2)
        check(after.contains(aliasSvc), "Zusatz-IP-Dienst angelegt")
        check(Net.state(of: aliasSvc).ip == "10.77.0.5", "Zusatz-IP gesetzt: \(Net.state(of: aliasSvc))")
        let vlanSvc = v.target
        if vlanOK {
            check(after.contains(vlanSvc), "VLAN-Dienst »\(vlanSvc)« angelegt")
            check(Net.state(of: vlanSvc).ip == "10.78.0.5", "VLAN-IP gesetzt: \(Net.state(of: vlanSvc))")
        }
        let st = Net.state(of: aliasSvc)
        let alias = Profile(name: "A", networks: [Net.makeConfig(service: base, state: Net.state(of: base), aliases: [st])])
        print("Zusatz-IP als Profil gelesen:", alias.summary)
        print(Net.run(Net.tool, ["-listVLANs"]).output)
        print(Net.run("/sbin/ifconfig", ["-a"]).output)

        // Aufräumen über den Plan ohne Zusatz-IP → Dienst muss entfernt werden
        let clean = try Net.plan(Profile(name: "CI2", networks: [NetConfig(service: base)]), services: after, order: Net.serviceOrder(), devices: Net.devices())
        sudoRun(onlyExtras(clean, keep: base))
        check(!Net.services().contains(aliasSvc), "Zusatz-IP-Dienst wieder entfernt")
        if let dev = devs[base] { sudoRun([["-deleteVLAN", vlanSvc, dev, "77"]]) }
        print("Dienste am Ende:", Net.services())
    } catch {
        check(false, "Plan: \(error.localizedDescription)")
    }
}

print(failures == 0 ? "\nALLE TESTS OK" : "\n\(failures) TEST(S) FEHLGESCHLAGEN")
exit(failures == 0 ? 0 : 1)
