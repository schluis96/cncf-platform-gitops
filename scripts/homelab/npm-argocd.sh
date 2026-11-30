#!/usr/bin/env bash
# Crea/actualiza el proxy host argocd.fibermancha.es en NPM Plus.
#   upstream:  https://<MAC_LAN_IP>:<BRIDGE_PORT>  (puente launchd -> NodePort 32443)
#   TLS:       certificado Let's Encrypt existente/creado aparte (NPM_CERT_ID)
#   acceso:    lista de acceso solo-LAN (NPM_ACCESS_LIST_ID)
# Requisito previo: haber verificado NPM -> MAC_LAN_IP:BRIDGE_PORT (docs/argocd/03-comprobaciones.md).
source "$(dirname "$0")/lib.sh"
require_cmd curl jq
require NPM_URL NPM_IDENTITY NPM_SECRET NPM_CERT_ID NPM_ACCESS_LIST_ID MAC_LAN_IP BRIDGE_PORT

export NPM_IDENTITY NPM_SECRET
TOKEN="$(jq -nc '{identity:env.NPM_IDENTITY, secret:env.NPM_SECRET}' \
  | curl -fsS -H 'Content-Type: application/json' -d @- "${NPM_URL}/api/tokens" | jq -r .token)"
[[ -n "$TOKEN" && "$TOKEN" != null ]] || die "no se pudo autenticar contra NPM Plus"
AUTH_HDR="$(mktemp_private)"; printf 'Authorization: Bearer %s\n' "$TOKEN" >"$AUTH_HDR"
npm() { local m="$1" p="$2"; shift 2; curl -fsS -X "$m" -H @"$AUTH_HDR" -H 'Content-Type: application/json' "${NPM_URL}/api${p}" "$@"; }

BODY="$(jq -nc --arg d "$ARGOCD_HOST" --arg h "$MAC_LAN_IP" --argjson p "$BRIDGE_PORT" \
  --argjson c "$NPM_CERT_ID" --argjson a "$NPM_ACCESS_LIST_ID" '{
  domain_names:[$d], forward_scheme:"https", forward_host:$h, forward_port:$p,
  certificate_id:$c, ssl_forced:true, http2_support:true, hsts_enabled:true, hsts_subdomains:false,
  block_exploits:true, allow_websocket_upgrade:true, caching_enabled:false,
  access_list_id:$a, advanced_config:"", locations:[], meta:{}}')"

ID="$(npm GET /nginx/proxy-hosts | jq -r --arg d "$ARGOCD_HOST" '.[] | select(.domain_names | index($d)) | .id' | head -1)"
if [[ -z "$ID" ]]; then
  plan "crear proxy host ${ARGOCD_HOST} -> https://${MAC_LAN_IP}:${BRIDGE_PORT}"
  applying && npm POST /nginx/proxy-hosts -d "$BODY" >/dev/null
else
  plan "actualizar proxy host ${ID} (${ARGOCD_HOST})"
  applying && npm PUT "/nginx/proxy-hosts/${ID}" -d "$BODY" >/dev/null
fi
applying || log "Simulación terminada. Ejecuta con APPLY=1 para aplicar."
