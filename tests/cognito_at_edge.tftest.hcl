# Tests for where the cognito_at_edge function is attached: the default behavior for the whole
# site, or its own ordered behavior for one path.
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

run "no_sign_in_by_default" {
  command = plan

  assert {
    condition     = length(one(aws_cloudfront_distribution.cloudfront_distribution.default_cache_behavior).lambda_function_association) == 0
    error_message = "Expected no function on the default behavior without cognito_at_edge."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior) == 0
    error_message = "Expected no ordered behavior without cognito_at_edge."
  }
}

# path_pattern defaults to "*", the whole site
run "whole_site_uses_default_behavior" {
  command = plan

  variables {
    cognito_at_edge = {
      lambda_qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
    }
  }

  assert {
    condition     = one(one(aws_cloudfront_distribution.cloudfront_distribution.default_cache_behavior).lambda_function_association).lambda_arn == "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
    error_message = "Expected the function on the default behavior."
  }

  assert {
    condition     = one(one(aws_cloudfront_distribution.cloudfront_distribution.default_cache_behavior).lambda_function_association).event_type == "viewer-request"
    error_message = "Expected the function to run on viewer-request."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior) == 0
    error_message = "Expected no ordered behavior for whole-site sign-in."
  }
}

run "slash_star_also_means_whole_site" {
  command = plan

  variables {
    cognito_at_edge = {
      lambda_qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
      path_pattern         = "/*"
    }
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.cloudfront_distribution.default_cache_behavior).lambda_function_association) == 1
    error_message = "Expected /* to put the function on the default behavior."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior) == 0
    error_message = "Expected no ordered behavior for /*."
  }
}

run "path_uses_ordered_behavior" {
  command = plan

  variables {
    cognito_at_edge = {
      lambda_qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
      path_pattern         = "/members/*"
    }
  }

  assert {
    condition     = length(one(aws_cloudfront_distribution.cloudfront_distribution.default_cache_behavior).lambda_function_association) == 0
    error_message = "Expected the default behavior to stay public."
  }

  assert {
    condition     = aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[0].path_pattern == "/members/*"
    error_message = "Expected an ordered behavior for /members/*."
  }

  assert {
    condition     = one(aws_cloudfront_distribution.cloudfront_distribution.ordered_cache_behavior[0].lambda_function_association).lambda_arn == "arn:aws:lambda:us-east-1:123456789012:function:auth:3"
    error_message = "Expected the function on the ordered behavior."
  }
}

run "rejects_unpublished_version" {
  command = plan

  variables {
    cognito_at_edge = {
      lambda_qualified_arn = "arn:aws:lambda:us-east-1:123456789012:function:auth:$LATEST"
    }
  }

  expect_failures = [var.cognito_at_edge]
}
