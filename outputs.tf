output "cluster_name" {
  description = "Kubernetes cluster name."
  value       = var.cluster_name
}

output "cluster_domain" {
  description = "Kubernetes cluster DNS domain."
  value       = var.cluster_domain
}

output "cluster_api_endpoint" {
  description = "Stable Kubernetes API endpoint configured in Talos."
  value       = local.api_endpoint
}

output "control_plane_nodes" {
  description = "Control-plane hostnames and private node addresses."
  value       = { for name in keys(var.control_planes) : name => local.ips[name] }
}

output "worker_nodes" {
  description = "Worker hostnames and private node addresses."
  value       = { for name in keys(var.workers) : name => local.ips[name] }
}

output "node_names" {
  description = "All configured Talos node hostnames."
  value       = sort(keys(local.nodes))
}

output "haproxy_enabled" {
  description = "Whether the local Docker-based HAProxy service is enabled."
  value       = var.haproxy_enabled
}

output "haproxy_bind_address" {
  description = "Host address used by the local HAProxy listener, or null when disabled."
  value       = var.haproxy_enabled ? var.haproxy_bind_address : null
}

output "haproxy_port" {
  description = "Local HAProxy Kubernetes API listener port."
  value       = var.haproxy_port
}

output "haproxy_balance_algorithm" {
  description = "Configured HAProxy backend balancing algorithm."
  value       = var.haproxy_balance_algorithm
}

output "haproxy_image" {
  description = "Configured HAProxy container image."
  value       = var.haproxy_image
}
