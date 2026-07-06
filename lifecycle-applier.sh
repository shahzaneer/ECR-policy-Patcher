#!/bin/bash
set -euo pipefail

echo "========================================"
echo "  ECR Lifecycle Policy Deployment"
echo "========================================"

# Read repos into an array to handle whitespace safely
repos=$(aws ecr describe-repositories --query "repositories[*].repositoryName" --output text)

for repo in $repos; do
  echo "Repository: $repo"

  # Check if a lifecycle policy already exists. 
  # We redirect stderr to dev/null so it doesn't print messy AWS errors if it's missing.
  if aws ecr get-lifecycle-policy --repository-name "$repo" > /dev/null 2>&1; then
    echo "SKIP: Policy already exists on $repo."
  else
    echo "No policy found. Applying lifecycle policy..."
    if aws ecr put-lifecycle-policy \
        --repository-name "$repo" \
        --lifecycle-policy-text file://policy.json; then
      echo "SUCCESS: Policy applied to $repo"
    else
      echo "FAILED: Policy not applied to $repo"
    fi
  fi

  echo "----------------------------------------"
done

echo "Deployment completed."
