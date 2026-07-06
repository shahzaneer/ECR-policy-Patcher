from aws_cdk import (
    Stack,
    Duration,
    aws_lambda as _lambda,
    aws_events as events,
    aws_events_targets as targets,
    aws_iam as iam,
)
from constructs import Construct


class EcrLifecycleStack(Stack):
    def __init__(self, scope: Construct, construct_id: str, **kwargs) -> None:
        super().__init__(scope, construct_id, **kwargs)

        fn = _lambda.Function(
            self,
            "EcrLifecycleFunction",
            runtime=_lambda.Runtime.PYTHON_3_12,
            handler="index.handler",
            code=_lambda.Code.from_asset("lambda"),
            timeout=Duration.seconds(30),
            memory_size=128,
        )

        fn.add_to_role_policy(
            iam.PolicyStatement(
                actions=[
                    "ecr:DescribeRepositories",
                    "ecr:GetLifecyclePolicy",
                    "ecr:PutLifecyclePolicy",
                ],
                resources=["*"],
            )
        )

        rule = events.Rule(
            self,
            "EcrLifecycleDailyRule",
            schedule=events.Schedule.cron(minute="0", hour="0"),
        )

        rule.add_target(targets.LambdaFunction(fn))
