"""
AWS Cost Advisor Agent - Bedrock AgentCore Runtime 用エントリーポイント

Strands Agents SDK + Bedrock AgentCore Runtime で動作するエージェント。
agentcore CLI でデプロイする際に使用します。
"""

import logging

import boto3
from bedrock_agentcore.runtime import BedrockAgentCoreApp
from strands import Agent, tool
from strands.models import BedrockModel

logger = logging.getLogger()
logger.setLevel(logging.INFO)


# ---------------------------------------------------------------------------
# Tools
# ---------------------------------------------------------------------------

@tool
def get_aws_costs(start_date: str, end_date: str, granularity: str = "MONTHLY") -> dict:
    """AWS Cost Explorer からコストと使用量データを取得します。

    Args:
        start_date: 開始日 (YYYY-MM-DD 形式)
        end_date: 終了日 (YYYY-MM-DD 形式)
        granularity: 集計粒度 - DAILY, MONTHLY, HOURLY のいずれか

    Returns:
        AWS サービス別のコストと使用量データ
    """
    client = boto3.client("ce", region_name="us-east-1")
    response = client.get_cost_and_usage(
        TimePeriod={"Start": start_date, "End": end_date},
        Granularity=granularity,
        Metrics=["UnblendedCost", "UsageQuantity"],
        GroupBy=[{"Type": "DIMENSION", "Key": "SERVICE"}],
    )
    return response


@tool
def get_cost_forecast(start_date: str, end_date: str, granularity: str = "MONTHLY") -> dict:
    """AWS のコスト予測を取得します。

    Args:
        start_date: 予測開始日 (YYYY-MM-DD 形式)
        end_date: 予測終了日 (YYYY-MM-DD 形式)
        granularity: 集計粒度 - DAILY または MONTHLY

    Returns:
        コスト予測データ
    """
    client = boto3.client("ce", region_name="us-east-1")
    response = client.get_cost_forecast(
        TimePeriod={"Start": start_date, "End": end_date},
        Metric="UNBLENDED_COST",
        Granularity=granularity,
    )
    return response


@tool
def get_top_cost_services(start_date: str, end_date: str, top_n: int = 5) -> str:
    """コストが高い上位 N 個のサービスを取得します。

    Args:
        start_date: 開始日 (YYYY-MM-DD 形式)
        end_date: 終了日 (YYYY-MM-DD 形式)
        top_n: 取得する上位サービス数 (デフォルト: 5)

    Returns:
        上位サービスのコスト情報 (テキスト形式)
    """
    client = boto3.client("ce", region_name="us-east-1")
    response = client.get_cost_and_usage(
        TimePeriod={"Start": start_date, "End": end_date},
        Granularity="MONTHLY",
        Metrics=["UnblendedCost"],
        GroupBy=[{"Type": "DIMENSION", "Key": "SERVICE"}],
    )

    services = []
    for period in response.get("ResultsByTime", []):
        for group in period.get("Groups", []):
            service_name = group["Keys"][0]
            amount = float(group["Metrics"]["UnblendedCost"]["Amount"])
            if amount > 0:
                services.append({"service": service_name, "amount": amount})

    services.sort(key=lambda x: x["amount"], reverse=True)
    top_services = services[:top_n]

    result_lines = [f"Top {top_n} services by cost ({start_date} to {end_date}):"]
    for i, svc in enumerate(top_services, 1):
        result_lines.append(f"  {i}. {svc['service']}: ${svc['amount']:.2f}")

    total = sum(s["amount"] for s in services)
    result_lines.append(f"  Total: ${total:.2f}")

    return "\n".join(result_lines)


# ---------------------------------------------------------------------------
# Agent
# ---------------------------------------------------------------------------

SYSTEM_PROMPT = """\
あなたは AWS コストアドバイザーエージェントです。
ユーザーの AWS コストと使用量に関する質問に回答します。

あなたができること:
- AWS Cost Explorer を使って過去のコストデータを照会する
- コスト予測を取得する
- サービス別にコストを分析する
- コスト最適化のインサイトとアドバイスを提供する

ルール:
- 金額は常に USD で小数点以下2桁まで表示してください
- 日付範囲が指定されない場合は、当月のデータをデフォルトで使用してください
- 今日の日付を把握し、適切な日付範囲を計算してください
- 回答は明確かつ簡潔に、具体的な金額を含めてください
- ユーザーの言語に合わせて回答してください (日本語で質問されたら日本語で回答)
"""

model = BedrockModel(
    model_id="anthropic.claude-sonnet-4-20250514-v1:0",
    region_name="us-west-2",
)

agent = Agent(
    model=model,
    system_prompt=SYSTEM_PROMPT,
    tools=[get_aws_costs, get_cost_forecast, get_top_cost_services],
)


# ---------------------------------------------------------------------------
# AgentCore App
# ---------------------------------------------------------------------------

app = BedrockAgentCoreApp()


@app.entrypoint
def invoke(payload):
    """AgentCore Runtime からのリクエストを処理します。"""
    user_message = payload.get("prompt", "今月のAWSコストをサービス別に教えてください")
    logger.info("AgentCore invoke - prompt: %s", user_message)
    response = agent(user_message)
    return str(response)


if __name__ == "__main__":
    app.run()
