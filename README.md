# AWS Cost Advisor Agent ハンズオン

Strands Agents SDK を使って AI エージェントを構築し、Bedrock AgentCore にデプロイして、AWS Chatbot 経由で Slack から対話形式で AWS コスト情報を照会するハンズオンです。

## アーキテクチャ

```
┌─────────────┐    ┌──────────────────────┐    ┌──────────────────────────────┐
│             │    │   AWS Chatbot        │    │   AWS Lambda                 │
│   Slack     │◄──►│   (Amazon Q Developer│───►│   (Strands Agents SDK)       │
│   Channel   │    │    in chat apps)     │    │                              │
│             │    │                      │    │   ┌────────────────────────┐  │
│  @aws run   │    │   Custom Actions:    │    │   │  Cost Advisor Agent    │  │
│  cost-query │    │   - cost-query       │    │   │                        │  │
│             │    │   - cost-forecast    │    │   │  Tools:                │  │
└─────────────┘    │   - top-costs        │    │   │  - get_aws_costs       │  │
                   └──────────────────────┘    │   │  - get_cost_forecast   │  │
                                               │   │  - get_cost_by_tag     │  │
                              ┌─────────────┐  │   │  - get_top_cost_services│ │
                              │  Amazon     │  │   └────────────┬───────────┘  │
                              │  Bedrock    │◄─┤                │              │
                              │  (Claude)   │  │                ▼              │
                              └─────────────┘  │   ┌────────────────────────┐  │
                                               │   │  AWS Cost Explorer API │  │
                                               │   └────────────────────────┘  │
                                               └──────────────────────────────┘
                   ┌──────────────────────────────┐
                   │  Bedrock AgentCore Runtime    │  ← 上級編: 同じエージェントを
                   │  (サーバーレス microVM)        │    AgentCore にもデプロイ可能
                   └──────────────────────────────┘
```

## 前提条件

- AWS アカウント (管理者権限推奨)
- AWS CLI v2 がインストール済み
- Docker がインストール済み
- Slack ワークスペースの管理者権限
- Amazon Bedrock で Claude モデルへのアクセスが有効化済み (us-west-2 リージョン)

## プロジェクト構成

```
.
├── README.md                          # このファイル
├── agent/
│   ├── handler.py                     # Lambda ハンドラー (Strands Agent)
│   ├── agentcore_app.py               # AgentCore Runtime 用エントリーポイント
│   ├── requirements.txt               # Lambda 用依存パッケージ
│   ├── requirements-agentcore.txt     # AgentCore 用依存パッケージ
│   ├── Dockerfile                     # Lambda コンテナイメージ
│   └── Dockerfile.agentcore           # AgentCore コンテナイメージ
├── cfn/
│   └── template.yaml                  # CloudFormation テンプレート
└── scripts/
    ├── deploy.sh                      # デプロイスクリプト
    └── cleanup.sh                     # クリーンアップスクリプト
```

---

## ハンズオン手順

### Step 1: Slack ワークスペースの準備

#### 1-1. AWS Chatbot で Slack を認証する

1. AWS マネジメントコンソールにログイン
2. **Amazon Q Developer** > **Chat applications** に移動
   - URL: `https://console.aws.amazon.com/chatbot/`
3. **Configure a Slack channel** をクリック
4. **Configure new client** をクリック
5. Slack の OAuth 画面で **Allow** をクリックして AWS を認証
6. 認証完了後、表示される **Workspace ID** をメモしておく

#### 1-2. Slack チャンネル ID を取得する

1. Slack アプリを開く
2. 使用するチャンネルを右クリック → **チャンネル詳細を表示**
3. 最下部に表示される **チャンネル ID** (例: `C0XXXXXXX`) をメモ

### Step 2: Bedrock モデルアクセスの有効化

1. AWS コンソールで **Amazon Bedrock** に移動
2. リージョンを **us-west-2 (Oregon)** に変更
3. 左メニューの **Model access** をクリック
4. **Manage model access** をクリック
5. **Anthropic** > **Claude Sonnet 4** にチェックを入れて保存

### Step 3: エージェントコードの確認

`agent/handler.py` がエージェントの本体です。主な構成要素:

```python
from strands import Agent, tool
from strands.models import BedrockModel

# @tool デコレータでツールを定義
@tool
def get_aws_costs(start_date: str, end_date: str, granularity: str = "MONTHLY") -> dict:
    """AWS Cost Explorer からコストと使用量データを取得します。"""
    client = boto3.client("ce", region_name="us-east-1")
    return client.get_cost_and_usage(...)

# Bedrock モデルを指定してエージェントを構築
model = BedrockModel(model_id="anthropic.claude-sonnet-4-20250514-v1:0", region_name="us-west-2")
agent = Agent(model=model, system_prompt=SYSTEM_PROMPT, tools=[get_aws_costs, ...])

# Lambda ハンドラーからエージェントを呼び出し
def handler(event, context):
    result = agent(prompt)
    return {"statusCode": 200, "body": json.dumps({"response": str(result)})}
```

**Strands Agents SDK のポイント:**

- `@tool` デコレータで Python 関数をそのまま AI ツールに変換
- docstring と型ヒントからツールの仕様を自動生成
- エージェントはユーザーの質問を理解し、適切なツールを選択して実行

### Step 4: デプロイ

#### 自動デプロイ (推奨)

```bash
./scripts/deploy.sh \
  --slack-workspace-id T0XXXXXXX \
  --slack-channel-id C0XXXXXXX \
  --region us-west-2
```

#### 手動デプロイ

##### 4-1. ECR リポジトリの作成

```bash
export AWS_REGION=us-west-2
export PROJECT_NAME=cost-advisor-agent
export AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export ECR_URI="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com/${PROJECT_NAME}"

aws ecr create-repository \
  --repository-name ${PROJECT_NAME} \
  --region ${AWS_REGION} \
  --image-scanning-configuration scanOnPush=true
```

##### 4-2. Docker イメージのビルドとプッシュ

```bash
# ECR にログイン
aws ecr get-login-password --region ${AWS_REGION} | \
  docker login --username AWS --password-stdin ${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com

# イメージをビルド
cd agent/
docker build -t ${PROJECT_NAME}:latest .

# ECR にプッシュ
docker tag ${PROJECT_NAME}:latest ${ECR_URI}:latest
docker push ${ECR_URI}:latest
cd ..
```

##### 4-3. CloudFormation スタックのデプロイ

```bash
aws cloudformation create-stack \
  --stack-name ${PROJECT_NAME}-stack \
  --template-body file://cfn/template.yaml \
  --parameters \
    ParameterKey=ProjectName,ParameterValue=${PROJECT_NAME} \
    ParameterKey=LambdaImageUri,ParameterValue=${ECR_URI}:latest \
    ParameterKey=SlackWorkspaceId,ParameterValue=T0XXXXXXX \
    ParameterKey=SlackChannelId,ParameterValue=C0XXXXXXX \
  --capabilities CAPABILITY_NAMED_IAM \
  --region ${AWS_REGION}

# デプロイ完了を待機
aws cloudformation wait stack-create-complete \
  --stack-name ${PROJECT_NAME}-stack \
  --region ${AWS_REGION}
```

### Step 5: Slack からエージェントを使う

#### カスタムアクション (プリセットコマンド)

Slack チャンネルで以下のコマンドを入力:

| コマンド | 説明 |
|----------|------|
| `@aws run cost-query` | 今月の AWS コストをサービス別に表示 |
| `@aws run cost-forecast` | 来月の AWS コスト予測を表示 |
| `@aws run top-costs` | コストが高い上位5サービスを表示 |

#### 自由なプロンプトで問い合わせ

```
@aws lambda invoke --function-name cost-advisor-agent --payload '{"prompt": "先月と今月のコストを比較して"}' /dev/stdout
```

```
@aws lambda invoke --function-name cost-advisor-agent --payload '{"prompt": "EC2のコストが先月からどれくらい増えた?"}' /dev/stdout
```

```
@aws lambda invoke --function-name cost-advisor-agent --payload '{"prompt": "コスト削減のアドバイスをください"}' /dev/stdout
```

### Step 6: 動作確認 (CLI)

Lambda 関数を直接呼び出してテストすることもできます:

```bash
# 今月のコストを照会
aws lambda invoke \
  --function-name cost-advisor-agent \
  --payload '{"prompt": "今月のAWSコストをサービス別に教えてください"}' \
  --cli-binary-format raw-in-base64-out \
  response.json

cat response.json | python -m json.tool
```

---

## 上級編: Bedrock AgentCore へのデプロイ

AgentCore Runtime を使うと、サーバーレスな microVM 上でエージェントを実行でき、セッション分離やスケーリングが自動管理されます。

### 方法 A: agentcore CLI でデプロイ

```bash
# agentcore CLI のインストール
pip install bedrock-agentcore-starter-toolkit

# プロジェクトの設定
cd agent/
agentcore configure --entrypoint agentcore_app.py

# ローカルテスト (Docker 必要)
agentcore launch --local

# AWS にデプロイ
agentcore launch

# テスト呼び出し
agentcore invoke '{"prompt": "今月のAWSコストを教えてください"}'
```

### 方法 B: CloudFormation でデプロイ

```bash
# AgentCore 用イメージをビルド・プッシュ
docker build -t ${PROJECT_NAME}-agentcore:latest -f Dockerfile.agentcore .
docker tag ${PROJECT_NAME}-agentcore:latest ${ECR_URI}:agentcore
docker push ${ECR_URI}:agentcore

# CloudFormation スタックを更新 (AgentCore 有効)
aws cloudformation update-stack \
  --stack-name ${PROJECT_NAME}-stack \
  --template-body file://cfn/template.yaml \
  --parameters \
    ParameterKey=ProjectName,ParameterValue=${PROJECT_NAME} \
    ParameterKey=LambdaImageUri,ParameterValue=${ECR_URI}:latest \
    ParameterKey=SlackWorkspaceId,ParameterValue=T0XXXXXXX \
    ParameterKey=SlackChannelId,ParameterValue=C0XXXXXXX \
    ParameterKey=DeployAgentCore,ParameterValue=true \
    ParameterKey=AgentCoreImageUri,ParameterValue=${ECR_URI}:agentcore \
  --capabilities CAPABILITY_NAMED_IAM \
  --region ${AWS_REGION}
```

---

## クリーンアップ

ハンズオン終了後は、不要な課金を避けるためにリソースを削除してください:

```bash
./scripts/cleanup.sh --region us-west-2 --project-name cost-advisor-agent
```

または手動で:

```bash
# ECR イメージを削除
aws ecr batch-delete-image \
  --repository-name cost-advisor-agent \
  --image-ids "$(aws ecr list-images --repository-name cost-advisor-agent --query 'imageIds[*]' --output json)"

# CloudFormation スタックを削除
aws cloudformation delete-stack --stack-name cost-advisor-agent-stack --region us-west-2
aws cloudformation wait stack-delete-complete --stack-name cost-advisor-agent-stack --region us-west-2
```

---

## トラブルシューティング

### Lambda がタイムアウトする

- CloudFormation テンプレートのタイムアウト値 (デフォルト 120 秒) を増やしてください
- Lambda のメモリを増やすことで CPU も増加し、処理が速くなります

### Bedrock モデルにアクセスできない

- Bedrock コンソールでモデルアクセスが有効化されているか確認
- Lambda の IAM ロールに `bedrock:InvokeModel` 権限があるか確認
- リージョンが正しいか確認 (デフォルト: us-west-2)

### Cost Explorer のデータが取得できない

- Cost Explorer API は `us-east-1` リージョンでのみ利用可能です
- AWS アカウントで Cost Explorer が有効になっているか確認
- IAM ロールに `ce:GetCostAndUsage` 権限があるか確認

### Slack でコマンドが動作しない

- AWS Chatbot コンソールで Slack ワークスペースが正しく認証されているか確認
- Slack チャンネル ID が正しいか確認
- Chatbot の IAM ロールに Lambda invoke 権限があるか確認
- Slack チャンネルに AWS Chatbot アプリが追加されているか確認

---

## 参考リンク

- [Strands Agents SDK - GitHub](https://github.com/strands-agents/sdk-python)
- [Strands Agents Documentation](https://strandsagents.com/latest/)
- [Amazon Bedrock AgentCore](https://aws.amazon.com/bedrock/agentcore/)
- [AWS Chatbot (Amazon Q Developer in chat applications)](https://docs.aws.amazon.com/chatbot/latest/adminguide/what-is.html)
- [AWS Cost Explorer API](https://docs.aws.amazon.com/cost-management/latest/userguide/ce-api.html)
