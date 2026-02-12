#!/usr/bin/env bash
set -euo pipefail

# ===========================================================================
# cleanup.sh - リソースのクリーンアップスクリプト
#
# 使い方:
#   ./scripts/cleanup.sh [--region us-west-2] [--project-name cost-advisor-agent]
# ===========================================================================

REGION="${AWS_DEFAULT_REGION:-us-west-2}"
PROJECT_NAME="cost-advisor-agent"

while [[ $# -gt 0 ]]; do
  case $1 in
    --region)       REGION="$2";        shift 2 ;;
    --project-name) PROJECT_NAME="$2";  shift 2 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

STACK_NAME="${PROJECT_NAME}-stack"

echo "=============================================="
echo " リソースのクリーンアップ"
echo "=============================================="
echo " Stack: ${STACK_NAME}"
echo " Region: ${REGION}"
echo "=============================================="
echo ""

read -p "本当にすべてのリソースを削除しますか? (y/N): " confirm
if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
  echo "キャンセルしました。"
  exit 0
fi

# ECR イメージの削除 (スタック削除前に必要)
echo "ECR リポジトリのイメージを削除中..."
aws ecr batch-delete-image \
  --repository-name "${PROJECT_NAME}" \
  --image-ids "$(aws ecr list-images --repository-name "${PROJECT_NAME}" --region "${REGION}" --query 'imageIds[*]' --output json 2>/dev/null)" \
  --region "${REGION}" 2>/dev/null || echo "ECR イメージなし、スキップ"

# CloudFormation スタックの削除
echo "CloudFormation スタックを削除中..."
aws cloudformation delete-stack \
  --stack-name "${STACK_NAME}" \
  --region "${REGION}"

echo "スタック削除を待機中..."
aws cloudformation wait stack-delete-complete \
  --stack-name "${STACK_NAME}" \
  --region "${REGION}"

echo ""
echo "クリーンアップ完了!"
