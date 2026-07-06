# ECR Lifecycle Policy Auto-Patcher — Implementation Plan

## Overview

Automate attachment of the ECR lifecycle policy (`policy.json`) to ECR repositories.  
Currently done manually via `lifecycle-applier.sh`. This plan replaces the manual step with a scheduled Lambda that runs **daily**.

---

## Architecture

```
EventBridge Rule (daily cron, midnight UTC)
        │
        ▼
   Lambda Function (Python 3.12)
        │
        ├─ ecr.describe_repositories()          (paginated)
        ├─ ecr.get_lifecycle_policy(repo)        (check if exists)
        └─ ecr.put_lifecycle_policy(repo, policy) (if missing)
              │
              ▼
        CloudWatch Logs
```

### Components

| Component          | Details                                                               |
|--------------------|-----------------------------------------------------------------------|
| **EventBridge Rule** | `cron(0 0 * * ? *)` — daily at midnight UTC                          |
| **Lambda**         | Python 3.12, 128 MB memory, 30 s timeout                             |
| **IAM Role**       | Scoped to `ecr:DescribeRepositories`, `ecr:GetLifecyclePolicy`, `ecr:PutLifecyclePolicy` on `*` |
| **Policy storage** | Embedded in Lambda handler code                                       |
| **IaC**            | AWS CDK (Python)                                                      |

### Lambda Flow (pseudocode)

```python
POLICY = { "rules": [...] }  # same content as policy.json

def handler(event, context):
    repos = ecr.describe_repositories()        # paginated
    for repo in repos:
        try:
            ecr.get_lifecycle_policy(repo)     # already exists → skip
            print(f"SKIP: {repo} (policy exists)")
        except LifecyclePolicyNotFoundException:
            ecr.put_lifecycle_policy(repo, json.dumps(POLICY))
            print(f"APPLIED: {repo}")
```

### Policy Applied

```json
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Keep only last 10 tagged images per repository",
      "selection": {
        "tagStatus": "tagged",
        "tagPatternList": ["*"],
        "countType": "imageCountMoreThan",
        "countNumber": 10
      },
      "action": { "type": "expire" }
    }
  ]
}
```

---

## File Structure (additions in bold)

```
ecr-lifecyclepolicy/
├── policy.json                    (kept — source of truth for policy)
├── lifecycle-applier.sh           (kept — manual backfill tool)
├── PLAN.md                        (this file)
└── cdk/                           ← new
    ├── cdk.json
    ├── requirements.txt
    ├── app.py                       (CDK app entry point)
    ├── ecr_lifecycle_stack.py       (stack: Rule + Lambda + IAM)
    └── lambda/
        └── index.py                 (Lambda handler)
```

---

## CDK Stack Details

### Stack: `EcrLifecycleStack`

| Construct           | Configuration                                                    |
|----------------------|------------------------------------------------------------------|
| `lambda.Function`   | `runtime: PYTHON_3_12`, `memorySize: 128`, `timeout: 30s`      |
| `events.Rule`       | `schedule: cron({ minute: "0", hour: "0" })`                    |
| `events_targets.LambdaFunction` | Links Rule → Lambda                               |
| `iam.PolicyStatement` | `ecr:DescribeRepositories`, `ecr:GetLifecyclePolicy`, `ecr:PutLifecyclePolicy` on `*` |

---

## Cost Estimate

Pricing as of July 2026, **us-east-2** region. Assumes ~50 ECR repositories.

| Service               | Usage                                          | Monthly Cost  |
|-----------------------|------------------------------------------------|---------------|
| **Lambda**            | 31 invocations/mo × 128MB × ~3s avg duration   | **$0.00**     |
|                       | (well within free tier: 1M invocations + 400K GB-seconds) |               |
| **EventBridge**       | 31 scheduled rule triggers/mo                  | **$0.00**     |
|                       | (within free tier: 1M invocations)              |               |
| **CloudWatch Logs**   | ~0.5 GB/month (small log volume)               | **~$0.25**    |
|                       | (free tier: 5GB; only paid if exceeded)         |               |
| **IAM**               | No additional charge                           | **$0.00**     |
| **Total estimated**   |                                                | **~$0.00–$0.25/mo** |

### Notes

- Free tier covers all Lambda and EventBridge usage at this scale.
- CloudWatch Logs may incur a small charge if volume exceeds 5 GB (unlikely for this workload).
- No CloudTrail costs — this approach does **not** depend on CloudTrail.

---

## Tradeoffs

| Aspect                 | Decision                                                                 |
|------------------------|--------------------------------------------------------------------------|
| **Latency**            | Policy applied on next daily run (≤24h) — acceptable for a cleanup policy |
| **No CloudTrail dep**  | Simpler than event-driven approach; no CloudTrail config needed          |
| **Idempotency**        | Safe to run multiple times; skips repos that already have a policy       |
| **Existing repos**     | Handled automatically on first run; `lifecycle-applier.sh` also available |
| **Policy updates**     | Edit `index.py` (embedded policy) and redeploy CDK stack                 |

---

## Implementation Steps

1. **Bootstrap** CDK project (`cdk init app --language python` in `cdk/`)
2. **Write** `cdk/lambda/index.py` — Lambda handler (paginated ECR scan + policy apply)
3. **Write** `cdk/ecr_lifecycle_stack.py` — CDK stack (Lambda, EventBridge rule, IAM)
4. **Write** `cdk/app.py` — CDK app entry
5. **Bootstrap** CDK in the account/region if not already done
6. **Deploy** via `cdk deploy`
7. **Verify** — manually trigger the Lambda once, check CloudWatch Logs

---

## Prerequisites

- AWS CDK CLI installed (`npm install -g aws-cdk`)
- Python 3.12+ and pip
- AWS credentials configured for `us-east-2` (or target region)
- CDK bootstrap completed in target account/region (`cdk bootstrap`)
