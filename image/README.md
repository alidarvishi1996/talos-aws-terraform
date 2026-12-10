# Talos Container Image

[`Dockerfile`](Dockerfile) builds the container-mode Talos image that Floci uses to represent a simulated EC2 instance. It is not an AWS machine image, and it does not boot a Talos ISO.

The build takes `TALOS_IMAGE` as its base image, sets `PLATFORM=container`, and declares the Talos runtime, state, and filesystem paths as Docker volumes. Terraform builds the result as `floci-talos:<talos_version>`. The image is then referenced by the matching entry in [`../talos-floci/catalog.yaml`](../talos-floci/catalog.yaml), where Floci can use it when an `aws_instance` is launched.

The image is built by Terraform's `terraform_data.image` resource. Its base image comes from the configured local registry mirror when enabled, or from `ghcr.io` otherwise. The Docker host must be able to access that image. For a new Talos version, run `./terraform.sh prepare`, restart Floci so it reloads the updated AMI catalog, and then run `./terraform.sh plan` and `./terraform.sh apply`.

CPU and memory limits are applied to the running Docker container by Terraform. The simulated EC2 root-volume size is metadata for Floci's block-device handling; it does not set a Docker storage quota.
