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
| **IaC**            | Terraform (HCL)                                                       |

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
└── terraform/                     ← new
    ├── .gitignore
    ├── main.tf                      (entire stack: IAM, Lambda, EventBridge)
    └── lambda/
        └── index.py                 (Lambda handler)
```

---

## Terraform Stack Details

### Resources in `main.tf`

| Resource | Name | Details |
|---|---|---|
| `data.archive_file` | `lambda_zip` | Zips `lambda/index.py` at plan time |
| `aws_iam_role` | `ecr-lifecycle-lambda-role` | Lambda assume role |
| `aws_iam_role_policy_attachment` | `AWSLambdaBasicExecutionRole` | CloudWatch logs |
| `aws_iam_role_policy` | `ecr-lifecycle-permissions` | ECR Describe/Get/Put lifecycle |
| `aws_lambda_function` | `ecr-lifecycle-policy-applier` | Python 3.12, 128MB, 30s |
| `aws_cloudwatch_event_rule` | `ecr-lifecycle-daily-trigger` | `cron(0 0 * * ? *)` |
| `aws_cloudwatch_event_target` | Lambda target | Wires rule → Lambda |
| `aws_lambda_permission` | `AllowEventBridgeInvoke` | Allow EventBridge to invoke |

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
| **Policy updates**     | Edit `lambda/index.py` (embedded policy) and run `terraform apply`       |

---

## Implementation Steps

1. **Write** `terraform/main.tf` — All resources (IAM, Lambda, EventBridge)
2. **Write** `terraform/lambda/index.py` — Lambda handler
3. **Initialize** `cd terraform && terraform init`
4. **Preview** changes with `terraform plan`
5. **Deploy** with `terraform apply`
6. **Verify** — manually invoke the Lambda via AWS console or CLI

---

## Prerequisites

- Terraform installed (`brew install terraform`)
- AWS credentials configured for `us-east-2` (or target region)
