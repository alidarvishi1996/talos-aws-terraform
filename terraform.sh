#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
registry_env=${REGISTRY_ENV_FILE:-ops/registry/runtime/credentials.env}
if [[ -z ${TF_VAR_registry_username+x} && -z ${TF_VAR_registry_password+x} && -f $registry_env ]]; then
  source "$registry_env"
  if [[ -n ${REGISTRY_USERNAME:-} || -n ${REGISTRY_PASSWORD:-} ]]; then
    export TF_VAR_registry_username="${REGISTRY_USERNAME:?missing registry username}"
    export TF_VAR_registry_password="${REGISTRY_PASSWORD:?missing registry password}"
  fi
fi
if [[ ${1:-} == prepare ]]; then
  shift
  exec bash scripts/prepare-images.sh "$@"
fi
terraform "$@"
case "${1:-}" in
  apply)
    # A full apply exports both client configs. Targeted applies may not have them yet.
    if terraform output -json | jq -e 'has("kubeconfig") and has("talosconfig")' >/dev/null; then
      terraform output -raw kubeconfig > kubeconfig.yaml
      terraform output -raw talosconfig > talosconfig.yaml
    fi
    ;;
  destroy)
    if [[ -z $(terraform state list) ]]; then
      rm -f -- kubeconfig.yaml talosconfig.yaml
    fi
    ;;
esac
