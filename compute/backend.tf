terraform {
  backend "s3" {
    bucket         = "neversion-tfstate-45d9048b" # must match bootstrap's state_bucket_name
    key            = "compute/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "neversion-tf-locks"
    encrypt        = true
  }
}

# Reads the VPC's outputs from its state file in the same bucket, different key.
# This is what makes the two folders independent: `terraform destroy` here
# never touches vpc/terraform.tfstate.
data "terraform_remote_state" "vpc" {
  backend = "s3"
  config = {
    bucket = "neversion-tfstate-45d9048b"
    key    = "vpc/terraform.tfstate"
    region = "us-west-2"
  }
}
