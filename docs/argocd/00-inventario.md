# 00 · Inventario y estado inicial (2026-11-30)

Todas las comprobaciones fueron de solo lectura.

## Repositorio `cncf-platform-gitops`
- Un único commit (`175c9e8 Initial commit`), solo con `.gitattributes`.
- Sin seguimiento: `bootstrap/argocd/values-default.yaml`, que está **vacío** (0 bytes). Lo he dejado tal cual.
  Si se quiere usar como referencia: `helm show values argo/argo-cd --version 10.20.2 > bootstrap/argocd/values-default.yaml`.
- No había `.gitignore`. He añadido uno que excluye `*.env`, tokens, claves y kubeconfigs.

## Estación de trabajo y clúster
| Elemento | Valor |
|---|---|
| Mac (en0) | 192.168.190.29, puerta de enlace 192.168.190.1 (DHCP) |
| DNS del Mac | 192.168.100.10, 192.168.100.11 (AdGuard Home) |
| Minikube | perfil `cncf-lab`, driver docker, containerd 2.3.4, k8s v1.37.0, IP de nodo 192.168.49.2 |
| Puertos publicados por el nodo | solo `127.0.0.1` (aleatorios): 22, 2376, 5000, **8443 (API)**, **32443 (NodePort)** |
| Addons | `default-storageclass`, `storage-provisioner` (sin ingress) |
| Namespace `argocd` | existe (creado ~15 min antes de la inspección) y vacío |
| Emisor de tokens de SA | `https://kubernetes.default.svc.cluster.local`, una clave RS256 |
| Cortafuegos de macOS | **desactivado** |
| Herramientas | kubectl 1.37.3, helm 4.3.2, minikube, docker 29.9.3, bao 2.7.3, jq, curl, openssl, dig |
| No disponibles | kcadm.sh, gh, yq, socat, argocd CLI, sops/age |
| Repo Helm `argo` | ya configurado; `argo/argo-cd` 10.20.2 = Argo CD v3.6.3 |

## Servicios compartidos y mecanismos de administración
| Servicio | Endpoint | Hallazgo | Mecanismo elegido |
|---|---|---|---|
| Keycloak | `https://accesos.fibermancha.es` → 192.168.100.14 (NPM) | Discovery OIDC correcto; PKCE S256 soportado; API admin responde 401 sin token | Admin REST API con `curl`, autenticando con un cliente de servicio temporal del realm (`client_credentials`) |
| OpenBao | `https://secrets.fibermancha.es` → 192.168.100.14 | v2.7.1, inicializado, sin sellar, activo | CLI `bao`. El token local `~/.vault-token` devuelve **403** (caducado o de otra instancia): hace falta un token nuevo |
| NPM Plus | `https://proxy.fibermancha.es` → 192.168.100.14 | v2.15.1 (2026-10-22), setup completo, login por contraseña y OIDC | API REST `/api` (token desde `/api/tokens`) |
| AdGuard Home | 192.168.100.10 y .11 (80/443) | Login web. HTTPS por IP falla la verificación del certificado (el nombre no coincide) | API `/control/*` con Basic Auth, **solo por HTTPS con nombre válido** (falta saber el FQDN) |

Certificados: Let's Encrypt (CA intermedia YE1), uno por nombre (p. ej. SAN `accesos.fibermancha.es`).
DNS público: `fibermancha.es` está en Cloudflare; ninguno de los nombres internos resuelve públicamente.
Por eso los certificados se emiten casi con seguridad por DNS-01.

## Hallazgo crítico de red
NPM Plus (192.168.100.14) **no puede** llegar a Minikube: con el driver docker en macOS, la IP del nodo (192.168.49.2)
solo existe dentro de la VM de Docker Desktop, y los puertos publicados escuchan solo en `127.0.0.1` del Mac.
Hace falta un puente explícito en el Mac (ver [01-diseno.md](01-diseno.md#2-publicación-https)).
