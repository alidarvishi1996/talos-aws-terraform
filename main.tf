terraform {
  required_version = ">= 1.9"
  required_providers {
    aws   = { source = "hashicorp/aws", version = "~> 6.0" }
    talos = { source = "siderolabs/talos", version = "= 0.12.0" }
  }
}

provider "aws" {
  region                      = var.region
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
  endpoints {
    ec2 = var.floci_endpoint
    sts = var.floci_endpoint
  }
  default_tags {
    tags = { Cluster = var.cluster_name }
  }
}

locals {
  nodes      = merge(var.control_planes, var.workers)
  ips        = { for name, node in local.nodes : name => cidrhost(var.network_cidr, node.host_offset) }
  base_image = "${var.registry_mirror_enabled ? var.registry_mirror_endpoint : "ghcr.io"}/siderolabs/talos:${var.talos_version}"
  haproxy_config = var.haproxy_enabled ? templatefile("${path.module}/ops/haproxy/haproxy.cfg.tftpl", {
    bind_address      = var.haproxy_bind_address
    bind_port         = var.haproxy_port
    balance_algorithm = var.haproxy_balance_algorithm
    control_planes = [
      for name in sort(keys(var.control_planes)) : {
        name = name
        ip   = local.ips[name]
      }
    ]
  }) : ""
}

resource "aws_vpc" "cluster" {
  cidr_block = var.network_cidr
  tags       = { Name = var.cluster_name }

  lifecycle {
    precondition {
      condition     = length(setintersection(keys(var.control_planes), keys(var.workers))) == 0 && length(distinct(values(local.ips))) == length(local.nodes)
      error_message = "Use unique names and addresses across control planes and workers."
    }
    precondition {
      condition = alltrue([for name, node in local.nodes :
        can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", name)) &&
        node.host_offset >= 4 && floor(node.host_offset) == node.host_offset &&
        node.host_offset < pow(2, 32 - tonumber(split("/", var.network_cidr)[1])) - 1 &&
        node.vcpu >= 0.01 && node.memory_mib >= 6 && floor(node.memory_mib) == node.memory_mib &&
        node.system_disk_gib >= 1 && floor(node.system_disk_gib) == node.system_disk_gib
      ])
      error_message = "Check node hostnames, usable subnet offsets, CPU, whole MiB of RAM and whole GiB of disk."
    }
  }
}

resource "aws_subnet" "nodes" {
  vpc_id            = aws_vpc.cluster.id
  cidr_block        = var.network_cidr
  availability_zone = var.availability_zone
  tags              = { Name = var.cluster_name }
}

data "aws_ami" "talos" {
  filter {
    name   = "name"
    values = ["talos-container-${var.talos_version}"]
  }
}

resource "terraform_data" "image" {
  triggers_replace = [
    local.base_image,
    filesha256("${path.module}/image/Dockerfile"),
    filesha256("${path.module}/scripts/build-talos-image.sh"),
  ]

  provisioner "local-exec" {
    environment = {
      BASE_IMAGE              = local.base_image
      NODE_IMAGE              = "floci-talos:${var.talos_version}"
      REGISTRY_MIRROR_ENABLED = tostring(var.registry_mirror_enabled)
      REGISTRY_ENDPOINT       = var.registry_mirror_endpoint == null ? "" : var.registry_mirror_endpoint
    }
    command = "bash scripts/build-talos-image.sh"
  }
}

resource "aws_instance" "node" {
  for_each      = local.nodes
  ami           = data.aws_ami.talos.id
  instance_type = each.value.instance_type
  subnet_id     = aws_subnet.nodes.id
  private_ip    = local.ips[each.key]
  tags          = { Name = each.key }
  root_block_device {
    volume_size           = each.value.system_disk_gib
    delete_on_termination = true
  }
  depends_on = [terraform_data.image]
}

resource "terraform_data" "limits" {
  for_each         = local.nodes
  triggers_replace = [aws_instance.node[each.key].id, each.value.vcpu, each.value.memory_mib, each.value.instance_type]
  provisioner "local-exec" {
    environment = {
      INSTANCE_ID = aws_instance.node[each.key].id
      CPUS        = tostring(each.value.vcpu)
      RAM         = "${each.value.memory_mib}m"
      SWAP_LIMIT  = "${2 * each.value.memory_mib}m"
    }
    command = <<-SH
      set -eu
      guest=$(docker ps -q --filter "name=$INSTANCE_ID$")
      test -n "$guest"
      docker update --cpus "$CPUS" --memory "$RAM" --memory-swap "$SWAP_LIMIT" "$guest"
    SH
  }
}

resource "terraform_data" "haproxy" {
  count = var.haproxy_enabled ? 1 : 0

  input = {
    project_root = path.module
    image        = var.haproxy_image
  }

  triggers_replace = [sha256(jsonencode({ config = local.haproxy_config, image = var.haproxy_image }))]

  provisioner "local-exec" {
    command = "bash \"${path.module}/scripts/haproxy.sh\" provision"

    environment = {
      HAPROXY_CONFIG_B64 = base64encode(local.haproxy_config)
      HAPROXY_IMAGE      = var.haproxy_image
      HAPROXY_PROJECT    = "talos-aws-kubernetes-api"
    }
  }

  provisioner "local-exec" {
    when    = destroy
    command = "bash \"${self.input.project_root}/scripts/haproxy.sh\" down"

    environment = {
      HAPROXY_IMAGE   = self.input.image
      HAPROXY_PROJECT = "talos-aws-kubernetes-api"
    }
  }

  depends_on = [terraform_data.limits]
}

output "node_ips" {
  value = { for name, node in aws_instance.node : name => node.private_ip }
}
