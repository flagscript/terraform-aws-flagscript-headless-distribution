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
