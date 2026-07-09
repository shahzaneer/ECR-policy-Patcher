module "ecr_lifecycle" {
  source = "../modules/ecr-lifecycle"

  tags = {
    Environment = "enterprise"
  }
}
