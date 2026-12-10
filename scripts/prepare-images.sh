#!/usr/bin/env bash
# Called by ./terraform.sh prepare after init, from the project directory.
set -euo pipefail
settings=$(terraform console "$@" <<'HCL' | jq -r 'fromjson'
jsonencode({ release = var.talos_version, k8s = var.kubernetes_version, registry = var.registry_mirror_endpoint, enabled = var.registry_mirror_enabled, sources = var.registry_mirror_sources })
HCL
)
release=$(jq -r '.release' <<<"$settings")
k8s=$(jq -r '.k8s' <<<"$settings")
if ! talosctl version --client --short | grep -Fxq "Talos $release"; then
  echo "Use talosctl $release to obtain the matching image list." >&2
  exit 1
fi

if jq -e '.enabled' <<<"$settings" >/dev/null; then
  registry=$(jq -r '.registry' <<<"$settings")
  config=$(mktemp -d)
  trap 'rm -rf -- "$config"' EXIT
  if [[ -n ${TF_VAR_registry_username:-} ]]; then
    printf '%s' "$TF_VAR_registry_password" | docker --config "$config" login "$registry" \
      --username "$TF_VAR_registry_username" --password-stdin >/dev/null
  fi
  images=$(talosctl image k8s-bundle --k8s-version "$k8s")
  node_image="ghcr.io/siderolabs/talos:$release"
  while read -r source; do
    if [[ $source != "$node_image" ]] && ! jq -e --arg host "${source%%/*}" '.sources | index($host) != null' <<<"$settings" >/dev/null; then
      continue
    fi
    target="$registry/${source#*/}"
    if docker --config "$config" pull "$target"; then
      continue
    fi
    if ! docker image inspect "$source" >/dev/null 2>&1; then
      docker pull "$source"
    fi
    docker tag "$source" "$target"
    docker --config "$config" push "$target"
  done <<<"$node_image
$images"
fi

catalog=talos-floci/catalog.yaml
if ! grep -Fxq "    name: talos-container-$release" "$catalog"; then
  digest=$(printf '%s' "$release" | sha256sum)
  cat >> "$catalog" <<YAML
  - imageId: ami-${digest:0:17}
    name: talos-container-$release
    dockerImage: floci-talos:$release
    description: Talos Linux container platform
    architecture: x86_64
    creationDate: '$(date -u +%FT%TZ)'
YAML
  echo "Added $release to $catalog. Load the updated catalog at the next Floci startup."
fi
