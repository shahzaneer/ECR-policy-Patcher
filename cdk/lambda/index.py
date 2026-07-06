import json
import boto3

POLICY = {
    "rules": [
        {
            "rulePriority": 1,
            "description": "Keep only last 10 tagged images per repository",
            "selection": {
                "tagStatus": "tagged",
                "tagPatternList": ["*"],
                "countType": "imageCountMoreThan",
                "countNumber": 10,
            },
            "action": {"type": "expire"},
        }
    ]
}

ecr = boto3.client("ecr")


def handler(event, context):
    applied_count = 0
    skipped_count = 0
    error_count = 0

    paginator = ecr.get_paginator("describe_repositories")
    for page in paginator.paginate():
        for repo in page["repositories"]:
            repo_name = repo["repositoryName"]

            try:
                ecr.get_lifecycle_policy(repositoryName=repo_name)
                print(f"SKIP: {repo_name} (policy already exists)")
                skipped_count += 1
            except ecr.exceptions.LifecyclePolicyNotFoundException:
                try:
                    ecr.put_lifecycle_policy(
                        repositoryName=repo_name,
                        lifecyclePolicyText=json.dumps(POLICY),
                    )
                    print(f"APPLIED: {repo_name}")
                    applied_count += 1
                except Exception as e:
                    print(f"ERROR: {repo_name} — {str(e)}")
                    error_count += 1

    print(
        f"SUMMARY: applied={applied_count} skipped={skipped_count} errors={error_count}"
    )
