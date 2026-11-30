#!/usr/bin/env bash
# Puente de red Mac -> Minikube (driver docker en macOS).
#
# Problema: Docker Desktop solo publica los puertos del nodo minikube en 127.0.0.1
# con un puerto aleatorio (p. ej. 127.0.0.1:52097 -> 32443/tcp), así que NPM Plus no
# puede llegar al clúster.
# Solución: socat escucha en la IP LAN del Mac, acepta SOLO conexiones desde NPM Plus
# (range=NPM_IP/32) y reenvía TCP (TLS extremo a extremo hasta argocd-server) al puerto
# publicado del NodePort 32443, resuelto en cada arranque.
#
# Uso:
#   mac-bridge.sh run        # proceso en primer plano (lo invoca launchd)
#   mac-bridge.sh install    # instala/actualiza el LaunchAgent (requiere APPLY=1)
#   mac-bridge.sh uninstall
#   mac-bridge.sh listen-test  # listener temporal 60 s para probar NPM -> Mac
source "$(dirname "$0")/lib.sh"
require MAC_LAN_IP BRIDGE_PORT NPM_IP

NODEPORT="${NODEPORT:-32443}"
LABEL="es.fibermancha.cncf-lab.argocd-bridge"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
SCRIPT="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

case "${1:-}" in
  run)
    require_cmd socat docker
    hostport="$(docker port "${MINIKUBE_PROFILE:-cncf-lab}" "${NODEPORT}/tcp" | grep -m1 '^127.0.0.1:' | cut -d: -f2)"
    [[ -n "$hostport" ]] || die "minikube no publica ${NODEPORT}/tcp"
    log "puente ${MAC_LAN_IP}:${BRIDGE_PORT} (solo ${NPM_IP}) -> 127.0.0.1:${hostport} (NodePort ${NODEPORT})"
    exec socat "TCP-LISTEN:${BRIDGE_PORT},bind=${MAC_LAN_IP},reuseaddr,fork,range=${NPM_IP}/32" \
               "TCP:127.0.0.1:${hostport}"
    ;;
  install)
    require_cmd socat
    plan "instalar LaunchAgent ${PLIST}"
    applying || exit 0
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>${SCRIPT}</string><string>run</string></array>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>15</integer>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/argocd-bridge.log</string>
  <key>StandardOutPath</key><string>$HOME/Library/Logs/argocd-bridge.log</string>
</dict></plist>
EOF
    launchctl bootout "gui/$(id -u)/${LABEL}" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    log "LaunchAgent cargado"
    ;;
  uninstall)
    plan "desinstalar LaunchAgent ${LABEL}"
    applying || exit 0
    launchctl bootout "gui/$(id -u)/${LABEL}" 2>/dev/null || true
    rm -f "$PLIST"
    ;;
  listen-test)
    require_cmd python3
    log "Escuchando 60 s en http://${MAC_LAN_IP}:${BRIDGE_PORT}/ — lanza el curl desde el host de NPM Plus"
    python3 -m http.server "$BRIDGE_PORT" --bind "$MAC_LAN_IP" --directory "$(mktemp -d)" & pid=$!
    sleep 60; kill "$pid" 2>/dev/null || true
    ;;
  *) die "uso: $0 run|install|uninstall|listen-test" ;;
esac
