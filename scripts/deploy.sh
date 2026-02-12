#!/usr/bin/env bash
set -euo pipefail

# ===========================================================================
# deploy.sh - AWS Cost Advisor Agent デプロイスクリプト
#
# 使い方:
#   ./scripts/deploy.sh \
#     --slack-workspace-id T0XXXXXXX \
#     --slack-channel-id C0XXXXXXX \
#     [--region us-west-2] \
#     [--project-name cost-advisor-agent] \
#     [--deploy-agentcore]
# ===========================================================================

# --- デフォルト値 ---
REGION="${AWS_DEFAULT_REGION:-us-west-2}"
PROJECT_NAME="cost-advisor-agent"
SLACK_WORKSPACE_ID=""
SLACK_CHANNEL_ID=""
DEPLOY_AGENTCORE="false"
BEDROCK_MODEL_ID="anthropic.claude-sonnet-4-20250514-v1:0"
BEDROCK_REGION="us-west-2"

# --- 引数パース ---
while [[ $# -gt 0 ]]; do
  case $1 in
    --region)           REGION="$2";              shift 2 ;;
    --project-name)     PROJECT_NAME="$2";        shift 2 ;;
    --slack-workspace-id) SLACK_WORKSPACE_ID="$2"; shift 2 ;;
    --slack-channel-id) SLACK_CHANNEL_ID="$2";    shift 2 ;;
    --deploy-agentcore) DEPLOY_AGENTCORE="true";  shift   ;;
    --model-id)         BEDROCK_MODEL_ID="$2";    shift 2 ;;
    --bedrock-region)   BEDROCK_REGION="$2";      shift 2 ;;
    -h|--help)
      echo "Usage: $0 --slack-workspace-id <ID> --slack-channel-id <ID> [options]"
      echo ""
      echo "Options:"
      echo "  --region              AWS リージョン (default: us-west-2)"
      echo "  --project-name        プロジェクト名 (default: cost-advisor-agent)"
      echo "  --slack-workspace-id  Slack ワークスペース ID (必須)"
      echo "  --slack-channel-id    Slack チャンネル ID (必須)"
      echo "  --deploy-agentcore    Bedrock AgentCore もデプロイする"
      echo "  --model-id            Bedrock モデル ID"
      echo "  --bedrock-region      Bedrock リージョン"
      exit 0
      ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

# --- バリデーション ---
if [[ -z "$SLACK_WORKSPACE_ID" || -z "$SLACK_CHANNEL_ID" ]]; then
  echo "ERROR: --slack-workspace-id と --slack-channel-id は必須です。"
  echo "       ./scripts/deploy.sh --help で使い方を確認してください。"
  exit 1
fi

# --- AWS アカウント情報 ---
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
ECR_URI="${AWS_ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com/${PROJECT_NAME}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

echo "=============================================="
echo " AWS Cost Advisor Agent - デプロイ"
echo "=============================================="
echo " Region:           ${REGION}"
echo " Project:          ${PROJECT_NAME}"
echo " AWS Account:      ${AWS_ACCOUNT_ID}"
echo " ECR URI:          ${ECR_URI}"
echo " Slack Workspace:  ${SLACK_WORKSPACE_ID}"
echo " Slack Channel:    ${SLACK_CHANNEL_ID}"
echo " Deploy AgentCore: ${DEPLOY_AGENTCORE}"
echo "=============================================="

# =========================================================================
# Step 1: ECR リポジトリの作成 (存在しない場合)
# =========================================================================
echo ""
echo "[Step 1/4] ECR リポジトリを確認中..."
aws ecr describe-repositories --repository-names "${PROJECT_NAME}" --region "${REGION}" 2>/dev/null || \
  aws ecr create-repository --repository-name "${PROJECT_NAME}" --region "${REGION}" --image-scanning-configuration scanOnPush=true

# =========================================================================
# Step 2: Docker イメージのビルドとプッシュ
# =========================================================================
echo ""
echo "[Step 2/4] Docker イメージをビルド・プッシュ中..."

# ECR ログイン
aws ecr get-login-password --region "${REGION}" | \
  docker login --username AWS --password-stdin "${AWS_ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

# Lambda 用イメージのビルド
docker build -t "${PROJECT_NAME}:latest" -f "${PROJECT_ROOT}/agent/Dockerfile" "${PROJECT_ROOT}/agent/"
docker tag "${PROJECT_NAME}:latest" "${ECR_URI}:latest"
docker push "${ECR_URI}:latest"

LAMBDA_IMAGE_URI="${ECR_URI}:latest"
echo "Lambda Image URI: ${LAMBDA_IMAGE_URI}"

# AgentCore 用イメージ (オプション)
AGENTCORE_IMAGE_URI=""
if [[ "$DEPLOY_AGENTCORE" == "true" ]]; then
  echo "AgentCore 用イメージをビルド中..."
  docker build -t "${PROJECT_NAME}-agentcore:latest" -f "${PROJECT_ROOT}/agent/Dockerfile.agentcore" "${PROJECT_ROOT}/agent/"
  docker tag "${PROJECT_NAME}-agentcore:latest" "${ECR_URI}:agentcore"
  docker push "${ECR_URI}:agentcore"
  AGENTCORE_IMAGE_URI="${ECR_URI}:agentcore"
  echo "AgentCore Image URI: ${AGENTCORE_IMAGE_URI}"
fi

# =========================================================================
# Step 3: CloudFormation スタックのデプロイ
# =========================================================================
echo ""
echo "[Step 3/4] CloudFormation スタックをデプロイ中..."

STACK_NAME="${PROJECT_NAME}-stack"

CFN_PARAMS=(
  "ParameterKey=ProjectName,ParameterValue=${PROJECT_NAME}"
  "ParameterKey=LambdaImageUri,ParameterValue=${LAMBDA_IMAGE_URI}"
  "ParameterKey=BedrockModelId,ParameterValue=${BEDROCK_MODEL_ID}"
  "ParameterKey=BedrockRegion,ParameterValue=${BEDROCK_REGION}"
  "ParameterKey=SlackWorkspaceId,ParameterValue=${SLACK_WORKSPACE_ID}"
  "ParameterKey=SlackChannelId,ParameterValue=${SLACK_CHANNEL_ID}"
  "ParameterKey=DeployAgentCore,ParameterValue=${DEPLOY_AGENTCORE}"
)

if [[ "$DEPLOY_AGENTCORE" == "true" && -n "$AGENTCORE_IMAGE_URI" ]]; then
  CFN_PARAMS+=("ParameterKey=AgentCoreImageUri,ParameterValue=${AGENTCORE_IMAGE_URI}")
fi

# スタックが存在するか確認
if aws cloudformation describe-stacks --stack-name "${STACK_NAME}" --region "${REGION}" 2>/dev/null; then
  echo "既存のスタックを更新中..."
  aws cloudformation update-stack \
    --stack-name "${STACK_NAME}" \
    --template-body "file://${PROJECT_ROOT}/cfn/template.yaml" \
    --parameters "${CFN_PARAMS[@]}" \
    --capabilities CAPABILITY_NAMED_IAM \
    --region "${REGION}" || echo "更新が不要な場合はスキップします。"
else
  echo "新しいスタックを作成中..."
  aws cloudformation create-stack \
    --stack-name "${STACK_NAME}" \
    --template-body "file://${PROJECT_ROOT}/cfn/template.yaml" \
    --parameters "${CFN_PARAMS[@]}" \
    --capabilities CAPABILITY_NAMED_IAM \
    --region "${REGION}"
fi

echo "CloudFormation スタックのデプロイを待機中..."
aws cloudformation wait stack-create-complete --stack-name "${STACK_NAME}" --region "${REGION}" 2>/dev/null || \
  aws cloudformation wait stack-update-complete --stack-name "${STACK_NAME}" --region "${REGION}" 2>/dev/null || true

# =========================================================================
# Step 4: デプロイ結果の表示
# =========================================================================
echo ""
echo "[Step 4/4] デプロイ完了!"
echo ""
echo "=============================================="
echo " デプロイ結果"
echo "=============================================="

aws cloudformation describe-stacks \
  --stack-name "${STACK_NAME}" \
  --region "${REGION}" \
  --query "Stacks[0].Outputs" \
  --output table

echo ""
echo "=============================================="
echo " 次のステップ"
echo "=============================================="
echo "1. Slack チャンネルで @aws と入力してボットを呼び出してください"
echo "2. 以下のコマンドを試してください:"
echo "   @aws run cost-query"
echo "   @aws run cost-forecast"
echo "   @aws run top-costs"
echo "3. または直接 Lambda を呼び出してテスト:"
echo "   @aws lambda invoke --function-name ${PROJECT_NAME} --payload '{\"prompt\": \"今月のコストは?\"}' /dev/stdout"
echo "=============================================="
