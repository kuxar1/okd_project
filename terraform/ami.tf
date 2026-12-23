# Fedora deletes cloud images after 24 months, so the AMIs built into this
# installer are gone. The disk they were made from is still published:
# "./okd.sh download" fetches it and this file turns it into our own AMI.

resource "aws_s3_bucket" "import" {
  bucket_prefix = "okd-fcos-import-"
  force_destroy = true
}

resource "aws_s3_object" "fcos" {
  bucket = aws_s3_bucket.import.id
  key    = "fcos.vmdk"
  source = "${path.module}/../build/fcos.vmdk"
}

# Permissions from https://docs.aws.amazon.com/vm-import/latest/userguide/required-permissions.html
resource "aws_iam_role" "vmimport" {
  name = "okd-vmimport"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vmie.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "sts:ExternalId" = "vmimport" } }
    }]
  })
}

resource "aws_iam_role_policy" "vmimport" {
  name = "import"
  role = aws_iam_role.vmimport.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetBucketLocation", "s3:GetObject", "s3:ListBucket"]
        Resource = [aws_s3_bucket.import.arn, "${aws_s3_bucket.import.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["ec2:ModifySnapshotAttribute", "ec2:CopySnapshot", "ec2:RegisterImage", "ec2:Describe*"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_ebs_snapshot_import" "fcos" {
  role_name = aws_iam_role.vmimport.name

  disk_container {
    format = "VMDK"

    user_bucket {
      s3_bucket = aws_s3_object.fcos.bucket
      s3_key    = aws_s3_object.fcos.key
    }
  }

  depends_on = [aws_iam_role_policy.vmimport]
}

resource "aws_ami" "fcos" {
  name                = "okd-fedora-coreos-37.20221127.3.0-x86_64"
  architecture        = "x86_64"
  virtualization_type = "hvm"
  ena_support         = true
  root_device_name    = "/dev/xvda"

  ebs_block_device {
    device_name = "/dev/xvda"
    snapshot_id = aws_ebs_snapshot_import.fcos.id
    volume_type = "gp3"
  }
}
