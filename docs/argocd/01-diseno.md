# 01 · Diseño y decisiones técnicas

```
Navegador / CLI (LAN)
   │ DNS: argocd.fibermancha.es → 192.168.100.14   (reescritura en AdGuard)
   ▼
NPM Plus :443  TLS Let's Encrypt · lista de acceso solo LAN · HSTS
   │ HTTPS → 192.168.190.29:8443
   ▼
Mac: socat (LaunchAgent) · bind en IP LAN · acepta solo 192.168.100.14
   │ TCP → 127.0.0.1:<puerto publicado> → nodo minikube :32443
   ▼
Service argocd-server (NodePort 32443) · TLS propio de Argo CD
   │ OIDC (back-channel) → https://accesos.fibermancha.es/realms/fibermancha
   ▼
Secret argocd-oidc-keycloak ◄── External Secrets ◄── OpenBao (auth JWT, solo lectura)
```

## 1. Identidad: Keycloak (realm `fibermancha`)
- **D1 · OIDC directo, sin Dex.** Argo CD v3 habla OIDC de forma nativa. Así hay un componente menos y un salto menos con secretos.
- **D2 · Dos clientes.**
  - `argocd`: confidencial, solo *Standard Flow*. Redirect `https://argocd.fibermancha.es/auth/callback`, web origin con el mismo host,
    post-logout `https://argocd.fibermancha.es/*`. Implicit, Direct Access Grants y Service Accounts desactivados.
  - `argocd-cli`: público, PKCE **S256** obligatorio, redirect `http://localhost:8085/auth/callback` (el que usa `argocd login --sso`).
    Va aparte para no meter el secreto del cliente web en los portátiles. En `oidc.config` se declara como `cliClientID`.
- **D3 · Claim de grupos.** Client scope `groups` con un mapper *Group Membership*: `claim.name=groups`, `full.path=false`,
  en ID token, access token y userinfo. Se asigna como scope **por defecto** a los dos clientes.
- **D4 · Grupos RBAC.** `argocd-admins` → `role:admin`; `argocd-readonly` → `role:readonly`. Los grupos se crean vacíos:
  quién entra en cada uno lo decide una persona.
- **D5 · Mínimo privilegio en RBAC.** `policy.default: ""`: un usuario autenticado sin grupo no ve nada.
  `admin.enabled` sigue en `true` solo durante el arranque; se pasa a `false` cuando el SSO esté validado.
- **D6 · Credencial de automatización.** Cliente de servicio **temporal** `lab-automation` en el realm `fibermancha`
  (no en `master`), con roles de `realm-management`: `manage-clients`, `view-clients`, `query-groups` y `manage-users`
  (crear grupos exige `manage-users`). Se deshabilita al terminar. Así no hace falta la cuenta de admin global.

## 2. Publicación HTTPS
- **D7 · NPM Plus termina el TLS público.** Reutiliza el patrón del homelab: Let's Encrypt por DNS-01, que funciona sin exposición pública.
  Nota: el nombre `argocd.fibermancha.es` aparecerá en los logs públicos de Certificate Transparency. Revela el nombre, pero no expone el servicio.
- **D8 · Puente en el Mac con socat y LaunchAgent.** Alternativas descartadas:
  - `kubectl port-forward`: se queda colgado si se reinicia el pod y fija un único pod.
  - `minikube tunnel`: en macOS con driver docker también escucha en `127.0.0.1`.
  - Recrear minikube con `--listen-address`: expondría también la API de Kubernetes.

  Con socat el puente es a nivel TCP: el TLS va de extremo a extremo hasta argocd-server, socat filtra el origen (`range=192.168.100.14/32`)
  y el puerto publicado se resuelve dinámicamente en cada arranque con `docker port`. Se usa el NodePort **32443** porque
  minikube ya lo publica, así que no hay que recrear el clúster.
- **D9 · No se desactiva TLS en ningún salto.** `server.insecure: false` y NPM reenvía con `https`.
  Limitación conocida: el nginx de NPM no verifica por defecto el certificado del upstream (es el comportamiento estándar, no un cambio nuestro),
  y el certificado de argocd-server es autofirmado. **Endurecimiento posterior:** emitir el certificado de argocd-server con cert-manager
  desde una CA interna y añadir `proxy_ssl_verify on` + `proxy_ssl_trusted_certificate` en el *advanced config* del proxy host.
- **D10 · Sin exposición a Internet.** No hay registros DNS públicos. El proxy host lleva una lista de acceso de NPM restringida a redes privadas.
  socat solo acepta conexiones de NPM. Hay que confirmar que el router no reenvía el 443 público hacia NPM para este host.
- **D11 · gRPC.** A través de NPM el CLI usa `--grpc-web` (`argocd login argocd.fibermancha.es --sso --grpc-web`), sin configurar HTTP/2 a medida.
- **Requisito:** reserva DHCP para que el Mac mantenga 192.168.190.29 en `en0`. Si cambia, solo hay que actualizar `MAC_LAN_IP` y relanzar el puente y el script de NPM.

## 3. DNS interno
- **D12 · Reescritura puntual** `argocd.fibermancha.es → 192.168.100.14` en **cada** instancia de AdGuard (.10 y .11),
  salvo que estén sincronizadas (p. ej. con adguardhome-sync), en cuyo caso solo en la primaria. No se usa un comodín
  para no alterar la resolución de otros nombres. El script aborta si el nombre ya apunta a otro sitio.

## 4. Secretos: OpenBao
- **D13 · Ruta** `<kv>/cncf-lab/argocd/oidc-keycloak`, clave `clientSecret`. El script de Keycloak lo copia por tubería
  (`jq -j | bao kv put clientSecret=-`): nunca pasa por la terminal, los argumentos ni los logs.
- **D14 · Auth JWT en lugar de auth Kubernetes.** La auth `kubernetes` obliga a OpenBao a llamar a la TokenReview API,
  y desde Proxmox no se puede llegar a Minikube. La auth `jwt-cncf-lab` valida localmente los tokens de ServiceAccount
  con la clave pública del clúster (`/var/lib/minikube/certs/sa.pub`) y `bound_issuer`.
  El rol `argocd-eso` exige `sub=system:serviceaccount:argocd:argocd-eso` y `aud=openbao`, con un token batch de 15 min
  y la política `cncf-lab-argocd-read` (solo `read` en `<kv>/data/cncf-lab/argocd/*`).
  Si se recrea minikube cambia la clave, y basta con relanzar `openbao-argocd.sh` (es idempotente).
- **D15 · External Secrets Operator** materializa el Secret `argocd-oidc-keycloak` con la etiqueta `app.kubernetes.io/part-of: argocd`,
  que Argo CD necesita para resolver `$argocd-oidc-keycloak:clientSecret`. ESO se instalará en una fase posterior; sus manifiestos ya están preparados.
- **D16 · Token de bootstrap.** Para configurar OpenBao basta un token de vida corta con esta política (no root):

```hcl
path "sys/mounts"                    { capabilities = ["read"] }
path "sys/auth"                      { capabilities = ["read"] }
path "sys/auth/jwt-cncf-lab"         { capabilities = ["create", "update", "sudo"] }
path "auth/jwt-cncf-lab/*"           { capabilities = ["create", "update", "read"] }
path "sys/policies/acl/cncf-lab-argocd-read" { capabilities = ["create", "update", "read"] }
path "kv/data/cncf-lab/argocd/*"     { capabilities = ["create", "update"] }
path "kv/metadata/cncf-lab/argocd/*" { capabilities = ["read"] }
```
(Hay que ajustar `kv` al nombre real del mount KV v2.)
