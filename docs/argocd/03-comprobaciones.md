# 03 · Comprobaciones

## Realizadas (2026-11-30, solo lectura)
| Comprobación | Resultado |
|---|---|
| `minikube profile list` | `cncf-lab` OK, k8s v1.37.0, containerd |
| `kubectl get ns argocd` | existe y está vacío |
| `dig accesos.fibermancha.es` (AdGuard) | 192.168.100.14 |
| `dig argocd.fibermancha.es` (AdGuard) | sin respuesta (todavía no hay reescritura) |
| `dig @1.1.1.1 {accesos,argocd,secrets,proxy}.fibermancha.es` | sin respuesta: no hay exposición DNS pública |
| Discovery OIDC del realm `fibermancha` | issuer correcto, PKCE S256 soportado |
| `GET /admin/realms/fibermancha` sin token | 401: la API admin está accesible y protegida |
| `GET https://secrets.fibermancha.es/v1/sys/health` | inicializado, sin sellar, v2.7.1 |
| `bao token lookup` con `~/.vault-token` | 403: el token local no sirve |
| `GET https://proxy.fibermancha.es/api/` | NPM Plus 2.15.1, setup completo |
| AdGuard `http://192.168.100.1{0,1}/` | 302 a login. HTTPS por IP falla la verificación TLS (esperado) |
| Mac → 192.168.100.14:443 | alcanzable |
| Mac → 192.168.49.2:8443 | **no** alcanzable (driver docker) |
| `docker ps` (nodo minikube) | puertos publicados solo en 127.0.0.1, incluido 32443 |
| Cortafuegos de macOS | desactivado |
| `helm template` con la propuesta `values-oidc-nodeport.yaml` (chart 10.20.2) | renderiza correctamente; NodePorts 32080 y 32443 |
| `bash -n scripts/homelab/*.sh` | sintaxis correcta |

## Pendientes
1. **NPM → Mac** (bloqueante para el paso 7):
   ```bash
   scripts/homelab/mac-bridge.sh listen-test        # en el Mac, escucha 60 s
   # desde el host/contenedor de NPM Plus:
   curl -sS -m 5 -o /dev/null -w '%{http_code}\n' http://192.168.190.29:8443/   # esperado: 200
   ```
   Si da timeout, falta una regla en el router de 192.168.100.14 a 192.168.190.29:8443/tcp.
2. Tras el paso 1: `nc -z 192.168.190.29 8443` desde NPM y `tail ~/Library/Logs/argocd-bridge.log` en el Mac.
3. Tras el paso 2: pedir un token de prueba con un usuario de `argocd-readonly` y comprobar que el ID token lleva `"groups":["argocd-readonly"]`.
4. Tras el paso 4: `bao kv metadata get -mount=<kv> cncf-lab/argocd/oidc-keycloak` (solo metadatos, sin `get` del valor).
5. Tras el paso 5: `dig +short argocd.fibermancha.es @192.168.100.10` y `@192.168.100.11` deben dar 192.168.100.14.
   `dig @1.1.1.1` debe seguir vacío.
6. Tras el paso 7: `curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}' https://argocd.fibermancha.es/` debe dar
   `502 0` antes de instalar Argo CD (TLS válido, upstream ausente). Además, una petición desde fuera de la LAN tiene que fallar.
