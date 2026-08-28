output "instance_arn" {
  description = "ARN of the app server EC2 instance, consumed by other Terraform states (e.g. oidc/ for IAM scoping)."
  value       = aws_instance.app_server.arn
}
