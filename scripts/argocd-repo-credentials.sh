#!/usr/bin/env bash
# Registra en Argo CD la clave de despliegue (deploy key) de SOLO LECTURA de GitHub para
# git@github.com:schluis96/cncf-platform-gitops.git.
#
#   1. Generar la clave fuera del repo:
#        ssh-keygen -t ed25519 -N '' -C argocd-cncf-lab -f ~/.config/cncf-lab/argocd-deploy-key
#   2. GitHub → repo → Settings → Deploy keys → Add: pegar el .pub y NO marcar "Allow write access".
#   3. Simular:  scripts/argocd-repo-credentials.sh ~/.config/cncf-lab/argocd-deploy-key
#      Aplicar:  APPLY=1 scripts/argocd-repo-credentials.sh ~/.config/cncf-lab/argocd-deploy-key
#
# La clave privada solo viaja por la tubería hacia el API server: no se escribe en el repo
# ni se imprime. La verificación del host SSH usa argocd-ssh-known-hosts-cm, que ya contiene
# las claves de github.com (SHA256 +DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU, ed25519).
set -euo pipefail
set +x

KEY="${1:?uso: $0 <ruta-clave-privada>}"
NS=argocd
NAME=repo-cncf-platform-gitops
URL=git@github.com:schluis96/cncf-platform-gitops.git

[[ "$(kubectl config current-context)" == cncf-lab ]] || { echo "contexto distinto de cncf-lab" >&2; exit 1; }
[[ -f "$KEY" ]] || { echo "no existe $KEY" >&2; exit 1; }
perm="$(stat -f %Lp "$KEY" 2>/dev/null || stat -c %a "$KEY")"
[[ "$perm" == 600 || "$perm" == 400 ]] || { echo "permisos de $KEY demasiado abiertos ($perm)" >&2; exit 1; }
case "$(head -1 "$KEY")" in *"PRIVATE KEY"*) ;; *) echo "$KEY no parece una clave privada" >&2; exit 1 ;; esac

mode=(--dry-run=server)
[[ "${APPLY:-0}" == 1 ]] && mode=()

kubectl -n "$NS" create secret generic "$NAME" \
    --from-literal=type=git --from-literal=url="$URL" --from-literal=project=platform-bootstrap \
    --from-file=sshPrivateKey="$KEY" --dry-run=client -o yaml \
  | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
  | kubectl apply --server-side --field-manager=cncf-lab-bootstrap ${mode[@]+"${mode[@]}"} -f - >&2
