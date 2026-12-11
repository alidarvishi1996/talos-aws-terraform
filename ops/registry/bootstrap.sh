#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

registry_dir="ops/registry"
runtime_dir="$registry_dir/runtime"
certs_dir="$runtime_dir/certs"
auth_dir="$runtime_dir/auth"
data_dir="$runtime_dir/data"
credentials_file="$runtime_dir/credentials.env"

fail() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

[[ -f "$registry_dir/compose.yaml" ]] || fail "Run this script from the repository root."

for command_name in docker openssl awk grep; do
  command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done

settings_file="$registry_dir/registry.env"
[[ -f "$settings_file" ]] || settings_file="$registry_dir/registry.env.example"
source "$settings_file"
registry_bind_address="${REGISTRY_BIND_ADDRESS:-}"
registry_port="${REGISTRY_PORT:-}"
[[ "$registry_bind_address" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail "Set REGISTRY_BIND_ADDRESS in ops/registry/registry.env to a host IPv4 reachable by Floci and Talos."
[[ "$registry_port" =~ ^[0-9]+$ ]] && (( 10#$registry_port >= 1 && 10#$registry_port <= 65535 )) || fail "REGISTRY_PORT must be between 1 and 65535."

docker info >/dev/null 2>&1 || fail "Docker Engine is unavailable to this user. Check Docker service/socket permissions."
docker compose version >/dev/null 2>&1 || fail "Docker Compose plugin is required."

mkdir -p "$certs_dir" "$auth_dir" "$data_dir"
chmod 700 "$runtime_dir" "$certs_dir" "$auth_dir" "$data_dir"

create_registry_leaf_certificate() {
  local temporary_dir
  temporary_dir="$(mktemp -d "$certs_dir/.registry-cert.XXXXXX")"
  trap 'rm -rf -- "${temporary_dir:-}" "$certs_dir/ca.srl"' RETURN

  openssl req -new -newkey rsa:3072 -nodes -sha256 \
    -subj "/CN=${registry_bind_address}" \
    -keyout "$temporary_dir/registry.key" \
    -out "$temporary_dir/registry.csr"
  cat > "$temporary_dir/registry.ext" <<EXT
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:${registry_bind_address}
EXT
  openssl x509 -req -in "$temporary_dir/registry.csr" \
    -CA "$certs_dir/ca.crt" -CAkey "$certs_dir/ca.key" -CAcreateserial \
    -out "$temporary_dir/registry.crt" -days 825 -sha256 \
    -extfile "$temporary_dir/registry.ext"

  chmod 600 "$temporary_dir/registry.key"
  chmod 644 "$temporary_dir/registry.crt"
  mv -f -- "$temporary_dir/registry.key" "$certs_dir/registry.key"
  mv -f -- "$temporary_dir/registry.crt" "$certs_dir/registry.crt"
  rm -rf -- "$temporary_dir"
  temporary_dir=""
  trap - RETURN
}

certs_complete=true
for cert_file in ca.key ca.crt registry.key registry.crt; do
  [[ -s "$certs_dir/$cert_file" ]] || certs_complete=false
done

if [[ "$certs_complete" != true ]]; then
  for cert_file in ca.key ca.crt registry.key registry.crt; do
    [[ ! -e "$certs_dir/$cert_file" ]] || fail "Partial certificate set found. Preserve it or remove ops/registry/runtime/certs contents before regenerating."
  done

  openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes -subj "/CN=Talos Lab Registry CA" -keyout "$certs_dir/ca.key" -out "$certs_dir/ca.crt"
  create_registry_leaf_certificate
elif ! openssl x509 -in "$certs_dir/registry.crt" -noout -ext subjectAltName | grep -Fq "IP Address:${registry_bind_address}"; then
  printf 'Registry bind address changed; renewing the server certificate with the existing local CA.\n'
  create_registry_leaf_certificate
fi

chmod 600 "$certs_dir/ca.key" "$certs_dir/registry.key"
chmod 644 "$certs_dir/ca.crt" "$certs_dir/registry.crt"

if [[ ! -s "$credentials_file" ]]; then
  registry_password="$(openssl rand -hex 32)"
  cat > "$credentials_file" <<EOF
REGISTRY_USERNAME=talos-registry
REGISTRY_PASSWORD=$registry_password
EOF
fi

# The local credentials file contains generated shell-safe values.
source "$credentials_file"
[[ -n "$REGISTRY_USERNAME" && -n "$REGISTRY_PASSWORD" ]] || fail "Registry credentials file is incomplete."

temporary_htpasswd="$auth_dir/htpasswd.tmp"
printf '%s\n' "$REGISTRY_PASSWORD" | docker run --rm -i --entrypoint htpasswd httpd:2 -Bni "$REGISTRY_USERNAME" > "$temporary_htpasswd"
mv "$temporary_htpasswd" "$auth_dir/htpasswd"
chmod 600 "$credentials_file" "$auth_dir/htpasswd"

cat > "$runtime_dir/compose.env" <<EOF
REGISTRY_BIND_ADDRESS=${registry_bind_address}
REGISTRY_PORT=${registry_port}
EOF
chmod 600 "$runtime_dir/compose.env"

printf 'Registry TLS and authentication files are ready under %s.\n' "$runtime_dir"
printf 'Credentials are stored locally in %s (ignored by Git).\n' "$credentials_file"
printf 'Compose endpoint is %s:%s.\n' "$registry_bind_address" "$registry_port"
