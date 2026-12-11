variable "cluster_name" {
  type = string
}

variable "cluster_domain" {
  type = string
}

variable "cluster_api_endpoint" {
  description = "Externally managed Kubernetes API endpoint. Required for multiple control planes unless local HAProxy is enabled."
  type        = string
  default     = null
  validation {
    condition = var.haproxy_enabled ? (
      var.cluster_api_endpoint == null && length(var.control_planes) >= 3 && var.haproxy_bind_address != null
      ) : (
      (length(var.control_planes) == 1 || var.cluster_api_endpoint != null) &&
      (var.cluster_api_endpoint == null || can(regex("^https://[^/ ]+(:[0-9]+)?$", var.cluster_api_endpoint)))
    )
    error_message = "Use one control plane, an odd number of control planes with an external HTTPS endpoint, or enable local HAProxy with at least three control planes and a reachable bind address."
  }
}

variable "schedule_on_control_planes" {
  type = bool
}

variable "haproxy_enabled" {
  description = "Run a local Docker-based HAProxy TCP load balancer for the Kubernetes API."
  type        = bool
  default     = false
}

variable "haproxy_bind_address" {
  description = "Host IPv4 address reachable by all Floci/Talos containers where local HAProxy listens. Required when haproxy_enabled is true."
  type        = string
  default     = null

  validation {
    condition     = var.haproxy_bind_address == null || try(cidrhost("${var.haproxy_bind_address}/32", 0), "") != ""
    error_message = "haproxy_bind_address must be null or a valid IPv4 address configured on the Docker host."
  }
}

variable "haproxy_port" {
  description = "TCP port for the Kubernetes API listener on the Docker host."
  type        = number
  default     = 6443

  validation {
    condition     = var.haproxy_port >= 1 && var.haproxy_port <= 65535 && floor(var.haproxy_port) == var.haproxy_port
    error_message = "haproxy_port must be a whole number between 1 and 65535."
  }
}

variable "haproxy_balance_algorithm" {
  description = "HAProxy TCP backend balancing strategy for API connections."
  type        = string
  default     = "roundrobin"

  validation {
    condition     = contains(["roundrobin", "leastconn", "source"], var.haproxy_balance_algorithm)
    error_message = "haproxy_balance_algorithm must be roundrobin, leastconn, or source."
  }
}

variable "haproxy_image" {
  description = "HAProxy container image used on the Docker host."
  type        = string
  default     = "haproxy:3.2-alpine"

  validation {
    condition     = trimspace(var.haproxy_image) != ""
    error_message = "haproxy_image must be a non-empty image reference."
  }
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

variable "ntp_servers" {
  description = "Reachable NTP server IP addresses or DNS names configured on all Talos nodes. DNS names require functioning DNS."
  type        = list(string)

  validation {
    condition     = length(var.ntp_servers) > 0 && alltrue([for server in var.ntp_servers : trimspace(server) != ""])
    error_message = "ntp_servers must contain at least one reachable NTP server."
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
