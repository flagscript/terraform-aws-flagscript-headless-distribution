output "api_endpoint" {
  description = "URI of the API."
  value       = aws_apigatewayv2_api.this.api_endpoint
}

output "api_id" {
  description = "ID of the API, for adding routes and integrations."
  value       = aws_apigatewayv2_api.this.id
}

output "authorizer_id" {
  description = "ID of the Cognito JWT authorizer. Set it as authorizer_id, with authorization_type = \"JWT\", on every route that needs sign-in."
  value       = aws_apigatewayv2_authorizer.cognito.id
}

output "execution_arn" {
  description = "Execution ARN of the API, for the source_arn of Lambda permissions."
  value       = aws_apigatewayv2_api.this.execution_arn
}
