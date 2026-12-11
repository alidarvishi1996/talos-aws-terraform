# Talos Kubernetes on Floci with Terraform

This project provisions a Talos Kubernetes cluster through the AWS provider while running against **Floci**, a local AWS API simulator. Terraform uses AWS-style resources such as a VPC, subnet, AMI lookup, and EC2 instances. Floci implements the EC2 API used here and starts each simulated instance as a Docker container.

> **This is a local lab, not an AWS deployment.** The AWS provider endpoints are redirected to Floci, and the configured AWS credentials are dummy values. No AWS account or AWS resources are used. The simulated instances are Talos Linux containers, not virtual machines booted from a Talos ISO.

## Architecture

```mermaid
flowchart LR
  subgraph Host[Linux Docker host]
    TF[Terraform<br/>AWS provider + Talos provider]
    Compose[Docker Compose]
    Floci[Floci<br/>AWS API simulator :4567]
    Registry[Private OCI registry<br/>TLS + authentication :5000]
    HAProxy[Optional local HAProxy<br/>host-network container :6443]
    Docker[Docker Engine]
    TF -->|EC2 API: VPC, subnet, AMI, instances| Floci
    Compose --> Floci
    Floci -->|Docker socket<br/>create simulated EC2 instances| Docker
    TF -->|build Talos container image| Docker
    TF -->|prepare and push images| Registry
  end

  subgraph Lab[Simulated cluster network]
    CP1[Control-plane Talos container]
    CP2[Control-plane Talos container]
    CP3[Control-plane Talos container]
    W1[Worker Talos container]
    CP1 <-->|etcd| CP2
    CP2 <-->|etcd| CP3
    CP1 <-->|cluster networking| W1
  end

  Docker --> CP1
  Docker --> CP2
  Docker --> CP3
  Docker --> W1
  CP1 -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  CP2 -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  CP3 -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  W1 -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  Client[kubectl] -->|Kubernetes API| HAProxy
  TalosClient[talosctl] -->|Talos API| CP1
  HAProxy -->|TCP load balancing| CP1
  HAProxy -->|TCP load balancing| CP2
  HAProxy -->|TCP load balancing| CP3
```

Floci is exposed on `127.0.0.1:4567` by the included Compose file. It mounts the host Docker socket because Floci needs to create and manage containers for simulated EC2 instances. Treat this service as a trusted local development tool; access to the Docker socket is highly privileged.

## What this project provisions

- **Floci** provides the local EC2-compatible API. The AWS provider's EC2 and STS endpoints point to Floci, with placeholder credentials.
- **Terraform** creates a VPC, subnet, and one `aws_instance` per configured control plane and worker. `host_offset` determines each node's stable private IP within `network_cidr`.
- **Talos container image** is built from the configured upstream or local Registry base image and registered in the Floci AMI catalog. When the local mirror is private, Terraform authenticates the build through a short-lived Docker config instead of requiring a persistent `docker login` session.
- **Talos provider** generates machine configuration, applies it to each node, bootstraps etcd, checks cluster health, and retrieves kubeconfig.
- **Local OCI registry** stores the Talos and Kubernetes images needed by the nodes. Talos is configured with the mirror endpoint, its CA certificate, and registry credentials.
- **NTP** is explicitly configured on every Talos node from `ntp_servers`; usable time sync is needed for etcd.
- **Optional HAProxy** runs as a Docker container on the Linux host and balances Kubernetes API TCP connections across the control planes. It is local lab infrastructure, not an AWS load balancer.

## Dockerfile and container-based Talos

[`image/Dockerfile`](image/Dockerfile) is the adapter between a Talos release image and Floci's container-backed EC2 implementation. It accepts a `TALOS_IMAGE` build argument, uses that image as its base, sets `PLATFORM=container`, and declares the Talos runtime and state paths as volumes. Terraform builds it as `floci-talos:<talos_version>`.

This Dockerfile does **not** build an AWS AMI or boot a Talos ISO. It packages Talos for container execution, which is how Floci represents the simulated EC2 instance. CPU and memory are applied to the resulting Docker container with `docker update`. `system_disk_gib` describes the EC2 API volume size; it does not reserve that amount of Docker-host disk space.

## Requirements

- Linux with Docker Engine and the Docker Compose plugin
- Terraform `>= 1.9`
- `bash`, `jq`, `openssl`, Python 3, and `talosctl` matching the configured Talos version
- `kubectl` to access the resulting Kubernetes cluster
- A reachable NTP service. Internet-connected examples use `time.cloudflare.com` and need DNS plus outbound UDP/123; offline labs should use a reachable local NTP server IP.
- Docker Compose v2 and a Docker-host address reachable from the Talos containers if local HAProxy is enabled
- Network access to download Floci, Terraform providers, and any upstream images that are not already cached; after those artifacts are prepared, the cluster image pulls can use the local registry
- Host networking that lets the host, Floci containers, and Talos containers reach the configured node and registry addresses

## Quick start

Run commands from the repository root.

**Floci is a prerequisite. Start it before running any Terraform command** (`init`, `prepare`, `plan`, or `apply`). Terraform's AWS provider is configured to send its EC2 and STS requests to Floci; without the simulator running, Terraform cannot read or manage the simulated AWS resources.

1. Start Floci:

   ```bash
   docker compose -f talos-floci/compose.yaml up -d
   ```

2. Create your local settings from the tracked example and review the node/network values:

   ```bash
   cp terraform.tfvars.example terraform.tfvars
   ```

   `terraform.tfvars` controls the cluster name and versions, node maps, IP offsets, CPU, memory, disk, network ranges, Floci endpoint, and registry mirror. This local file is ignored by Git.

   The example uses `time.cloudflare.com`. If the Talos containers cannot resolve DNS or reach the Internet, set `ntp_servers` to the IP of an NTP server reachable from them before applying.

3. Create the local registry credentials, certificates, and storage:

   ```bash
   cp ops/registry/registry.env.example ops/registry/registry.env
   # Set REGISTRY_BIND_ADDRESS to a persistent host IP reachable by Floci and Talos; this host uses 172.17.0.1.
   bash ops/registry/bootstrap.sh
   docker compose --env-file ops/registry/runtime/compose.env -f ops/registry/compose.yaml up -d
   ```

4. Configure Docker on the host to trust the registry CA. See [Registry setup](ops/registry/README.md).
5. Initialize Terraform, prepare the required images, then review and apply the plan:

   ```bash
   ./terraform.sh init
   ./terraform.sh prepare
   ./terraform.sh plan
   ./terraform.sh apply
   ```

   Use `./terraform.sh` for Terraform commands so registry credentials from `ops/registry/runtime/credentials.env` are exported to the Talos provider. Do not put registry passwords in `terraform.tfvars`.

6. Access the cluster:

   ```bash
   kubectl --kubeconfig ./kubeconfig.yaml get nodes -o wide
   talosctl --talosconfig ./talosconfig.yaml --nodes 10.78.1.10 services
   ```

The Talos and Kubernetes config files are generated after a successful full apply and are ignored by Git. Terraform state also contains sensitive cluster material and registry credentials; keep it private and do not publish it.

## Configure the cluster

Edit your local `terraform.tfvars` (create it from `terraform.tfvars.example` if needed). The map key is the node hostname, and each `host_offset` is converted to an IP using `cidrhost(network_cidr, host_offset)`.

```hcl
workers = {
  worker01 = { host_offset = 11, instance_type = "t3.medium", vcpu = 2, memory_mib = 4096, system_disk_gib = 40 }
  worker02 = { host_offset = 12, instance_type = "t3.medium", vcpu = 2, memory_mib = 4096, system_disk_gib = 40 }
  worker03 = { host_offset = 13, instance_type = "t3.medium", vcpu = 2, memory_mib = 4096, system_disk_gib = 40 }
}
```

Add or remove entries in `control_planes` and `workers` to change the node set. Choose unique hostnames and offsets. Control-plane count must be odd for etcd quorum. For multiple control planes, either set `cluster_api_endpoint` to an externally managed reachable HTTPS load balancer, or enable local HAProxy as described below. Keep node, pod, service, registry, NTP, and host-listener networks reachable and non-overlapping.

Changes to node identity, AMI version, or IP may replace instances. Review every plan before applying. Drain workers before removing them from a live cluster. Replacing the only control plane can require restoring etcd or creating a new cluster.

## Verified HA lab topology

The current Floci test run completed with three Control Plane nodes and one Worker, all reported `Ready` by Kubernetes. The tested versions were Talos `v1.14.7` and Kubernetes `v1.37.0`; node addresses and versions come from the local Terraform settings and can differ in another environment.

| Node | Kubernetes role | Internal IP |
|---|---|---|
| `master01` | `control-plane` | `10.78.1.10` |
| `master02` | `control-plane` | `10.78.1.11` |
| `master03` | `control-plane` | `10.78.1.12` |
| `worker01` | Worker | `10.78.1.13` |

The Kubernetes API endpoint for this host is `https://172.17.0.1:6443`, provided by the local HAProxy container. The Registry uses `172.17.0.1:5000` on the same Docker host. These are host-specific Docker bridge addresses; use addresses that exist on and are reachable through your own Docker host. Verify the cluster with:

```bash
kubectl --kubeconfig ./kubeconfig.yaml get nodes -o wide
kubectl --kubeconfig ./kubeconfig.yaml get pods -A
```

All four nodes should show `Ready` after bootstrap and cluster health checks complete.

## Optional HA Kubernetes API endpoint

For a local HA lab, configure three or another odd number of control planes and enable HAProxy in `terraform.tfvars`. The tracked starting profile is [`terraform.tfvars.ha.example`](terraform.tfvars.ha.example); review every value and use it only when creating a fresh cluster or a deliberately separate Terraform state. Do not copy it over an active cluster's settings without reviewing the Terraform plan.

```hcl
cluster_api_endpoint       = null
schedule_on_control_planes = false
haproxy_enabled            = true
haproxy_bind_address       = "172.17.0.1"
haproxy_port               = 6443
haproxy_balance_algorithm  = "roundrobin"
haproxy_image              = "haproxy:3.2-alpine"
```

`haproxy_bind_address` must be an IPv4 address assigned to the Docker host and reachable from every Talos container. It does not have to be the registry address; using the same address is convenient only when it is actually reachable and TCP/6443 is free. The Terraform configuration sets the cluster API endpoint to `https://<haproxy_bind_address>:<haproxy_port>`, renders a backend for each control plane, validates the configuration, and starts the Compose service before applying Talos machine configurations. HAProxy uses host networking so no Ubuntu-specific package or Docker port mapping is involved. Ensure your host firewall permits TCP/6443 from the clients that need the API and that the Talos containers can route to the listener.

The service lifecycle is represented in Terraform state. When HAProxy settings change, Terraform regenerates and validates the config and restarts the service. When HAProxy is disabled or its Terraform resource is destroyed, the destroy provisioner stops its Compose project. Docker Engine, Compose v2, and the configured HAProxy image must be available on the Terraform host. Inspect or control it manually with:

```bash
bash scripts/haproxy.sh status
bash scripts/haproxy.sh logs
bash scripts/haproxy.sh check
bash scripts/haproxy.sh up
bash scripts/haproxy.sh down
```

Do not run `down` while the cluster is in use; the kubeconfig endpoint will stop responding. With HAProxy disabled, a single-control-plane cluster uses its node address by default, while a multi-control-plane cluster requires an external `cluster_api_endpoint`.

## Time synchronization and offline operation

Terraform patches `machine.time.servers` on every control-plane and worker using `ntp_servers`. The list is required and has no implicit local gateway default. With Internet access, `ntp_servers = ["time.cloudflare.com"]` works only if the containers can resolve DNS and reach NTP over UDP/123. Use your organization's public or private NTP service if that is the intended source.

For an offline lab, replace the DNS name with the IP address of a local NTP server reachable from every Talos container, for example:

```hcl
ntp_servers = ["192.168.150.20"]
```

Do not use the Docker host or registry address as an NTP server unless an NTP daemon is actually listening there and reachable over UDP/123. A hostname requires working DNS even when the registry and Terraform providers are cached.

The local Registry is an authenticated storage registry, not a pull-through proxy. Populate it with all required images before disconnecting. A truly fresh Terraform workspace also needs Terraform providers and Talos image/catalog artifacts prepared; local image caching does not make missing external API metadata available. Floci, the Docker daemon, the registry, NTP, and Talos nodes must remain mutually reachable for an offline cluster to operate.

## Image preparation and versions

`./terraform.sh prepare` gets the Kubernetes image list from the matching `talosctl`, checks the local registry first, then uses the Docker image cache or upstream registries for missing images and pushes them into the local registry. It also adds the Talos container image to `talos-floci/catalog.yaml` if that version is not listed. Floci reads the AMI catalog at startup, so restart Floci after adding a new catalog entry and before running `plan` or `apply` for that version.

The local registry is an authenticated registry, not a pull-through cache. The host Docker daemon must trust its CA to build or push images, and Talos receives the CA and credentials through its machine configuration. See [`ops/registry/README.md`](ops/registry/README.md).

## Destroy and stop services

Destroy only the resources tracked by this Terraform state:

```bash
./terraform.sh plan -destroy
./terraform.sh destroy
```

Floci, the local registry, registry image data, and generated certificates are managed separately from the Terraform state and are not removed by `terraform destroy`. HAProxy is different: when enabled, Terraform manages its Compose service and stops it when destroying that Terraform state. Stop the independent Floci and registry services when desired:

```bash
docker compose --env-file ops/registry/runtime/compose.env -f ops/registry/compose.yaml stop
docker compose -f talos-floci/compose.yaml stop
```

Do not delete `ops/registry/runtime` unless you intend to discard registry data and credentials. Floci may also create a volume-helper container to manage simulated EC2 block devices; its lifecycle belongs to Floci, not this Terraform state.

Terraform also does not remove the local `floci-talos:<version>` Docker image created by the `terraform_data.image` build provisioner. Remove it manually with `docker image rm floci-talos:<version>` only after no Floci instance uses that image.

## Troubleshooting

- **`127.0.0.1:4567: connection refused`**: start or restart Floci with the Compose command above, then retry Terraform.
- **`no basic auth credentials` while a Talos node pulls from the mirror**: make sure the registry is running and use `./terraform.sh apply`. The wrapper loads the ignored credentials file and Terraform applies them to the Talos registry configuration.
- **`x509` certificate errors**: verify that `registry_ca_file` points to the registry CA and that the host Docker daemon trusts the same CA.
- **Nodes time out while pulling images**: check that Talos can route to `registry_mirror_endpoint`, and run `./terraform.sh prepare` to populate missing image paths. This registry does not proxy upstream requests.
- **etcd remains in `Preparing` or bootstrap/health checks wait**: inspect `ntp_servers`, node DNS, and reachability to the configured NTP service over UDP/123. etcd needs synchronized time.
- **The API endpoint times out with HAProxy enabled**: check `bash scripts/haproxy.sh status` and `logs`, verify `haproxy_bind_address` is assigned to the Docker host and reachable from the Talos containers, confirm TCP/6443 is allowed and unused, and check that all control-plane backends are healthy.
- **`discovery.talos.dev` timeouts in Talos logs**: the nodes cannot reach Talos's external discovery service. This is separate from the local Floci API and registry; allow outbound connectivity if you need that discovery service.

## Repository map

| Path | Purpose |
|---|---|
| `main.tf`, `cluster.tf`, `variables.tf` | AWS-simulated infrastructure, Talos cluster configuration, and inputs |
| `terraform.tfvars.example`, `terraform.tfvars.ha.example` | Shareable single-control-plane and local HA settings examples |
| `terraform.tfvars` | Local-only cluster settings; ignored by Git |
| `image/Dockerfile` | Builds the container-mode Talos image used by Floci |
| `talos-floci/` | Floci Compose service and Talos AMI catalog |
| `ops/registry/` | Authenticated local OCI registry, bootstrap, and setup guide |
| `scripts/prepare-images.sh` | Prepares Talos and Kubernetes images in the local registry and updates the catalog |
| `scripts/build-talos-image.sh` | Builds the Floci Talos image and uses temporary Registry authentication when needed |
| `terraform.sh` | Terraform wrapper that loads local registry credentials |
| `ops/haproxy/` and `scripts/haproxy.sh` | Optional host-network Docker Compose HAProxy service and lifecycle helper |

## Before publishing

Review the staged file list before pushing. Never publish Terraform state, plan files, `kubeconfig.yaml`, `talosconfig.yaml`, local `*.tfvars`, AWS credentials, private keys, registry credentials, or registry runtime data. The `.gitignore` excludes these local artifacts while keeping `terraform.tfvars.example` and `.terraform.lock.hcl` publishable. Keep any remote Terraform state backend private and encrypted.
