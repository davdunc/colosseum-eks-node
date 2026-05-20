#!/usr/bin/env bash
# =============================================================================
# build-ami.sh — Build Fedora 44 EKS node AMI via bootc-image-builder
# Colosseum infrastructure, Gamma Grove Trading LLC
#
# Prerequisites:
#   - Podman installed and running (rootless OK if storage is shared)
#   - ~/.aws/credentials configured (or use env vars / instance profile)
#   - S3 bucket exists for AMI intermediary upload
#   - IAM permissions: ec2:ImportSnapshot, ec2:RegisterImage, s3:PutObject, etc.
#     See: https://github.com/osbuild/bootc-image-builder#aws-credentials
#
# Usage:
#   ./build-ami.sh [K8S_VERSION] [AWS_REGION]
#   ./build-ami.sh 1.33 us-east-1
# =============================================================================
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration — override via env or positional args
# ---------------------------------------------------------------------------
K8S_VERSION="${1:-1.33}"
AWS_REGION="${2:-us-east-1}"
AWS_BUCKET="${AMI_BUCKET:-colosseum-eks-ami-builds}"
AMI_NAME="colosseum-eks-node-f44-k${K8S_VERSION}-$(date +%Y%m%d)"
IMAGE_REF="ghcr.io/davdunc/colosseum-eks-node:f44"
BIB_IMAGE="quay.io/centos-bootc/bootc-image-builder:latest"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "================================================================="
echo "  Colosseum EKS Node AMI Build"
echo "  Image:      ${IMAGE_REF}"
echo "  K8s target: ${K8S_VERSION}"
echo "  AMI name:   ${AMI_NAME}"
echo "  Region:     ${AWS_REGION}"
echo "  S3 bucket:  ${AWS_BUCKET}"
echo "================================================================="

# ---------------------------------------------------------------------------
# Step 1: Build and push the container image (if local changes exist)
# ---------------------------------------------------------------------------
echo ""
echo ">>> Step 1: Building container image..."
podman build \
    --build-arg K8S_VERSION="${K8S_VERSION}" \
    -t "${IMAGE_REF}" \
    "${SCRIPT_DIR}"

echo ">>> Pushing to ghcr.io..."
podman push "${IMAGE_REF}"

# ---------------------------------------------------------------------------
# Step 2: Run bootc-image-builder to produce the AMI
# ---------------------------------------------------------------------------
echo ""
echo ">>> Step 2: Running bootc-image-builder..."
podman run \
    --rm \
    --privileged \
    --pull=newer \
    --security-opt label=type:unconfined_t \
    -v "${HOME}/.aws:/root/.aws:ro" \
    -v "${SCRIPT_DIR}/config.toml:/config.toml:ro" \
    -v /var/lib/containers/storage:/var/lib/containers/storage \
    "${BIB_IMAGE}" \
        --type ami \
        --config /config.toml \
        --aws-ami-name "${AMI_NAME}" \
        --aws-bucket "${AWS_BUCKET}" \
        --aws-region "${AWS_REGION}" \
        "${IMAGE_REF}"

# ---------------------------------------------------------------------------
# Step 3: Retrieve the AMI ID and tag it
# ---------------------------------------------------------------------------
echo ""
echo ">>> Step 3: Retrieving AMI ID..."
AMI_ID=$(aws ec2 describe-images \
    --region "${AWS_REGION}" \
    --filters "Name=name,Values=${AMI_NAME}" \
    --query 'Images[0].ImageId' \
    --output text)

echo "    AMI ID: ${AMI_ID}"

aws ec2 create-tags \
    --region "${AWS_REGION}" \
    --resources "${AMI_ID}" \
    --tags \
        Key=Name,Value="${AMI_NAME}" \
        Key=Project,Value=Colosseum \
        Key=Component,Value=eks-node \
        Key=FedoraVersion,Value=44 \
        Key=K8sVersion,Value="${K8S_VERSION}" \
        Key=ManagedBy,Value=bootc-image-builder \
        Key=Owner,Value=davdunc

echo ""
echo "================================================================="
echo "  Build complete!"
echo "  AMI ID:   ${AMI_ID}"
echo "  AMI Name: ${AMI_NAME}"
echo ""
echo "  To use in a managed node group, add to your Terraform/eksctl:"
echo "    ami_id = \"${AMI_ID}\""
echo "  Remember: set HttpPutResponseHopLimit=2 in the launch template."
echo "================================================================="
