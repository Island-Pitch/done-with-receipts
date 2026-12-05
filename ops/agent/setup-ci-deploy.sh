#!/usr/bin/env bash
# One-time: let CI deploy the agent WITHOUT storing cloud keys anywhere.
#
# CI authenticates with a short-lived OIDC token that the cloud provider trusts
# because of a role whose trust policy names this repository and nothing else.
# There is no access key to leak, rotate, or find in a log.
#
#   ops/agent/setup-ci-deploy.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/agent/config.sh"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
ROLE="${AGENT_NAME}-ci-deploy"
PROVIDER="arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com"

aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER" >/dev/null 2>&1 || {
  echo "creating the OIDC provider"
  aws iam create-open-id-connect-provider \
    --url https://token.actions.githubusercontent.com \
    --client-id-list sts.amazonaws.com \
    --thumbprint-list 6938fd4d98bab03faadb97b34396831e3780aea1 >/dev/null
}

# `sub` is pinned to THIS repository's main branch. Without the repository any
# repository on the forge could assume the role; without the branch, any branch
# or pull request in this one could push an image and redeploy the agent.
TRUST="$(cat <<JSON
{"Version":"2012-10-17","Statement":[{
  "Effect":"Allow",
  "Principal":{"Federated":"$PROVIDER"},
  "Action":"sts:AssumeRoleWithWebIdentity",
  "Condition":{
    "StringEquals":{"token.actions.githubusercontent.com:aud":"sts.amazonaws.com",
                    "token.actions.githubusercontent.com:sub":"repo:$AGENT_GITHUB_REPO:ref:refs/heads/main"}}}]}
JSON
)"
aws iam create-role --role-name "$ROLE" --assume-role-policy-document "$TRUST" >/dev/null 2>&1 \
  || aws iam update-assume-role-policy --role-name "$ROLE" --policy-document "$TRUST" >/dev/null

# SCOPED: push this one image repository, update this one function, read the
# function's own config. Deliberately NOT iam:*, NOT lambda:* on everything, and
# NOT any schedule API — CI must not be able to change when the agent runs.
POLICY="$(cat <<JSON
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["ecr:GetAuthorizationToken"],"Resource":"*"},
 {"Effect":"Allow","Action":["ecr:BatchCheckLayerAvailability","ecr:CompleteLayerUpload",
   "ecr:InitiateLayerUpload","ecr:PutImage","ecr:UploadLayerPart","ecr:BatchGetImage",
   "ecr:GetDownloadUrlForLayer"],
  "Resource":"arn:aws:ecr:$AWS_REGION:$ACCOUNT:repository/$ECR_REPO"},
 {"Effect":"Allow","Action":["lambda:UpdateFunctionCode","lambda:GetFunction",
   "lambda:GetFunctionConfiguration","lambda:InvokeFunction"],
  "Resource":"arn:aws:lambda:$AWS_REGION:$ACCOUNT:function:$AGENT_NAME"}]}
JSON
)"
aws iam put-role-policy --role-name "$ROLE" \
  --policy-name "${AGENT_NAME}-ci-deploy" --policy-document "$POLICY" >/dev/null

echo "role ready: arn:aws:iam::$ACCOUNT:role/$ROLE"
echo
echo "add it to the repository as a variable (NOT a secret — it is not one):"
echo "  gh variable set AWS_DEPLOY_ROLE_ARN --body arn:aws:iam::$ACCOUNT:role/$ROLE"
