<!-- BEGIN_TF_DOCS -->
# terraform-aws-flagscript-headless-distribution

Terraform module that creates a private, CloudFront-fronted S3 origin for a headless (static) website, following reasonable AWS defaults. It can also run a warm standby origin in a second region.

## Features

- **CloudFront distribution** with HTTPS only (redirect), TLS 1.2+, IPv6, compression and an optional custom 404 page.
- **ACM certificate** for the site domain, requested in `us-east-1` (as CloudFront requires) with DNS validation.
- **Private S3 origin(s)** reached only through Origin Access Control (OAC). Public access is fully blocked and the bucket policy is scoped to this distribution.
- **Optional multi-region failover.** Set `s3_origin_backup_region` to create a second bucket, replicate one way from primary to backup, and add a CloudFront origin group that fails over on 5xx responses by default.
- **Encryption by default.** SSE-S3 is used unless you pass customer-managed KMS keys per region through `bucket_encryption_keys`. SSE-C is blocked. Replication of KMS-encrypted objects is configured automatically.
- **Versioning and EventBridge notifications** are enabled on every bucket.
- **Optional GitHub deployment role.** Set `github_deployment_paths` to create an IAM role that GitHub Actions can assume through OIDC. It can only upload site content and invalidate the distribution's cache.
- **Optional Cognito sign-in.** Set `cognito_at_edge` to attach a Lambda@Edge authentication function, such as one built on cognito-at-edge, to the whole site or to one path.
- **Optional API.** Set `api_gateway_endpoint` to serve an API Gateway HTTP API under `/api/*` on the site's domain, such as one created by the `distribution-api` submodule.

## Usage

```hcl
provider "aws" {
  alias  = "dist"
  region = "us-east-1"
}

provider "aws" {
  alias  = "dns"
  region = "us-east-1"
}

module "headless_distribution" {
  source  = "flagscript/flagscript-headless-distribution/aws"
  version = "~> 1.14"

  providers = {
    aws.dist = aws.dist
    aws.dns  = aws.dns
  }

  distribution_name        = "example-site"
  domain                   = "www.example.com"
  hosted_zone_id           = "Z0123456789EXAMPLE"
  s3_origin_primary_region = "us-east-1"

  # Optional: warm standby origin with one-way replication
  s3_origin_backup_region = "us-west-2"

  # Optional: role GitHub Actions assumes to deploy from the main branch
  github_deployment_paths = ["repo:example-org/example-site:ref:refs/heads/main"]

  # Optional: require Cognito sign-in for the whole site (see "Requiring sign-in with Cognito")
  cognito_at_edge = {
    lambda_qualified_arn = module.members_site_edge_auth.qualified_arn
  }

  # Optional: serve an HTTP API under /api/* (see "Serving an API")
  api_gateway_endpoint = module.distribution_api.api_endpoint
  custom_404_page      = ""
}
```

### Providers

This module requires two aliased AWS providers:

| Alias | Purpose |
|-------|---------|
| `aws.dist` | Account that owns the CloudFront distribution, ACM certificate and S3 origin buckets. Resources that must live in a specific region set `region` per resource, so this provider's region doesn't matter. |
| `aws.dns` | Account that owns the Route 53 hosted zone identified by `hosted_zone_id`. It can be the same provider as `aws.dist` when everything lives in one account. |

### Deploying content

Upload your site to the **primary** bucket. Buckets are named `<distribution_name>-distribution-<account_id>-<region>-an` (for example `example-site-distribution-123456789012-us-east-1-an`). The name is also in the `distribution_bucket_name` output, keyed by region (for example `module.headless_distribution.distribution_bucket_name["us-east-1"]`). With failover enabled, replication copies every upload and delete to the backup bucket, so normal deploys only need to write to the primary.

#### Deploying during a primary-region outage

The GitHub deployment role can also write to the backup bucket. This is so you can still publish while the primary region is down and CloudFront is serving from the backup. Replication only goes from primary to backup, so changes written straight to the backup are never copied back. When the primary recovers, CloudFront switches back to it and serves the older content. Deploy to the primary again once it's available, and your next normal deploy brings both buckets back in line.

### GitHub deployment role

Set `github_deployment_paths` to create a role that GitHub Actions can assume through OIDC, with no stored AWS keys. Its ARN is in the `github_deployment_role_arn` output. The role can:

- List, upload and delete objects in the distribution buckets (`s3:ListBucket`, `s3:PutObject`, `s3:DeleteObject`). It can't delete old object versions, so a bad deploy can be rolled back.
- Use each region's `bucket_encryption_keys` key, only through S3 and only for its own bucket, when KMS encryption is on.
- Create and check cache invalidations on this distribution only.
- Look up resources by tag (`tag:GetResources`), so a workflow can find the bucket and distribution without hard-coding them.

Each entry in `github_deployment_paths` is a subject (`sub` claim) of GitHub's OIDC token, which says which workflows may assume the role. A workflow whose token matches any entry can assume it, so you can list several branches, environments or repositories:

| Entry | Who can deploy |
|-------|----------------|
| `repo:example-org/example-site:ref:refs/heads/main` | Workflows running on the `main` branch |
| `repo:example-org/example-site:environment:production` | Jobs that use the `production` environment, so you can add reviewers or wait timers in GitHub |
| `repo:example-org/example-site:*` | Any workflow in the repository, including other branches and pull requests |

For example, to deploy from `main` in the site repository and from the `production` environment in a second repository:

```hcl
github_deployment_paths = [
  "repo:example-org/example-site:ref:refs/heads/main",
  "repo:example-org/example-content:environment:production",
]
```

Entries are matched with `StringLike`, so `*` is a wildcard. Validation requires an exact owner and repository name in every entry, but a wildcard after them still opens the role to every branch and pull request in that repository. Use a branch or environment instead. No role is created while the list is empty.

The module looks up GitHub's OIDC identity provider (`https://token.actions.githubusercontent.com`) rather than creating it, because an account can only have one. Create it once per account before enabling the role, or the plan fails.

An example workflow:

```yaml
name: Deploy
on:
  push:
    branches: [main]

permissions:
  id-token: write # lets the job request an OIDC token
  contents: read

jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      # ... build the site into ./dist ...
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: ${{ vars.DEPLOY_ROLE_ARN }}
          aws-region: us-east-1
      - run: aws s3 sync ./dist "s3://${{ vars.DISTRIBUTION_BUCKET }}" --delete
      - run: aws cloudfront create-invalidation --distribution-id "${{ vars.DISTRIBUTION_ID }}" --paths "/*"
```

Set the repository variables from the module's `github_deployment_role_arn`, `distribution_bucket_name` (the primary region's entry) and `distribution_id` outputs.

### Requiring sign-in with Cognito

Set `cognito_at_edge` to require Cognito sign-in for the whole site or for one path. The module attaches your Lambda@Edge function as a viewer-request trigger:

- **Whole site:** leave out `path_pattern` (or set it to `*` or `/*`). The function runs on the default cache behavior, so every request needs sign-in, including `robots.txt`, the favicon and the custom 404 page. The exception is `/api/*` when `api_gateway_endpoint` is set (see "Serving an API").
- **One path:** set `path_pattern`, for example `/members/*`. The module adds a cache behavior for that pattern with the function attached, and the rest of the site stays public.

Build the function with a cognito-at-edge wrapper, such as [disney/terraform-aws-lambda-at-edge-cognito-authentication](https://github.com/disney/terraform-aws-lambda-at-edge-cognito-authentication), and give it a confidential client from [cognito-auth-client](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/modules/cognito-auth-client).

```hcl
# Whole site
cognito_at_edge = {
  lambda_qualified_arn = module.members_site_edge_auth.qualified_arn
}

# Or only pages under /members/
cognito_at_edge = {
  lambda_qualified_arn = module.members_site_edge_auth.qualified_arn
  path_pattern         = "/members/*"
}
```

- **The function must be a published version in `us-east-1`**, which Lambda@Edge requires. Validation rejects an ARN without a version number, `$LATEST`, or a function in another region.
- **With a path, the client's callback and sign-out URLs must match `path_pattern`.** After sign-in, Cognito sends the browser back to the client's callback URL, and the function finishes sign-in there. CloudFront only runs the function for requests that match `path_pattern`, so a callback such as `/parseauth` is never seen when the pattern is `/members/*`. Use URLs under the protected path, for example `https://members.example.com/members/parseauth`, and configure the same path in the function. Whole-site sign-in covers every path, so this doesn't apply.
- **Switching between the whole site and a path** updates the distribution in place. Nothing is replaced, but CloudFront takes a few minutes to deploy the change.

### Serving an API

Set `api_gateway_endpoint` to serve an API Gateway HTTP API under `/api/*`. The [distribution-api](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/modules/distribution-api) submodule creates one with a Cognito JWT authorizer, and its README shows how to add a protected route.

```hcl
api_gateway_endpoint = module.distribution_api.api_endpoint
custom_404_page      = ""
```

- **The Cognito sign-in function doesn't run on `/api/*`**, even with whole-site sign-in. Each API route must check its own token. With `distribution-api`, a route is public unless it attaches the authorizer.
- **Set `custom_404_page = ""`.** CloudFront error responses cover the whole distribution, so otherwise an API 404 is replaced by the custom page with a 200 status. Without the custom page, a missing page on the site shows S3's plain error.
- **Paths are forwarded unchanged**, so `/api/example` reaches the API as `/api/example`. Site files under `api/` in the bucket aren't served.
- **The `Authorization` header, query strings, cookies and other viewer headers** are forwarded, except `Host`. Responses aren't cached unless the API sends caching headers, and then for at most 1 second, separately for each `Authorization` value.
- **HTTPS only:** plain HTTP requests to `/api/*` are refused rather than redirected.
- **The endpoint** must be `https://` and a hostname, with no path or trailing slash.

### Failover tuning

When `s3_origin_backup_region` is set, these inputs control how quickly CloudFront moves to the backup origin:

| Input | Default | Allowed |
|-------|---------|---------|
| `failover_status_codes` | `[500, 502, 503, 504]` | Any of `400, 403, 404, 416, 500, 502, 503, 504` (not empty) |
| `origin_connection_attempts` | `2` | Whole number, 1–3 |
| `origin_connection_timeout` | `5` | Whole number of seconds, 1–10 |

In the worst case, CloudFront waits about attempts × timeout seconds (10 by default) before failing over. Adding `403` or `404` to the status codes also fails over when an object is missing from the primary, but a real missing page is then requested from the backup too.

### Notes

- **Naming:** `distribution_name` names the S3 buckets and the replication IAM role. It must be lowercase letters, numbers and hyphens, start with a letter or number, and be at most 19 characters so the bucket names stay within the 63-character S3 limit. `domain` must be lowercase and at most 63 characters, because it names the Origin Access Control.
- **Renaming:** changing `distribution_name` replaces the buckets. With `force_destroy = true` the old buckets and their contents are deleted, so redeploy your site afterwards.
- **Replication timing:** replication is asynchronous. Most objects copy within seconds to minutes, so right after a deploy the backup can briefly serve older content during a failover.
- **Existing objects:** replication only copies objects written **after** it's enabled. Use S3 Batch Replication to backfill a backup bucket added to an existing site.
- **KMS keys:** with a backup region, `bucket_encryption_keys` must have keys for **both** regions or **neither** (enforced by validation). The backup-region key re-encrypts replicas. Each key policy must also allow the `cloudfront.amazonaws.com` service principal to `kms:Decrypt`, or CloudFront can't read the objects (see the `kms-failover` example).
- **Force destroy:** buckets are created with `force_destroy = true` because their contents are build artifacts that can be redeployed.
- **Deployment role and KMS:** the role's KMS permissions only take effect if each key's policy lets IAM policies grant access (the default "Enable IAM User Permissions" statement for the account root does this). If a key policy names its principals explicitly, add the deployment role to it.
- **Permissions boundary:** a boundary set with `permissions_boundary_policy_name` must also allow the role's S3, KMS, CloudFront and `tag:GetResources` actions. Anything the boundary doesn't allow is denied, even though the role's own policy allows it.
- **Tag visibility:** `tag:GetResources` can't be limited to specific resources, so the deployment role can read the ARNs and tags of every tagged resource in the account. Don't put anything sensitive in tag values.

## Submodules

- [cognito-auth-pool](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/modules/cognito-auth-pool): Cognito user pool with managed login pages on a custom domain, and optional Login with Amazon, Sign in with Apple and Sign in with Google
- [cognito-auth-client](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/modules/cognito-auth-client): app client with managed login branding. Public for sign-in from browser code, or confidential (with a secret) for Lambda@Edge authentication in front of a distribution. Add one per site or app.
- [distribution-api](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/modules/distribution-api): shared API Gateway HTTP API with a Cognito JWT authorizer, served under `/api/*` through `api_gateway_endpoint`

## Examples

- [basic](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/examples/basic): single-region distribution
- [failover](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/examples/failover): primary and backup origins with replication
- [kms-failover](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/examples/kms-failover): failover with customer-managed KMS keys in each region

## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.16 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | >= 6.72 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_aws.dist"></a> [aws.dist](#provider\_aws.dist) | >= 6.72 |
| <a name="provider_aws.dns"></a> [aws.dns](#provider\_aws.dns) | >= 6.72 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_acm_certificate.website_certificate](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/acm_certificate) | resource |
| [aws_acm_certificate_validation.website_certificate_validation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/acm_certificate_validation) | resource |
| [aws_cloudfront_cache_policy.api](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_cache_policy) | resource |
| [aws_cloudfront_distribution.cloudfront_distribution](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_distribution) | resource |
| [aws_cloudfront_origin_access_control.origin_access_control](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_origin_access_control) | resource |
| [aws_iam_role.distribution_replication_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role.github_oidc_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.github_oidc_role_policy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_iam_role_policy.replication](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_route53_record.cloudfront_a_record](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_route53_record.cloudfront_aaaa_record](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_route53_record.website_certificate_validation_records](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [aws_s3_bucket.website_distribution_bucket](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket) | resource |
| [aws_s3_bucket_notification.website_distribution_bucket_notifications](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_notification) | resource |
| [aws_s3_bucket_policy.website_distribution_bucket_policy](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_policy) | resource |
| [aws_s3_bucket_public_access_block.website_distribution_bucket_public_access_block](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_public_access_block) | resource |
| [aws_s3_bucket_replication_configuration.distribution_replication_primary_to_secondary](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_replication_configuration) | resource |
| [aws_s3_bucket_server_side_encryption_configuration.website_distribution_bucket_encryption](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_server_side_encryption_configuration) | resource |
| [aws_s3_bucket_versioning.website_distribution_bucket_versioning](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/s3_bucket_versioning) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_distribution_name"></a> [distribution\_name](#input\_distribution\_name) | Friendly name for the distribution. | `string` | n/a | yes |
| <a name="input_domain"></a> [domain](#input\_domain) | The domain of the headless website. | `string` | n/a | yes |
| <a name="input_hosted_zone_id"></a> [hosted\_zone\_id](#input\_hosted\_zone\_id) | Id of the hosted zone to hold the route 53 records. | `string` | n/a | yes |
| <a name="input_s3_origin_primary_region"></a> [s3\_origin\_primary\_region](#input\_s3\_origin\_primary\_region) | The primary region for the S3 origin. | `string` | n/a | yes |
| <a name="input_acm_key_algorithm"></a> [acm\_key\_algorithm](#input\_acm\_key\_algorithm) | Specifies the algorithm of the public and private key pair that your Amazon issued certificate uses to encrypt data. | `string` | `"EC_prime256v1"` | no |
| <a name="input_api_gateway_endpoint"></a> [api\_gateway\_endpoint](#input\_api\_gateway\_endpoint) | URI of the API. | `string` | `null` | no |
| <a name="input_bucket_encryption_keys"></a> [bucket\_encryption\_keys](#input\_bucket\_encryption\_keys) | Optional KMS keys to use for S3 bucket encryption, keyed by deployment region. | `map(string)` | `{}` | no |
| <a name="input_cognito_at_edge"></a> [cognito\_at\_edge](#input\_cognito\_at\_edge) | Optional Cognito sign-in for the site, run by a Lambda@Edge function such as one built on cognito-at-edge. `lambda_qualified_arn` is the ARN of a published version of the function in us-east-1 (ending in `:<version>`, not `$LATEST`), attached as a viewer-request trigger. `path_pattern` is the CloudFront path pattern it protects, e.g. `/members/*`. Leave it out (or use `*` or `/*`) to protect the whole site. No sign-in is added when null. | <pre>object({<br/>    lambda_qualified_arn = string<br/>    path_pattern         = optional(string, "*")<br/>  })</pre> | `null` | no |
| <a name="input_custom_404_page"></a> [custom\_404\_page](#input\_custom\_404\_page) | Path to the custom 404 page. | `string` | `"/404.html"` | no |
| <a name="input_default_root_object"></a> [default\_root\_object](#input\_default\_root\_object) | Object that you want CloudFront to return (for example, index.html) when an end user requests the root URL. | `string` | `"index.html"` | no |
| <a name="input_failover_status_codes"></a> [failover\_status\_codes](#input\_failover\_status\_codes) | HTTP status codes that trigger failover to the backup origin. | `list(number)` | <pre>[<br/>  500,<br/>  502,<br/>  503,<br/>  504<br/>]</pre> | no |
| <a name="input_github_deployment_paths"></a> [github\_deployment\_paths](#input\_github\_deployment\_paths) | GitHub OIDC subjects (the token's `sub` claim) allowed to assume the deployment role, e.g. `repo:my-org/my-site:ref:refs/heads/main` or `repo:my-org/my-site:environment:production`. A token matching any entry can assume the role. Matched with StringLike, so `*` is a wildcard: `repo:my-org/my-site:*` allows every branch, tag and pull request in that repository. No role is created when the list is empty. | `list(string)` | `[]` | no |
| <a name="input_http_version"></a> [http\_version](#input\_http\_version) | Maximum HTTP version to support on the distribution. | `string` | `"http2"` | no |
| <a name="input_origin_connection_attempts"></a> [origin\_connection\_attempts](#input\_origin\_connection\_attempts) | Number of times CloudFront attempts to connect to the origin. | `number` | `2` | no |
| <a name="input_origin_connection_timeout"></a> [origin\_connection\_timeout](#input\_origin\_connection\_timeout) | Maximum time in seconds that CloudFront waits when trying to establish a connection to the origin. | `number` | `5` | no |
| <a name="input_permissions_boundary_policy_name"></a> [permissions\_boundary\_policy\_name](#input\_permissions\_boundary\_policy\_name) | Optional name of the permissions boundary policy to attach to the OIDC deployment roles for deployment. | `string` | `null` | no |
| <a name="input_price_class"></a> [price\_class](#input\_price\_class) | Price class for this distribution. | `string` | `"PriceClass_All"` | no |
| <a name="input_s3_origin_backup_region"></a> [s3\_origin\_backup\_region](#input\_s3\_origin\_backup\_region) | The backup region for the S3 origin - will be replicated from the primary region. | `string` | `null` | no |
| <a name="input_tags"></a> [tags](#input\_tags) | Additional tags to merge into module tags. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_acm_certificate_arn"></a> [acm\_certificate\_arn](#output\_acm\_certificate\_arn) | ARN for the ACM certificate. |
| <a name="output_distribution_arn"></a> [distribution\_arn](#output\_distribution\_arn) | ARN for the distribution. |
| <a name="output_distribution_bucket_arn"></a> [distribution\_bucket\_arn](#output\_distribution\_bucket\_arn) | Regional map of ARN for the S3 bucket. |
| <a name="output_distribution_bucket_name"></a> [distribution\_bucket\_name](#output\_distribution\_bucket\_name) | Regional map of name for the S3 bucket. |
| <a name="output_distribution_domain_name"></a> [distribution\_domain\_name](#output\_distribution\_domain\_name) | Domain name for the distribution. |
| <a name="output_distribution_hosted_zone_id"></a> [distribution\_hosted\_zone\_id](#output\_distribution\_hosted\_zone\_id) | Hosted zone ID for the distribution. |
| <a name="output_distribution_id"></a> [distribution\_id](#output\_distribution\_id) | Identifier for the distribution. |
| <a name="output_github_deployment_role_arn"></a> [github\_deployment\_role\_arn](#output\_github\_deployment\_role\_arn) | ARN for the github oidc deployment role. |

## Contributing

Commits follow [Conventional Commits](https://www.conventionalcommits.org/), which commitlint enforces through lefthook. Releases and the changelog are generated by semantic-release when changes merge to `main`.

The documentation tables above are generated by [terraform-docs](https://terraform-docs.io/) on pre-commit. To change the surrounding text, edit `docs/header.md` or `docs/footer.md` (or `modules/<name>/docs/header.md` for a submodule), not this README.

## License

MIT licensed. See [LICENSE](https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/blob/main/LICENSE).
<!-- END_TF_DOCS -->