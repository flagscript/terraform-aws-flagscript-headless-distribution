# REQUIRED PARAMETERS
# These parameters must be supplied when consuming this module.
variable "cognito_client_ids" {
  description = "IDs of the Cognito app clients whose tokens the API accepts."
  type        = list(string)
}

variable "cognito_user_pool_issuer_url" {
  description = "Issuer URL of the Cognito user pool (the token's `iss` claim), e.g. https://cognito-idp.us-east-1.amazonaws.com/us-east-1_example. Use cognito-auth-pool's user_pool_issuer_url output."
  type        = string
}

variable "name" {
  description = "Name prefix for every resource the module creates, e.g. \"mywebsite-api\"."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,38}[a-z0-9]$", var.name))
    error_message = "name must be 3-40 characters of lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen."
  }
}

variable "primary_region" {
  description = "AWS region to create the module's resources in."
  type        = string

  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]$", var.primary_region))
    error_message = "primary_region must be a valid AWS region name, e.g. us-east-1."
  }
}

# OPTIONAL PARAMETERS
# These parameters have reasonable defaults.
variable "apigateway_description" {
  default     = null
  description = "Description of the API."
  type        = string
}
variable "detailed_metrics_enabled" {
  default     = false
  description = "Whether detailed metrics are enabled for the default route."
  type        = bool
}

variable "log_retention_days" {
  default     = 7
  description = "How long to keep the api access logs."
  type        = number

  validation {
    condition     = contains([0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731], var.log_retention_days)
    error_message = "The log_retention_days value must be one of 0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, or 731. If you select 0, the events in the log group are always retained and never expire."
  }
}

variable "tags" {
  default     = {}
  description = "Additional tags to merge into module tags."
  type        = map(string)
}

variable "throttling_burst_limit" {
  default     = 20
  description = "Throttling burst limit for the default route."
  type        = number
}

variable "throttling_rate_limit" {
  default     = 10
  description = "Throttling rate limit for the default route."
  type        = number
}
