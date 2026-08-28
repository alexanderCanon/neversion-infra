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

# --- VARIABLES ---

variable "aws_region" {
  type        = string
  default     = "us-west-2"
  description = "AWS region"
}

variable "az" {
  type        = string
  default     = "us-west-2a"
  description = "Availability zone for the default subnet you'll use"
}

# --- DEFAULT VPC ---
# We reuse the account's default VPC instead of creating a new one.
# Terraform "adopts" it as a manageable resource.

resource "aws_default_vpc" "main" {
  # No CIDR override — keeps the existing default VPC as-is.
  assign_generated_ipv6_cidr_block = true
  tags = {
    Name = "default-vpc-ipv6"
  }
}

# Attach an Amazon-provided /56 IPv6 block to the default VPC.
resource "aws_vpc_ipv6_cidr_block_association" "ipv6" {
  vpc_id = aws_default_vpc.main.id
  assign_generated_ipv6_cidr_block = true
}

# --- DEFAULT SUBNET (adopted, IPv6 added, IPv4 auto-assign disabled) ---

resource "aws_default_subnet" "main" {
  availability_zone = var.az

  # This is the key line: stop auto-assigning public IPv4 addresses.
  map_public_ip_on_launch = false

  # Carve a /64 out of the VPC's /56 for this subnet.
  ipv6_cidr_block                = cidrsubnet(aws_vpc_ipv6_cidr_block_association.ipv6.ipv6_cidr_block, 8, 1)
  assign_ipv6_address_on_creation = true

  tags = {
    Name = "default-subnet-ipv6"
  }

  depends_on = [aws_vpc_ipv6_cidr_block_association.ipv6]
}

# --- EGRESS-ONLY INTERNET GATEWAY (IPv6 outbound, nothing inbound) ---

resource "aws_egress_only_internet_gateway" "eigw" {
  vpc_id = aws_default_vpc.main.id

  tags = {
    Name = "eigw-ipv6"
  }
}

# --- ROUTE TABLE FOR IPv6 EGRESS ---
# NOTE: the default VPC's default route table already has a route for
# the IPv4 IGW. We create a dedicated table for the IPv6-only subnet
# instead of touching the default route table, to avoid side effects
# on other resources that might rely on the default IPv4 routing.

resource "aws_route_table" "ipv6_egress" {
  vpc_id = aws_default_vpc.main.id

  route {
    ipv6_cidr_block        = "::/0"
    egress_only_gateway_id = aws_egress_only_internet_gateway.eigw.id
  }

  tags = {
    Name = "rt-ipv6-egress-only"
  }
}

resource "aws_route_table_association" "ipv6_egress" {
  subnet_id      = aws_default_subnet.main.id
  route_table_id = aws_route_table.ipv6_egress.id
}

# --- SECURITY GROUP: IPv6 EGRESS ONLY, NO INGRESS, NO IPv4 AT ALL ---

resource "aws_security_group" "ipv6_only" {
  name        = "ipv6-only-egress"
  description = "No ingress. Egress restricted to IPv6 only (no IPv4 egress)."
  vpc_id      = aws_default_vpc.main.id

  # Zero ingress rules on purpose.

  egress {
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    ipv6_cidr_blocks = ["::/0"]
    # Intentionally no cidr_blocks (IPv4) here.
  }

  tags = {
    Name = "sg-ipv6-only"
  }
}

resource "aws_security_group" "eice" {
  name        = "eice-sg"
  description = "Security group for the EC2 Instance Connect Endpoint"
  vpc_id      = aws_default_vpc.main.id

  egress {
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.ipv6_only.id]
  }

  tags = {
    Name = "sg-eice"
  }
}

resource "aws_ec2_instance_connect_endpoint" "main" {
  subnet_id           = aws_default_subnet.main.id
  security_group_ids  = [aws_security_group.eice.id]
  preserve_client_ip = false
  tags = {
    Name = "eice-neversion"
  }
}

resource "aws_security_group_rule" "ssh_from_eice" {
  type                     = "ingress"
  from_port                = 22
  to_port                  = 22
  protocol                 = "tcp"
  security_group_id        = aws_security_group.ipv6_only.id
  source_security_group_id = aws_security_group.eice.id
}

# --- OUTPUTS (consumed by 02-compute.tf) ---

output "vpc_id" {
  value = aws_default_vpc.main.id
}

output "subnet_id" {
  value = aws_default_subnet.main.id
}

output "security_group_id" {
  value = aws_security_group.ipv6_only.id
}
