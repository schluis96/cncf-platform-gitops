#!/usr/bin/env bash
# Prepara OpenBao para que el clúster cncf-lab lea SOLO los secretos de Argo CD:
#   - política  cncf-lab-argocd-read   (read en <kv>/data/cncf-lab/argocd/*)
#   - auth JWT  jwt-cncf-lab           (valida tokens de ServiceAccount con la clave
#                                       pública del clúster; OpenBao no necesita
#                                       alcanzar la API de Minikube)
#   - rol       argocd-eso             (solo SA argocd:argocd-eso, audiencia openbao, TTL 15m)
# Idempotente: escribir política/config/rol con los mismos valores no cambia nada.
source "$(dirname "$0")/lib.sh"
require_cmd bao minikube jq
require BAO_ADDR BAO_TOKEN BAO_KV_MOUNT
export BAO_ADDR BAO_TOKEN

PROFILE="${MINIKUBE_PROFILE:-cncf-lab}"
AUTH_PATH="jwt-cncf-lab"
POLICY="cncf-lab-argocd-read"
SA_NS="argocd"; SA_NAME="argocd-eso"
ISSUER="$(kubectl get --raw /.well-known/openid-configuration | jq -r .issuer)"

# Comprobaciones previas (solo lectura)
bao secrets list -format=json | jq -e --arg m "${BAO_KV_MOUNT}/" '.[$m].options.version=="2"' >/dev/null \
  || die "el mount '${BAO_KV_MOUNT}' no existe o no es KV v2"

POLICY_HCL="$(mktemp_private)"
cat >"$POLICY_HCL" <<EOF
path "${BAO_KV_MOUNT}/data/cncf-lab/argocd/*" {
  capabilities = ["read"]
}
EOF
plan "escribir política ${POLICY}"
applying && bao policy write "$POLICY" "$POLICY_HCL" >/dev/null

if bao auth list -format=json | jq -e --arg p "${AUTH_PATH}/" 'has($p)' >/dev/null; then
  log "auth ${AUTH_PATH}/ ya habilitado"
else
  plan "habilitar auth jwt en ${AUTH_PATH}/"
  applying && bao auth enable -path="$AUTH_PATH" -description="SA tokens cncf-lab (minikube)" jwt >/dev/null
fi

SA_PUB="$(mktemp_private)"
minikube -p "$PROFILE" ssh -- sudo cat /var/lib/minikube/certs/sa.pub >"$SA_PUB"
grep -q "BEGIN PUBLIC KEY" "$SA_PUB" || die "no se pudo leer la clave pública de SA del clúster"
plan "configurar ${AUTH_PATH} (issuer ${ISSUER}, clave pública de SA del clúster)"
applying && bao write "auth/${AUTH_PATH}/config" \
  bound_issuer="$ISSUER" jwt_validation_pubkeys=@"$SA_PUB" >/dev/null

plan "escribir rol ${AUTH_PATH}/role/argocd-eso"
applying && bao write "auth/${AUTH_PATH}/role/argocd-eso" \
  role_type=jwt user_claim=sub \
  bound_audiences=openbao \
  bound_subject="system:serviceaccount:${SA_NS}:${SA_NAME}" \
  token_policies="$POLICY" token_ttl=15m token_max_ttl=30m token_type=batch >/dev/null

applying || log "Simulación terminada. Ejecuta con APPLY=1 para aplicar."
