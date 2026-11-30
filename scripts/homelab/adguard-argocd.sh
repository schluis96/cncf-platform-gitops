#!/usr/bin/env bash
# Añade la reescritura DNS argocd.fibermancha.es -> NPM Plus en cada AdGuard Home.
# Idempotente: no hace nada si ya existe la misma reescritura; aborta si existe
# una distinta (para no pisar configuración ajena).
source "$(dirname "$0")/lib.sh"
require_cmd curl jq
require ADGUARD_URLS ADGUARD_USER ADGUARD_PASSWORD NPM_IP

NETRC="$(mktemp_private)"
for url in $ADGUARD_URLS; do
  [[ "$url" == https://* ]] || die "ADGUARD_URLS debe usar https (${url})"
  host="${url#https://}"; host="${host%%/*}"; host="${host%%:*}"
  printf 'machine %s login %s password %s\n' "$host" "$ADGUARD_USER" "$ADGUARD_PASSWORD" >"$NETRC"
  current="$(curl -fsS --netrc-file "$NETRC" "${url}/control/rewrite/list" \
    | jq -r --arg d "$ARGOCD_HOST" '.[] | select(.domain==$d) | .answer')"
  if [[ "$current" == "$NPM_IP" ]]; then
    log "${host}: reescritura ya presente"
  elif [[ -n "$current" ]]; then
    die "${host}: ${ARGOCD_HOST} ya apunta a '${current}'; revisar a mano"
  else
    plan "${host}: añadir ${ARGOCD_HOST} -> ${NPM_IP}"
    applying && curl -fsS --netrc-file "$NETRC" -H 'Content-Type: application/json' \
      -X POST "${url}/control/rewrite/add" \
      -d "$(jq -nc --arg d "$ARGOCD_HOST" --arg a "$NPM_IP" '{domain:$d, answer:$a}')" >/dev/null
  fi
done
applying || log "Simulación terminada. Ejecuta con APPLY=1 para aplicar."
