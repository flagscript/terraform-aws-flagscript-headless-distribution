# Deployment Policy
data "aws_iam_policy_document" "github_oidc_deployment_policy_document" {
  count    = local.create_github_deployment_role ? 1 : 0
  provider = aws.dist
  statement {
    sid       = "ListDistributionBucket"
    actions   = ["s3:ListBucket"]
    resources = [for region in local.deployment_regions : aws_s3_bucket.website_distribution_bucket[region].arn]
  }

  statement {
    sid       = "WriteDistributionObjects"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = [for region in local.deployment_regions : "${aws_s3_bucket.website_distribution_bucket[region].arn}/*"]
  }

  # One statement per region: each key is only usable through S3 in its own region, for its own bucket
  dynamic "statement" {
    for_each = { for region in local.deployment_regions : region => var.bucket_encryption_keys[region] if contains(keys(var.bucket_encryption_keys), region) }
    content {
      sid       = "EncryptDistributionObjects${replace(title(statement.key), "-", "")}"
      actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
      resources = [statement.value]
      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["s3.${statement.key}.amazonaws.com"]
      }
      condition {
        test     = "StringLike"
        variable = "kms:EncryptionContext:aws:s3:arn"
        values = [
          aws_s3_bucket.website_distribution_bucket[statement.key].arn,        # bucket key is enabled
          "${aws_s3_bucket.website_distribution_bucket[statement.key].arn}/*", # when it isn't
        ]
      }
    }
  }

  statement {
    sid       = "InvalidateDistribution"
    actions   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
    resources = [aws_cloudfront_distribution.cloudfront_distribution.arn]
  }

  # Find the resources by tags. tag:GetResources can't be limited to specific resources.
  statement {
    sid       = "FindDistributionByTag"
    actions   = ["tag:GetResources"]
    resources = ["*"]
  }

}

# Github oidc role
data "aws_iam_policy_document" "github_oidc_assume_role_policy_document" {
  count    = local.create_github_deployment_role ? 1 : 0
  provider = aws.dist
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    effect  = "Allow"

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [var.github_deployment_path]
    }

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github_oidc_provider[0].arn]
    }
  }
}

resource "aws_iam_role" "github_oidc_role" {
  count                = local.create_github_deployment_role ? 1 : 0
  provider             = aws.dist
  assume_role_policy   = data.aws_iam_policy_document.github_oidc_assume_role_policy_document[0].json
  description          = "IAM role for GitHub OIDC deployment to ${var.domain}."
  name                 = "${local.title_domain}GithubOidcRole"
  permissions_boundary = local.use_permissions_boundary ? data.aws_iam_policy.permissions_boundary_policy[0].arn : null
  tags = merge(
    local.common_tags,
    {
      "Name" = "${local.title_domain}GithubOidcRole"
    }
  )
}

resource "aws_iam_role_policy" "github_oidc_role_policy" {
  count    = local.create_github_deployment_role ? 1 : 0
  provider = aws.dist
  name     = "${local.title_domain}GithubDeploymentPolicy"
  role     = aws_iam_role.github_oidc_role[0].name
  policy   = data.aws_iam_policy_document.github_oidc_deployment_policy_document[0].json
}
