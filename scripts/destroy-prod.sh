#!/usr/bin/env bash
set -euo pipefail

# Destroy all production Terraform stacks in reverse dependency order,
# while preserving bootstrap/ (S3 remote state bucket + DynamoDB lock table).
#
# Usage:
#   ./scripts/destroy-prod.sh --profile <name> --module params --dry-run  # Preview a single module
#   ./scripts/destroy-prod.sh --profile <name> --module params            # Destroy a single module
#   ./scripts/destroy-prod.sh --profile <name> --dry-run                  # Preview all modules
#   ./scripts/destroy-prod.sh --profile <name>                            # Destroy all modules

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

DRY_RUN=false
AUTO_APPROVE=false
PROFILE="${AWS_PROFILE:-}"
TARGET_MODULE=""

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Destroys production infrastructure modules in reverse dependency order:
  1. params/   (SSM Parameter Store entries under /app/prod/*)
  2. oidc/     (GitHub Actions OIDC provider & IAM deployment role)
  3. compute/  (EC2 instance, IAM roles/profile, ECR repository)
  4. vpc/      (EICE, EIGW, IPv6 route table, SGs, IPv6 CIDR association)

Preserves:
  - bootstrap/ (S3 remote state bucket & DynamoDB lock table)

Options:
  --module NAME   Destroy only one module: params, oidc, compute, or vpc (recommended order)
  --profile NAME  AWS CLI profile to use (or set AWS_PROFILE; prompted interactively if unset)
  --dry-run       Run 'terraform plan -destroy' without destroying
  --auto-approve  Skip per-module Terraform confirmation (still requires initial confirmation)
  -h, --help      Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --module|-m)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --module requires a module name (params, oidc, compute, or vpc)." >&2
        exit 1
      fi
      TARGET_MODULE="$2"
      shift 2
      ;;
    --module=*)
      TARGET_MODULE="${1#*=}"
      shift
      ;;
    --profile)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --profile requires a profile name." >&2
        exit 1
      fi
      PROFILE="$2"
      shift 2
      ;;
    --profile=*)
      PROFILE="${1#*=}"
      shift
      ;;
    --dry-run|--plan)
      DRY_RUN=true
      shift
      ;;
    --auto-approve)
      AUTO_APPROVE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

for cmd in terraform aws; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command '$cmd' not found in PATH." >&2
    exit 1
  fi
done

if [[ -z "$PROFILE" && -z "${AWS_ACCESS_KEY_ID:-}" ]]; then
  if ! aws sts get-caller-identity >/dev/null 2>&1; then
    echo "==> No default AWS credentials found."
    AVAILABLE_PROFILES="$(aws configure list-profiles 2>/dev/null || true)"
    if [[ -n "$AVAILABLE_PROFILES" ]]; then
      echo "Available AWS CLI profiles:"
      while IFS= read -r p; do
        echo "  - $p"
      done <<< "$AVAILABLE_PROFILES"
      echo ""
    fi
    read -r -p "Enter AWS profile name to use: " PROFILE
    if [[ -z "$PROFILE" ]]; then
      echo "Error: no AWS profile provided. Aborting." >&2
      exit 1
    fi
  fi
fi

if [[ -n "$PROFILE" ]]; then
  export AWS_PROFILE="$PROFILE"
  echo "==> Using AWS_PROFILE=${AWS_PROFILE}"
fi

echo "==> Checking active AWS credentials..."
aws sts get-caller-identity --output table

if [[ -n "$TARGET_MODULE" ]]; then
  case "$TARGET_MODULE" in
    params|oidc|compute|vpc)
      MODULES=("$TARGET_MODULE")
      ;;
    bootstrap)
      echo "Error: bootstrap/ is intentionally protected and not managed by this script." >&2
      exit 1
      ;;
    *)
      echo "Error: invalid module '$TARGET_MODULE'. Valid modules: params, oidc, compute, vpc." >&2
      exit 1
      ;;
  esac
else
  MODULES=(params oidc compute vpc)
fi

if [[ "$DRY_RUN" == "false" ]]; then
  echo ""
  echo "========================================================================="
  echo "  WARNING: DESTRUCTIVE OPERATION - PRODUCTION INFRASTRUCTURE TEARDOWN"
  echo "========================================================================="
  if [[ -n "$TARGET_MODULE" ]]; then
    echo "This will PERMANENTLY DESTROY ONLY the '${TARGET_MODULE}/' Terraform stack."
    echo "(Recommended teardown order: params -> oidc -> compute -> vpc)"
    CONFIRM_TOKEN="destroy-${TARGET_MODULE}"
  else
    echo "This will PERMANENTLY DESTROY the following Terraform stacks:"
    echo "  - params/   (SSM Parameter Store /app/prod/* secrets & config)"
    echo "  - oidc/     (GitHub Actions OIDC provider & IAM role)"
    echo "  - compute/  (EC2 instance, IAM roles, ECR repository & images)"
    echo "  - vpc/      (EICE, EIGW, IPv6 route tables, SGs, IPv6 CIDR)"
    CONFIRM_TOKEN="destroy-prod"
  fi
  echo ""
  echo "The bootstrap/ stack (S3 state bucket + DynamoDB lock table) will NOT be touched."
  echo "========================================================================="
  echo ""
  read -r -p "Type '${CONFIRM_TOKEN}' to confirm: " CONFIRM
  if [[ "$CONFIRM" != "$CONFIRM_TOKEN" ]]; then
    echo "Aborted."
    exit 1
  fi
fi

# Populate dummy TF_VAR_* values when terraform.tfvars is absent, so
# terraform plan/destroy does not hang prompting for required variables.
# Actual resource IDs are read from Terraform remote state.
set_fallback_vars() {
  local module="$1"
  local module_dir="${REPO_ROOT}/${module}"

  if [[ -f "${module_dir}/terraform.tfvars" ]]; then
    return 0
  fi

  case "$module" in
    params)
      export TF_VAR_spring_datasource_url="${TF_VAR_spring_datasource_url:-destroy-placeholder}"
      export TF_VAR_spring_datasource_username="${TF_VAR_spring_datasource_username:-destroy-placeholder}"
      export TF_VAR_auth_api_url="${TF_VAR_auth_api_url:-destroy-placeholder}"
      export TF_VAR_cors_allowed_origins="${TF_VAR_cors_allowed_origins:-destroy-placeholder}"
      export TF_VAR_spring_datasource_password="${TF_VAR_spring_datasource_password:-destroy-placeholder}"
      export TF_VAR_neversion_gateway_secret="${TF_VAR_neversion_gateway_secret:-destroy-placeholder}"
      export TF_VAR_auth_admin_key="${TF_VAR_auth_admin_key:-destroy-placeholder}"
      ;;
    compute)
      export TF_VAR_ssh_public_key="${TF_VAR_ssh_public_key:-destroy-placeholder}"
      export TF_VAR_console_password="${TF_VAR_console_password:-destroy-placeholder}"
      ;;
  esac
}

run_module() {
  local module="$1"
  local module_dir="${REPO_ROOT}/${module}"

  echo ""
  echo "-------------------------------------------------------------------------"
  echo "==> Processing module: ${module}/"
  echo "-------------------------------------------------------------------------"

  (
    cd "$module_dir"
    set_fallback_vars "$module"

    terraform init -input=false

    if [[ "$DRY_RUN" == "true" ]]; then
      terraform plan -destroy -input=false
    else
      # Ensure force_delete = true is synced into state before destroying ECR,
      # otherwise destroy fails with RepositoryNotEmptyException if images exist.
      if [[ "$module" == "compute" ]]; then
        if terraform state list 2>/dev/null | grep -qx "aws_ecr_repository.neversion_api"; then
          echo "==> Syncing ECR force_delete = true to state before destroy..."
          terraform apply -target=aws_ecr_repository.neversion_api -auto-approve -input=false
        fi
      fi

      if [[ "$AUTO_APPROVE" == "true" ]]; then
        terraform destroy -auto-approve -input=false
      else
        terraform destroy
      fi
    fi
  )
}

for module in "${MODULES[@]}"; do
  run_module "$module"
done

echo ""
if [[ "$DRY_RUN" == "true" ]]; then
  echo "==> Dry run complete. No resources were destroyed."
else
  echo "==> Production Terraform stacks destroyed successfully (bootstrap/ preserved)."
  echo ""
  PROFILE_FLAG=""
  if [[ -n "${AWS_PROFILE:-}" ]]; then
    PROFILE_FLAG=" --profile ${AWS_PROFILE}"
  fi
  echo "Manual post-destroy cleanup reminders:"
  echo "  1. Delete manual SSM parameter (if no longer needed):"
  echo "     aws ssm delete-parameter --name /neversion/tailscale-authkey --region us-west-2${PROFILE_FLAG}"
  echo "  2. Remove the terminated EC2 node from the Tailscale admin console."
  echo "  3. Disable/remove deployment workflows or AWS_OIDC_ROLE_ARN in alexanderCanon/neversion-api."
fi
