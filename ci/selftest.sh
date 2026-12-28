#!/bin/bash
# Selbsttest auf dem GitHub-Mac
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p out

echo "== Selbsttest kompilieren"
xcrun swiftc -Onone Sources/Model.swift Sources/Net.swift Sources/Vendors.swift ci/SelfTest.swift -o selftest || exit 1

echo "== Selbsttest ausführen"
./selftest --write
rc=$?

echo "== App kurz starten (Absturz-Check + Bildschirmfoto)"
if [ -d "dist/IP Switcher.app" ]; then
  "dist/IP Switcher.app/Contents/MacOS/IPSwitcher" > out/app-run.log 2>&1 &
  pid=$!
  sleep 10
  screencapture -x out/screenshot.png 2>/dev/null || echo "kein Bildschirmfoto möglich"
  if kill -0 $pid 2>/dev/null; then
    echo "OK   App läuft nach 10 s noch"
    kill $pid
  else
    echo "FAIL App ist abgestürzt"
    cat out/app-run.log
    rc=1
  fi
fi
exit $rc
