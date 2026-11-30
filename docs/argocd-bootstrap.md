# Bootstrap de Argo CD en Minikube

## Decisiones

- Se usa el chart `argo-cd` del repositorio mantenido por el proyecto Argo (`https://argoproj.github.io/argo-helm`), fijado en **10.20.0**, que instala Argo CD **3.6.3**. El chart declara Kubernetes `>=1.25` y Helm 3+ como requisitos; comprueba que el Minikube del laboratorio cumple esa base antes de desplegar. Referencias: [chart y requisitos](https://github.com/argoproj/argo-helm/tree/main/charts/argo-cd), [versiones publicadas](https://github.com/argoproj/argo-helm/releases) y [guía oficial de instalación de Argo CD](https://argo-cd.readthedocs.io/en/stable/operator-manual/installation/).
- Instalación inicial sin HA: una réplica por componente y Redis simple. Un laboratorio Minikube de un nodo no puede ofrecer tolerancia a fallos entre nodos.
- Los requests y limits están ajustados al perfil de 6 vCPU / 10 GiB, dejando margen para Kubernetes y los workloads del laboratorio. La configuración está en [values-default.yaml](../bootstrap/argocd/values-default.yaml).
- ApplicationSet Controller, Dex y Notifications quedan habilitados. Se instala el servicio del servidor como `ClusterIP`; no se habilita ningún Ingress ni se instala un controlador Ingress.
- El acceso administrativo es local con `kubectl port-forward`. La contraseña inicial la genera Argo CD y se guarda en el Secret del clúster; no se versiona ni se incluye en los valores.
- No se crean Applications, ApplicationSets ni configuración de autogestión u OIDC en este paso.

## Instalación

Desde la raíz del repositorio, con Minikube iniciado y el contexto `cncf-lab` seleccionado:

```sh
./scripts/bootstrap-argocd.sh
```

El script comprueba herramientas, contexto y conexión al API antes de operar; actualiza el repositorio Helm, ejecuta `helm lint`, renderiza el chart fijado y valida todos los manifiestos con `kubectl apply --server-side --dry-run=server` antes de crear el namespace e instalar. Helm espera al rollout. Después comprueba Deployments, StatefulSet, trabajo de inicialización, ApplicationSet, tipo `ClusterIP` y ausencia de Ingresses, y lista Pods y Services.

Para acceso local, en una terminal:

```sh
kubectl -n argocd port-forward svc/argocd-server 8080:443
```

En otra terminal, consulta la contraseña inicial y úsala en `https://localhost:8080` con el usuario `admin`:

```sh
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

Guarda la contraseña en un gestor seguro y cámbiala tras el primer acceso. No la pegues en un archivo del repositorio ni en la línea de comandos de herramientas que guarden el historial.

## Estado y diagnóstico

```sh
kubectl -n argocd get deploy,statefulset,pods,svc
kubectl -n argocd get ingress
helm -n argocd status argocd
```

El despliegue está listo cuando todas las réplicas de Deployments y StatefulSets están disponibles, los Pods están `Running`/`Completed` y `argocd-server` expone `ClusterIP`. La consulta de Ingresses debe devolver `No resources found`.
