#!/usr/bin/env bash
set -euo pipefail
umask 077

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v kubectl >/dev/null 2>&1; then
    printf 'kubectl is required to check Kubernetes API readiness.\n' >&2
    exit 1
fi

for stage in tf-k8s-cluster tf-cilium; do
    if [[ "$stage" == tf-cilium ]]; then
        printf '\n=== Waiting for Kubernetes API readiness ===\n'
        deadline=$((SECONDS + 300))
        until kubectl --kubeconfig="$repo_dir/tf-k8s-cluster/artifacts/kubeconfig" \
            --request-timeout=5s get --raw=/readyz; do
            if ((SECONDS >= deadline)); then
                printf '\nKubernetes API did not become ready within 300 seconds; Cilium deployment stopped.\n' >&2
                exit 1
            fi
            printf '\nAPI not ready; retrying in 5 seconds.\n' >&2
            sleep 5
        done
        printf '\n'
    fi

    printf '\n=== Deploying %s ===\n' "$stage"
    terraform -chdir="$repo_dir/$stage" init
    terraform -chdir="$repo_dir/$stage" apply
done
