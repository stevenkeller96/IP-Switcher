// IP Switcher – Befehle mit Admin-Rechten ausführen

import Foundation

enum PrivilegeError: Error {
    case cancelled
    case failed(String)
}

enum Privileged {
    static let sudoersPath = "/etc/sudoers.d/ipswitcher"
    static var passwordlessInstalled: Bool { FileManager.default.fileExists(atPath: sudoersPath) }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func asEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Shell-Befehl mit macOS-Passwortdialog ausführen (Hauptthread)
    static func runAsAdmin(_ script: String, prompt: String = "IP Switcher möchte die Netzwerkeinstellungen ändern.") -> Result<Void, PrivilegeError> {
        let source = "do shell script \"\(asEscape(script))\" with prompt \"\(asEscape(prompt))\" with administrator privileges"
        guard let apple = NSAppleScript(source: source) else {
            return .failure(.failed("AppleScript konnte nicht erstellt werden."))
        }
        var err: NSDictionary?
        let out = apple.executeAndReturnError(&err)
        if let err = err {
            if (err[NSAppleScript.errorNumber] as? Int) == -128 { return .failure(.cancelled) }
            return .failure(.failed(err[NSAppleScript.errorMessage] as? String ?? "Unbekannter Fehler"))
        }
        if let text = out.stringValue, text.contains("** Error") { return .failure(.failed(text)) }
        return .success(())
    }

    static func apply(_ commands: [[String]], reason: String? = nil,
                      completion: @escaping (Result<Void, PrivilegeError>) -> Void) {
        guard !commands.isEmpty else {
            DispatchQueue.main.async { completion(.success(())) }
            return
        }
        let full = commands.map { [Net.tool] + $0 }
        let flush = [["/usr/bin/dscacheutil", "-flushcache"], ["/usr/bin/killall", "-HUP", "mDNSResponder"]]

        if passwordlessInstalled {
            DispatchQueue.global(qos: .userInitiated).async {
                var result: Result<Void, PrivilegeError> = .success(())
                for c in full {
                    let r = Net.run("/usr/bin/sudo", ["-n"] + c)
                    if r.status != 0 || r.output.contains("** Error") {
                        result = .failure(.failed(r.output.trimmingCharacters(in: .whitespacesAndNewlines)))
                        break
                    }
                }
                for c in flush { Net.run("/usr/bin/sudo", ["-n"] + c) }
                DispatchQueue.main.async { completion(result) }
            }
        } else {
            let chain = full.map { $0.map(shellQuote).joined(separator: " ") }.joined(separator: " && ")
            let tail = flush.map { $0.joined(separator: " ") }.joined(separator: "; ")
            let script = "\(chain) && { \(tail); true; } 2>/dev/null"
            var prompt = "IP Switcher möchte die Netzwerkeinstellungen ändern."
            if let r = reason { prompt += " (Automatisch: \(r))" }
            DispatchQueue.main.async { completion(runAsAdmin(script, prompt: prompt)) }
        }
    }

    static func setPasswordless(_ on: Bool) -> Result<Void, PrivilegeError> {
        guard on else { return runAsAdmin("/bin/rm -f \(sudoersPath)") }
        let rule = """
        # Von IP Switcher angelegt: Netzwerkeinstellungen ohne Passwort umschalten.
        # Entfernen: in IP Switcher den Schalter ausschalten oder diese Datei löschen.
        \(NSUserName()) ALL=(root) NOPASSWD: /usr/sbin/networksetup, /usr/bin/dscacheutil -flushcache, /usr/bin/killall -HUP mDNSResponder

        """
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ipswitcher.sudoers")
        do { try rule.write(to: tmp, atomically: true, encoding: .utf8) }
        catch { return .failure(.failed(error.localizedDescription)) }
        let t = shellQuote(tmp.path)
        return runAsAdmin("/usr/sbin/visudo -cf \(t) && /usr/bin/install -m 0440 -o root -g wheel \(t) \(sudoersPath)")
    }
}
