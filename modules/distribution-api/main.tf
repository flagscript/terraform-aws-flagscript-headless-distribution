resource "aws_apigatewayv2_api" "this" {
  region          = var.primary_region
  description     = var.apigateway_description
  ip_address_type = "dualstack"
  name            = "${var.name}-apigateway"
  protocol_type   = "HTTP"
  # No cors_configuration: CloudFront serves /api/* from the site's own domain,
  # so the browser never makes a cross-origin call.
  tags = merge(
    local.common_tags,
    {
      "Name" = "${var.name}-apigateway"
    }
  )
}

resource "aws_apigatewayv2_stage" "this" {
  region      = var.primary_region
  api_id      = aws_apigatewayv2_api.this.id
  auto_deploy = true # new routes from modules go live without a deployment resource
  description = var.apigateway_description
  name        = "$default" # no stage segment in the URL
  tags = merge(
    local.common_tags,
    {
      "Name" = "$default"
    }
  )

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.this.arn
    format = jsonencode({
      apiId              = "$context.apiId"
      error              = "$context.authorizer.error"
      identityCaller     = "$context.identity.caller"
      integrationLatency = "$context.integration.latency"
      requestTime        = "$context.requestTime"
      requestId          = "$context.requestId"
      routeKey           = "$context.routeKey"
      status             = "$context.status"
      sub                = "$context.authorizer.claims.sub"
    })
  }

  default_route_settings {
    detailed_metrics_enabled = var.detailed_metrics_enabled
    throttling_burst_limit   = var.throttling_burst_limit
    throttling_rate_limit    = var.throttling_rate_limit
  }
}
