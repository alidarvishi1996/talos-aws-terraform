locals {
  endpoint          = local.ips[var.bootstrap_control_plane]
  api_endpoint      = var.haproxy_enabled ? "https://${var.haproxy_bind_address}:${var.haproxy_port}" : coalesce(var.cluster_api_endpoint, "https://${local.endpoint}:6443")
  control_plane_ips = [for name in keys(var.control_planes) : local.ips[name]]
  time_sync_patch   = yamlencode({ machine = { time = { servers = var.ntp_servers } } })
  mirror_patches = var.registry_mirror_enabled ? [yamlencode({
    machine = { registries = {
      mirrors = { for source in var.registry_mirror_sources : source => {
        endpoints = ["https://${var.registry_mirror_endpoint}"], skipFallback = true
      } }
      config = { (var.registry_mirror_endpoint) = merge(
        var.registry_ca_file == null ? {} : { tls = { ca = filebase64(var.registry_ca_file) } },
        var.registry_username == null ? {} : { auth = { username = var.registry_username, password = var.registry_password } }
      ) }
    } }
  })] : []
}

resource "talos_machine_secrets" "cluster" {
  talos_version = var.talos_version
}

data "talos_machine_configuration" "node" {
  for_each           = local.nodes
  cluster_name       = var.cluster_name
  cluster_endpoint   = local.api_endpoint
  machine_type       = contains(keys(var.control_planes), each.key) ? "controlplane" : "worker"
  machine_secrets    = talos_machine_secrets.cluster.machine_secrets
  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version

  config_patches = concat([
    yamlencode({ apiVersion = "v1alpha1", kind = "KubeNodeConfig", nodeIP = { validSubnets = [aws_subnet.nodes.cidr_block] } }),
    yamlencode({ apiVersion = "v1alpha1", kind = "HostnameConfig", "$patch" = "delete" }),
    yamlencode({ apiVersion = "v1alpha1", kind = "HostnameConfig", hostname = each.key }),
    yamlencode({
      apiVersion     = "v1alpha1"
      kind           = "KubeNetworkConfig"
      dnsDomain      = var.cluster_domain
      podSubnets     = var.pod_subnets
      serviceSubnets = var.service_subnets
    }),
    local.time_sync_patch
    ], local.mirror_patches, contains(keys(var.control_planes), each.key) ? [
    yamlencode({ cluster = { etcd = { advertisedSubnets = [aws_subnet.nodes.cidr_block] } } }),
    ] : [], contains(keys(var.control_planes), each.key) && var.schedule_on_control_planes ? [
    yamlencode({ apiVersion = "v1alpha1", kind = "KubeNodeConfig", taints = { "node-role.kubernetes.io/control-plane" = { "$patch" = "delete" } } })
  ] : [])
}

resource "talos_machine_configuration_apply" "node" {
  for_each                    = local.nodes
  client_configuration        = talos_machine_secrets.cluster.client_configuration
  machine_configuration_input = data.talos_machine_configuration.node[each.key].machine_configuration
  node                        = aws_instance.node[each.key].private_ip
  depends_on                  = [terraform_data.limits, terraform_data.haproxy]
  lifecycle {
    replace_triggered_by = [aws_instance.node[each.key].id]
  }
}

resource "talos_machine_bootstrap" "cluster" {
  node                 = local.endpoint
  client_configuration = talos_machine_secrets.cluster.client_configuration
  depends_on           = [talos_machine_configuration_apply.node]

}

data "talos_cluster_health" "cluster" {
  client_configuration = talos_machine_secrets.cluster.client_configuration
  endpoints            = local.control_plane_ips
  control_plane_nodes  = local.control_plane_ips
  worker_nodes         = [for name in keys(var.workers) : local.ips[name]]
  depends_on           = [talos_machine_bootstrap.cluster, talos_machine_configuration_apply.node]
  timeouts             = { read = "10m" }
}

resource "talos_cluster_kubeconfig" "cluster" {
  node                 = local.endpoint
  client_configuration = talos_machine_secrets.cluster.client_configuration
  depends_on           = [talos_machine_bootstrap.cluster]
}

data "talos_client_configuration" "cluster" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.cluster.client_configuration
  endpoints            = local.control_plane_ips
  nodes                = values(local.ips)
}

output "talosconfig" {
  sensitive = true
  value     = data.talos_client_configuration.cluster.talos_config
}

output "kubeconfig" {
  sensitive = true
  value     = talos_cluster_kubeconfig.cluster.kubeconfig_raw
}
