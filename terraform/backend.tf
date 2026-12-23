# State of the cheap, long-lived base for the cluster: DNS zone, boot image,
# installer user. The cluster itself is created and destroyed by
# openshift-install (../okd.sh) and never appears here.

terraform {
  # The state contains the installer's AWS key, so the bucket must stay private.
  backend "s3" {
    bucket       = "devopsing-tfstate-882386995952"
    key          = "okd-test-task/terraform.tfstate"
    region       = "eu-central-1"
    use_lockfile = true
    encrypt      = true
  }
}
