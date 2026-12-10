variable "cluster_name" {
  type = string
}

variable "cluster_domain" {
  type = string
}

variable "cluster_api_endpoint" {
  type    = string
  default = null
  validation {
    condition     = var.cluster_api_endpoint == null ? length(var.control_planes) == 1 : can(regex("^https://[^/ ]+(:[0-9]+)?$", var.cluster_api_endpoint))
    error_message = "Provide a reachable HTTPS API endpoint for multiple control planes."
  }
}

variable "schedule_on_control_planes" {
  type = bool
}

variable "pod_subnets" {
  type = list(string)
  validation {
    condition     = length(var.pod_subnets) > 0 && alltrue([for cidr in var.pod_subnets : can(cidrhost(cidr, 0))])
    error_message = "Supply valid Kubernetes Pod CIDRs."
  }
}

variable "service_subnets" {
  type = list(string)
  validation {
    condition     = length(var.service_subnets) == length(var.pod_subnets) && alltrue([for cidr in var.service_subnets : can(cidrhost(cidr, 0))])
    error_message = "Supply valid Service CIDRs matching the number of Pod CIDRs."
  }
}

variable "talos_version" {
  type = string
  validation {
    condition     = can(regex("^v[0-9]+[.][0-9]+[.][0-9]+$", var.talos_version))
    error_message = "Use a Talos release tag such as v1.14.7."
  }
}

variable "kubernetes_version" {
  type = string
}

variable "floci_endpoint" {
  type = string
  validation {
    condition     = can(regex("^https?://[^/ ]+/?$", var.floci_endpoint))
    error_message = "Use the full HTTP(S) URL of the Floci service."
  }
}

variable "region" {
  type = string
}

variable "availability_zone" {
  type = string
  validation {
    condition     = startswith(var.availability_zone, var.region)
    error_message = "Select an availability zone in the configured region."
  }
}

variable "network_cidr" {
  type = string
  validation {
    condition     = can(cidrnetmask(var.network_cidr)) && try(tonumber(split("/", var.network_cidr)[1]) >= 16 && tonumber(split("/", var.network_cidr)[1]) <= 28 && split("/", var.network_cidr)[0] == cidrhost(var.network_cidr, 0), false)
    error_message = "Use an aligned IPv4 VPC CIDR between /16 and /28."
  }
}

variable "bootstrap_control_plane" {
  type = string
  validation {
    condition     = contains(keys(var.control_planes), var.bootstrap_control_plane)
    error_message = "The bootstrap name must be a key in control_planes."
  }
}

variable "control_planes" {
  type = map(object({ host_offset = number, instance_type = string, vcpu = number, memory_mib = number, system_disk_gib = number }))
  validation {
    condition     = length(var.control_planes) % 2 == 1
    error_message = "Choose an odd number of control planes."
  }
}

variable "workers" {
  type    = map(object({ host_offset = number, instance_type = string, vcpu = number, memory_mib = number, system_disk_gib = number }))
  default = {}
}

variable "registry_mirror_enabled" {
  type = bool
  validation {
    condition     = !var.registry_mirror_enabled || (length(var.registry_mirror_sources) > 0 && can(regex("^[A-Za-z0-9.-]+(:[0-9]+)?$", var.registry_mirror_endpoint)))
    error_message = "An enabled mirror needs a registry host[:port] and at least one source."
  }
}

variable "registry_mirror_endpoint" {
  type    = string
  default = null
}

variable "registry_mirror_sources" {
  type    = set(string)
  default = []
}

variable "registry_ca_file" {
  type    = string
  default = null
}

variable "registry_username" {
  type      = string
  default   = null
  sensitive = true
  validation {
    condition     = (var.registry_username == null) == (var.registry_password == null)
    error_message = "Supply both registry credentials or neither."
  }
}

variable "registry_password" {
  type      = string
  default   = null
  sensitive = true
}
