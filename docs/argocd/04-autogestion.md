# 04 · Transición del release Helm `argocd` a Argo CD self-managed

Estado: **adopción completada (2026-11-30 17:51 CET)**. Application `argocd` en `Synced/Healthy`, sincronizada manualmente
(ver §11), sin auto-sync, prune ni self-heal. No se ha ejecutado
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
**Decisión (2026-11-30):** el repositorio `schluis96/cncf-platform-gitops` se mantiene **público**.
- Las dos fuentes usan HTTPS **sin credenciales**: `https://argoproj.github.io/argo-helm` y `https://github.com/schluis96/cncf-platform-gitops.git`.
  No existe ningún Secret de repositorio y el AppProject solo admite esas dos URL.
- La validación TLS hacia GitHub se mantiene, con la CA del sistema de la imagen de Argo CD.
- Consecuencia: cualquiera puede leer el repositorio. **Nunca** se versionan secretos (`.gitignore` y la revisión de §10),
  y `docs/` expone nombres e IP internas del homelab, que no son secretos.
- Si en el futuro pasa a ser privado: una deploy key de solo lectura con URL SSH (las huellas de `github.com` en
  `argocd-ssh-known-hosts-cm` ya están verificadas) o una GitHub App con `Contents: read-only`, con el Secret entregado por OpenBao y ESO.

## 7. Procedimiento (cuando se apruebe)
1. Commit y push de estos manifiestos a `main`. La Application lee `values-default.yaml` desde `origin/main`.
2. (Sin credenciales: repositorio público por HTTPS, §6.)
3. Copia de seguridad (§9, paso 0).
4. `kubectl apply -f bootstrap/argocd/self-managed/appproject.yaml`
5. (Sin Secret de repositorio.)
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

## 10. Ejecución del 2026-11-30 (hasta antes de la primera sincronización)
### Revisión de información sensible (archivos versionados e historial)
4 commits (`175c9e8`, `ef0d8b1`, `011b6ca`, `03f814a`) y los 23 ficheros que han existido en algún momento. Se ha revisado con `git grep` sobre todas las revisiones:
- **Sin coincidencias:** claves privadas o certificados PEM, tokens de GitHub (`ghp_`, `github_pat_`), AWS, OpenBao (`hvs.`), JWT, Slack, OpenAI y Google,
  cadenas base64 largas, y asignaciones `password|secret|token|api_key|client_secret` con valor.
- **Falsos positivos:** `STORE_SECRET=1` y `APPLY=1` (indicadores de los scripts). `scripts/homelab/.env.example` tiene todos sus valores vacíos.
- **Ficheros con nombres sensibles:** solo `external-secret-oidc.yaml`, que es una referencia y no contiene ningún valor.
- **Autor de los commits:** dirección `noreply` de GitHub.
- **Información no secreta, pero pública:** IP y nombres internos del homelab en `docs/` y `scripts/homelab/`.

### Copia de seguridad
`~/.config/cncf-lab/backup-202611301740/` (directorio `700`, ficheros `600`, `SHA256SUMS`). Contiene:
- values de usuario y values efectivos de la revisión 2, manifiesto (48 objetos), hooks e historial;
- los 2 Secrets del release Helm, `argocd-secret`, `argocd-redis` y `argocd-initial-admin-secret`;
- los 3 CRDs, los ConfigMaps, ClusterRoles/Bindings, los objetos Argo previos y un inventario (63 objetos).

### Aplicación
- `kubectl apply --server-side --field-manager=cncf-lab-bootstrap` de `appproject.yaml` y `application.yaml`, con las URL HTTPS y sin Secret de repositorio.
- La Application queda **sin `automated`**, **sin finalizers** y sin `operation`.

### Generación de manifiestos
- `sourceTypes: [Helm, ""]`. Revisiones resueltas: chart `10.20.0` y Git `03f814a`.
- El repo-server genera **52 manifiestos** (48 recursos y 4 hooks). Sin `ComparisonError`.

### App Diff completo
Obtenido con `GET /api/v1/applications/argocd/managed-resources`, comparando `normalizedLiveState` con `predictedLiveState` (ServerSideDiff).
| Resultado | Recursos |
|---|---|
| `OutOfSync`: única diferencia `+ metadata.annotations["argocd.argoproj.io/tracking-id"]` | 45: 6 Deployments, 1 StatefulSet, 8 ConfigMaps, 2 Secrets, 6 Services, 6 ServiceAccounts, 6 Roles, 6 RoleBindings, 2 ClusterRoles, 2 ClusterRoleBindings |
| `Synced`, sin diferencias | 3 CRDs: el estado objetivo que genera Argo CD no les añade `tracking-id` (observado; causa no investigada) |
| Hooks (`PreSync`), marcados `requiresPruning` | SA, Role y RoleBinding `argocd-redis-secret-init` que creó Helm. Con prune desactivado no se tocan; en el sync se recrean por `BeforeHookCreation` |
| Huérfanos (solo aviso) | `argocd-initial-admin-secret`, `argocd-redis`, `sh.helm.release.v1.argocd.v1`, `sh.helm.release.v1.argocd.v2`, AppProjects `default` y `platform-bootstrap`, Application `argocd` |

Cifras: 45 líneas añadidas, **0 eliminadas**. Comparando el JSON de cada recurso sin la anotación de tracking, los 45 son idénticos.
En `argocd-secret`, las claves vivas y las previstas coinciden (`admin.password`, `admin.passwordMtime`, `server.secretkey`, `tls.crt`, `tls.key`):
SSA no elimina los campos que pertenecen a `argocd-server`.

**Diferencias funcionales respecto al despliegue actual: ninguna.**

### Comprobación de que no se ha alterado nada
- Pods con el mismo UID y 0 reinicios; `generation` sin cambios en Deployments y StatefulSet.
- Helm sigue en la revisión 2 `deployed` y conserva los Secrets `sh.helm.release.v1.argocd.v1/v2`.
- `argocd-server` sin `tracking-id`.

### Observaciones
- La contraseña inicial de `admin` (`argocd-initial-admin-secret`) **sigue siendo válida**: no se ha cambiado tras el primer acceso,
  como pedía `docs/argocd-bootstrap.md`. Se ha usado solo para leer el diff por la API, con un port-forward en `127.0.0.1` y TLS verificado
  contra el certificado de `argocd-server` (sin `-k`).
- La sesión no se pudo cerrar en el servidor (el logout devolvió 415); el token se borró localmente y caduca solo.

## 11. Adopción: primera sincronización (2026-11-30)
### Comprobaciones previas
| Paso | Resultado |
|---|---|
| Commit `eafe8a0` (URL HTTPS, documentación) | Revisado sin secretos (la única coincidencia era el texto `github_pat_` del propio documento) y publicado en `origin/main` |
| `origin/main` frente a lo aplicado | `spec`, anotaciones y finalizers de Application y AppProject **idénticos** al dry-run de los ficheros de `origin/main` |
| Hard refresh | Revisiones `10.20.0` y `eafe8a0`; sin `ComparisonError` |
| App Diff (repetido) | 45 recursos solo con `tracking-id`, 3 CRDs idénticas, **0 diferencias funcionales** |
| Copia de seguridad `backup-202611301740` | `shasum -c` OK en 12 ficheros; YAML parseable; permisos `700/600`; manifiesto, values y Secrets de Helm idénticos al estado actual; restauración en dry-run server-side 48/48 |
| Copia complementaria `backup-202611301747-presync` | `argocd-secret` tras la rotación de contraseña, Application y AppProject |
| Sync en dry-run | 48/48 `Synced`, nada persistido |

### Sincronizaciones
1. **16:49:01–16:49:04 UTC**, `prune=false`, sin force, estrategia `apply`: 48/48 `serverside-applied`.
   **Desviación:** la estrategia `apply` de Argo CD omite los hooks (`skipHooks=true` en el log del controller).
   La elegí por error, pensando que solo controlaba `force`.
2. **16:50:54–16:51:08 UTC**, sync correctivo, `prune=false`, sin force, estrategia `hook` (la de por defecto):
   48/48 `Synced` más los hooks PreSync SA, Role, RoleBinding y Job `argocd-redis-secret-init`, todos `Succeeded`.
   El Job registra "Password secret is configured properly". `argocd-redis` mantiene el mismo UID, resourceVersion y contenido.
   SA, Role y RoleBinding del hook se recrearon (`BeforeHookCreation`), como estaba previsto.

**Recomendación para futuros syncs:** usar la estrategia por defecto (`hook`). No usar `strategy.apply`.

### Resultado
- `Synced` / `Healthy`, historial con 2 despliegues de `10.20.0` + `eafe8a0`. `spec.syncPolicy.automated` sigue sin definir.
- **Tracking:** 45 recursos con `argocd.argoproj.io/tracking-id`. Los 3 CRDs no lo tienen, por diseño (ver más abajo).
  `argocd-controller` es ahora co-manager SSA junto a `helm`.
- **Disponibilidad:** 7/7 workloads disponibles. La UI responde 200 con TLS verificado, la API v3.6.3 también, y el clúster `in-cluster` está `Successful`.
- **Helm:** revisión 2 `deployed`. Los Secrets `sh.helm.release.v1.argocd.v1/v2` conservan UID, resourceVersion y payload (SHA-256 idéntico).
- App Diff posterior: 48/48 idénticos.

### Comparación con la línea base
| Elemento | Antes | Después | Valoración |
|---|---|---|---|
| UID de los 7 pods | – | **idénticos** | sin recreación |
| Reinicios | 0 | 0 | – |
| UID de ReplicaSets y ControllerRevision | – | idénticos, `deployment.kubernetes.io/revision=1` | sin rollout |
| `generation` StatefulSet | 1 | 1 | – |
| `generation` de los 6 Deployments | 1 | **2** | **Diferencia esperada, no funcional:** el `spec` es idéntico. Kubernetes v1.37 incrementa la `generation` de un Deployment también cuando cambian sus **anotaciones**, porque se copian a los ReplicaSets (`pkg/registry/apps/deployment/strategy.go:118-123`). Los StatefulSets solo la incrementan si cambia el `spec`. La causa es la anotación `tracking-id`. El segundo sync no la volvió a incrementar |
| Anotaciones de los ReplicaSets | – | heredan `tracking-id` del Deployment | inocuo: `isSelfReferencedObj` exige que coincidan grupo, tipo y nombre, así que Argo CD no los trata como recursos propios |
| Pod `argocd-redis-secret-init-*` | – | `Succeeded` (pod del Job hook) | lo elimina el TTL del Job (60 s) |

### Por qué los CRDs no tienen tracking (investigado, sin cambios)
- En Argo CD v3.6.3, el repo-server **no añade la anotación de tracking a ningún CRD**
  (`reposerver/repository/repository.go:1849`: `if q.AppLabelKey != "" && q.AppName != "" && !kube.IsCRD(target)`).
  El controller solo la reaplica si corrige el namespace (`controller/state.go`, `NormalizeTargetObjects`), que no es el caso.
- Por eso el estado objetivo coincide con el vivo (`Synced`), y aun así los CRDs se aplican en cada sync (`serverside-applied`),
  porque se emparejan por GVK y nombre mientras sigan en el chart.
- Implicación: si algún día desaparecen del chart, Argo CD no los identificará como propios. No los podará y tampoco los borrará en cascada.
  Es coherente con `helm.sh/resource-policy: keep` y con el objetivo del riesgo R1.
- **Decisión:** no se cambia su configuración. Añadir `Prune=false,Delete=false` sigue siendo una defensa adicional opcional, pero no es necesaria.

### Credenciales
- **Contraseña inicial de `admin` rotada** por la API (`PUT /api/v1/account/password`). Es una contraseña aleatoria de 32 caracteres
  guardada en el Llavero de macOS (servicio `argocd-cncf-lab`, cuenta `admin`). Se escribió a través de la entrada estándar de `security -i`,
  así que nunca apareció en los argumentos, la terminal, Git ni los logs.
- Al cambiar la contraseña se actualiza `admin.passwordMtime`, y Argo CD rechaza los tokens emitidos antes de ese momento.
  Comprobado: la sesión de prueba anterior al cambio devuelve **401**, y la contraseña inicial también **401**.
  Así queda invalidado el token del 2026-11-30 que no se pudo cerrar.
- `argocd-initial-admin-secret` se conserva (es un recurso huérfano y no se elimina), pero su contenido **ya no es válido**.
  Argo CD recomienda borrarlo; es decisión del propietario.
- El cambio de contraseña no genera diferencias (las claves de `argocd-secret` pertenecen a `argocd-server`).
- El logout de la sesión usada para la adopción respondió 200, **pero el token sigue siendo aceptado**: Argo CD v3.6.3 no revoca
  los tokens Bearer al hacer logout. El token solo existió en un fichero temporal con permisos 600, ya borrado, y caduca en 24 h.
  Para invalidarlo de inmediato, basta con volver a rotar la contraseña (previsto al migrarla a Bitwarden).
