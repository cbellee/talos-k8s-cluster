#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_TOKEN:?GITHUB_TOKEN must be set}"

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
export KUBECONFIG="$repo_dir/tf-k8s-cluster/artifacts/kubeconfig"
context="$(kubectl config current-context)"
if [[ "$context" != admin@talos-k8s-cluster ]]; then
    printf 'Refusing bootstrap with unexpected context: %s\n' "$context" >&2
    exit 1
fi

flux check --pre
flux bootstrap github \
    --owner=cbellee \
    --repository=talos-k8s-cluster \
    --branch=main \
    --path=gitops/clusters/talos-k8s-cluster \
    --personal

flux get kustomizations -A
