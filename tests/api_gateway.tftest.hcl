# Tests for serving an HTTP API under /api/*: the behavior and origin, their order relative to
# Cognito sign-in, and the endpoint validation.
#
# Run with: terraform init && terraform test

mock_provider "aws" {
  alias  = "dist"
  source = "./tests/mocks"
}

mock_provider "aws" {
  alias  = "dns"
  source = "./tests/mocks"
}

variables {
  distribution_name        = "example-site"
  domain                   = "www.example.com"
  hosted_zone_id           = "Z0123456789EXAMPLE"
  s3_origin_primary_region = "us-east-1"
}

run "no_api_by_default" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior) == 0
    error_message = "Expected no API behavior without api_gateway_endpoint."
  }

  assert {
    condition     = length(aws_cloudfront_cache_policy.api) == 0
    error_message = "Expected no API cache policy without api_gateway_endpoint."
  }

  assert {
    condition     = !contains([for origin in aws_cloudfront_distribution.cloudfront_distribution.origin : origin.origin_id], "distribution-api")
    error_message = "Expected no API origin without api_gateway_endpoint."
  }
}

run "api_gets_its_own_behavior_and_origin" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com"
  }

  assert {
    condition     = aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[0].path_pattern == "/api/*"
    error_message = "Expected a behavior for /api/*."
  }

  assert {
    condition     = aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[0].target_origin_id == "distribution-api"
    error_message = "Expected /api/* to target the API origin."
  }

  assert {
    condition     = contains(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[0].allowed_methods, "POST")
    error_message = "Expected /api/* to allow writes."
  }

  # The origin needs a bare hostname
  assert {
    condition     = one([for origin in aws_cloudfront_distribution.cloudfront_distribution.origin : origin.domain_name if origin.origin_id == "distribution-api"]) == "abc123.execute-api.us-east-1.amazonaws.com"
    error_message = "Expected the API origin to be the endpoint without https://."
  }
}

# Without Authorization in the cache key, CloudFront strips it from GET requests and could share
# one user's response with another.
run "api_cache_key_includes_authorization" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com"
  }

  assert {
    condition     = contains(one(one(one(aws_cloudfront_cache_policy.api[0].parameters_in_cache_key_and_forwarded_to_origin).headers_config).headers).items, "Authorization")
    error_message = "Expected Authorization in the API cache key."
  }

  assert {
    condition     = aws_cloudfront_cache_policy.api[0].default_ttl == 0
    error_message = "Expected API responses not to be cached by default."
  }
}

# CloudFront uses the first matching behavior, so the API must come before a Cognito path
run "api_comes_before_cognito_path" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com"
    cognito_at_edge = {
      lambda_qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
      path_pattern         = "/members/*"
    }
  }

  assert {
    condition     = aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[*].path_pattern == tolist(["/api/*", "/members/*"])
    error_message = "Expected /api/* before /members/*."
  }
}

run "api_skips_whole_site_sign_in" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com"
    cognito_at_edge = {
      lambda_qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
    }
  }

  assert {
    condition     = length(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[0].lambda_function_association) == 0
    error_message = "Expected no sign-in function on /api/*."
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.cloudfront_distribution.default_cache_behavior).lambda_function_association) == 1
    error_message = "Expected the rest of the site to still need sign-in."
  }
}

# Error responses apply to the whole distribution, so API sites turn the custom page off
run "empty_custom_404_page_leaves_api_404s_alone" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com"
    custom_404_page      = ""
  }

  assert {
    condition     = length(aws_cloudfront_distribution.cloudfront_distribution.custom_error_response) == 0
    error_message = "Expected no custom error response."
  }
}

run "endpoint_with_trailing_slash_is_rejected" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com/"
  }

  expect_failures = [var.api_gateway_endpoint]
}

run "endpoint_with_path_is_rejected" {
  command = plan

  variables {
    api_gateway_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com/api"
  }

  expect_failures = [var.api_gateway_endpoint]
}

run "endpoint_without_https_is_rejected" {
  command = plan

  variables {
    api_gateway_endpoint = "abc123.execute-api.us-east-1.amazonaws.com"
  }

  expect_failures = [var.api_gateway_endpoint]
}
