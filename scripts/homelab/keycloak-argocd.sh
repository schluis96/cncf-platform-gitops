#!/usr/bin/env bash
# Prepara en Keycloak (realm fibermancha):
#   - client scope "groups" con Group Membership mapper (claim "groups", nombres sin ruta)
#   - cliente confidencial "argocd" (UI web)
#   - cliente público "argocd-cli" con PKCE S256 (CLI `argocd login --sso`)
#   - grupos argocd-admins y argocd-readonly (sin miembros: se asignan a mano)
# Con APPLY=1 y STORE_SECRET=1 copia el client secret a OpenBao sin mostrarlo.
# Idempotente: crea lo que falta, actualiza la config de los clientes, no borra nada.
source "$(dirname "$0")/lib.sh"
require_cmd curl jq
require KC_URL KC_REALM KC_ADMIN_CLIENT_ID KC_ADMIN_CLIENT_SECRET

BASE="https://${ARGOCD_HOST}"
API="${KC_URL}/admin/realms/${KC_REALM}"

TOKEN="$(curl -fsS "${KC_URL}/realms/${KC_REALM}/protocol/openid-connect/token" \
  --data-urlencode grant_type=client_credentials \
  --data-urlencode "client_id=${KC_ADMIN_CLIENT_ID}" \
  --data-urlencode "client_secret@-" < <(printf %s "${KC_ADMIN_CLIENT_SECRET}") | jq -r .access_token)"
[[ -n "$TOKEN" && "$TOKEN" != null ]] || die "no se pudo autenticar contra Keycloak"
AUTH_HDR="$(mktemp_private)"; printf 'Authorization: Bearer %s\n' "$TOKEN" >"$AUTH_HDR"

kc() { # kc METHOD PATH [json]
  local m="$1" p="$2"; shift 2
  curl -fsS -X "$m" -H @"$AUTH_HDR" -H 'Content-Type: application/json' "${API}${p}" "$@"
}

# --- client scope "groups" ---------------------------------------------------
SCOPE_ID="$(kc GET /client-scopes | jq -r '.[] | select(.name=="groups") | .id')"
if [[ -z "$SCOPE_ID" ]]; then
  plan "crear client scope 'groups'"
  if applying; then
    kc POST /client-scopes -d '{"name":"groups","protocol":"openid-connect",
      "attributes":{"include.in.token.scope":"true","display.on.consent.screen":"false"}}'
    SCOPE_ID="$(kc GET /client-scopes | jq -r '.[] | select(.name=="groups") | .id')"
  fi
else log "client scope 'groups' ya existe"; fi

if [[ -n "$SCOPE_ID" ]]; then
  if ! kc GET "/client-scopes/${SCOPE_ID}/protocol-mappers/models" | jq -e '.[] | select(.name=="groups")' >/dev/null; then
    plan "añadir mapper Group Membership al scope 'groups'"
    applying && kc POST "/client-scopes/${SCOPE_ID}/protocol-mappers/models" -d '{
      "name":"groups","protocol":"openid-connect","protocolMapper":"oidc-group-membership-mapper",
      "config":{"claim.name":"groups","full.path":"false","id.token.claim":"true",
                "access.token.claim":"true","userinfo.token.claim":"true","introspection.token.claim":"true"}}'
  else log "mapper 'groups' ya existe"; fi
fi

# --- clientes ----------------------------------------------------------------
upsert_client() { # upsert_client clientId json
  local cid="$1" body="$2" id
  id="$(kc GET "/clients?clientId=${cid}" | jq -r '.[0].id // empty')"
  if [[ -z "$id" ]]; then
    plan "crear cliente '${cid}'"
    applying && kc POST /clients -d "$body"
  else
    plan "actualizar config del cliente '${cid}' (${id})"
    applying && kc PUT "/clients/${id}" -d "$(jq -c --arg id "$id" '. + {id:$id}' <<<"$body")"
  fi
  if applying && [[ -n "$SCOPE_ID" ]]; then
    id="$(kc GET "/clients?clientId=${cid}" | jq -r '.[0].id')"
    kc PUT "/clients/${id}/default-client-scopes/${SCOPE_ID}" >/dev/null
  else plan "asignar scope 'groups' por defecto a '${cid}'"; fi
}

upsert_client argocd "$(jq -nc --arg b "$BASE" '{
  clientId:"argocd", name:"Argo CD", protocol:"openid-connect", enabled:true,
  publicClient:false, clientAuthenticatorType:"client-secret",
  standardFlowEnabled:true, implicitFlowEnabled:false, directAccessGrantsEnabled:false,
  serviceAccountsEnabled:false, frontchannelLogout:true,
  rootUrl:$b, baseUrl:"/applications", redirectUris:[$b+"/auth/callback"], webOrigins:[$b],
  attributes:{"post.logout.redirect.uris":($b+"/*")}}')"

upsert_client argocd-cli "$(jq -nc '{
  clientId:"argocd-cli", name:"Argo CD CLI", protocol:"openid-connect", enabled:true,
  publicClient:true, standardFlowEnabled:true, implicitFlowEnabled:false,
  directAccessGrantsEnabled:false, serviceAccountsEnabled:false,
  redirectUris:["http://localhost:8085/auth/callback"], webOrigins:[],
  attributes:{"pkce.code.challenge.method":"S256"}}')"

# --- grupos ------------------------------------------------------------------
for g in argocd-admins argocd-readonly; do
  if kc GET "/groups?search=${g}&exact=true" | jq -e --arg g "$g" '.[] | select(.name==$g)' >/dev/null; then
    log "grupo '${g}' ya existe"
  else
    plan "crear grupo '${g}'"
    applying && kc POST /groups -d "$(jq -nc --arg g "$g" '{name:$g}')"
  fi
done

# --- secreto -> OpenBao (sin pasar por stdout) -------------------------------
if applying && [[ "${STORE_SECRET:-0}" == "1" ]]; then
  require_cmd bao; require BAO_ADDR BAO_TOKEN BAO_KV_MOUNT
  id="$(kc GET "/clients?clientId=argocd" | jq -r '.[0].id')"
  kc GET "/clients/${id}/client-secret" | jq -j .value \
    | bao kv put -mount="$BAO_KV_MOUNT" cncf-lab/argocd/oidc-keycloak clientSecret=- >/dev/null
  log "client secret de 'argocd' guardado en ${BAO_KV_MOUNT}/cncf-lab/argocd/oidc-keycloak"
fi

applying || log "Simulación terminada. Ejecuta con APPLY=1 para aplicar."
