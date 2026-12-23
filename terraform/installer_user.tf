# openshift-install copies the key it runs with into the cluster, so it must not
# be a personal one. AdministratorAccess is what the OKD docs ask for: the
# cluster creates an IAM user with narrow permissions for each of its components.

resource "aws_iam_user" "installer" {
  name = "okd-installer"
}

resource "aws_iam_user_policy_attachment" "installer" {
  user       = aws_iam_user.installer.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_access_key" "installer" {
  user = aws_iam_user.installer.name
}
