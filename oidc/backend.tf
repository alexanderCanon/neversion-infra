terraform {
  backend "s3" {
    bucket         = "neversion-tfstate-45d9048b" # must match bootstrap's state_bucket_name
    key            = "oidc/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "neversion-tf-locks"
    encrypt        = true
  }
}
data "terraform_remote_state" "compute" {
  backend = "s3"
  config = {
    bucket = "neversion-tfstate-45d9048b"
    key    = "compute/terraform.tfstate"
    region = "us-west-2"
  }
}
