// IP Switcher – Hauptfenster, Profil-Editor, Netz-Scan

import SwiftUI
import AppKit

// MARK: - Hauptfenster

struct ManagerView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var selected: Profile? {
        guard let id = model.selectedID else { return nil }
        return model.profiles.first { $0.id == id }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                let groups = model.groups
                if groups.allSatisfy({ $0.isEmpty }) {
                    rows(model.profiles)
                } else {
                    ForEach(groups, id: \.self) { g in
                        Section(g.isEmpty ? "Ohne Gruppe" : g) {
                            rows(model.profiles.filter { $0.group == g })
                        }
                    }
                }
            }
            .onDeleteCommand {
                if let id = model.selectedID { model.delete(id) }
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 270)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                StatusPanel(model: model)
            }
        } detail: {
            if let id = model.selectedID, let current = model.profiles.first(where: { $0.id == id }) {
                ProfileEditor(model: model, profile: Binding(
                    get: { model.profiles.first(where: { $0.id == id }) ?? current },
                    set: { new in
                        if let i = model.profiles.firstIndex(where: { $0.id == id }) { model.profiles[i] = new }
                    }))
                    .id(id)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "network").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("Profil links auswählen oder mit + anlegen").foregroundStyle(.secondary)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button { if let p = selected { model.apply(p) } } label: {
                    Label("Aktivieren", systemImage: "play.fill")
                }
                .help("Ausgewähltes Profil aktivieren")
                .disabled(selected == nil || model.busy)

                Button { model.undo() } label: {
                    Label("Zurück", systemImage: "arrow.uturn.backward")
                }
                .help(model.lastSnapshot.map { "Zurück zur Einstellung \($0.label)" } ?? "Noch nichts zum Zurücksetzen")
                .disabled(model.lastSnapshot == nil || model.busy)

                Button { WindowHelper.show(openWindow, "scan") } label: {
                    Label("Netz-Scan", systemImage: "dot.radiowaves.left.and.right")
                }
                .help("Geräte im Netz suchen")

                Button { model.addProfile(model.newProfile(group: selected?.group ?? "")) } label: {
                    Label("Neues Profil", systemImage: "plus")
                }
                .help("Neues Profil")

                Menu {
                    Button("Aktuelle Einstellung als Profil übernehmen") { model.addProfile(model.profileFromCurrent()) }
                    if let p = selected { Button("»\(p.name)« duplizieren") { model.duplicate(p) } }
                    Divider()
                    Button("Profile importieren …") { model.importWithPanel() }
                    Button("Alle Profile exportieren …") { model.exportProfiles(group: nil) }
                    ForEach(model.groups.filter { !$0.isEmpty }, id: \.self) { g in
                        Button("Gruppe »\(g)« exportieren …") { model.exportProfiles(group: g) }
                    }
                    Divider()
                    Button("Status aktualisieren") { model.refresh() }
                } label: {
                    Label("Mehr", systemImage: "ellipsis.circle")
                }
                .help("Importieren, Exportieren, Duplizieren")
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            model.refresh()
        }
        .onDisappear { WindowHelper.updatePolicy() }
    }

    @ViewBuilder
    private func rows(_ list: [Profile]) -> some View {
        ForEach(list) { p in
            ProfileRow(profile: p, active: model.isActive(p))
                .tag(p.id)
                .contextMenu {
                    Button("Aktivieren") { model.apply(p) }
                    Button("Duplizieren") { model.duplicate(p) }
                    Divider()
                    Button("Löschen", role: .destructive) { model.delete(p.id) }
                }
        }
    }
}

struct ProfileRow: View {
    let profile: Profile
    let active: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(active ? Color.green : Color.secondary.opacity(0.3))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(profile.name)
                    if profile.hasAutoRule {
                        Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("Wird automatisch aktiviert")
                    }
                }
                Text(profile.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

struct StatusPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let st = model.primaryState
        let link = model.link(for: model.primary)
        VStack(spacing: 0) {
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text("AKTUELLE VERBINDUNG")
                    .font(.caption2).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Circle()
                        .fill(st.ip.isEmpty ? Color.red : Color.green)
                        .frame(width: 8, height: 8)
                    Text(model.primary.isEmpty ? "Kein Netzwerk" : model.primary)
                        .font(.headline)
                }
                Text(st.ip.isEmpty ? "keine IP" : "\(st.ip)\(Net.prefixLength(st.subnet).map { "/\($0)" } ?? "")  ·  \(st.mode?.label ?? "–")")
                    .font(.system(.callout, design: .monospaced))
                Text("Router: \(st.router.isEmpty ? "–" : st.router)")
                    .font(.caption).foregroundStyle(.secondary)
                Text("DNS: \(st.dns.isEmpty ? "automatisch" : st.dns.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
                if let l = link, l.active, !l.speedText.isEmpty {
                    Text("Verbindung: \(l.speedText)").font(.caption).foregroundStyle(.secondary)
                }
                if let s = model.ssid {
                    Text("WLAN: \(s)").font(.caption).foregroundStyle(.secondary)
                }
                Text("Öffentlich: \(model.publicIP ?? "–")")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Auf DHCP stellen") { model.setDHCP(model.primary) }
                        .disabled(model.primary.isEmpty || model.busy)
                    if model.lastSnapshot != nil {
                        Button("Zurück") { model.undo() }
                            .disabled(model.busy)
                            .help(model.lastSnapshot.map { "Zurück zur Einstellung \($0.label)" } ?? "")
                    }
                }
                .controlSize(.small)
                .padding(.top, 6)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.bar)
    }
}

// MARK: - Profil bearbeiten

struct ProfileEditor: View {
    @ObservedObject var model: AppModel
    @Binding var profile: Profile

    var otherGroups: [String] { model.groups.filter { !$0.isEmpty && $0 != profile.group } }

    var linkOptions: [String] {
        var o = model.userServices
        if !profile.autoOnLink.isEmpty && !o.contains(profile.autoOnLink) { o.append(profile.autoOnLink) }
        return o
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $profile.name)
                LabeledContent("Gruppe") {
                    HStack(spacing: 6) {
                        TextField("Gruppe", text: $profile.group, prompt: Text("keine – z.B. Projekt oder Venue"))
                            .labelsHidden()
                        if !otherGroups.isEmpty || !profile.group.isEmpty {
                            Menu {
                                ForEach(otherGroups, id: \.self) { g in
                                    Button(g) { profile.group = g }
                                }
                                if !profile.group.isEmpty {
                                    Divider()
                                    Button("Keine Gruppe") { profile.group = "" }
                                }
                            } label: {
                                Image(systemName: "folder")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Vorhandene Gruppe wählen")
                        }
                    }
                }
            }

            ForEach($profile.networks) { $net in
                NetworkSection(model: model, net: $net, canRemove: profile.networks.count > 1) {
                    let removedTarget = net.target
                    let removedID = net.id
                    profile.networks.removeAll { $0.id == removedID }
                    if profile.internetVia == removedTarget { profile.internetVia = "" }
                }
            }

            Section {
                Button {
                    let used = Set(profile.networks.map(\.service))
                    let next = model.userServices.first { !used.contains($0) } ?? model.userServices.first ?? "Wi-Fi"
                    profile.networks.append(NetConfig(service: next))
                } label: {
                    Label("Weiteres Netzwerk hinzufügen", systemImage: "plus.circle")
                }
                Picker("Internet über", selection: $profile.internetVia) {
                    Text("Reihenfolge nicht ändern").tag("")
                    ForEach(Array(Set(profile.networks.map(\.target))).sorted(), id: \.self) { t in
                        Text(t).tag(t)
                    }
                }
            } header: {
                Text("Mehrere Netze")
            } footer: {
                Text("Beispiel: Kabel mit fester IP fürs Show-Netz plus WLAN mit DHCP fürs Internet. Der Dienst unter »Internet über« kommt in der Dienstreihenfolge nach oben. Ein Netz ohne Router wird nie fürs Internet benutzt.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("Wenn Kabel verbunden an", selection: $profile.autoOnLink) {
                    Text("aus").tag("")
                    ForEach(linkOptions, id: \.self) { s in Text(s).tag(s) }
                }
                LabeledContent("Im WLAN") {
                    HStack(spacing: 6) {
                        TextField("WLAN", text: $profile.autoSSID, prompt: Text("aus – WLAN-Name eintragen"))
                            .labelsHidden()
                        Button("Aktuelles") { takeCurrentSSID() }
                            .help("Name des WLANs übernehmen, mit dem der Mac gerade verbunden ist")
                    }
                }
                if !model.autoSwitch {
                    Label("Automatisches Umschalten ist im Menü gerade ausgeschaltet.", systemImage: "pause.circle")
                        .font(.caption).foregroundStyle(Color.orange)
                }
            } header: {
                Text("Automatisch aktivieren")
            } footer: {
                Text("Reagiert, wenn an diesem Anschluss ein Kabel verbunden oder der USB-Adapter mit Kabel eingesteckt wird, bzw. wenn sich der Mac mit diesem WLAN verbindet. Ein- und ausschalten im Menü unter »Automatisch umschalten«.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    if let problem = model.problems(profile) {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.orange)
                    } else if model.isActive(profile) {
                        Label("Aktiv", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.green)
                    }
                    Spacer()
                    Button("Löschen", role: .destructive) { model.delete(profile.id) }
                    Button("Aktivieren") { model.apply(profile) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.problems(profile) != nil || model.busy)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(profile.name.isEmpty ? "Profil" : profile.name)
    }

    private func takeCurrentSSID() {
        WiFi.shared.requestAuthorization()
        if let s = model.ssid ?? WiFi.shared.currentSSID() {
            profile.autoSSID = s
        } else if WiFi.shared.denied {
            model.alert("WLAN-Name nicht verfügbar",
                        "macOS gibt den WLAN-Namen nur frei, wenn IP Switcher die Ortungsdienste nutzen darf:\nSystemeinstellungen → Datenschutz & Sicherheit → Ortungsdienste → IP Switcher einschalten.")
        } else {
            model.alert("Kein WLAN gefunden",
                        "Der Mac ist gerade mit keinem WLAN verbunden – oder macOS fragt gleich nach der Erlaubnis für die Ortungsdienste. Danach nochmal »Aktuelles« klicken.")
        }
    }
}

struct NetworkSection: View {
    @ObservedObject var model: AppModel
    @Binding var net: NetConfig
    let canRemove: Bool
    let onRemove: () -> Void
    @State private var searching = false

    var options: [String] {
        var o = model.userServices
        if !net.service.isEmpty && !o.contains(net.service) { o.append(net.service) }
        return o
    }

    var link: LinkInfo? { model.link(for: net.target) ?? model.link(for: net.service) }

    var body: some View {
        Section {
            Picker("Anschluss", selection: $net.service) {
                ForEach(options, id: \.self) { s in Text(s).tag(s) }
            }
            LabeledContent("VLAN") {
                HStack(spacing: 8) {
                    Toggle("VLAN", isOn: Binding(
                        get: { net.vlan > 0 },
                        set: { on in net.vlan = on ? (net.vlan > 0 ? net.vlan : 10) : 0 }))
                        .labelsHidden()
                    if net.vlan > 0 {
                        TextField("Tag", value: $net.vlan, format: .number.grouping(.never), prompt: Text("Tag"))
                            .labelsHidden()
                            .frame(width: 70)
                        Text("Dienst »\(net.target)«").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Picker("IP-Adresse beziehen", selection: $net.mode) {
                ForEach(IPMode.allCases) { m in Text(m.label).tag(m) }
            }
            .pickerStyle(.segmented)

            if net.mode == .manual {
                LabeledContent("IP-Adresse") {
                    HStack(spacing: 6) {
                        TextField("IP-Adresse", text: $net.ip, prompt: Text("z.B. 192.168.1.50 oder 10.0.0.5/16"))
                            .labelsHidden()
                            .onSubmit { splitCIDRInput() }
                        Button {
                            splitCIDRInput()
                            searching = true
                            model.suggestFreeIP(for: net) { ip in
                                if let ip = ip { net.ip = ip }
                                searching = false
                            }
                        } label: {
                            if searching { ProgressView().controlSize(.small) } else { Text("Freie IP") }
                        }
                        .disabled(searching || model.findingFreeIP)
                        .help("Nächste freie Adresse in diesem Netz suchen")
                    }
                }
                LabeledContent("Subnetz") {
                    HStack(spacing: 6) {
                        TextField("Subnetz", text: $net.subnet, prompt: Text("255.255.255.0 oder /24"))
                            .labelsHidden()
                            .onSubmit { net.subnet = Net.normalizeMask(net.subnet) }
                        if let p = Net.prefixLength(net.maskValue) {
                            Text("/\(p)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                TextField("Router", text: $net.router, prompt: Text("optional – für Show-Netze leer lassen"))
            }

            TextField("DNS-Server", text: $net.dns, prompt: Text("automatisch"))
            TextField("Suchdomains", text: $net.searchDomains, prompt: Text("automatisch"))

            ForEach($net.aliases) { $alias in
                LabeledContent("Zusätzliche IP") {
                    HStack(spacing: 6) {
                        TextField("IP", text: $alias.ip, prompt: Text("z.B. 169.254.10.5"))
                            .labelsHidden()
                        TextField("Maske", text: $alias.subnet, prompt: Text("/16"))
                            .labelsHidden()
                            .frame(width: 120)
                            .onSubmit { alias.subnet = Net.normalizeMask(alias.subnet) }
                        Button {
                            let removeID = alias.id
                            net.aliases.removeAll { $0.id == removeID }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Zusätzliche IP entfernen")
                    }
                }
            }
            Button {
                net.aliases.append(IPAlias(subnet: net.mode == .manual ? net.maskValue : "255.255.0.0"))
            } label: {
                Label("Zusätzliche IP auf diesem Anschluss", systemImage: "plus")
            }
            .buttonStyle(.borderless)
        } header: {
            HStack(spacing: 6) {
                Circle()
                    .fill(link?.active == true ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text(net.target.isEmpty ? "Netzwerk" : net.target)
                if let l = link {
                    Text(l.statusText).foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                if canRemove {
                    Button("Entfernen", role: .destructive, action: onRemove)
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        } footer: {
            if !net.aliases.isEmpty {
                Text("Zusätzliche IPs legt IP Switcher als eigenen Netzwerkdienst an, z.B. »\(Net.aliasName(net.target, 2))«.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func splitCIDRInput() {
        let parts = Net.splitCIDR(net.ip)
        if let m = parts.mask {
            net.ip = parts.ip
            net.subnet = m
        }
    }
}

// MARK: - Netz-Scan

struct ScanView: View {
    @ObservedObject var model: AppModel
    @StateObject private var scanner = Scanner()
    @State private var service = ""
    @State private var selection = Set<String>()

    var candidates: [String] {
        model.services.filter { !(model.states[$0]?.ip ?? "").isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("Netz", selection: $service) {
                    if !candidates.contains(service) { Text(service.isEmpty ? "–" : service).tag(service) }
                    ForEach(candidates, id: \.self) { s in
                        let st = model.states[s] ?? NetState()
                        Text("\(s) – \(st.ip)\(Net.prefixLength(st.subnet).map { "/\($0)" } ?? "")").tag(s)
                    }
                }
                .frame(maxWidth: 420)
                Spacer()
                if scanner.running {
                    ProgressView(value: scanner.progress).frame(width: 150)
                    Button("Stopp") { scanner.cancel() }
                } else {
                    Button("Scannen") { scanner.scan(service: service, model: model) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(service.isEmpty)
                }
            }

            if let l = model.link(for: service) {
                Text("Schnittstelle \(l.device): \(l.statusText)\(l.mac.isEmpty ? "" : " · MAC \(l.mac)")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !scanner.info.isEmpty {
                Text(scanner.info).font(.caption).foregroundStyle(.secondary)
            }

            Table(scanner.hosts, selection: $selection) {
                TableColumn("IP-Adresse") { h in
                    Text(h.ip).font(.system(.body, design: .monospaced)).fontWeight(h.isSelf ? .semibold : .regular)
                }
                .width(min: 110, ideal: 130)
                TableColumn("MAC-Adresse") { h in
                    Text(h.mac.isEmpty ? "–" : h.mac).font(.system(.body, design: .monospaced))
                }
                .width(min: 140, ideal: 160)
                TableColumn("Hersteller") { h in
                    Text(h.vendor.isEmpty ? "–" : h.vendor)
                }
                TableColumn("Hinweis") { h in
                    Text(h.note).foregroundStyle(.secondary)
                }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                Button("IP kopieren") { copy(ids.sorted { (Net.toUInt($0) ?? 0) < (Net.toUInt($1) ?? 0) }.joined(separator: "\n")) }
                Button("Zeile kopieren") { copy(text(for: scanner.hosts.filter { ids.contains($0.ip) })) }
            }

            HStack {
                Text(scanner.hosts.isEmpty ? "Noch kein Scan" : "\(scanner.hosts.count) Geräte gefunden")
                Spacer()
                Button("Liste kopieren") { copy(text(for: scanner.hosts)) }
                    .disabled(scanner.hosts.isEmpty)
            }
            .font(.caption)
        }
        .padding()
        .frame(minWidth: 680, minHeight: 420)
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            if service.isEmpty { service = model.primary }
        }
        .onDisappear { WindowHelper.updatePolicy() }
    }

    private func text(for list: [ScanHost]) -> String {
        list.map { "\($0.ip)\t\($0.mac)\t\($0.vendor)\t\($0.note)" }.joined(separator: "\n")
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
