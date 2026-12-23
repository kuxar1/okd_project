output "cloudflare_ns_records" {
  description = "Create one NS record per value for the subdomain in Cloudflare"
  value       = aws_route53_zone.okd.name_servers
}

# The rest is read by okd.sh: every name becomes an upper-case environment variable.

output "base_domain" {
  value = var.base_domain
}

output "region" {
  value = var.region
}

output "ami_id" {
  value = aws_ami.fcos.id
}

output "aws_access_key_id" {
  value     = aws_iam_access_key.installer.id
  sensitive = true
}

output "aws_secret_access_key" {
  value     = aws_iam_access_key.installer.secret
  sensitive = true
}
