#!/usr/bin/env bash
set -Eeuo pipefail

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

: "${BASE_IMAGE:?BASE_IMAGE must be set by Terraform}"
: "${NODE_IMAGE:?NODE_IMAGE must be set by Terraform}"

registry_enabled="${REGISTRY_MIRROR_ENABLED:-false}"
registry_endpoint="${REGISTRY_ENDPOINT:-}"
registry_username="${TF_VAR_registry_username:-}"
registry_password="${TF_VAR_registry_password:-}"

if [[ -z "$registry_username" && -z "$registry_password" ]]; then
  registry_env="${REGISTRY_ENV_FILE:-ops/registry/runtime/credentials.env}"
  if [[ -f "$registry_env" ]]; then
    # This is the private, ignored file created by ops/registry/bootstrap.sh.
    # shellcheck disable=SC1090
    source "$registry_env"
    registry_username="${REGISTRY_USERNAME:-}"
    registry_password="${REGISTRY_PASSWORD:-}"
  fi
fi

if [[ -n "$registry_username" && -z "$registry_password" ]] ||
  [[ -z "$registry_username" && -n "$registry_password" ]]; then
  printf 'ERROR: both Registry username and password are required for an authenticated build.\n' >&2
  exit 1
fi

build() {
  docker build --build-arg "TALOS_IMAGE=$BASE_IMAGE" -t "$NODE_IMAGE" ./image
}

if [[ "$registry_enabled" == true && -n "$registry_endpoint" &&
  "$BASE_IMAGE" == "$registry_endpoint/"* && -n "$registry_username" ]]; then
  docker_config="$(mktemp -d "${TMPDIR:-/tmp}/talos-docker-config.XXXXXX")"
  chmod 0700 "$docker_config"
  trap 'rm -rf -- "${docker_config:-}"' EXIT

  printf '%s' "$registry_password" |
    docker --config "$docker_config" login "$registry_endpoint" \
      --username "$registry_username" --password-stdin >/dev/null
  docker --config "$docker_config" build \
    --build-arg "TALOS_IMAGE=$BASE_IMAGE" \
    -t "$NODE_IMAGE" ./image
else
  build
fi
