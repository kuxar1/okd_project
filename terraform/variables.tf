variable "region" {
  description = "AWS region for the boot image and the cluster"
  type        = string
  default     = "eu-central-1"
}

variable "base_domain" {
  description = "Subdomain delegated from Cloudflare to Route 53"
  type        = string
  default     = "okd.devopsing.dev"
}
