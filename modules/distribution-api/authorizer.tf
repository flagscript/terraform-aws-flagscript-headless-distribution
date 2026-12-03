# Checks the Cognito token before a route's integration runs. HTTP APIs have no API-wide
# authorizer: a route is public unless it sets authorization_type = "JWT" and authorizer_id.
resource "aws_apigatewayv2_authorizer" "cognito" {
  region           = var.primary_region
  api_id           = aws_apigatewayv2_api.this.id
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  name             = "cognito"

  jwt_configuration {
    audience = var.cognito_client_ids
    issuer   = var.cognito_user_pool_issuer_url
  }
}
