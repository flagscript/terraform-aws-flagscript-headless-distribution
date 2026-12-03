locals {
  # Tags
  common_tags = merge(
    {
      "terraform:module:repository" = "https://github.com/flagscript/terraform-aws-flagscript-headless-distribution/tree/main/modules/distribution-api"
      "terraform:module"            = "terraform-aws-flagscript-headless-distribution//modules/distribution-api"
    },
    var.tags
  )
}
