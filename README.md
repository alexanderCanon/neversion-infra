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
├── params/          # SSM Parameter Store entries for application runtime
└── scripts/         # Operational helper scripts (e.g., production teardown)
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

## Teardown (Destroy Production Infrastructure)

To destroy all production resources while **preserving `bootstrap/`** (S3 remote state bucket and DynamoDB lock table), stacks must be torn down in **reverse dependency order**:

`params/` → `oidc/` → `compute/` → `vpc/`

### Option 1: Using the teardown script (Recommended)

You can destroy **one module at a time** in reverse dependency order (`params` → `oidc` → `compute` → `vpc`) using `--module`, or omit `--module` to run all four in sequence:

```bash
# Example: preview and destroy one module at a time
./scripts/destroy-prod.sh --profile <YOUR_AWS_PROFILE> --module params --dry-run
./scripts/destroy-prod.sh --profile <YOUR_AWS_PROFILE> --module params

# Then repeat for: oidc, compute, vpc
```

Or run all modules together:

1. Preview the destroy plan without deleting anything (pass `--profile <name>`, set `AWS_PROFILE`, or let the script prompt you interactively):
   ```bash
   ./scripts/destroy-prod.sh --profile <YOUR_AWS_PROFILE> --dry-run
   ```
2. Run the interactive teardown (requires typing `destroy-prod` to confirm):
   ```bash
   ./scripts/destroy-prod.sh --profile <YOUR_AWS_PROFILE>
   ```

The script verifies active AWS credentials, syncs `force_delete = true` on the ECR repository before destroying `compute/` (so non-empty repositories don't block teardown), and supplies fallback placeholder variables if local `.tfvars` files are absent.

### Option 2: Manual step-by-step destroy

```bash
# 1. Destroy application SSM parameters
cd params && terraform init && terraform destroy

# 2. Destroy GitHub Actions OIDC provider & role (must run before compute/)
cd ../oidc && terraform init && terraform destroy

# 3. Sync ECR force_delete = true, then destroy EC2, IAM roles, and ECR
cd ../compute && terraform init
terraform apply -target=aws_ecr_repository.neversion_api
terraform destroy

# 4. Destroy networking resources (EICE, EIGW, route table, SGs, IPv6 CIDR)
cd ../vpc && terraform init && terraform destroy
```

> **Note on `vpc/` teardown**: `aws_default_vpc` and `aws_default_subnet` are adopted default AWS resources, so `terraform destroy` removes them from state without deleting the account's default VPC/subnet. If `aws_vpc_ipv6_cidr_block_association.ipv6` fails with `DependencyViolation` because the default subnet still holds its `/64` IPv6 CIDR block in AWS, disassociate the subnet's IPv6 CIDR in the AWS VPC console (or CLI) and re-run `terraform destroy` in `vpc/`.

### Post-Destroy Manual Cleanup

After Terraform finishes, clean up resources managed outside Terraform:

1. **Tailscale SSM parameter**:
   ```bash
   aws ssm delete-parameter --name "/neversion/tailscale-authkey" --region "us-west-2"
   ```
2. **Tailscale Admin Console**: Remove the terminated EC2 node from your tailnet.
3. **GitHub Actions (`alexanderCanon/neversion-api`)**: Disable the deploy workflow or remove the `AWS_OIDC_ROLE_ARN` secret so future pushes to `main` do not fail trying to assume the deleted IAM role.

---

## Security

- All local `.tfvars` containing secrets and `.tfstate` files are ignored by git.
- **Never commit `.tfvars` or `.tfstate` files to version control.**
