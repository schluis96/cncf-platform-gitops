# 04 · Transición del release Helm `argocd` a Argo CD self-managed

Estado: **preparado, sin aplicar**. No se ha creado la Application, no se ha sincronizado nada, no se ha ejecutado
`helm uninstall` y los metadatos del release (`sh.helm.release.v1.argocd.v1/v2`) siguen intactos.
No se ha tocado Keycloak, OpenBao, NPM Plus ni AdGuard.

## 1. Estado de partida (verificado el 2026-11-30)
| Elemento | Valor |
|---|---|
| Contexto / namespace / release | `cncf-lab` / `argocd` / `argocd` |
| Revisiones | 1 `superseded`, **2 `deployed`** (chart `argo-cd-10.20.0`, app `v3.6.3`, imagen `quay.io/argoproj/argocd:v3.6.3`) |
| Método de aplicación de Helm | Helm 4.3.2, **server-side apply** (manager `helm`, operación `Apply`) |
| Applications existentes | ninguna; solo el AppProject `default` |
| Repo Git | `HEAD == origin/main == ef0d8b1`, árbol limpio |

## 2. Values efectivos frente al repositorio
- `helm get values argocd --revision 1` y `--revision 2` son **idénticos**.
- Una vez normalizados a JSON, coinciden **exactamente** con `bootstrap/argocd/values-default.yaml`. Algunas claves del fichero
  (`global.networkPolicy.create: false`, `redis-ha.enabled: false`, `server.ingress.enabled: false`) coinciden con los defaults del chart:
  son redundantes, pero no causan ninguna diferencia.
- Los values no contienen secretos (no hay claves `secret`, `password`, `token`, `key` ni `cert`).
- Para revisarlo se guardaron los values en ficheros temporales fuera del repo y solo se listaron sus claves.

**Fuente de verdad única:** `bootstrap/argocd/values-default.yaml`. Lo consumen el bootstrap con Helm y la Application.
La propuesta anterior `values-lab.yaml` (OIDC + NodePort, chart 10.20.2) **no estaba aplicada** y se ha movido a
`docs/argocd/propuestas/values-oidc-nodeport.yaml` para que no haya dos ficheros de valores. Se fusionará mediante PR cuando se active OIDC.

## 3. Manifiestos preparados
| Fichero | Propósito |
|---|---|
| `bootstrap/argocd/self-managed/appproject.yaml` | AppProject `platform-bootstrap`: 2 orígenes, destino in-cluster/`argocd`, solo los tipos cluster-scoped del chart (CRD, ClusterRole, ClusterRoleBinding) |
| `bootstrap/argocd/self-managed/application.yaml` | Application `argocd` con `spec.sources` (chart `argo-cd` 10.20.0 + `releaseName: argocd`, y Git con `ref: values` → `$values/bootstrap/argocd/values-default.yaml`) |
| `scripts/argocd-repo-credentials.sh` | Registra la deploy key de solo lectura (simula por defecto; `APPLY=1` para aplicar) |

Decisiones de la Application:
- **Sin `syncPolicy.automated`**: no hay sync automático, prune ni self-heal. Toda sincronización es manual y selectiva.
- **Sin `resources-finalizer.argocd.argoproj.io`**: así, borrar la Application deja a Argo CD en pie. Es la protección más importante en una app que se gestiona a sí misma.
- `ServerSideApply=true`: el CRD `applicationsets.argoproj.io` ocupa unos 1,5 MB y no cabe en la anotación `last-applied` (256 KiB).
  Además Helm 4 ya aplica con SSA, así que ambos managers comparten la propiedad de los campos sin conflictos.
- `ServerSideDiff=true` (anotación compare-options): el diff lo calcula el API server y respeta los campos de otros managers,
  como las claves que `argocd-server` añade a `argocd-secret`.
- `FailOnSharedResource=true`, `CreateNamespace=false` (el namespace no lo gestiona la app, evitando que Argo CD pueda borrar su propio namespace), `PruneLast=true`.
- Validación: `kubectl apply --dry-run=server` de los dos manifiestos ha sido correcta (no persiste nada).

## 4. Revisión técnica
### Renderizado Helm frente a Argo CD
Argo CD ejecuta `helm template` con la versión de Kubernetes y las API del clúster de destino. Lo he reproducido con
`helm template argocd argo/argo-cd --version 10.20.0 -n argocd -f values-default.yaml --kube-version 1.37.0 --api-versions=<las del clúster>`:
- Excluyendo hooks, el resultado es **idéntico** a `helm get manifest argocd`: 48 objetos, y solo difieren líneas en blanco.
- Hooks: 4 objetos, iguales a `helm get hooks`.
- El chart no usa `lookup` ni `.Release.IsInstall/IsUpgrade/Revision`. El único valor no determinista (`now` en `admin.passwordMtime`)
  solo se renderiza si se define `configs.secret.argocdServerAdminPassword`, cosa que no ocurre aquí.
- Un `kubectl diff --server-side --field-manager=argocd-controller` del renderizado contra el clúster vivo da un **diff vacío**:
  no hay deriva.

### Resource tracking
- Argo CD v3 usa por defecto el tracking por **anotación** (`argocd.argoproj.io/tracking-id`). `argocd-cm` no fija otro método,
  y `application.instanceLabelKey` (`argocd.argoproj.io/instance`) es el valor por defecto del chart.
- Los recursos vivos **no** tienen la anotación de tracking; solo llevan `meta.helm.sh/release-*` y `app.kubernetes.io/managed-by: Helm`.
- Las etiquetas y anotaciones de Helm se conservan: el chart las sigue renderizando, así que Helm puede seguir reconociendo el release.

### Hooks
| Hook Helm | Equivalente en Argo CD | Efecto |
|---|---|---|
| `pre-install,pre-upgrade` (SA, Role, RoleBinding y Job `argocd-redis-secret-init`) | `PreSync` | Se ejecuta en **cada** sync manual |
| `hook-delete-policy: before-hook-creation` | `BeforeHookCreation` | Antes de crearlos, Argo CD borra los SA/Role/RoleBinding de hook que creó Helm (siguen vivos) |

El Job genera el Secret `argocd-redis` **solo si no existe**: es idempotente. Ese Secret no está en el chart (su manager es `argocd`), así que la Application no lo gestiona ni lo podaría.
El Job tiene `ttlSecondsAfterFinished: 60`.

### CRDs
- El chart renderiza 3 CRDs (`applications`, `applicationsets`, `appprojects`) en `templates/`, con `helm.sh/resource-policy: keep`
  y `argocd.argoproj.io/sync-options: ServerSideApply=true`.
- **No hay que confiar** en `helm.sh/resource-policy: keep`: es una semántica de Helm y no un sync-option de Argo CD. Hoy los protegen la ausencia de finalizer y que prune esté desactivado.
  Mejora posterior: añadir `Delete=false,Prune=false` en `crds.annotations` cuando termine la transición. No se hace ahora para que la
  primera sincronización solo añada anotaciones de tracking.
- Borrar un CRD de Argo CD borra **todas** las Applications y AppProjects. Ver el riesgo R1.

## 5. Diferencias esperadas
**Al aplicar la Application, sin sincronizar:**
- Previsiblemente, estado `OutOfSync` en los 48 recursos. La única diferencia es la anotación `argocd.argoproj.io/tracking-id`,
  porque los recursos se crearon con Helm. No debería aparecer ningún cambio en `spec`, `data` ni las etiquetas.
- Health `Healthy`, ya que todo está desplegado.
- El AppProject avisa de recursos huérfanos (`orphanedResources.warn`): `sh.helm.release.v1.argocd.v*`, `argocd-initial-admin-secret`,
  `argocd-redis` y los recursos de hook. Son **solo avisos**, porque prune está desactivado. Los recursos de hook no cuentan para el estado de sync.

Si aparece cualquier otra diferencia, **no se sincroniza**: se investiga antes (ver criterios de aborto en §7).

**En la primera sincronización manual:**
- Se añade `tracking-id` a los 48 recursos y `argocd-controller` pasa a ser co-manager SSA de los campos que ya gestionaba `helm`.
- El Job hook se ejecuta (PreSync) y no cambia `argocd-redis`.
- Ningún Deployment cambia su plantilla de pod, así que **no hay reinicio de pods**.

## 6. Acceso al repositorio
**Hallazgo:** `schluis96/cncf-platform-gitops` es actualmente **público** (`"private": false` en la API de GitHub),
no privado. Hoy Argo CD podría leerlo por HTTPS sin credenciales.

Como el objetivo es un repositorio privado, la Application usa SSH (`git@github.com:...`) y necesita:
- **Deploy key de solo lectura**, que es el mínimo privilegio: un solo repositorio, sin escritura y sin identidad de usuario.
  - Generarla fuera del repo: `ssh-keygen -t ed25519 -N '' -C argocd-cncf-lab -f ~/.config/cncf-lab/argocd-deploy-key`.
  - Registrar el `.pub` en GitHub (*Settings → Deploy keys*) **sin** "Allow write access".
  - `APPLY=1 scripts/argocd-repo-credentials.sh ~/.config/cncf-lab/argocd-deploy-key` crea un Secret de repositorio
    acotado al proyecto `platform-bootstrap`. La clave viaja solo por tubería y nunca se escribe en Git.
- **Verificación del host SSH:** `argocd-ssh-known-hosts-cm` ya trae las claves de `github.com`. He comprobado que sus huellas
  (ED25519 `+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU`, RSA `uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s`,
  ECDSA `p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM`) coinciden con las publicadas por GitHub. **No** se desactiva la verificación.
- El repositorio Helm oficial es público y va por HTTPS: no necesita credenciales.
- Más adelante, la clave puede pasar a OpenBao y sincronizarse con ESO, igual que el secreto OIDC.

Alternativa: una GitHub App instalada solo en este repositorio con `Contents: read-only`. Usa tokens de corta duración y
URL HTTPS, pero su configuración es más compleja. Si el repositorio sigue siendo público, basta con cambiar las dos URL a
`https://github.com/schluis96/cncf-platform-gitops.git` y no hace falta ningún Secret.

Nota: siendo público, `docs/` expone nombres e IP internas del homelab. No son secretos, pero conviene tenerlo en cuenta.

## 7. Procedimiento (cuando se apruebe)
1. Commit y push de estos manifiestos a `main`. La Application lee `values-default.yaml` desde `origin/main`.
2. Crear y registrar la deploy key (§6). Si el repositorio sigue público, cambiar las URL a HTTPS.
3. Copia de seguridad (§9, paso 0).
4. `kubectl apply -f bootstrap/argocd/self-managed/appproject.yaml`
5. `APPLY=1 scripts/argocd-repo-credentials.sh <clave>`. Comprobar en *Settings → Repositories* que la conexión es `Successful`.
6. `kubectl apply -f bootstrap/argocd/self-managed/application.yaml`. **No** sincronizar todavía.
7. Revisar el diff en la UI (*App Diff*) o con `argocd app diff argocd` (el CLI no está instalado en el Mac).
   **Abortar** (borrar solo la Application, §9-A) si aparece cualquier diferencia distinta de `tracking-id`, si algún recurso
   se marca para borrado o si la versión del chart no es 10.20.0.
8. Sincronización manual: `argocd app sync argocd`, sin `--prune` y sin `--force`.
   También se puede ir por partes: primero `--resource apps:Deployment:argocd/argocd-dex-server` y después el resto.
9. Verificar: `Synced/Healthy`; `kubectl -n argocd get pods` sin reinicios; `helm -n argocd status argocd` sigue en revisión 2 `deployed`.
10. Tras un periodo de observación, en otra PR: valorar `automated` (sin prune), después `selfHeal` y por último las anotaciones de los CRDs.

A partir del paso 6, **no** se usa `helm upgrade`: el script de bootstrap lo bloquea salvo con `ALLOW_HELM_RECOVERY=1`.
El release Helm se queda congelado en la revisión 2 como referencia de recuperación. Esto es intencionado.

## 8. Riesgos
| # | Riesgo | Mitigación |
|---|---|---|
| R1 | Borrado en cascada de Argo CD o de sus CRDs (y con ellos todas las Applications) | Sin finalizer, sin prune, `CreateNamespace=false`; CRDs protegibles con `Delete=false,Prune=false` en una fase posterior |
| R2 | Un cambio erróneo en `values-default.yaml` rompe el propio Argo CD, que es quien tendría que corregirlo | Sync manual, PR revisada, `helm template` antes de mergear; recuperación con Helm (§9-B) |
| R3 | Dos controladores (`helm upgrade` y Argo CD) compiten por los mismos recursos | Helm congelado y bloqueado en el script; recuperación explícita con `ALLOW_HELM_RECOVERY=1` |
| R4 | El release Helm se queda obsoleto: `helm status` dice revisión 2 aunque Argo CD aplique cambios nuevos | Conocido y aceptado: Helm solo sirve de vía de recuperación, no de fuente de verdad |
| R5 | Diferencias falsas (campos con defaults o añadidos por controladores) | `ServerSideDiff=true`; ignorar diferencias de forma puntual solo si se confirma en el paso 7 |
| R6 | El repositorio deja de ser accesible (key revocada, repo privado sin key, GitHub caído) | Sin `automated` no se aplica nada; Argo CD sigue funcionando con `ComparisonError` |
| R7 | `targetRevision: main` hace que cualquier push afecte a lo que se compara | Sin sync automático no se aplica nada; más adelante, protección de rama o una etiqueta |
| R8 | El hook PreSync falla (imagen, RBAC) y bloquea el sync | El hook es idempotente; diagnóstico con `kubectl -n argocd logs job/argocd-redis-secret-init` |
| R9 | Pérdida de `argocd-secret` (`server.secretkey`) o de `argocd-redis`, que invalida sesiones | No están en el diff (ServerSideDiff y no gestionado); incluidos en la copia de seguridad |

## 9. Recuperación
**0 · Copia de seguridad previa** (fuera del repo, `chmod 600`, contiene secretos):
```bash
B=~/.config/cncf-lab/backup-$(date +%Y%m%d%H%M); install -d -m 700 "$B"
helm -n argocd get values argocd -o yaml      > "$B/values-r2.yaml"
helm -n argocd get manifest argocd            > "$B/manifest-r2.yaml"
kubectl -n argocd get secret -l owner=helm -o yaml > "$B/helm-release-secrets.yaml"
kubectl -n argocd get secret argocd-secret argocd-redis argocd-initial-admin-secret -o yaml > "$B/argocd-secrets.yaml"
kubectl get crd applications.argoproj.io applicationsets.argoproj.io appprojects.argoproj.io -o yaml > "$B/crds.yaml"
chmod -R go-rwx "$B"
```

**A · Volver atrás antes o después del primer sync** (Argo CD sigue funcionando):
```bash
kubectl -n argocd delete application argocd   # sin finalizer: NO borra recursos
kubectl -n argocd delete appproject platform-bootstrap
kubectl -n argocd delete secret repo-cncf-platform-gitops
```
Las anotaciones `tracking-id` que queden son inofensivas para Helm. Helm continúa en la revisión 2.

**B · Argo CD roto por una sincronización** (la UI y la API no responden):
```bash
ALLOW_HELM_RECOVERY=1 ./scripts/bootstrap-argocd.sh
# o, directamente, con los values de una revisión conocida:
helm -n argocd upgrade argocd argo/argo-cd --version 10.20.0 \
  -f bootstrap/argocd/values-default.yaml --server-side=true --force-conflicts --wait
```
Si Argo CD vuelve a la vida con la Application apuntando al commit erróneo, revierte el commit en Git antes de volver a sincronizar.
Sin `automated` no se reaplica solo.

**C · CRDs borrados** (desaparecen todas las Applications):
recrear con `kubectl apply --server-side -f "$B/crds.yaml"`, o con el paso B; después volver a aplicar `appproject.yaml` y `application.yaml` desde Git.

**D · Metadatos de Helm dañados:**
`kubectl apply --server-side -f "$B/helm-release-secrets.yaml"`. No se borran en ningún paso de este procedimiento.
