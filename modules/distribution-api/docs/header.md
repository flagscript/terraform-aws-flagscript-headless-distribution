# distribution-api

Submodule that creates a shared API Gateway HTTP API for a site served by the root module, with a JWT authorizer that checks Cognito tokens. The root module serves it under `/api/*` on the site's own domain. Routes and integrations are added separately, so several modules can share one API.

## Features

- **HTTP API** with a `$default` stage that deploys new routes automatically, and an IPv4 and IPv6 endpoint.
- **Cognito JWT authorizer** for routes that need sign-in, accepting tokens issued to the app clients you list.
- **Throttling** for the API's default routes (10 requests per second with a burst of 20, unless changed).
- **Access logs** in CloudWatch, kept for 7 days unless changed.
- **No CORS needed:** CloudFront serves the API from the site's domain, so the browser never makes a cross-origin call.

## Usage

```hcl
module "distribution_api" {
  source  = "flagscript/flagscript-headless-distribution/aws//modules/distribution-api"
  version = "~> 1.14"

  providers = {
    aws = aws.dist
  }

  name                         = "example-site-api"
  primary_region               = "us-east-1"
  cognito_client_ids           = [module.members_site_client.client_id]
  cognito_user_pool_issuer_url = module.auth.user_pool_issuer_url
}
```

Pass the endpoint to the root module:

```hcl
module "headless_distribution" {
  source  = "flagscript/flagscript-headless-distribution/aws"
  version = "~> 1.14"

  # ... other inputs ...

  api_gateway_endpoint = module.distribution_api.api_endpoint
  custom_404_page      = "" # keeps the API's own 404 responses
}
```

### Adding a protected route

**A route is public unless it attaches the authorizer.** HTTP APIs have no API-wide authorizer, so set both `authorization_type` and `authorizer_id` on every route that needs sign-in:

```hcl
resource "aws_apigatewayv2_integration" "example" {
  region                 = "us-east-1" # the API's region
  api_id                 = module.distribution_api.api_id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.example.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "example" {
  region             = "us-east-1"
  api_id             = module.distribution_api.api_id
  route_key          = "GET /api/example"
  target             = "integrations/${aws_apigatewayv2_integration.example.id}"
  authorization_type = "JWT"
  authorizer_id      = module.distribution_api.authorizer_id
}

resource "aws_lambda_permission" "example" {
  region        = "us-east-1"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.example.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${module.distribution_api.execution_arn}/*/*/api/example"
}
```

Route keys must start with `/api/`, because CloudFront forwards the path unchanged.

### Providers

This submodule uses the **default** `aws` provider, not an alias. Pass the provider for the account that should own the API, for example `providers = { aws = aws.dist }`. Resources set `region` per resource from `primary_region`, so the provider's own region doesn't matter.

### Notes

- **Issuer and audience:** `cognito_user_pool_issuer_url` is the pool's `https://cognito-idp.<region>.amazonaws.com/<pool id>` URL, not its login domain. `cognito_client_ids` are app client IDs, not the pool ID. With either wrong, API Gateway rejects every token.
- **Sending the token:** the authorizer reads the `Authorization` header and doesn't look at cookies. cognito-at-edge keeps tokens in cookies, so the page's JavaScript has to copy the token into the header, which isn't possible if those cookies are `HttpOnly`.
- **Groups:** the authorizer doesn't check Cognito groups. To limit a route to a group such as `admin`, check the token's `cognito:groups` claim in the route's Lambda function.
- **Direct access:** the API's `execute-api` endpoint stays public, so a caller can skip CloudFront. The authorizer still checks tokens there.
- **Throttling is shared:** the limits cover every caller, so one busy client can use up another's share. Raise them for a busier site.
