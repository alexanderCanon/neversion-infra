terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  type    = string
  default = "us-west-2"
}

# --- Non-sensitive parameters ---

resource "aws_ssm_parameter" "spring_datasource_url" {
  name  = "/app/prod/SPRING_DATASOURCE_URL"
  type  = "String"
  value = var.spring_datasource_url
}

resource "aws_ssm_parameter" "spring_datasource_username" {
  name  = "/app/prod/SPRING_DATASOURCE_USERNAME"
  type  = "String"
  value = var.spring_datasource_username
}

resource "aws_ssm_parameter" "auth_api_url" {
  name  = "/app/prod/AUTH_API_URL"
  type  = "String"
  value = var.auth_api_url
}

resource "aws_ssm_parameter" "cors_allowed_origins" {
  name  = "/app/prod/CORS_ALLOWED_ORIGINS"
  type  = "String"
  value = var.cors_allowed_origins
}

# --- Sensitive parameters (SecureString) ---

resource "aws_ssm_parameter" "spring_datasource_password" {
  name  = "/app/prod/SPRING_DATASOURCE_PASSWORD"
  type  = "SecureString"
  value = var.spring_datasource_password
}

resource "aws_ssm_parameter" "neversion_gateway_secret" {
  name  = "/app/prod/NEVERSION_GATEWAY_SECRET"
  type  = "SecureString"
  value = var.neversion_gateway_secret
}

resource "aws_ssm_parameter" "auth_admin_key" {
  name  = "/app/prod/AUTH_ADMIN_KEY"
  type  = "SecureString"
  value = var.auth_admin_key
}

# --- Variable declarations ---

variable "spring_datasource_url" {
  type = string
}

variable "spring_datasource_username" {
  type = string
}

variable "auth_api_url" {
  type = string
}

variable "cors_allowed_origins" {
  type = string
}

variable "spring_datasource_password" {
  type      = string
  sensitive = true
}

variable "neversion_gateway_secret" {
  type      = string
  sensitive = true
}

variable "auth_admin_key" {
  type      = string
  sensitive = true
}
