resource "aws_cloudwatch_log_group" "this" {
  region            = var.primary_region
  name              = "/aws/apigateway/${var.name}-apigateway"
  retention_in_days = var.log_retention_days
  tags = merge(
    {
      "Name" = "/aws/apigateway/${var.name}-apigateway"
    },
    local.common_tags
  )
}
