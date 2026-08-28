terraform {
  backend "s3" {
    bucket         = "neversion-tfstate-45d9048b" # must match bootstrap's state_bucket_name
    key            = "params/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "neversion-tf-locks"
    encrypt        = true
  }
}
