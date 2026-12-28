// IP Switcher – Menüleiste

import SwiftUI
import AppKit

struct MenuLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showNameInMenuBar") private var showName = true

    var title: String {
        if let p = model.activeProfile { return p.name }
        let ip = model.primaryState.ip
        return ip.isEmpty ? "Offline" : ip
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: model.busy ? "arrow.triangle.2.circlepath" : "network")
            if showName { Text(title) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openWindowRequest)) { note in
            WindowHelper.show(openWindow, note.object as? String ?? "manager")
        }
    }
}

struct MenuContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showNameInMenuBar") private var showName = true
    @AppStorage("openWindowAtLaunch") private var openAtLaunch = true

    var body: some View {
        let st = model.primaryState
        Group {
            Text("\(model.primary.isEmpty ? "Kein Netzwerk" : model.primary): \(st.ip.isEmpty ? "keine IP" : st.ip)")
            Text("\(st.mode?.label ?? "–") · Router \(st.router.isEmpty ? "–" : st.router) · DNS \(st.dns.isEmpty ? "automatisch" : st.dns.joined(separator: ", "))")
            if let l = model.link(for: model.primary), l.active, !l.speedText.isEmpty {
                Text("Verbindung: \(l.speedText)")
            }
            if let s = model.ssid { Text("WLAN: \(s)") }
            Text("Öffentliche IP: \(model.publicIP ?? "–")")
        }

        Divider()

        Group {
            if model.profiles.isEmpty {
                Text("Noch keine Profile")
            }
            ForEach(model.profiles.filter { $0.group.isEmpty }) { p in
                profileToggle(p)
            }
            ForEach(model.groups.filter { !$0.isEmpty }, id: \.self) { g in
                let members = model.profiles.filter { $0.group == g }
                Menu(members.contains { model.isActive($0) } ? "✓ \(g)" : g) {
                    ForEach(members) { p in profileToggle(p) }
                }
            }
        }

        Divider()

        Group {
            if let s = model.lastSnapshot {
                Button("Zurück: \(s.label) (\(s.date.formatted(date: .omitted, time: .shortened)))") {
                    DispatchQueue.main.async { model.undo() }
                }
            }
            Menu("Auf DHCP stellen") {
                ForEach(model.userServices, id: \.self) { s in
                    Button(s) { DispatchQueue.main.async { model.setDHCP(s) } }
                }
            }
            Button("Netz-Scan …") { WindowHelper.show(openWindow, "scan") }
            Button("Aktuelle Einstellung als Profil sichern …") {
                model.addProfile(model.profileFromCurrent())
                WindowHelper.show(openWindow)
            }
            Button("Fenster öffnen …") { WindowHelper.show(openWindow) }
                .keyboardShortcut(",")
        }

        Divider()

        Group {
            Toggle("Automatisch umschalten", isOn: $model.autoSwitch)
            Toggle("Fenster beim Start öffnen", isOn: $openAtLaunch)
            Toggle("Profilname in der Menüleiste", isOn: $showName)
            Toggle("Beim Anmelden starten", isOn: Binding(
                get: { model.launchAtLogin },
                set: { on in DispatchQueue.main.async { model.setLaunchAtLogin(on) } }))
            Toggle("Ohne Passwortabfrage umschalten", isOn: Binding(
                get: { model.passwordless },
                set: { on in DispatchQueue.main.async { model.setPasswordless(on) } }))
        }

        Divider()

        Button("IP Switcher beenden") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func profileToggle(_ p: Profile) -> some View {
        Toggle(isOn: Binding(get: { model.isActive(p) },
                             set: { _ in DispatchQueue.main.async { model.apply(p) } })) {
            Text(p.name)
        }
    }
}
