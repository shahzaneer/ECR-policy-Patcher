# Understanding CDK vs AWS CLI — For This Project

## The Core Difference

| | AWS CLI | CDK (Cloud Development Kit) |
|---|---|---|
| **Style** | Imperative — you tell AWS *what to do* | Declarative — you tell AWS *what you want to exist* |
| **State** | Stateless — you run commands, you get output. No memory of what happened. | Stateful — CDK generates CloudFormation stacks. AWS tracks every resource it created for you. |
| **Update/Rollback** | Manual — if step 4 of 7 fails, steps 1–3 are already done. You clean up manually. | Automatic — CloudFormation rolls back the whole stack if anything fails. |
| **Destroy** | You must remember every resource you created and delete them one by one. | `cdk destroy` tears down everything in one command. |
| **Preview** | No preview. You run the command and hope. | `cdk diff` shows exactly what will change before you deploy. |

---

## Concrete Comparison — This Project

Let's compare what it would take to set up our daily lifecycle policy applier using **CLI from scratch vs CDK**.

### What this project creates

```
1. IAM Role        → lets Lambda talk to ECR + write logs
2. IAM Policy       → scoped ECR permissions (Describe, Get, Put LifecyclePolicy)
3. Lambda Function  → the Python code that scans repos and applies the policy
4. EventBridge Rule → cron trigger: daily at midnight UTC
5. Lambda Permission → allows EventBridge to invoke the Lambda
```

### Approach A — Pure AWS CLI (bash script)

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

# Step 4: Wait for IAM propagation (yes, you need a sleep here!)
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

**Problems with this approach:**

1. **9 manual steps** — miss one, and things break silently.
2. **Sleep hack** for IAM propagation — unreliable; sometimes 10s isn't enough.
3. **ARNs are hardcoded** — every command references an ARN from a previous command. Typo one account ID and you get a cryptic error.
4. **No cleanup path** — to destroy this, you need 5+ `aws delete-*` commands in reverse order, and you'll probably forget the inline policy.
5. **Update = destroy + recreate** — want to change the timeout from 30s to 60s? You must `aws lambda update-function-configuration`. Want to change the cron to 8 AM? `aws events put-rule` again. Each change is a separate command you must remember and correctly sequence. Want to add a new IAM permission? Find the role ARN, compose the JSON, run the command.
6. **No versioning** — the bash script is your only record. If someone runs it twice, it creates duplicate resources or fails with "already exists" errors.
7. **No diff** — you can't preview what will happen before running `aws iam create-role`.
8. **Error recovery** — if step 6 succeeds but step 7 fails, you have a Lambda with no trigger. The IAM role exists. The inline policy exists. You now have orphaned resources that cost nothing but clutter your account forever until you manually find and delete them.

### Approach B — CDK (what we built)

```python
# ecr_lifecycle_stack.py — the ENTIRE definition, all 5 resources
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

**How CDK solves every CLI problem:**

| CLI Problem | CDK Solution |
|---|---|
| 9 manual steps | 1 file, ~20 lines of Python. CDK figures out the order. |
| IAM propagation sleep | CDK handles creation order: Role → Policy → Lambda → Rule → Permission. No sleeps needed. |
| Hardcoded ARNs | CDK uses references (`fn.function_arn`, `rule.rule_arn`). No copy-paste. |
| No cleanup path | `cdk destroy` removes everything, in correct reverse order. |
| Updates are painful | Change `timeout=30` to `timeout=60` → run `cdk deploy`. Only the Lambda gets updated. |
| No versioning | Git tracks the CDK code. The code IS the documentation. |
| No diff preview | `cdk diff` shows you exactly what CloudFormation will change. |
| Error recovery | CloudFormation rolls back the entire stack if anything fails. No orphaned resources. |
| Duplicate runs | `cdk deploy` is idempotent. Run it 100 times, nothing breaks. |

---

## Why the Folder Structure?

```
ecr-lifecyclepolicy/
├── policy.json                    ← The lifecycle rules (source of truth)
├── lifecycle-applier.sh           ← Old manual script (kept as fallback/backfill)
├── cdk/                           ← CDK project root (isolated)
│   ├── cdk.json                   ← CDK configuration
│   ├── requirements.txt           ← Python dependencies for CDK code
│   ├── app.py                     ← Entry point: creates the stack
│   ├── ecr_lifecycle_stack.py     ← Stack: defines all AWS resources
│   └── lambda/                    ← Lambda source code (isolated from CDK code)
│       └── index.py               ← The actual Lambda handler
```

### Why separate `cdk/`?

CDK needs its own Python dependencies (`aws-cdk-lib`, `constructs`) that are only used at **build time** to generate the CloudFormation template. These are not needed by the Lambda at runtime. Keeping `cdk/` isolated prevents polluting the Lambda's environment and makes it clear what's infrastructure vs application code.

### Why separate `lambda/`?

When CDK runs `Code.from_asset("lambda")`, it zips that entire directory and uploads it to S3 as the Lambda deployment package. If `index.py` were in the root of `cdk/`, the zip would accidentally include `app.py`, `ecr_lifecycle_stack.py`, `requirements.txt`, etc. — bloating the Lambda package with files it doesn't need and potentially causing confusion.

### What does each file do?

| File | Runs when? | Purpose |
|---|---|---|
| `cdk/app.py` | `cdk deploy` / `cdk synth` | Creates the `EcrLifecycleStack` instance and calls `synth()`. This is the top-level "orchestrator" — the `main()` of your infrastructure. |
| `cdk/ecr_lifecycle_stack.py` | `cdk deploy` / `cdk synth` | Defines WHAT resources exist and their relationships. Think of it as a blueprint. A single app can have multiple stacks (e.g., network stack, database stack, app stack). |
| `cdk/lambda/index.py` | Lambda is triggered (daily midnight) | The actual business logic that runs on AWS. Completely separate from the CDK infrastructure code. |
| `cdk/cdk.json` | `cdk synth` | Tells CDK how to run your app (`"app": "python3 app.py"`) and sets feature flags. |
| `cdk/requirements.txt` | `cdk deploy` (via `pip install`) | CDK's build-time dependencies. Not Lambda dependencies — those are handled by the Lambda runtime being Python 3.12 with boto3 built-in. |

---

## The CDK Deploy Workflow

```
   You write:                          CDK does:
   ──────────                          ─────────

   cdk/lambda/index.py
         │
         ▼
   ecr_lifecycle_stack.py     ──────►  cdk synth
   (Python code: Lambda,              │
    Role, Rule, Permission)           ▼
                              CloudFormation template (JSON)
         │                             │
         ▼                             ▼
   cdk deploy                   CloudFormation orchestrates:
                                   1. Create IAM Role
                                   2. Attach AWSLambdaBasicExecutionRole
                                   3. Create inline ECR policy
                                   4. Zip lambda/ → upload to S3
                                   5. Create Lambda (references S3 key)
                                   6. Create EventBridge Rule
                                   7. Add Lambda as target
                                   8. Add Lambda invoke permission
```

The key insight: **you never interact with CloudFormation JSON directly**. You write Python, and CDK generates the JSON for you. This is why CDK is called an "Infrastructure as Code" framework — you use a real programming language with variables, loops, conditionals, and functions, instead of copy-pasting ARNs across 9 CLI commands.

---

## When Would You Use CLI Over CDK?

CLI still has its place:

- **One-off queries**: `aws ecr describe-repositories` — you'll do this all the time. CDK doesn't replace the CLI for interrogation.
- **Emergency manual fixes**: Something's broken, you need to change a security group NOW.
- **Scripts that are truly one-shot**: If you'll never need to update or destroy the resources, a bash script is fine. (But you almost always need to update or destroy things later.)
- **Learning AWS**: Running CLI commands teaches you the API. CDK abstracts that away. Good to know both.

The old `lifecycle-applier.sh` is a good example of CLI's sweet spot: a quick, one-off script to backfill existing repos. It doesn't need state management because it's just a fire-and-forget loop. But for the ongoing automation (Lambda + rule that lives forever and may need updates), CDK is the right tool.
