# Argo CD: integración con los servicios del homelab

Estado: **preparado y pendiente de aprobación**. Argo CD **no** está instalado.
Todavía no se ha modificado ningún servicio del homelab.

| Documento | Contenido |
|---|---|
| [00-inventario.md](00-inventario.md) | Estado inicial del repo, herramientas, servicios y mecanismos de administración |
| [01-diseno.md](01-diseno.md) | Arquitectura y decisiones técnicas |
| [02-plan-de-cambios.md](02-plan-de-cambios.md) | Plan de cambios por servicio, accesos necesarios y marcha atrás |
| [03-comprobaciones.md](03-comprobaciones.md) | Comprobaciones hechas y pendientes |

Artefactos del repositorio:

- `bootstrap/argocd/values-lab.yaml`: valores de Helm (chart `argo/argo-cd` 10.20.2, app v3.6.3).
- `bootstrap/argocd/manifests/external-secret-oidc.yaml`: SecretStore y ExternalSecret contra OpenBao.
- `scripts/homelab/*.sh`: automatización idempotente. **Por defecto solo simula**; aplica con `APPLY=1`.
- `scripts/homelab/.env.example`: plantilla de credenciales. El fichero real va en `~/.config/cncf-lab/homelab.env` (fuera de Git, `chmod 600`).
