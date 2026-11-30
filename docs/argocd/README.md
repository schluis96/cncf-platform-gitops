# Argo CD: integración con los servicios del homelab

Estado: Argo CD 3.6.3 instalado con Helm (release `argocd`, chart 10.20.0, revisión 2) con `scripts/bootstrap-argocd.sh`.
La integración con el homelab (Keycloak, OpenBao, NPM Plus, AdGuard) sigue **pendiente de aprobación**.
**Autogestión completada:** la Application `argocd` está `Synced/Healthy` y se sincroniza a mano, sin auto-sync, prune ni self-heal.

| Documento | Contenido |
|---|---|
| [00-inventario.md](00-inventario.md) | Estado inicial del repo, herramientas, servicios y mecanismos de administración |
| [01-diseno.md](01-diseno.md) | Arquitectura y decisiones técnicas |
| [02-plan-de-cambios.md](02-plan-de-cambios.md) | Plan de cambios por servicio, accesos necesarios y marcha atrás |
| [03-comprobaciones.md](03-comprobaciones.md) | Comprobaciones hechas y pendientes |
| [04-autogestion.md](04-autogestion.md) | Transición Helm → Application self-managed: diferencias, riesgos y recuperación |

Artefactos del repositorio:

- `bootstrap/argocd/values-default.yaml`: **única fuente de verdad** de los valores personalizados (los usan el bootstrap con Helm y la Application). No son los defaults del chart.
- `bootstrap/argocd/self-managed/`: AppProject `platform-bootstrap` y Application `argocd` (sin aplicar).
- `docs/argocd/propuestas/values-oidc-nodeport.yaml`: cambios futuros de OIDC y NodePort, **no consumidos**.
- `bootstrap/argocd/manifests/external-secret-oidc.yaml`: SecretStore y ExternalSecret contra OpenBao.
- `scripts/homelab/*.sh`: automatización idempotente. **Por defecto solo simula**; aplica con `APPLY=1`.
- `scripts/homelab/.env.example`: plantilla de credenciales. El fichero real va en `~/.config/cncf-lab/homelab.env` (fuera de Git, `chmod 600`).
