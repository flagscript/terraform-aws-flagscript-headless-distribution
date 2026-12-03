# AWS lookups
data "aws_caller_identity" "distribution" {
  provider = aws.dist
}

# Cloudfront
# Forwards everything the viewer sent (query strings, Content-Type, cookies)
# except Host, which has to be API Gateway's own hostname.
data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  provider = aws.dist
  name     = "Managed-AllViewerExceptHostHeader"
}

data "aws_cloudfront_cache_policy" "optimized_cloudfront_cache_policy" {
  provider = aws.dist
  name     = "Managed-CachingOptimized"
}

data "aws_cloudfront_response_headers_policy" "security_headers" {
  provider = aws.dist
  name     = "Managed-SecurityHeadersPolicy"
}

# Oidc
data "aws_iam_openid_connect_provider" "github_oidc_provider" {
  count    = local.create_github_deployment_role ? 1 : 0
  provider = aws.dist
  url      = "https://token.actions.githubusercontent.com"
}

data "aws_iam_policy" "permissions_boundary_policy" {
  count    = local.use_permissions_boundary ? 1 : 0
  provider = aws.dist
  name     = var.permissions_boundary_policy_name
}
