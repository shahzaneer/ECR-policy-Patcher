# Understanding CLI vs CDK vs Terraform — For This Project

## Three Ways to Build Infrastructure

| | AWS CLI | CDK | Terraform |
|---|---|---|---|
| **Language** | Bash / terminal commands | Python, TypeScript, Java, etc. | HCL (HashiCorp Configuration Language) |
| **Style** | Imperative — you run commands step by step | Declarative — you describe *what* exists, CDK generates CloudFormation | Declarative — you describe *what* exists, Terraform calls AWS APIs directly |
| **State** | None. No memory of what was created. | CloudFormation stacks (AWS-managed). | State file (`terraform.tfstate`) — local or S3 backend. |
| **Diff / Preview** | None. You run `aws create-*` and hope. | `cdk diff` shows CloudFormation changeset. | `terraform plan` shows exact diff before apply. |
| **Rollback** | Manual. If step 5 of 9 fails, steps 1–4 persist. | CloudFormation rolls back the entire stack on failure. | Terraform rolls back partial state, but may leave partial resources on hard failure. |
| **Destroy** | Manually `aws delete-*` every resource in reverse order. | `cdk destroy` — one command, everything gone. | `terraform destroy` — one command, everything gone. |
| **Dependencies** | None. Just the AWS CLI binary. | npm/pip + CDK CLI + CloudFormation service. | Single Go binary (`terraform`). No runtime, no service dependency. |
| **AWS coupling** | Tight. Only works with AWS. | Tight. Generates CloudFormation. Works only with AWS. | Loose. Works with AWS, GCP, Azure, Datadog, GitHub, and 100+ other providers. |
| **Abstraction level** | Raw API calls. You must know every parameter. | High-level constructs (Lambda, EventBridgeRule). A few lines = many resources. | Mid-level. You define each resource explicitly. No magic constructs. |

---

## Concrete Comparison — This Project

All three approaches create the same 6 AWS resources:

```
1. IAM Role          → Lambda's identity
2. IAM Policy        → CloudWatch logs (managed)
3. IAM Policy (inline) → ECR Describe/Get/Put lifecycle
4. Lambda Function   → Python code that scans repos, applies policy
5. EventBridge Rule  → cron(0 0 * * ? *) daily at midnight
6. Lambda Permission → Allow EventBridge to invoke the Lambda
```

### Approach A — AWS CLI (bash script)

```bash
# Step 1: Create IAM role
aws iam create-role --role-name EcrLifecycleRole --assume-role-policy-document '{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Service": "lambda.amazonaws.com"},
    "Action": "sts:AssumeRole"
  }]
}'

# Step 2: Attach managed policy for CloudWatch logs
aws iam attach-role-policy \
  --role-name EcrLifecycleRole \
  --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

# Step 3: Create inline policy for ECR permissions
aws iam put-role-policy --role-name EcrLifecycleRole --policy-name EcrAccess --policy-document '{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": ["ecr:DescribeRepositories","ecr:GetLifecyclePolicy","ecr:PutLifecyclePolicy"],
    "Resource": "*"
  }]
}'

# Step 4: Wait for IAM propagation
sleep 10

# Step 5: Zip the Lambda code
zip -j lambda.zip lambda/index.py

# Step 6: Create the Lambda function
aws lambda create-function \
  --function-name EcrLifecycleFunction \
  --runtime python3.12 \
  --role arn:aws:iam::577638381877:role/EcrLifecycleRole \
  --handler index.handler \
  --timeout 30 \
  --memory-size 128 \
  --zip-file fileb://lambda.zip

# Step 7: Create EventBridge rule
aws events put-rule \
  --name EcrLifecycleDailyRule \
  --schedule-expression "cron(0 0 * * ? *)"

# Step 8: Add Lambda as target
aws events put-targets \
  --rule EcrLifecycleDailyRule \
  --targets "Id=1,Arn=arn:aws:lambda:us-east-2:577638381877:function:EcrLifecycleFunction"

# Step 9: Allow EventBridge to invoke the Lambda
aws lambda add-permission \
  --function-name EcrLifecycleFunction \
  --statement-id EventBridgeInvoke \
  --action lambda:InvokeFunction \
  --principal events.amazonaws.com \
  --source-arn arn:aws:events:us-east-2:577638381877:rule/EcrLifecycleDailyRule
```

**Problems:**

1. **9 manual steps** — miss one, break silently.
2. **Sleep hack** for IAM propagation — unreliable.
3. **ARNs are hardcoded** — typo an account ID, cryptic error.
4. **No cleanup path** — to destroy, run 5+ `aws delete-*` commands in reverse order. You'll forget the inline policy.
5. **Updates are painful** — change timeout from 30s to 60s? `aws lambda update-function-configuration`. Change cron? `aws events put-rule` again. Each change is a separate command you must remember.
6. **No diff preview** — you can't see what will change before running `aws iam create-role`.
7. **Error recovery** — if step 6 succeeds but step 7 fails, you have an orphaned Lambda. The role exists. The policy exists. They clutter your account forever.

---

### Approach B — CDK (Python)

```python
fn = _lambda.Function(
    self, "EcrLifecycleFunction",
    runtime=_lambda.Runtime.PYTHON_3_12,
    handler="index.handler",
    code=_lambda.Code.from_asset("lambda"),
    timeout=Duration.seconds(30),
    memory_size=128,
)

fn.add_to_role_policy(iam.PolicyStatement(
    actions=["ecr:DescribeRepositories", "ecr:GetLifecyclePolicy", "ecr:PutLifecyclePolicy"],
    resources=["*"],
))

rule = events.Rule(self, "EcrLifecycleDailyRule",
    schedule=events.Schedule.cron(minute="0", hour="0"),
)
rule.add_target(targets.LambdaFunction(fn))
```

**What CDK solves over CLI:**

| CLI Problem | CDK Solution |
|---|---|
| 9 manual steps | 1 file, ~20 lines of Python. CDK figures out the order. |
| IAM propagation sleep | CDK handles creation order: Role → Policy → Lambda → Rule → Permission. No sleeps. |
| Hardcoded ARNs | CDK uses references (`fn.function_arn`, `rule.rule_arn`). No copy-paste. |
| No cleanup | `cdk destroy` removes everything, in correct reverse order. |
| Updates are painful | Change `timeout=30` to `timeout=60` → run `cdk deploy`. Only the Lambda updates. |
| No diff preview | `cdk diff` shows exactly what CloudFormation will change. |
| Error recovery | CloudFormation rolls back the entire stack if anything fails. |

---

### Approach C — Terraform (HCL) — **what we use now**

```hcl
# Entire stack in one file: main.tf

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/lambda.zip"
}

resource "aws_iam_role" "lambda_role" {
  name = "ecr-lifecycle-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "ecr_permissions" {
  name = "ecr-lifecycle-permissions"
  role = aws_iam_role.lambda_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ecr:DescribeRepositories",
        "ecr:GetLifecyclePolicy",
        "ecr:PutLifecyclePolicy",
      ]
      Resource = "*"
    }]
  })
}

resource "aws_lambda_function" "ecr_lifecycle" {
  filename         = data.archive_file.lambda_zip.output_path
  function_name    = "ecr-lifecycle-policy-applier"
  role             = aws_iam_role.lambda_role.arn
  handler          = "index.handler"
  runtime          = "python3.12"
  timeout          = 30
  memory_size      = 128
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
}

resource "aws_cloudwatch_event_rule" "daily_trigger" {
  name                = "ecr-lifecycle-daily-trigger"
  schedule_expression = "cron(0 0 * * ? *)"
}

resource "aws_cloudwatch_event_target" "lambda_target" {
  rule      = aws_cloudwatch_event_rule.daily_trigger.name
  target_id = "EcrLifecycleLambda"
  arn       = aws_lambda_function.ecr_lifecycle.arn
}

resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ecr_lifecycle.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.daily_trigger.arn
}
```

---

## CDK vs Terraform — Head to Head

Since both are IaC tools, here's why we chose Terraform for this project:

| Aspect | CDK | Terraform |
|---|---|---|
| **Lines of code** | ~20 lines (high-level constructs hide boilerplate) | ~70 lines (each resource is explicit HCL) |
| **What you control** | Less — CDK auto-creates the IAM role, auto-attaches Lambda Basic Execution, auto-generates logical IDs with hashes. | More — every resource, every policy, every attachment is explicit. Nothing is hidden. |
| **"Magic" factor** | High. `_lambda.Function(...)` creates 3 CloudFormation resources behind the scenes (function + role + managed policy). You don't see them unless you `cdk synth`. | Zero. Every resource in `main.tf` maps 1:1 to an AWS resource. What you see is what you get. |
| **Learning curve** | Low if you know Python. CDK constructs feel like writing application code. | Low. HCL is a simple config language, not a programming language. |
| **Dependency resolution** | Automatic. CDK infers dependency order from the code references. | Explicit in most cases. Terraform infers order from `resource.X.Y.attribute` references, which you must write yourself. |
| **State storage** | CloudFormation (AWS-managed). You never see the state. | Local file or S3. You control where state lives. You can inspect it with `terraform state list`. |
| **Plan output** | `cdk diff` — shows CloudFormation changeset. Readable but verbose JSON. | `terraform plan` — concise, human-readable diff. Shows add/change/destroy counts and inline diffs. |
| **Provider ecosystem** | AWS only. CDK generates CloudFormation. No non-AWS services. | Multi-cloud. Same workflow for AWS, GCP, Azure, Datadog, GitHub, etc. |
| **Toolchain** | Python runtime + pip + npm + CDK CLI. | Single binary. No runtime, no package manager. |
| **Community modules** | Construct Hub (CDK constructs). AWS-specific. | Terraform Registry. 4000+ providers, 15000+ modules. |
| **Drift detection** | CloudFormation drift detection (must be manually triggered). | `terraform refresh` + `terraform plan` detects drift as part of regular workflow. |

### Why Terraform for this project

1. **Explicitness wins for small infrastructure.** 6 resources total. Writing each one explicitly in HCL is clearer than relying on CDK to auto-create the IAM role behind the scenes. No guesswork about what resources exist.

2. **Single binary, zero dependencies.** Install `terraform` via Homebrew. Done. CDK requires: Node.js, npm, Python, pip, and the CDK CLI. That's 5 things that can go wrong (version mismatches, deprecation warnings like we saw with node v26 coming untested).

3. **`terraform plan` is superior to `cdk diff`.** The plan output tells you exactly how many resources will be added, changed, or destroyed. `cdk diff` shows a CloudFormation changeset in JSON. Terraform's output is more readable for a small stack.

4. **State file is yours.** You own the `terraform.tfstate` file. You can back it up, inspect it, move it to S3. CDK's state is locked inside CloudFormation — you can't export it or inspect it directly.

5. **No "magic" resources.** When you read `main.tf`, you see exactly 6 resources. With CDK, you wrote ~20 lines but it generated 8+ CloudFormation resources (the auto-role, the auto-managed-policy, etc.). For learning IaC, explicit is better.

6. **Transferable knowledge.** HCL + Terraform works on AWS, GCP, Azure, and 100+ other services. CDK only works on AWS. If you ever need to manage anything outside AWS, Terraform skills transfer directly.

---

## When to Use Which

| Scenario | Best Tool |
|---|---|
| Quick one-off query (`aws ecr describe-repositories`) | **AWS CLI** |
| Emergency security group change at 3 AM | **AWS CLI** |
| Huge AWS project with many interrelated services | **CDK** (high-level constructs save time) |
| Small-to-medium AWS project, want explicit control | **Terraform** |
| Multi-cloud infrastructure (AWS + GCP + Datadog) | **Terraform** (only option) |
| Learning how IaC tools work | **Terraform** (explicit resources = clearer mental model) |
| Team already uses TypeScript/Python and CloudFormation | **CDK** |

---

## Folder Structure — Terraform (current)

```
ecr-lifecyclepolicy/
├── policy.json                     ← Lifecycle rules (source of truth)
├── lifecycle-applier.sh            ← Old manual script (kept as fallback/backfill)
├── terraform/                      ← Terraform project root
│   ├── .gitignore                  ← Excludes .terraform/, *.zip, *.tfstate
│   ├── main.tf                     ← All 7 resources + 1 data source
│   └── lambda/                     ← Lambda source code (isolated)
│       └── index.py                ← Handler: scans ECR repos, applies policy
└── PLAN.md                         ← Architecture and cost docs
```

### Why `lambda/` is inside `terraform/`

Terraform uses `data.archive_file` to zip `lambda/` at plan time. The zip hash feeds into `source_code_hash`, so any change to `index.py` triggers a Lambda code update on the next `terraform apply`. Keeping `lambda/` as a subdirectory of `terraform/` keeps the relative path simple (`${path.module}/lambda`).

### What each file does

| File | When it runs | Purpose |
|---|---|---|
| `terraform/main.tf` | `terraform plan` / `apply` | Defines all AWS resources. HCL is the declarative specification. |
| `terraform/lambda/index.py` | Lambda is triggered (daily midnight) | Business logic. Completely IaC-agnostic — the same handler would work with CDK, CLI, or manual console setup. |
| `terraform/.gitignore` | Git push | Prevents committing the zip file, state files, and provider binaries. |

---

## Terraform Workflow

```
You write:                          Terraform does:
──────────                          ───────────────

terraform/lambda/index.py
        │
        ▼
terraform/main.tf           ──────► terraform init
(HCL: Role, Policy,               (downloads AWS provider plugin)
 Lambda, Rule, Permission)
        │
        ▼
terraform plan              ◄────── terraform reads state (if exists)
        │                          compares desired vs actual
        ▼                          shows diff: what will change
terraform apply             ──────► 1. Create IAM Role
                                    2. Attach Basic Execution policy
                                    3. Create inline ECR policy
                                    4. Zip lambda/ → compute hash
                                    5. Create/Update Lambda
                                    6. Create/Update EventBridge Rule
                                    7. Wire Rule → Lambda
                                    8. Add Lambda invoke permission
                                    9. Write state file (terraform.tfstate)
```

The key insight: **Terraform calls the AWS APIs directly** — it doesn't go through CloudFormation. This means:
- Deployments are faster (no CloudFormation orchestration overhead)
- Errors are clearer (AWS API error messages, not CloudFormation wrapper errors)
- You can inspect state directly (`terraform state show`, `terraform state list`)

---

## Summary

| | CLI | CDK | Terraform (we use this) |
|---|---|---|---|
| Files to manage | 1 bash script + 9 commands | ~3 Python files | 1 HCL file + 1 Python file |
| Dependencies | aws-cli | Node, npm, Python, pip, CDK CLI | terraform binary |
| Preview before deploy | None | `cdk diff` | `terraform plan` |
| Destroy everything | N manual delete commands | `cdk destroy` | `terraform destroy` |
| Best for | Queries, one-off fixes | Large AWS-only projects | Small/medium, explicit control, multi-cloud |
