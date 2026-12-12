package health

import (
	"context"
	"os"
	"testing"

	"github.com/fluxcd/cli-utils/pkg/kstatus/status"
	"github.com/fluxcd/pkg/apis/kustomize"
	"github.com/fluxcd/pkg/runtime/cel"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"sigs.k8s.io/yaml"
)

func TestGatewayClassHealth(t *testing.T) {
	data, err := os.ReadFile("../../gitops/clusters/talos-k8s-cluster/gateway-api.yaml")
	if err != nil {
		t.Fatal(err)
	}
	var manifest struct {
		Spec struct {
			HealthCheckExprs []kustomize.CustomHealthCheck `json:"healthCheckExprs"`
		} `json:"spec"`
	}
	if err := yaml.Unmarshal(data, &manifest); err != nil {
		t.Fatal(err)
	}
	if len(manifest.Spec.HealthCheckExprs) != 1 {
		t.Fatal("expected one GatewayClass health check")
	}
	evaluator, err := cel.NewStatusEvaluator(&manifest.Spec.HealthCheckExprs[0].HealthCheckExpressions)
	if err != nil {
		t.Fatal(err)
	}
	for _, tt := range []struct {
		name       string
		statusYAML string
		want       status.Status
		wantError  bool
	}{
		{"missing status", "", "", true},
		{"missing conditions", "status: {}", status.InProgressStatus, false},
		{"empty conditions", "status: {conditions: []}", status.InProgressStatus, false},
		{"accepted", "status: {conditions: [{type: Accepted, status: 'True', observedGeneration: 2}]}", status.CurrentStatus, false},
		{"rejected", "status: {conditions: [{type: Accepted, status: 'False', observedGeneration: 2}]}", status.FailedStatus, false},
		{"unknown", "status: {conditions: [{type: Accepted, status: Unknown, observedGeneration: 2}]}", status.InProgressStatus, false},
		{"stale accepted", "status: {conditions: [{type: Accepted, status: 'True', observedGeneration: 1}]}", status.InProgressStatus, false},
		{"stale rejected", "status: {conditions: [{type: Accepted, status: 'False', observedGeneration: 1}]}", status.InProgressStatus, false},
		{"missing observed generation", "status: {conditions: [{type: Accepted, status: 'True'}]}", status.InProgressStatus, false},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var obj unstructured.Unstructured
			input := "apiVersion: gateway.networking.k8s.io/v1\nkind: GatewayClass\nmetadata: {name: cilium, generation: 2}\n" + tt.statusYAML
			if err := yaml.Unmarshal([]byte(input), &obj.Object); err != nil {
				t.Fatal(err)
			}
			result, err := evaluator.Evaluate(context.Background(), &obj)
			if tt.wantError {
				// Flux retries missing top-level status as a health-check error.
				if err == nil {
					t.Fatal("missing status must not pass the health check")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if result.Status != tt.want {
				t.Fatalf("got %s, want %s", result.Status, tt.want)
			}
		})
	}
}
