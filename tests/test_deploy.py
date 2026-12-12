import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
MOCK = r'''#!/usr/bin/env python3
import base64
import json
import os
from pathlib import Path
import sys

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
root = Path(os.environ["TEST_ROOT"])
mode = os.environ.get("TEST_MODE", "fresh")
with (root / "calls.jsonl").open("a") as log:
    log.write(json.dumps([tool, *args]) + "\n")
if tool == "git":
    if "branch" in args:
        print("main")
    elif "rev-parse" in args:
        print("same-commit")
    elif "remote" in args:
        print("https://github.com/cbellee/talos-k8s-cluster.git")
elif tool == "terraform":
    stage = next(a.split("=", 1)[1] for a in args if a.startswith("-chdir="))
    stage = Path(stage).name
    if "console" in args:
        print(json.dumps(json.dumps({"age": str(root / "age-key"), "repo": "cbellee/talos-k8s-cluster"})))
    elif "show" in args:
        resources = []
        if mode in ("existing", "partial", "unmanaged", "before-bootstrap"):
            resources = [{"type": "libvirt_domain", "name": "node"}]
        print(json.dumps({"values": {"root_module": {"resources": resources}}}))
    elif "state" in args and mode in ("existing", "partial"):
        print("kubernetes_namespace_v1.flux_system")
        if mode == "existing":
            print("flux_bootstrap_git.cluster")
    elif "state" in args and mode == "before-bootstrap":
        sys.exit("No state file was found")
    elif "apply" in args:
        if mode == "router-failure" and stage == "tf-mikrotik":
            sys.exit(1)
        if stage == "tf-k8s-cluster":
            path = root / "tf-k8s-cluster/artifacts/kubeconfig"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("test-kubeconfig")
            (root / "infrastructure-applied").touch()
elif tool == "kubectl":
    if "current-context" in args:
        print("admin@talos-k8s-cluster")
    elif "namespace" in args:
        if mode == "stale-kubeconfig" and not (root / "infrastructure-applied").exists():
            sys.exit("Old cluster API is unreachable")
        if mode in ("existing", "partial", "unmanaged"):
            print("namespace/flux-system")
    elif "crds" in args and mode == "existing":
        print("customresourcedefinition.apiextensions.k8s.io/gatewayclasses.gateway.networking.k8s.io")
    elif "gatewayclass" in args and "get" in args and mode == "existing":
        print(json.dumps({"metadata": {"generation": 1}, "status": {"conditions": [
            {"type": "Accepted", "status": "True", "observedGeneration": 1}
        ]}}))
    elif "ciliumbgpnodeconfigs" in args:
        print(json.dumps({"items": [{"status": {"bgpInstances": [{"peers": [{"peeringState": "established"}]}]}}] * 3}))
    elif "secret" in args:
        print(base64.b64encode(b"public-test-certificate").decode(), end="")
    elif "kustomization/platform" in args and mode == "platform-failure":
        sys.exit(1)
elif tool == "sops":
    if os.environ.get("SOPS_AGE_KEY"):
        sys.exit("Ambient age keys must not mask a wrong bootstrap key")
    if not Path(args[-1]).is_file():
        sys.exit("Secret file does not exist")
    if mode == "wrong-key":
        sys.exit("Key does not decrypt this Secret")
elif tool == "dig":
    name = next(a for a in args if a.endswith(".talos.internal.bellee.net"))
    prefix = name.removesuffix(".talos.internal.bellee.net")
    names = ["colourserver-blue", "colourserver-green", "colourserver-blue.gateway", "photo-api", "grafana", "colourserver-green.gateway", "photo"]
    print("172.16.0." + str(names.index(prefix)))
elif tool == "curl":
    if mode == "https-failure":
        sys.exit(60)
    print("302" if any("grafana.talos" in a for a in args) else "200", end="")
'''


class DeployTests(unittest.TestCase):
    def run_deploy(self, mode="fresh"):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "scripts").mkdir()
            shutil.copy(ROOT / "deploy.sh", root)
            shutil.copy(ROOT / "scripts/deploy_helpers.sh", root / "scripts")
            for relative in (
                "gitops/platform/mikrotik-dns-controller/secret.yaml",
                "gitops/platform/monitoring/grafana-admin-secret.yaml",
            ):
                path = root / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("encrypted-test-secret")
            (root / "age-key").write_text("not-a-real-age-key")
            if mode in ("existing", "partial", "unmanaged", "before-bootstrap", "stale-kubeconfig"):
                artifact = root / "tf-k8s-cluster/artifacts/kubeconfig"
                artifact.parent.mkdir(parents=True)
                artifact.write_text("existing-test-config")
            binary = root / "bin"
            binary.mkdir()
            for name in ("terraform", "kubectl", "git", "sops", "openssl", "curl", "dig"):
                path = binary / name
                path.write_text(MOCK)
                path.chmod(0o755)
            env = dict(os.environ, PATH=f"{binary}:{os.environ['PATH']}",
                       TEST_ROOT=str(root), TEST_MODE=mode, GITHUB_TOKEN="not-a-token",
                       SOPS_AGE_KEY="ambient-key-must-not-be-used")
            result = subprocess.run(
                ["bash", str(root / "deploy.sh")], env=env,
                capture_output=True, text=True, timeout=30,
            )
            calls = [json.loads(line) for line in (root / "calls.jsonl").read_text().splitlines()]
            artifacts = list((root / "tf-k8s-cluster/artifacts").glob("internal-ca.*.crt"))
            return result, calls, bool(artifacts)

    @staticmethod
    def applies(calls):
        return [
            (Path(call[1].split("=", 1)[1]).name, call[3:])
            for call in calls if call[0] == "terraform" and "apply" in call
        ]

    def test_fresh_install_sequences_prerequisites(self):
        result, calls, certificate = self.run_deploy()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.applies(calls), [
            ("tf-k8s-cluster", ["-auto-approve"]),
            ("tf-cilium", ["-auto-approve", "-var=enable_gateway_api=false"]),
            ("tf-mikrotik", ["-auto-approve", "-var=discover_pod_cidrs=true", "-var=enable_peers=true"]),
            ("tf-gitops", ["-auto-approve"]),
            ("tf-cilium", ["-auto-approve", "-var=enable_gateway_api=true"]),
        ])
        enabled = next(i for i, call in enumerate(calls) if "-var=enable_gateway_api=true" in call)
        established = [i for i, call in enumerate(calls) if "--for=condition=Established" in call]
        self.assertEqual(len(established), 4)
        self.assertTrue(all(i < enabled for i in established))
        waits = [next(a for a in call if a.startswith("kustomization/"))
                 for call in calls if any(a.startswith("kustomization/") for a in call)]
        self.assertEqual(waits, ["kustomization/platform", "kustomization/tls", "kustomization/apps"])
        self.assertTrue(certificate)
        self.assertEqual(len([c for c in calls if c[0] == "dig"]), 7)
        requests = [c for c in calls if c[0] == "curl"]
        self.assertEqual(len(requests), 4)
        self.assertTrue(all("--cacert" in c and "--insecure" not in c for c in requests))

    def test_existing_crds_do_not_disable_gateway_api(self):
        result, calls, _ = self.run_deploy("existing")
        self.assertEqual(result.returncode, 0, result.stderr)
        cilium = [args for stage, args in self.applies(calls) if stage == "tf-cilium"]
        self.assertEqual(cilium, [["-auto-approve", "-var=enable_gateway_api=true"]])
        self.assertFalse(any("restart" in call for call in calls))

    def test_partial_bootstrap_resumes(self):
        result, _, _ = self.run_deploy("partial")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_resume_before_bootstrap_does_not_require_bootstrap_state(self):
        result, calls, _ = self.run_deploy("before-bootstrap")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any(c[0] == "terraform" and "state" in c for c in calls))

    def test_retained_kubeconfig_is_not_queried_before_recreating_infrastructure(self):
        result, calls, _ = self.run_deploy("stale-kubeconfig")
        self.assertEqual(result.returncode, 0, result.stderr)
        applied = next(i for i, call in enumerate(calls)
                       if call[0] == "terraform" and "apply" in call)
        first_api_request = next(i for i, call in enumerate(calls) if call[0] == "kubectl")
        self.assertGreater(first_api_request, applied)

    def test_unmanaged_flux_and_wrong_key_fail_before_applying(self):
        for mode in ("unmanaged", "wrong-key"):
            with self.subTest(mode=mode):
                result, calls, _ = self.run_deploy(mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.applies(calls), [])

    def test_router_failure_stops_before_flux(self):
        result, calls, _ = self.run_deploy("router-failure")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("tf-gitops", [stage for stage, _ in self.applies(calls)])
        self.assertNotIn("Deployment verified.", result.stdout)

    def test_readiness_and_certificate_failures_are_not_success(self):
        for mode in ("platform-failure", "https-failure"):
            with self.subTest(mode=mode):
                result, calls, _ = self.run_deploy(mode)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Deployment verified.", result.stdout)
                if mode == "platform-failure":
                    self.assertFalse(any("kustomization/apps" in call for call in calls))


if __name__ == "__main__":
    unittest.main()
