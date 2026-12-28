#!/bin/bash
# Baut "IP Switcher.app" aus dem Quellcode und legt sie in den Programme-Ordner.
# Einmalig per Doppelklick (bzw. Rechtsklick → Öffnen) ausführen.

cd "$(dirname "$0")" || exit 1
pause() { echo; read -n1 -s -r -p "Taste drücken zum Schließen …"; echo; }

echo "IP Switcher wird gebaut …"
echo

MAJOR=$(sw_vers -productVersion | cut -d. -f1)
if [ "$MAJOR" -lt 13 ]; then
  echo "IP Switcher braucht macOS 13 (Ventura) oder neuer."
  pause; exit 1
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Zum Bauen werden Apples »Command Line Tools« gebraucht (kostenlos, einmalig)."
  echo "Gleich erscheint ein Fenster – dort auf »Installieren« klicken."
  echo "Danach diese Datei einfach nochmal öffnen."
  xcode-select --install 2>/dev/null
  pause; exit 1
fi

APP="build/IP Switcher.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if ! xcrun swiftc -O -parse-as-library \
      -target "$(uname -m)-apple-macos13.0" \
      Sources/*.swift -o "$APP/Contents/MacOS/IPSwitcher"; then
  echo
  echo "✗ Bauen fehlgeschlagen. Bitte die Meldungen oben an Claude schicken."
  pause; exit 1
fi

codesign --force --deep --sign - "$APP" >/dev/null 2>&1

# laufende Version beenden und ersetzen
pkill -x IPSwitcher 2>/dev/null
sleep 1

DEST="/Applications"
if ! { rm -rf "$DEST/IP Switcher.app" && cp -R "$APP" "$DEST/"; } 2>/dev/null; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
  rm -rf "$DEST/IP Switcher.app"
  cp -R "$APP" "$DEST/"
fi

open "$DEST/IP Switcher.app"
echo "✓ Fertig! IP Switcher liegt in $DEST"
echo "  Das Netzwerk-Symbol erscheint oben rechts in der Menüleiste."
echo
echo "Dieses Fenster kannst du schließen."
