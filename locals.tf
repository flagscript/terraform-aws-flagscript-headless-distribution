locals {
  # Aws locals
  distribution_account_id = data.aws_caller_identity.distribution.account_id
  deployment_regions = concat(
    [var.s3_origin_primary_region],
    var.s3_origin_backup_region != null ? [var.s3_origin_backup_region] : []
  )
  # domains
  normalized_domain       = replace(var.domain, ".", "-")
  title_distribution_name = replace(title(var.distribution_name), "-", "")
  title_domain            = replace(title(local.normalized_domain), "-", "")
  # Resources
  create_github_deployment_role = length(compact(var.github_deployment_paths)) > 0
  deploy_api_gateway            = var.api_gateway_endpoint != null
  deploy_cognito_at_edge        = var.cognito_at_edge != null
  # A conditional rather than &&, so a null variable never reads .path_pattern
  cognito_at_edge_whole_site = local.deploy_cognito_at_edge ? contains(["*", "/*"], var.cognito_at_edge.path_pattern) : false
  use_permissions_boundary   = var.permissions_boundary_policy_name != null
  use_s3_failover            = var.s3_origin_backup_region != null
  # Tagging
  common_tags = merge(
    {
      "terraform:module:repository" = "https://github.com/flagscript/terraform-aws-flagscript-headless-distribution"
      "terraform:module"            = "flagscript-headless-distribution"
    },
    var.tags
  )
}
