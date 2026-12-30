#!/usr/bin/env bash
# Build the image, push it, point the function at it, self-test, roll back on
# failure. CI runs the same steps (see .github/workflows/deploy-agent-lambda.yml);
# this is the hand-run version for the first deploy and for emergencies.
#
#   ops/agent/deploy-lambda.sh            # build, push, update, self-test
#   ops/agent/deploy-lambda.sh --rollback # go back to the previous image
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
. "$ROOT/ops/agent/config.sh"
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
REGISTRY="$ACCOUNT.dkr.ecr.$AWS_REGION.amazonaws.com"
IMAGE="$REGISTRY/$ECR_REPO"
SHA="$(git -C "$ROOT" rev-parse --short HEAD)"

prev_image () {
  aws lambda get-function-configuration --function-name "$AGENT_NAME" \
    --region "$AWS_REGION" --query 'ImageUri' --output text
}

if [ "${1:-}" = "--rollback" ]; then
  # :previous is moved to the outgoing digest on every successful deploy below,
  # so a rollback needs no digest archaeology.
  echo "rolling back to $IMAGE:previous"
  aws lambda update-function-code --function-name "$AGENT_NAME" \
    --image-uri "$IMAGE:previous" --region "$AWS_REGION" --no-cli-pager >/dev/null
  aws lambda wait function-updated --function-name "$AGENT_NAME" --region "$AWS_REGION"
  echo "rolled back"
  exit 0
fi

# This client's own GitHub login, limited to its one repository. The first run
# opens a page for an organization owner to click Create and Install; later runs
# only check that it still reaches that repository and nothing else.
if [ -n "$AGENT_GITHUB_REPO" ]; then
  AWS_REGION="$AWS_REGION" python3 "$ROOT/ops/agent/github_app.py" setup --repo "$AGENT_GITHUB_REPO" \
    --name "$GITHUB_APP_NAME" --prefix "$SECRET_PREFIX" --account "$ACCOUNT"
fi

OLD="$(prev_image || true)"
echo "building $IMAGE:$SHA"
aws ecr get-login-password --region "$AWS_REGION" \
  | docker login --username AWS --password-stdin "$REGISTRY"
docker build --platform "linux/$AGENT_IMAGE_ARCH" \
  --build-arg "AGENT_REPO_SHA=$SHA" \
  --build-arg "SHELL_TIER_HOSTS=${SHELL_TIER_HOST:-}" \
  -t "$AGENT_NAME:local" -t "$IMAGE:$SHA" -t "$IMAGE:latest" \
  -f "$ROOT/ops/agent/Dockerfile" "$ROOT"

# Local checks BEFORE the push: everything here is free, and every one of these
# failures would otherwise surface as an opaque platform INIT error.
"$ROOT/ops/agent/image-smoke.sh" "$AGENT_NAME:local"

docker push "$IMAGE:$SHA"
docker push "$IMAGE:latest"

echo "pointing $AGENT_NAME at :$SHA"
aws lambda update-function-code --function-name "$AGENT_NAME" \
  --image-uri "$IMAGE:$SHA" --region "$AWS_REGION" --no-cli-pager >/dev/null
aws lambda wait function-updated --function-name "$AGENT_NAME" --region "$AWS_REGION"

# The self-test is the deploy gate. It claims no ticket and writes nothing, so
# it is safe to run on every deploy — and it is the only check that exercises
# the real credentials and the real network path from inside the sandbox.
echo "self-testing"
OUT="$(mktemp)"
aws lambda invoke --function-name "$AGENT_NAME" --region "$AWS_REGION" \
  --payload "$(printf '%s' '{"selftest":true}' | base64)" --no-cli-pager "$OUT" >/dev/null
VERDICT="$(jq -r '.status // "error"' "$OUT" 2>/dev/null || echo error)"
jq . "$OUT" 2>/dev/null || cat "$OUT"

case "$VERDICT" in
  ok)       echo "deploy ok" ;;
  degraded) echo "deploy ok, DEGRADED — a tier is down but the image is sound (see detail above)" ;;
  *)        echo "::error:: self-test returned '$VERDICT' — rolling back"
            [ -n "$OLD" ] && aws lambda update-function-code --function-name "$AGENT_NAME" \
              --image-uri "$OLD" --region "$AWS_REGION" --no-cli-pager >/dev/null
            exit 1 ;;
esac

# Tag the image we just replaced as :previous, so --rollback above works.
if [ -n "$OLD" ] && [ "$OLD" != "None" ]; then
  OLD_TAG="${OLD##*:}"
  MANIFEST="$(aws ecr batch-get-image --repository-name "$ECR_REPO" --region "$AWS_REGION" \
    --image-ids "imageTag=$OLD_TAG" --query 'images[0].imageManifest' --output text 2>/dev/null || true)"
  [ -n "$MANIFEST" ] && [ "$MANIFEST" != "None" ] && aws ecr put-image \
    --repository-name "$ECR_REPO" --region "$AWS_REGION" --image-tag previous \
    --image-manifest "$MANIFEST" >/dev/null 2>&1 || true
fi
