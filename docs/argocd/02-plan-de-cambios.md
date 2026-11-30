# 02 · Plan de cambios (PENDIENTE DE APROBACIÓN)

Cada paso se ejecuta primero en simulación (sin `APPLY`). Se revisa la salida y solo entonces se aplica con `APPLY=1`.
Los pasos están ordenados por dependencias.

| # | Servicio | Cambio | Script | Marcha atrás |
|---|---|---|---|---|
| 0 | Router | Comprobar que NPM (192.168.100.14) llega a 192.168.190.29:8443 y reservar esa IP por DHCP | `mac-bridge.sh listen-test` | n/a |
| 1 | Mac (local) | `brew install socat` y LaunchAgent del puente | `mac-bridge.sh install` | `mac-bridge.sh uninstall` |
| 2 | Keycloak | Scope `groups` + mapper, clientes `argocd` y `argocd-cli`, grupos `argocd-admins` y `argocd-readonly` | `keycloak-argocd.sh` | Borrar los 2 clientes, el scope y los 2 grupos (nada más se toca) |
| 3 | OpenBao | Política `cncf-lab-argocd-read`, auth `jwt-cncf-lab`, rol `argocd-eso` | `openbao-argocd.sh` | `bao auth disable jwt-cncf-lab`; `bao policy delete cncf-lab-argocd-read` |
| 4 | Keycloak → OpenBao | Copiar el client secret a `<kv>/cncf-lab/argocd/oidc-keycloak` | `STORE_SECRET=1 keycloak-argocd.sh` | `bao kv metadata delete -mount=<kv> cncf-lab/argocd/oidc-keycloak` + regenerar el secreto en Keycloak |
| 5 | AdGuard (.10/.11) | Reescritura `argocd.fibermancha.es → 192.168.100.14` | `adguard-argocd.sh` | Borrar la reescritura en *Filtros → Reescrituras DNS* |
| 6 | NPM Plus | Certificado LE para `argocd.fibermancha.es` (DNS-01, igual que los existentes) | UI (para no manejar el token de Cloudflare) | Borrar el certificado |
| 7 | NPM Plus | Proxy host con HTTPS forzado, HSTS, websockets, lista de acceso LAN y upstream `https://192.168.190.29:8443` | `npm-argocd.sh` | Borrar el proxy host |
| 8 | Revocación | Deshabilitar `lab-automation` en Keycloak, revocar el token de bootstrap de OpenBao y borrar `~/.config/cncf-lab/homelab.env` | manual | n/a |

**Fuera de alcance en esta fase:** instalar External Secrets Operator y activar OIDC. Cuando toque:
ESO → `kubectl apply -f bootstrap/argocd/manifests/external-secret-oidc.yaml` → fusionar `docs/argocd/propuestas/values-oidc-nodeport.yaml`
en `bootstrap/argocd/values-default.yaml` mediante PR → sync manual de la Application `argocd` (ver 04-autogestion.md).
Hasta que exista argocd-server, el paso 7 devolverá 502, y es lo esperado.

## Accesos necesarios (mínimos, temporales)
| Servicio | Qué necesito | Cómo entregarlo |
|---|---|---|
| Keycloak | Cliente de servicio `lab-automation` en el realm `fibermancha` con los roles de D6 | `KC_ADMIN_CLIENT_SECRET` en el env file |
| OpenBao | Token con la política de D16, TTL ≤ 1 h, y el nombre del mount KV v2 | `BAO_TOKEN`, `BAO_KV_MOUNT` |
| AdGuard | FQDN HTTPS de cada instancia y un usuario admin. Indicar si hay sincronización entre .10 y .11 | `ADGUARD_*` |
| NPM Plus | Usuario de NPM (o crear el proxy host desde la UI), ID del certificado y de la lista de acceso LAN | `NPM_*` |
| Router | Que una persona ejecute el `curl` de prueba desde el host o contenedor de NPM | resultado en el chat |

Ninguna credencial se pega en el chat ni se versiona: van en `~/.config/cncf-lab/homelab.env` (`chmod 600`).

## Uso
```bash
install -m 600 scripts/homelab/.env.example ~/.config/cncf-lab/homelab.env   # rellenar
scripts/homelab/keycloak-argocd.sh            # simulación
APPLY=1 scripts/homelab/keycloak-argocd.sh    # aplicar
```
