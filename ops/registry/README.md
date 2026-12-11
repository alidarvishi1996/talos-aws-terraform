# Local OCI Registry

This project runs its own authenticated OCI registry for Talos and Kubernetes images. Talos nodes use it as a registry mirror, while the host Docker daemon uses it as the source for the Talos container image and as the destination for prepared Kubernetes images. This is a regular registry with persistent local storage; it is **not** a pull-through proxy.

## Start the registry

Run these commands from the repository root:

```bash
cp ops/registry/registry.env.example ops/registry/registry.env
# Edit REGISTRY_BIND_ADDRESS if the example address is not reachable by the host and containers.
bash ops/registry/bootstrap.sh
docker compose --env-file ops/registry/runtime/compose.env \
  -f ops/registry/compose.yaml up -d
```

`REGISTRY_BIND_ADDRESS` must be an IPv4 address configured on the Docker host and reachable from Floci/Talos containers. This lab uses `172.17.0.1`, the Docker host's default bridge address; confirm the address exists and is reachable before using it. Avoid using a Floci VPC bridge address because Terraform destroy/recreate can remove that interface. `REGISTRY_PORT` defaults to `5000`. Set the same `host:port` in `terraform.tfvars` as `registry_mirror_endpoint`.

The Registry uses Docker host networking and binds directly to `REGISTRY_BIND_ADDRESS:REGISTRY_PORT`. This avoids the Docker published-port path, which can fail for requests originating on the host or in BuildKit when targeting the host's own bridge address. The Registry remains protected by TLS and authentication. Its image content is stored in the bind-mounted `runtime/data` directory; recreating the container does not delete that data.

The bootstrap script creates a local CA, a server certificate, a random registry password, an `htpasswd` entry, and the Compose environment file. It reuses existing runtime files. Generated certificates, credentials, registry data, and compose settings live under `ops/registry/runtime/`, which is ignored by Git. Back up this directory securely if the registry contents need to survive a host rebuild. If `REGISTRY_BIND_ADDRESS` changes, bootstrap renews only the server certificate using the existing CA. The CA, credentials, and image data are preserved.

## Trust the CA on the Docker host

Docker needs to trust the local registry certificate when `prepare-images.sh` pulls from or pushes to the registry. Install the generated CA for the configured registry address, then restart Docker if your distribution requires it:

```bash
registry="$(sed -n 's/^REGISTRY_BIND_ADDRESS=//p' ops/registry/registry.env):$(sed -n 's/^REGISTRY_PORT=//p' ops/registry/registry.env)"
sudo install -d -m 0755 "/etc/docker/certs.d/$registry"
sudo install -m 0644 ops/registry/runtime/certs/ca.crt \
  "/etc/docker/certs.d/$registry/ca.crt"
```

The CA certificate is also embedded in the Talos machine configuration when `registry_ca_file` is set. The Terraform Talos image build authenticates to the private base-image registry using a short-lived Docker config under the system temporary directory; credentials are not written to the user's persistent Docker config. Do not copy the CA private key (`ca.key`) to clients.

## Terraform and authentication

The example settings in `terraform.tfvars` are:

```hcl
registry_mirror_enabled  = true
registry_mirror_endpoint = "172.17.0.1:5000"
registry_mirror_sources  = ["factory.talos.dev", "ghcr.io", "registry.k8s.io", "docker.io", "quay.io"]
registry_ca_file         = "ops/registry/runtime/certs/ca.crt"
```

`./terraform.sh` loads `REGISTRY_USERNAME` and `REGISTRY_PASSWORD` from `ops/registry/runtime/credentials.env` and exports them to Terraform as sensitive variables. Use this wrapper for `prepare`, `plan`, and `apply`; calling `terraform` directly does not load the local credentials. The Talos provider places the credentials in the registry configuration sent to each node. Do not put passwords in `terraform.tfvars`, commit `credentials.env`, or paste secrets into logs.

To use a different credential file, set `REGISTRY_ENV_FILE` when invoking the wrapper. Alternatively, set both `TF_VAR_registry_username` and `TF_VAR_registry_password` in the environment. The registry endpoint, credentials, and CA must all describe the same running registry.

## Prepare image contents

After initializing Terraform and installing a `talosctl` version that matches `talos_version`, run:

```bash
./terraform.sh init
./terraform.sh prepare
```

The preparation script obtains the Kubernetes image list from `talosctl`, checks the local registry, and copies missing images from the local Docker cache or upstream registries. It pushes the images into the registry paths expected by the Talos mirror configuration. Upstream network access is needed only for images that are absent from both the registry and local Docker cache. The cluster's mirror requests use the local registry endpoint and do not automatically fall back to upstream because `skipFallback` is enabled.

## Stop and retain data

Stop the service without removing registry contents:

```bash
docker compose --env-file ops/registry/runtime/compose.env \
  -f ops/registry/compose.yaml stop
```

`terraform destroy` does not manage or remove this registry. Avoid deleting `ops/registry/runtime/` or using destructive volume cleanup commands unless you intend to delete the stored images, credentials, and generated certificates.
