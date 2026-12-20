#!/bin/bash
# Installe (ou met à jour) côté Mac, SANS root et SANS toucher à Tailscale :
#   - jeton de session dashboard dédié (fichier 0600) si absent ;
#   - LaunchAgent ai.hermes.dashboard      : hermes dashboard 127.0.0.1:9120 ;
#   - LaunchAgent ai.hermes.mobile-gw      : proxy liste blanche 127.0.0.1:9121 ;
#   - copie figée du proxy dans ~/.hermes/mobile-gw/bin (le dépôt peut changer de branche).
# Aucune écoute iroh n'est activée ici : voir README.md § Écoute iroh (`iroh_listen_port` dans config.json).
# La publication (`tailscale serve --https=8443`) et l'ACL restent conditionnées à une revue de sécurité
# préalable : voir README.md § Ouverture.
set -euo pipefail
umask 077

HERE="$(cd "$(dirname "$0")" && pwd)"
# Racine machine (pas $HERMES_HOME : un shell de profil pointerait vers ~/.hermes/profiles/<p>)
HH="${HERMES_ROOT:-$HOME/.hermes}"
GW="$HH/mobile-gw"
SEC="$HH/secrets/dashboard"
LA="$HOME/Library/LaunchAgents"
UID_N="$(id -u)"
HERMES_BIN="$HH/hermes-agent/.hermes/bin/hermes"

mkdir -p "$GW/bin" "$SEC" "$HH/logs"
chmod 700 "$GW" "$GW/bin" "$HH/secrets" "$SEC"

if [ ! -s "$SEC/session-token" ]; then
  /usr/bin/python3 -c 'import secrets; print(secrets.token_urlsafe(48))' > "$SEC/session-token"
fi
chmod 600 "$SEC/session-token"

install -m 0700 "$HERE/hermes_mobile_gw.py" "$GW/bin/hermes_mobile_gw.py"
[ -f "$GW/config.json" ] || install -m 0600 "$HERE/config.example.json" "$GW/config.json"
chmod 600 "$GW/config.json"

/usr/bin/python3 - "$LA" "$HH" "$HERMES_BIN" <<'PY'
import os, plistlib, sys
la, hh, hermes = sys.argv[1:]
logs = os.path.join(hh, "logs")
path = "%s/hermes-agent/.hermes/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" % hh
agents = {
  "ai.hermes.dashboard": {
    "ProgramArguments": [hermes, "dashboard", "--host", "127.0.0.1", "--port", "9120", "--no-open", "--skip-build"],
    "EnvironmentVariables": {"PATH": path, "HERMES_HOME": hh,
        "HERMES_DASHBOARD_SESSION_TOKEN": "file:%s/secrets/dashboard/session-token" % hh},
    "KeepAlive": {"SuccessfulExit": False}, "ThrottleInterval": 30, "Umask": 0o077,
    "StandardOutPath": logs + "/dashboard.log", "StandardErrorPath": logs + "/dashboard.error.log"},
  "ai.hermes.mobile-gw": {
    "ProgramArguments": ["/usr/bin/python3", "%s/mobile-gw/bin/hermes_mobile_gw.py" % hh, "serve"],
    "EnvironmentVariables": {"HERMES_MOBILE_GW_HOME": "%s/mobile-gw" % hh, "PATH": "/usr/local/bin:/usr/bin:/bin"},
    "KeepAlive": True, "ThrottleInterval": 60, "Umask": 0o077,
    "StandardOutPath": logs + "/mobile-gw.log", "StandardErrorPath": logs + "/mobile-gw.log"},
}
for label, spec in agents.items():
    spec.update(Label=label, RunAtLoad=True, WorkingDirectory=hh, LimitLoadToSessionType=["Aqua", "Background"])
    fn = os.path.join(la, label + ".plist")
    with open(fn, "wb") as f:
        plistlib.dump(spec, f)
    os.chmod(fn, 0o644)
    print(fn)
PY

for label in ai.hermes.dashboard ai.hermes.mobile-gw; do
  launchctl bootout "gui/$UID_N/$label" 2>/dev/null || true
  # bootout est asynchrone : attendre le déchargement, sinon bootstrap échoue (EIO 5)
  for _ in $(seq 1 40); do launchctl print "gui/$UID_N/$label" >/dev/null 2>&1 || break; sleep 0.5; done
  launchctl bootstrap "gui/$UID_N" "$LA/$label.plist"
done
sleep 3
launchctl print "gui/$UID_N/ai.hermes.mobile-gw" | /usr/bin/awk '/state =/{print "mobile-gw:", $0; exit}'
launchctl print "gui/$UID_N/ai.hermes.dashboard" | /usr/bin/awk '/state =/{print "dashboard:", $0; exit}'
