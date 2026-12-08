# Reads outputs from 01-vpc.tf. Run `terraform apply` on 01-vpc.tf first
# (or keep both files in the same state — recommended for a project this size).

terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# --- VARIABLES ---

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  type        = string
  default     = "us-west-2"
  description = "AWS region"
}

variable "instance_type" {
  type        = string
  default     = "t4g.micro"
  description = "EC2 ARM instance type"
}

variable "disk_size" {
  type        = number
  default     = 10
  description = "Root volume size in GB (gp3)"
}

variable "tailscale_authkey_ssm_path" {
  type        = string
  default     = "/neversion/tailscale-authkey"
  description = "SSM Parameter Store path where the Tailscale authkey (SecureString) lives. Put it there manually BEFORE apply: aws ssm put-parameter --name <path> --value <key> --type SecureString"
}

variable "ssh_public_key" {
  type        = string
  description = "Your persistent public SSH key content (e.g. contents of ~/.ssh/neversion-ec2.pub), added to authorized_keys directly. Avoids depending on the ec2-instance-connect package."
}

variable "console_password" {
  type        = string
  sensitive   = true
  description = "Password for the admin user, used only for EC2 Serial Console access (IAM-gated, no network needed)"
}

# --- DATA SOURCES ---

data "aws_ami" "debian12" {
  most_recent = true
  owners      = ["136693071363"] # Debian official account

  filter {
    name   = "name"
    values = ["debian-12-arm64-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

data "aws_caller_identity" "current" {}

# --- IAM: instance role with SSM read access + SSM Session Manager (emergency console access) ---

resource "aws_iam_role" "ec2_role" {
  name = "neversion-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "read_tailscale_key" {
  name = "read-tailscale-authkey"
  role = aws_iam_role.ec2_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${var.tailscale_authkey_ssm_path}"
    }]
  })
}

resource "aws_iam_role_policy" "ec2_deploy_permissions" {
  name = "neversion-ec2-deploy-permissions"
  role = aws_iam_role.ec2_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ECRAuth"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "ECRPull"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage"
        ]
        Resource = aws_ecr_repository.neversion_api.arn
      },
      {
        Sid    = "ReadProdParameters"
        Effect = "Allow"
        Action = [
          "ssm:GetParametersByPath",
          "ssm:GetParameters",
          "ssm:GetParameter"
        ]
        Resource = "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/app/prod/*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "neversion-ec2-profile"
  role = aws_iam_role.ec2_role.name
}

# --- EC2 INSTANCE ---

resource "aws_instance" "app_server" {
  ami                    = data.aws_ami.debian12.id
  instance_type          = var.instance_type
  subnet_id              = data.terraform_remote_state.vpc.outputs.subnet_id
  vpc_security_group_ids = [data.terraform_remote_state.vpc.outputs.security_group_id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name

  associate_public_ip_address = false
  user_data_replace_on_change = true

  root_block_device {
    volume_size           = var.disk_size
    volume_type           = "gp3"
    encrypted              = true
    delete_on_termination = true
  }

  user_data = <<-EOF
              #!/bin/bash
              set -e

              # 0. Admin password (Serial Console fallback) + your own SSH key
              echo "admin:${var.console_password}" | chpasswd
              mkdir -p /home/admin/.ssh
              echo "${var.ssh_public_key}" >> /home/admin/.ssh/authorized_keys
              chmod 700 /home/admin/.ssh
              chmod 600 /home/admin/.ssh/authorized_keys
              chown -R admin:admin /home/admin/.ssh

              # 1. 1GB swap
              fallocate -l 1G /swapfile
              chmod 600 /swapfile
              mkswap /swapfile
              swapon /swapfile
              echo '/swapfile none swap sw 0 0' >> /etc/fstab
              echo 'vm.swappiness=10' >> /etc/sysctl.conf
              sysctl -p

              # 2. Base packages
              apt-get update -y
              apt-get install -y ca-certificates curl gnupg lsb-release unzip

              # 3. Cloudflare WARP — mandatory, needed for SSM (no IPv6 support yet)
              curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg | gpg --yes --dearmor --output /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
              echo "deb [signed-by=/usr/share/keyrings/cloudflare-warp-archive-keyring.gpg] https://pkg.cloudflareclient.com/ $(lsb_release -cs) main" | tee /etc/apt/sources.list.d/cloudflare-client.list
              apt-get update -y
              apt-get install -y cloudflare-warp

              systemctl enable --now warp-svc

              for i in $(seq 1 30); do
                warp-cli --accept-tos status >/dev/null 2>&1 && break
                sleep 2
              done

              warp-cli --accept-tos registration new
              warp-cli --accept-tos connect

              for i in $(seq 1 30); do
                if warp-cli --accept-tos status | grep -q "Connected"; then
                  echo "WARP connected."
                  break
                fi
                sleep 2
                if [ "$i" -eq 30 ]; then
                  echo "WARP failed to connect after 60s — aborting boot script." >&2
                  exit 1
                fi
              done

              # 4. AWS CLI
              curl "https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip" -o "awscliv2.zip"
              unzip -q awscliv2.zip
              ./aws/install
              rm -rf awscliv2.zip aws/

              # 5. Docker
              install -m 0755 -d /etc/apt/keyrings
              curl -fsSL https://download.docker.com/linux/debian/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
              chmod a+r /etc/apt/keyrings/docker.gpg
              echo \
                "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian \
                $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
                tee /etc/apt/sources.list.d/docker.list > /dev/null
              apt-get update -y
              apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
              systemctl enable --now docker

              # 6. Tailscale
              curl -fsSL https://tailscale.com/install.sh | sh

              echo "Fetching Tailscale authkey from SSM..."
              TAILSCALE_AUTHKEY=$(aws ssm get-parameter \
                --name "${var.tailscale_authkey_ssm_path}" \
                --with-decryption \
                --query "Parameter.Value" \
                --output text \
                --region "${var.aws_region}")

              if [ -z "$TAILSCALE_AUTHKEY" ]; then
                echo "ERROR: Tailscale authkey came back empty from SSM. Aborting." >&2
                exit 1
              fi
              echo "Authkey fetched OK (length: $${#TAILSCALE_AUTHKEY} chars)."

              echo "Running tailscale up..."
              tailscale up --authkey="$TAILSCALE_AUTHKEY" --ssh --timeout=120s
              echo "tailscale up finished with exit code $?"

              # 7. cloudflared — installed only, not run
              curl -L https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-arm64 -o /usr/local/bin/cloudflared
              chmod +x /usr/local/bin/cloudflared
              EOF

  tags = {
    Name = "ec2-neversion-arm-ipv6"
  }
}

# --- ECR REPOSITORY ---

resource "aws_ecr_repository" "neversion_api" {
  name                 = "neversion-api"
  image_tag_mutability = "MUTABLE" # see note below — your workflow pushes :latest on every run
  force_delete         = true      # Allow `terraform destroy` even when container images exist in ECR

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = {
    Name    = "neversion-api"
    Project = "neversion"
  }
}

output "ecr_repository_arn" {
  description = "ARN of the neversion-api ECR repository, consumed by oidc/ for IAM scoping."
  value       = aws_ecr_repository.neversion_api.arn
}

output "ecr_repository_url" {
  description = "Push/pull URL for the neversion-api ECR repository."
  value       = aws_ecr_repository.neversion_api.repository_url
}

# --- OUTPUTS ---

output "instance_id" {
  value = aws_instance.app_server.id
}

output "instance_ipv6" {
  value = aws_instance.app_server.ipv6_addresses
}
