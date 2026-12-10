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
    Docker[Docker Engine]
    TF -->|EC2 API: VPC, subnet, AMI, instances| Floci
    Compose --> Floci
    Floci -->|Docker socket<br/>create simulated EC2 instances| Docker
    TF -->|build Talos container image| Docker
    TF -->|prepare and push images| Registry
  end

  subgraph Lab[Simulated cluster network]
    CP[Control-plane Talos container]
    W1[Worker Talos container]
    W2[Worker Talos container]
    CP <-->|Talos API / etcd| W1
    CP <-->|Talos API / etcd| W2
  end

  Docker --> CP
  Docker --> W1
  Docker --> W2
  CP -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  W1 -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  W2 -->|Kubernetes image pulls<br/>with registry credentials and CA| Registry
  Client[kubectl / talosctl] -->|Kubernetes and Talos APIs| CP
```

Floci is exposed on `127.0.0.1:4567` by the included Compose file. It mounts the host Docker socket because Floci needs to create and manage containers for simulated EC2 instances. Treat this service as a trusted local development tool; access to the Docker socket is highly privileged.

## What this project provisions

- **Floci** provides the local EC2-compatible API. The AWS provider's EC2 and STS endpoints point to Floci, with placeholder credentials.
- **Terraform** creates a VPC, subnet, and one `aws_instance` per configured control plane and worker. `host_offset` determines each node's stable private IP within `network_cidr`.
- **Talos container image** is built from the upstream Talos container image and registered in the Floci AMI catalog. Floci uses that catalog entry to launch the instance as a Docker container.
- **Talos provider** generates machine configuration, applies it to each node, bootstraps etcd, checks cluster health, and retrieves kubeconfig.
- **Local OCI registry** stores the Talos and Kubernetes images needed by the nodes. Talos is configured with the mirror endpoint, its CA certificate, and registry credentials.

## Dockerfile and container-based Talos

[`image/Dockerfile`](image/Dockerfile) is the adapter between a Talos release image and Floci's container-backed EC2 implementation. It accepts a `TALOS_IMAGE` build argument, uses that image as its base, sets `PLATFORM=container`, and declares the Talos runtime and state paths as volumes. Terraform builds it as `floci-talos:<talos_version>`.

This Dockerfile does **not** build an AWS AMI or boot a Talos ISO. It packages Talos for container execution, which is how Floci represents the simulated EC2 instance. CPU and memory are applied to the resulting Docker container with `docker update`. `system_disk_gib` describes the EC2 API volume size; it does not reserve that amount of Docker-host disk space.

## Requirements

- Linux with Docker Engine and the Docker Compose plugin
- Terraform `>= 1.9`
- `bash`, `jq`, `openssl`, and `talosctl` matching the configured Talos version
- `kubectl` to access the resulting Kubernetes cluster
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

3. Create the local registry credentials, certificates, and storage:

   ```bash
   cp ops/registry/registry.env.example ops/registry/registry.env
   # Edit REGISTRY_BIND_ADDRESS if 192.168.150.1 is not reachable by the containers.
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

Add or remove entries in `control_planes` and `workers` to change the node set. Choose unique hostnames and offsets. Control-plane count must be odd for etcd quorum. For multiple control planes, configure a reachable HTTPS `cluster_api_endpoint` backed by a load balancer; this project does not create that load balancer. Keep node, pod, service, and registry networks reachable and non-overlapping.

Changes to node identity, AMI version, or IP may replace instances. Review every plan before applying. Drain workers before removing them from a live cluster. Replacing the only control plane can require restoring etcd or creating a new cluster.

## Image preparation and versions

`./terraform.sh prepare` gets the Kubernetes image list from the matching `talosctl`, checks the local registry first, then uses the Docker image cache or upstream registries for missing images and pushes them into the local registry. It also adds the Talos container image to `talos-floci/catalog.yaml` if that version is not listed. Floci reads the AMI catalog at startup, so restart Floci after adding a new catalog entry and before running `plan` or `apply` for that version.

The local registry is an authenticated registry, not a pull-through cache. The host Docker daemon must trust its CA to build or push images, and Talos receives the CA and credentials through its machine configuration. See [`ops/registry/README.md`](ops/registry/README.md).

## Destroy and stop services

Destroy only the resources tracked by this Terraform state:

```bash
./terraform.sh plan -destroy
./terraform.sh destroy
```

Floci, the local registry, registry image data, and generated certificates are managed separately from the Terraform state and are not removed by `terraform destroy`. Stop them when desired:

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
- **`discovery.talos.dev` timeouts in Talos logs**: the nodes cannot reach Talos's external discovery service. This is separate from the local Floci API and registry; allow outbound connectivity if you need that discovery service.

## Repository map

| Path | Purpose |
|---|---|
| `main.tf`, `cluster.tf`, `variables.tf` | AWS-simulated infrastructure, Talos cluster configuration, and inputs |
| `terraform.tfvars.example` | Shareable starting point for local Terraform settings |
| `terraform.tfvars` | Local-only cluster settings; ignored by Git |
| `image/Dockerfile` | Builds the container-mode Talos image used by Floci |
| `talos-floci/` | Floci Compose service and Talos AMI catalog |
| `ops/registry/` | Authenticated local OCI registry, bootstrap, and setup guide |
| `scripts/prepare-images.sh` | Prepares Talos and Kubernetes images in the local registry and updates the catalog |
| `terraform.sh` | Terraform wrapper that loads local registry credentials |

## Before publishing

Review the staged file list before pushing. Never publish Terraform state, plan files, `kubeconfig.yaml`, `talosconfig.yaml`, local `*.tfvars`, AWS credentials, private keys, registry credentials, or registry runtime data. The `.gitignore` excludes these local artifacts while keeping `terraform.tfvars.example` and `.terraform.lock.hcl` publishable. Keep any remote Terraform state backend private and encrypted.
