#!/usr/bin/env bash
set -Eeuo pipefail

action="${1:-}"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
project_root="$(cd -- "${script_dir}/.." && pwd)"
compose_dir="${project_root}/ops/haproxy"
compose_file="${compose_dir}/compose.yaml"
config_file="${compose_dir}/haproxy.cfg"
project_name="${HAPROXY_PROJECT:-talos-aws-kubernetes-api}"

usage() {
  cat <<USAGE
Usage: $0 <provision|render|check|up|down|status|logs>

The provision action is called by Terraform. Other actions use outputs from
the active Terraform workspace and require HAProxy to be enabled and applied.

Environment:
  HAPROXY_IMAGE    Container image override (default: haproxy:3.2-alpine)
  HAPROXY_PROJECT  Docker Compose project name
USAGE
}

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

[[ -n "$action" ]] || { usage >&2; exit 2; }
case "$action" in
  provision|render|check|up|down|status|logs) ;;
  -h|--help|help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

command -v docker >/dev/null 2>&1 || fail "Docker Engine is required when local HAProxy is enabled."
docker compose version >/dev/null 2>&1 || fail "Docker Compose v2 (docker compose) is required."

compose() {
  HAPROXY_IMAGE="${HAPROXY_IMAGE:-haproxy:3.2-alpine}" \
    docker compose --project-directory "$compose_dir" -p "$project_name" -f "$compose_file" "$@"
}

write_config() {
  local content="$1" temporary
  [[ -n "$content" ]] || fail "Generated HAProxy configuration is empty."
  temporary="$(mktemp "${compose_dir}/.haproxy.cfg.XXXXXX")"
  trap 'rm -f -- "${temporary:-}"' RETURN
  printf '%s\n' "$content" >"$temporary"
  chmod 0644 "$temporary"
  mv -f -- "$temporary" "$config_file"
  trap - RETURN
}

provision() {
  command -v python3 >/dev/null 2>&1 || fail "Python 3 is required to decode Terraform's generated config."
  [[ -n "${HAPROXY_CONFIG_B64:-}" ]] || fail "Terraform did not provide HAPROXY_CONFIG_B64."
  local content
  content="$(python3 -c 'import base64, os; print(base64.b64decode(os.environ["HAPROXY_CONFIG_B64"]).decode(), end="")')" || fail "Could not decode the generated configuration."
  write_config "$content"
  compose run --rm --no-deps haproxy -c -f /usr/local/etc/haproxy/haproxy.cfg
  compose up -d
}

render() {
  command -v terraform >/dev/null 2>&1 || fail "Terraform is required to read outputs."
  command -v python3 >/dev/null 2>&1 || fail "Python 3 is required to format the backend list."

  local enabled bind_address bind_port endpoint balance backends content
  enabled="$(terraform -chdir="$project_root" output -raw haproxy_enabled 2>/dev/null)" || fail "Could not read Terraform outputs; apply the intended workspace first."
  [[ "$enabled" == true ]] || fail "HAProxy is disabled in this workspace. Set haproxy_enabled = true and apply."
  bind_address="$(terraform -chdir="$project_root" output -raw haproxy_bind_address 2>/dev/null)" || fail "Could not read haproxy_bind_address."
  bind_port="$(terraform -chdir="$project_root" output -raw haproxy_port 2>/dev/null)" || fail "Could not read haproxy_port."
  endpoint="$(terraform -chdir="$project_root" output -raw cluster_api_endpoint 2>/dev/null)" || fail "Could not read cluster_api_endpoint."
  balance="$(terraform -chdir="$project_root" output -raw haproxy_balance_algorithm 2>/dev/null)" || fail "Could not read the balance algorithm."

  [[ "$endpoint" == "https://${bind_address}:${bind_port}" ]] || fail "The cluster API endpoint does not match the HAProxy listener."
  [[ "$bind_address" =~ ^[0-9.]+$ && "$bind_port" =~ ^[0-9]+$ ]] || fail "The listener address or port is invalid."
  [[ "$balance" =~ ^(roundrobin|leastconn|source)$ ]] || fail "Unsupported HAProxy balance algorithm."

  backends="$(terraform -chdir="$project_root" output -json control_plane_nodes | python3 -c '
import json, sys
data = json.load(sys.stdin)
data = data.get("value", data) if isinstance(data, dict) else data
if not isinstance(data, dict) or not data:
    raise SystemExit("control_plane_nodes must be a non-empty hostname-to-IP map")
for name, address in sorted(data.items()):
    print(f"  server {name} {address}:6443 check inter 3s fall 3 rise 2")
')" || fail "Could not read Control Plane node outputs."
  [[ -n "$backends" ]] || fail "No Control Plane backends were returned."

  content="$(cat <<CONFIG
global
  log stdout format raw local0
  maxconn 4096

defaults
  log global
  mode tcp
  option tcplog
  timeout connect 5s
  timeout client 1h
  timeout server 1h
  timeout tunnel 1h

frontend kubernetes_api
  bind ${bind_address}:${bind_port}
  default_backend kubernetes_control_planes

backend kubernetes_control_planes
  balance ${balance}
  option tcp-check
  default-server inter 3s fall 3 rise 2
${backends}
CONFIG
)"
  write_config "$content"
  printf 'Rendered HAProxy configuration: %s\nFrontend: %s:%s\n' "$config_file" "$bind_address" "$bind_port"
}

case "$action" in
  provision)
    provision
    ;;
  render)
    render
    ;;
  check)
    render
    compose run --rm --no-deps haproxy -c -f /usr/local/etc/haproxy/haproxy.cfg
    ;;
  up)
    render
    compose run --rm --no-deps haproxy -c -f /usr/local/etc/haproxy/haproxy.cfg
    compose up -d
    ;;
  down)
    compose down
    ;;
  status)
    compose ps
    ;;
  logs)
    compose logs -f
    ;;
esac
