#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
printf 'Flux bootstrap is managed by Terraform. Use deploy.sh to verify prerequisites and run all stages.\n' >&2
exec "$repo_dir/deploy.sh" "$@"
