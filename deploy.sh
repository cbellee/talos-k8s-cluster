#!/usr/bin/env bash
set -euo pipefail
umask 077

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$repo_dir/scripts/deploy_helpers.sh"

for tool in terraform kubectl git jq sops openssl curl dig; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool is required."
done
: "${GITHUB_TOKEN:?Set GITHUB_TOKEN to a GitHub token with repository contents and deploy-key administration permissions.}"
export GITHUB_TOKEN
export KUBECONFIG="$repo_dir/tf-k8s-cluster/artifacts/kubeconfig"

[[ -z "$(git -C "$repo_dir" status --porcelain)" ]] ||
    fail "Commit and push local changes first; Flux reads the published repository."
[[ "$(git -C "$repo_dir" branch --show-current)" == main ]] || fail "Run deployment from main."
git -C "$repo_dir" fetch origin main
[[ "$(git -C "$repo_dir" rev-parse HEAD)" == "$(git -C "$repo_dir" rev-parse origin/main)" ]] ||
    fail "Local main must match origin/main before deployment."

for stage in tf-k8s-cluster tf-cilium tf-mikrotik tf-gitops; do
    terraform -chdir="$repo_dir/$stage" init
done

bootstrap_config="$(printf '%s\n' 'jsonencode({age=pathexpand(var.sops_age_key_path), repo="${var.github_owner}/${var.github_repository}"})' |
    terraform -chdir="$repo_dir/tf-gitops" console -no-color | jq -r 'fromjson')"
age_key="$(jq -r '.age' <<< "$bootstrap_config")"
repository="$(jq -r '.repo' <<< "$bootstrap_config")"
origin_url="$(git -C "$repo_dir" remote get-url origin)"
case "${origin_url%.git}" in
    "git@github.com:$repository"|"ssh://git@github.com/$repository"|"https://github.com/$repository") ;;
    *) fail "origin does not match the repository configured in tf-gitops." ;;
esac
[[ -r "$age_key" ]] || fail "SOPS age key is not readable: $age_key"
for secret in "$repo_dir/gitops/platform/mikrotik-dns-controller/secret.yaml" \
    "$repo_dir/gitops/platform/monitoring/grafana-admin-secret.yaml"; do
    env -u SOPS_AGE_KEY -u SOPS_AGE_KEY_CMD \
        -u SOPS_AGE_SSH_PRIVATE_KEY_FILE -u SOPS_AGE_SSH_PRIVATE_KEY_CMD \
        SOPS_AGE_KEY_FILE="$age_key" sops --decrypt "$secret" >/dev/null
done

if [[ -f "$KUBECONFIG" ]]; then
    namespace="$(kubectl --request-timeout=10s get namespace flux-system --ignore-not-found -o name)"
    if [[ -n "$namespace" ]]; then
        bootstrap_state="$(terraform -chdir="$repo_dir/tf-gitops" state list)" ||
            fail "Existing Flux namespace has no readable bootstrap state. Review ownership before deploying."
        if ! grep -Fxq 'kubernetes_namespace_v1.flux_system' <<< "$bootstrap_state"; then
            fail "Existing Flux is not managed by tf-gitops. Review and import its resources before using this entrypoint; no cluster changes were applied."
        fi
    fi
fi

apply_stage tf-k8s-cluster
wait_for_api
[[ "$(kubectl config current-context)" == admin@talos-k8s-cluster ]] ||
    fail "Refusing deployment to an unexpected kubeconfig context."

crds="$(kubectl --request-timeout=15s get crds -o name)"
gateway_enabled=false
restart_cilium=true
if grep -Fxq 'customresourcedefinition.apiextensions.k8s.io/gatewayclasses.gateway.networking.k8s.io' <<< "$crds"; then
    gateway_enabled=true
    gateway_class="$(kubectl --request-timeout=15s get gatewayclass cilium --ignore-not-found -o json)"
    if [[ -n "$gateway_class" ]] && jq -e \
        '.metadata.generation as $generation | any(.status.conditions[]?;
            .type == "Accepted" and .status == "True" and .observedGeneration == $generation)' \
        >/dev/null <<< "$gateway_class"; then
        restart_cilium=false
    fi
fi
apply_stage tf-cilium "-var=enable_gateway_api=$gateway_enabled"
kubectl wait --for=condition=Ready nodes --all --timeout=10m
apply_stage tf-mikrotik -var=discover_pod_cidrs=true -var=enable_peers=true
apply_stage tf-gitops

git -C "$repo_dir" fetch origin main
git -C "$repo_dir" merge --ff-only origin/main

for crd in gatewayclasses gateways httproutes referencegrants; do
    kubectl wait --for=create "crd/$crd.gateway.networking.k8s.io" --timeout=5m
    kubectl wait --for=condition=Established "crd/$crd.gateway.networking.k8s.io" --timeout=5m
done
if [[ "$gateway_enabled" == false ]]; then
    apply_stage tf-cilium -var=enable_gateway_api=true
fi
if [[ "$restart_cilium" == true ]]; then
    kubectl -n kube-system rollout restart deployment/cilium-operator
    kubectl -n kube-system rollout restart daemonset/cilium
fi
kubectl -n kube-system rollout status deployment/cilium-operator --timeout=5m
kubectl -n kube-system rollout status daemonset/cilium --timeout=5m
kubectl -n kube-system rollout status daemonset/cilium-envoy --timeout=5m
kubectl wait gatewayclass/cilium --for=condition=Accepted --timeout=5m
kubectl -n flux-system wait kustomization/platform --for=condition=Ready --timeout=15m
wait_for_bgp
kubectl -n flux-system wait kustomization/tls --for=condition=Ready --timeout=10m
kubectl -n cert-manager wait certificate/internal-ca --for=condition=Ready --timeout=5m
kubectl wait clusterissuer/internal-ca --for=condition=Ready --timeout=5m
kubectl -n flux-system wait kustomization/apps --for=condition=Ready --timeout=15m

ca_file="$(mktemp "$repo_dir/tf-k8s-cluster/artifacts/internal-ca.XXXXXX.crt")"
kubectl -n cert-manager get secret internal-ca -o jsonpath='{.data.tls\.crt}' |
    base64 --decode > "$ca_file"
openssl x509 -in "$ca_file" -noout -subject -issuer -dates -fingerprint -sha256
verify_endpoints "$ca_file"
printf '\nDeployment verified. Install this public CA in client trust stores: %s\n' "$ca_file"
