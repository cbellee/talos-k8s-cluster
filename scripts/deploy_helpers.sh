fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

apply_stage() {
    local stage="$1"
    shift
    printf '\n=== Deploying %s ===\n' "$stage"
    terraform -chdir="$repo_dir/$stage" apply -auto-approve "$@"
}

check_flux_ownership() {
    local namespace bootstrap_state
    namespace="$(kubectl --request-timeout=10s get namespace flux-system --ignore-not-found -o name)"
    if [[ -n "$namespace" ]]; then
        bootstrap_state="$(terraform -chdir="$repo_dir/tf-gitops" state list)" ||
            fail "Existing Flux namespace has no readable bootstrap state. Review ownership before deploying."
        if ! grep -Fxq 'kubernetes_namespace_v1.flux_system' <<< "$bootstrap_state"; then
            fail "Existing Flux is not managed by tf-gitops. Review and import its resources before using this entrypoint."
        fi
    fi
}

wait_for_api() {
    local deadline=$((SECONDS + 300))
    printf '\n=== Waiting for Kubernetes API readiness ===\n'
    until kubectl --request-timeout=5s get --raw=/readyz; do
        ((SECONDS < deadline)) || fail "Kubernetes API did not become ready within 300 seconds."
        printf 'API not ready; retrying in 5 seconds.\n' >&2
        sleep 5
    done
}

wait_for_bgp() {
    local deadline=$((SECONDS + 180))
    local status
    while true; do
        status="$(kubectl --request-timeout=15s get ciliumbgpnodeconfigs -o json)"
        if jq -e '(.items | length) == 3 and all(.items[];
            (.status.bgpInstances | length) > 0 and all(.status.bgpInstances[];
                (.peers | length) > 0 and all(.peers[]; .peeringState == "established")))' \
            >/dev/null <<< "$status"; then
            printf 'All three BGP sessions are established.\n'
            return
        fi
        ((SECONDS < deadline)) || fail "BGP sessions did not establish within 180 seconds: $status"
        printf 'Waiting for three established BGP sessions...\n' >&2
        sleep 5
    done
}

verify_endpoints() {
    local ca_file="$1"
    local name expected actual code
    while read -r name expected; do
        actual="$(dig @192.168.89.1 "$name.talos.internal.bellee.net" A +short +time=5 +tries=1)"
        [[ "$actual" == "$expected" ]] || fail "DNS mismatch for $name: expected $expected, received $actual"
    done <<'ADDRESSES'
colourserver-blue 172.16.0.0
colourserver-green 172.16.0.1
colourserver-blue.gateway 172.16.0.2
photo-api 172.16.0.3
grafana 172.16.0.4
colourserver-green.gateway 172.16.0.5
photo 172.16.0.6
ADDRESSES

    while read -r name expected; do
        code="$(curl --noproxy '*' --cacert "$ca_file" \
            --resolve "$name.talos.internal.bellee.net:443:$expected" \
            --connect-timeout 5 --max-time 20 --silent --show-error --output /dev/null \
            --write-out '%{http_code}' "https://$name.talos.internal.bellee.net/")"
        [[ "$code" == 200 || ("$name" == grafana && "$code" == 302) ]] ||
            fail "Unexpected HTTPS response for $name: HTTP $code"
    done <<'GATEWAYS'
colourserver-blue.gateway 172.16.0.2
colourserver-green.gateway 172.16.0.5
grafana 172.16.0.4
photo 172.16.0.6
GATEWAYS
}
