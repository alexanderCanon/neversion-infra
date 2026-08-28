# Neversion Infrastructure

Terraform infrastructure for Neversion backend services deployed on AWS.

## Architecture Overview

- **Compute & OS**: Single EC2 instance (Graviton / ARM64 - `t4g.micro`) running Debian 12 with Docker.
- **Networking**: IPv6-only egress via AWS Egress-Only Internet Gateway (EIGW), eliminating IPv4 public IP costs.
- **Outbound Connectivity**: Cloudflare WARP client installed to provide outbound IPv4 connectivity for services without IPv6 support (e.g., AWS SSM endpoints).
- **Secure Access**: Zero open public ingress ports. Access via Tailscale SSH and AWS EC2 Instance Connect Endpoint (EICE).
- **CI/CD**: Passwordless deployment from GitHub Actions using AWS IAM OIDC federation to push images to Amazon ECR and trigger SSM agent execution.
- **Secrets & Configuration**: Centralized configuration management using AWS Systems Manager (SSM) Parameter Store.

---

## Project Structure

```text
├── bootstrap/       # S3 bucket + DynamoDB table for Terraform remote state
├── vpc/             # VPC config, IPv6 subnets, route tables, and EICE
├── compute/         # EC2 instance, user-data, IAM roles, and ECR repository
├── oidc/            # GitHub Actions OIDC provider & IAM deployment role
└── params/          # SSM Parameter Store entries for application runtime
```

---

## Deployment Workflow

### 1. Prerequisites
- [Terraform](https://www.terraform.io/downloads.html) (>= 1.0.0)
- [AWS CLI](https://aws.amazon.com/cli/) configured with administrative privileges for your target account.
- Tailscale Auth Key stored in AWS SSM Parameter Store prior to compute provisioning:
  ```bash
  aws ssm put-parameter \
    --name "/neversion/tailscale-authkey" \
    --value "<YOUR_TAILSCALE_AUTHKEY>" \
    --type "SecureString" \
    --region "us-west-2"
  ```

### 2. Step 1: Bootstrap Remote State
Creates the S3 bucket and DynamoDB locking table. State for this step remains local.
```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars # Edit if you need a custom bucket name
terraform init
terraform apply
```

### 3. Step 2: Configure VPC & Networking
Sets up IPv6 association on the default VPC, creates egress route tables and security groups.
```bash
cd ../vpc
terraform init
terraform apply
```

### 4. Step 3: Provision Compute & ECR
Launches the EC2 ARM instance and creates the container registry.
```bash
cd ../compute
cp terraform.tfvars.example terraform.tfvars # Fill in your SSH key and serial console password
terraform init
terraform apply
```

### 5. Step 4: Configure GitHub Actions OIDC
Creates the IAM role for GitHub Actions to authenticate via OpenID Connect.
```bash
cd ../oidc
terraform init
terraform apply
```

### 6. Step 5: Application Parameters
Provisions encrypted application secrets and configuration parameters into SSM Parameter Store.
```bash
cd ../params
cp terraform.tfvars.example terraform.tfvars # Fill in your Supabase and application secrets
terraform init
terraform apply
```

---

## Security

- All local `.tfvars` containing secrets and `.tfstate` files are ignored by git.
- **Never commit `.tfvars` or `.tfstate` files to version control.**
