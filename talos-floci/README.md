# Floci AWS Simulator

This directory defines the Floci service used by the Terraform project to simulate the AWS EC2 API locally. It does not connect to AWS. Terraform's AWS provider sends EC2 and STS API requests to `http://127.0.0.1:4567`; Floci responds using its local state and Docker Engine to represent EC2 instances as containers.

## Compose service

Start Floci from the repository root:

```bash
docker compose -f talos-floci/compose.yaml up -d
```

The Compose file pins `floci/floci:2.5.0`, publishes container port `4566` on host loopback port `4567`, and mounts:

- `/var/run/docker.sock` so Floci can create and manage simulated EC2 containers and volume helpers.
- `catalog.yaml` read-only as the EC2 AMI catalog.
- A named Docker volume at `/app/data` for persistent Floci data.

The Docker socket grants broad control over the host Docker daemon. Run this simulator only in a trusted local environment. The loopback port binding keeps the Floci API unavailable to other machines by default.

## Talos image catalog

`catalog.yaml` maps a simulated AMI ID and name such as `talos-container-v1.14.7` to the Docker image `floci-talos:v1.14.7`. The root Terraform configuration looks up the AMI by its name. `./terraform.sh prepare` adds a catalog entry for a new Talos version; the `terraform_data.image` resource builds the Docker image during `apply`.

Floci loads the AMI catalog at startup. Restart the service after `prepare` adds a new catalog entry and before running Terraform for that version:

```bash
docker compose -f talos-floci/compose.yaml restart
```

The image referenced by `dockerImage` must exist in the same Docker daemon visible to Floci. See [`../image/README.md`](../image/README.md) for what the Talos Dockerfile does.

## Networking and state

Set `floci_endpoint` in `terraform.tfvars` to the host address and port reachable by the Terraform process. The default `http://127.0.0.1:4567` works when Terraform runs on the Docker host. It does not work from a separate container or remote machine without changing the bind and endpoint configuration.

The VPC and subnet are simulated API resources. Node IPs are assigned from the configured CIDR and `host_offset`; they are not public AWS addresses. The host, Floci, Talos containers, and registry must have working routes to the configured addresses for Talos API calls and image pulls.

The Floci named volume is independent of Terraform state. `terraform destroy` removes resources from the simulated account but does not stop Floci or delete its persistent application data. Stop Floci with:

```bash
docker compose -f talos-floci/compose.yaml stop
```

Floci may create an EC2 volume-helper container to manage block-device data. This helper belongs to Floci's implementation and lifecycle, not to the Terraform configuration.
