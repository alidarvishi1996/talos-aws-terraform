#!/usr/bin/env bash
set -Eeuo pipefail

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$project_root"
umask 077

if (($# == 0)) || [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  cat <<'USAGE'
Usage: ./terraform.sh <terraform command> [arguments...]

Examples:
  ./terraform.sh init
  ./terraform.sh prepare
  ./terraform.sh plan
  ./terraform.sh apply
  ./terraform.sh destroy

The helper loads ops/registry/runtime/credentials.env when registry credentials
are not already present in TF_VAR_registry_username/password. After a successful
apply, it writes kubeconfig.yaml and talosconfig.yaml when those outputs exist.
USAGE
  exit 0
fi

command_name="$1"
registry_env="${REGISTRY_ENV_FILE:-ops/registry/runtime/credentials.env}"

if [[ -z "${TF_VAR_registry_username:-}" && -z "${TF_VAR_registry_password:-}" && -f "$registry_env" ]]; then
  # This is a private, ignored file created by ops/registry/bootstrap.sh.
  # shellcheck disable=SC1090
  source "$registry_env"
  if [[ -n "${REGISTRY_USERNAME:-}" || -n "${REGISTRY_PASSWORD:-}" ]]; then
    : "${REGISTRY_USERNAME:?Registry credentials file has no username}"
    : "${REGISTRY_PASSWORD:?Registry credentials file has no password}"
    export TF_VAR_registry_username="$REGISTRY_USERNAME"
    export TF_VAR_registry_password="$REGISTRY_PASSWORD"
  fi
fi

if [[ -n "${TF_VAR_registry_username:-}" && -z "${TF_VAR_registry_password:-}" ]] ||
  [[ -z "${TF_VAR_registry_username:-}" && -n "${TF_VAR_registry_password:-}" ]]; then
  printf 'ERROR: set both TF_VAR_registry_username and TF_VAR_registry_password, or neither.\n' >&2
  exit 1
fi

if [[ "$command_name" == prepare ]]; then
  shift
  exec bash scripts/prepare-images.sh "$@"
fi

terraform "$@"

if [[ "$command_name" == apply ]]; then
  if terraform output -json 2>/dev/null | python3 -c '
import json, sys
outputs = json.load(sys.stdin)
sys.exit(0 if {"kubeconfig", "talosconfig"}.issubset(outputs) else 1)
'; then
    kube_tmp="$(mktemp "${project_root}/.kubeconfig.XXXXXX")"
    talos_tmp="$(mktemp "${project_root}/.talosconfig.XXXXXX")"
    trap 'rm -f -- "${kube_tmp:-}" "${talos_tmp:-}"' EXIT
    terraform output -raw kubeconfig >"$kube_tmp"
    terraform output -raw talosconfig >"$talos_tmp"
    chmod 0600 "$kube_tmp" "$talos_tmp"
    mv -f -- "$kube_tmp" kubeconfig.yaml
    mv -f -- "$talos_tmp" talosconfig.yaml
    trap - EXIT
    printf 'Wrote kubeconfig.yaml and talosconfig.yaml (mode 600).\n'
  fi
elif [[ "$command_name" == destroy ]]; then
  if remaining_state="$(terraform state list 2>/dev/null)" && [[ -z "$remaining_state" ]]; then
    rm -f -- kubeconfig.yaml talosconfig.yaml
  fi
fi
