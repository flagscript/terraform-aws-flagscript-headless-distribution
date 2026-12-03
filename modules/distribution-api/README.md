<!-- BEGIN_TF_DOCS -->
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

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.16 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.72 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws"></a> [aws](#provider\_aws) | >= 6.72 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_apigatewayv2_api.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/apigatewayv2_api) | resource |
| [aws_apigatewayv2_authorizer.cognito](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/apigatewayv2_authorizer) | resource |
| [aws_apigatewayv2_stage.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/apigatewayv2_stage) | resource |
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_cognito_client_ids"></a> [cognito\_client\_ids](#input\_cognito\_client\_ids) | IDs of the Cognito app clients whose tokens the API accepts. | `list(string)` | n/a | yes |
| <a name="input_cognito_user_pool_issuer_url"></a> [cognito\_user\_pool\_issuer\_url](#input\_cognito\_user\_pool\_issuer\_url) | Issuer URL of the Cognito user pool (the token's `iss` claim), e.g. https://cognito-idp.us-east-1.amazonaws.com/us-east-1_example. Use cognito-auth-pool's user\_pool\_issuer\_url output. | `string` | n/a | yes |
| <a name="input_name"></a> [name](#input\_name) | Name prefix for every resource the module creates, e.g. "mywebsite-api". | `string` | n/a | yes |
| <a name="input_primary_region"></a> [primary\_region](#input\_primary\_region) | AWS region to create the module's resources in. | `string` | n/a | yes |
| <a name="input_apigateway_description"></a> [apigateway\_description](#input\_apigateway\_description) | Description of the API. | `string` | `null` | no |
| <a name="input_detailed_metrics_enabled"></a> [detailed\_metrics\_enabled](#input\_detailed\_metrics\_enabled) | Whether detailed metrics are enabled for the default route. | `bool` | `false` | no |
| <a name="input_log_retention_days"></a> [log\_retention\_days](#input\_log\_retention\_days) | How long to keep the api access logs. | `number` | `7` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Additional tags to merge into module tags. | `map(string)` | `{}` | no |
| <a name="input_throttling_burst_limit"></a> [throttling\_burst\_limit](#input\_throttling\_burst\_limit) | Throttling burst limit for the default route. | `number` | `20` | no |
| <a name="input_throttling_rate_limit"></a> [throttling\_rate\_limit](#input\_throttling\_rate\_limit) | Throttling rate limit for the default route. | `number` | `10` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_api_endpoint"></a> [api\_endpoint](#output\_api\_endpoint) | URI of the API. |
| <a name="output_api_id"></a> [api\_id](#output\_api\_id) | ID of the API, for adding routes and integrations. |
| <a name="output_authorizer_id"></a> [authorizer\_id](#output\_authorizer\_id) | ID of the Cognito JWT authorizer. Set it as authorizer\_id, with authorization\_type = "JWT", on every route that needs sign-in. |
| <a name="output_execution_arn"></a> [execution\_arn](#output\_execution\_arn) | Execution ARN of the API, for the source\_arn of Lambda permissions. |

## Contributing

Commits follow [Conventional Commits](https://www.conventionalcommits.org/), which commitlint enforces through lefthook. Releases and the changelog are generated by semantic-release when changes merge to `main`.

The documentation tables above are generated by [terraform-docs](https://terraform-docs.io/) on pre-commit. To change the surrounding text, edit `docs/header.md` or `docs/footer.md` (or `modules/<name>/docs/header.md` for a submodule), not this README.

## License

MIT licensed. See [LICENSE](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/blob/main/LICENSE).
<!-- END_TF_DOCS -->