terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
  # No backend block here on purpose — this state stays LOCAL.
  # This is the chicken-and-egg piece: you can't store the state of the
  # state-storage bucket inside itself. Run `terraform apply` here once,
  # keep the resulting terraform.tfstate file safe, and never run
  # `terraform destroy` in this folder unless you're tearing down everything.
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  type    = string
  default = "us-west-2"
}

variable "state_bucket_name" {
  type        = string
  description = "Must be globally unique across all of AWS. Change this before applying."
  default     = "neversion-tfstate-45d9048b"
}

resource "aws_s3_bucket" "tfstate" {
  bucket = var.state_bucket_name

  # Extra safety: accidental `terraform destroy` in vpc/ or compute/ can
  # never take this bucket down with it.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Lock table so vpc/ and compute/ don't corrupt state with concurrent applies.
resource "aws_dynamodb_table" "tf_locks" {
  name         = "neversion-tf-locks"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }
}

output "bucket_name" {
  value = aws_s3_bucket.tfstate.id
}

output "lock_table_name" {
  value = aws_dynamodb_table.tf_locks.name
}
