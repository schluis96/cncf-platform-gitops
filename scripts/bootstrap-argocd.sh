#!/usr/bin/env bash
set -euo pipefail

readonly EXPECTED_CONTEXT="cncf-lab"
readonly RELEASE="argocd"
readonly NAMESPACE="argocd"
readonly CHART="argo/argo-cd"
readonly CHART_VERSION="10.20.0"
readonly VALUES="bootstrap/argocd/values-default.yaml"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

command -v helm >/dev/null || fail "helm no está instalado"
command -v kubectl >/dev/null || fail "kubectl no está instalado"
command -v python3 >/dev/null || fail "python3 no está instalado (se usa para leer la versión del API)"
[[ -f "$VALUES" ]] || fail "no existe $VALUES (ejecuta desde la raíz del repo)"

context="$(kubectl config current-context)"
[[ "$context" == "$EXPECTED_CONTEXT" ]] || fail "contexto activo '$context'; se esperaba '$EXPECTED_CONTEXT'"
kubectl cluster-info >/dev/null || fail "el API server del contexto '$EXPECTED_CONTEXT' no responde"
# Tras la transición a autogestión, Argo CD es el único que modifica este release.
# Helm queda solo como vía de recuperación explícita (docs/argocd/04-autogestion.md).
if kubectl -n "$NAMESPACE" get applications.argoproj.io "$RELEASE" >/dev/null 2>&1 \
   && [[ "${ALLOW_HELM_RECOVERY:-0}" != 1 ]]; then
  fail "la Application '$RELEASE' gestiona este release; sincroniza desde Argo CD o usa ALLOW_HELM_RECOVERY=1 (recuperación)"
fi
server_version="$(kubectl version -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')"
[[ "$server_version" =~ ^v?1\.([0-9]+) ]] && (( BASH_REMATCH[1] >= 25 )) || \
  fail "Kubernetes $server_version no cumple el mínimo del chart (1.25)"

helm repo list | awk '$1 == "argo" && $2 == "https://argoproj.github.io/argo-helm" { found=1 } END { exit !found }' || \
  helm repo add argo https://argoproj.github.io/argo-helm
helm repo update argo

workdir="$(mktemp -d)"
rendered="$workdir/rendered.yaml"
trap 'rm -rf "$workdir"' EXIT

helm pull "$CHART" --version "$CHART_VERSION" --untar --untardir "$workdir"
helm lint "$workdir/argo-cd" --values "$VALUES"
helm template "$RELEASE" "$workdir/argo-cd" \
  --namespace "$NAMESPACE" --values "$VALUES" >"$rendered"
[[ -s "$rendered" ]] || fail "Helm no generó manifiestos"
# Dry-run en el API server: valida el conjunto renderizado sin persistir recursos.
# Server-side apply evita la anotación client-side de más de 256 KiB en ApplicationSet CRD.
if ! kubectl apply --server-side --force-conflicts --dry-run=server -f "$rendered" >"$workdir/validation.log" 2>&1; then
  cat "$workdir/validation.log" >&2
  fail "falló la validación server-side de los manifiestos"
fi
printf 'Manifiestos validados por el API server.\n'

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
helm upgrade --install "$RELEASE" "$CHART" \
  --version "$CHART_VERSION" --namespace "$NAMESPACE" \
  --values "$VALUES" --wait --timeout 10m

kubectl wait --for=condition=Available deployment --all -n "$NAMESPACE" --timeout=2m
kubectl rollout status statefulset/argocd-application-controller -n "$NAMESPACE" --timeout=2m
kubectl wait --for=condition=Complete job/argocd-redis-secret-init -n "$NAMESPACE" --timeout=2m
[[ "$(kubectl get service argocd-server -n "$NAMESPACE" -o jsonpath='{.spec.type}')" == "ClusterIP" ]] || \
  fail "argocd-server no tiene tipo ClusterIP"
kubectl get deployment argocd-applicationset-controller -n "$NAMESPACE" >/dev/null || \
  fail "ApplicationSet Controller no está desplegado"
if [[ -n "$(kubectl get ingress -n "$NAMESPACE" -o name)" ]]; then
  fail "se encontraron recursos Ingress en $NAMESPACE"
fi

kubectl get deployments,statefulsets -n "$NAMESPACE" -o wide
kubectl get pods -n "$NAMESPACE" -o wide
kubectl get svc -n "$NAMESPACE" -o wide
printf 'Comprobación OK: Deployments disponibles, StatefulSet listo, ApplicationSet habilitado, servidor ClusterIP y sin Ingress.\n'
