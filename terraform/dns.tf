# Only this subdomain is delegated to Route 53, the parent zone stays in Cloudflare.

resource "aws_route53_zone" "okd" {
  name = var.base_domain

  # Makes the zone the first thing "terraform destroy" removes. While a cluster
  # exists the zone holds its records and cannot be deleted, so the destroy stops
  # here and the key that ./okd.sh down needs stays alive.
  depends_on = [
    aws_iam_access_key.installer,
    aws_iam_user_policy_attachment.installer,
  ]
}
