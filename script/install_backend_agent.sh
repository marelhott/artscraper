#!/usr/bin/env bash
# Instalace/odinstalace backendu ArtScraperu jako per-user LaunchAgent.
#
# Proč: když ArtScraper.app (podepsaná, spuštěná z /Applications) spouští
# gui_app.py jako svůj child proces, Pinterest TLS handshaky intermitentně
# zamrzají (hardened-runtime / XPC_SERVICE_NAME omezení child subprocessů).
# Backend spuštěný nezávisně přes launchd tento problém nemá.
#
# Použití:
#   ./script/install_backend_agent.sh install   # nainstaluje + spustí
#   ./script/install_backend_agent.sh uninstall # odinstaluje
#   ./script/install_backend_agent.sh status    # stav agenta
set -euo pipefail

LABEL="cz.mulenmara.ArtScraper.backend"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PYTHON="$ROOT_DIR/.venv/bin/python3"
GUI_APP="$ROOT_DIR/gui_app.py"
PORT="${ARTSCRAPER_PORT:-5050}"

cmd="${1:-install}"

generate_plist() {
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PYTHON}</string>
        <string>${GUI_APP}</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${ROOT_DIR}</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PORT</key>
        <string>${PORT}</string>
        <key>PYTHONUNBUFFERED</key>
        <string>1</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ThrottleInterval</key>
    <integer>5</integer>
    <key>StandardOutPath</key>
    <string>/tmp/artscraper-backend.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/artscraper-backend.err</string>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF
}

backend_ready() {
  "$PYTHON" - "$PORT" <<'PYTHON'
import os, sys, urllib.request
from pathlib import Path
try:
    root = Path(os.environ.get("PINTEREST_DL_APP_ROOT", Path.home() / ".pinterest-dl-app"))
    token = (root / "backend-token").read_text().strip()
    request = urllib.request.Request(f"http://127.0.0.1:{sys.argv[1]}/api/login/status",
                                     headers={"Authorization": f"Bearer {token}"})
    with urllib.request.urlopen(request, timeout=3) as response:
        sys.exit(0 if response.status == 200 else 1)
except Exception:
    sys.exit(1)
PYTHON
}

case "$cmd" in
  install)
    if [[ ! -x "$PYTHON" ]]; then
      echo "✗ .venv python nenalezen na $PYTHON" >&2
      echo "  Vytvoř ho: python3 -m venv .venv && .venv/bin/pip install -r requirements.txt" >&2
      exit 1
    fi
    if [[ ! -f "$GUI_APP" ]]; then
      echo "✗ gui_app.py nenalezen na $GUI_APP" >&2
      exit 1
    fi
    mkdir -p "$(dirname "$PLIST")"
    generate_plist > "$PLIST"
    echo "✓ plist zapsán: $PLIST"

    # unload staré verze pokud běží, pak load nové
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    launchctl enable "gui/$(id -u)/$LABEL"
    launchctl kickstart -k "gui/$(id -u)/$LABEL"
    echo "✓ LaunchAgent načten a spuštěn (port $PORT)"
    echo "  Logy: /tmp/artscraper-backend.log a /tmp/artscraper-backend.err"
    sleep 2
    if backend_ready; then
      echo "✓ backend odpovídá na http://127.0.0.1:${PORT}"
    else
      echo "⚠ backend ještě nedostupní — zkontroluj /tmp/artscraper-backend.err"
    fi
    ;;
  uninstall)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "✓ LaunchAgent odinstalován"
    ;;
  status)
    if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
      echo "✓ agent je zaveden"
      launchctl print "gui/$(id -u)/$LABEL" | grep -E "state|pid|last exit" | head
    else
      echo "✗ agent není zaveden"
    fi
    if backend_ready; then
      echo "✓ backend odpovídá"
    else
      echo "✗ backend nedostupný na portu $PORT"
    fi
    ;;
  *)
    echo "usage: $0 [install|uninstall|status]" >&2
    exit 2
    ;;
esac
