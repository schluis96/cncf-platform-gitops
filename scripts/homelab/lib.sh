#!/usr/bin/env bash
# Utilidades comunes. Principios:
#  - Modo simulación por defecto: solo se modifica algo con APPLY=1.
#  - Nunca se imprimen secretos (set +x forzado, valores pasados por stdin/ficheros temporales 600).
#  - TLS siempre verificado (sin -k / --insecure).
set -euo pipefail
set +x

ENV_FILE="${ENV_FILE:-$HOME/.config/cncf-lab/homelab.env}"
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  set -a; source "$ENV_FILE"; set +a
fi

APPLY="${APPLY:-0}"
ARGOCD_HOST="${ARGOCD_HOST:-argocd.fibermancha.es}"

log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
plan() { log "PLAN: $*"; }
die()  { log "ERROR: $*"; exit 1; }

require() { for v in "$@"; do [[ -n "${!v:-}" ]] || die "variable $v no definida (ver $ENV_FILE)"; done; }
require_cmd() { for c in "$@"; do command -v "$c" >/dev/null || die "falta el comando $c"; done; }

applying() { [[ "$APPLY" == "1" ]]; }

# Fichero temporal privado, eliminado al salir.
mktemp_private() {
  local f; f="$(mktemp)"; chmod 600 "$f"
  _TMPFILES+=("$f"); echo "$f"
}
_TMPFILES=()
trap 'rm -f "${_TMPFILES[@]:-}" 2>/dev/null || true' EXIT
