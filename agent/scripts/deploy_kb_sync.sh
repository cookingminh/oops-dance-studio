#!/usr/bin/env bash
# Package agent/kb_sync and upload it to the oops-kb-sync Lambda.
set -euo pipefail
FUNCTION=oops-kb-sync
REGION=ap-southeast-2
PROFILE=${AWS_PROFILE:-oops}

cd "$(dirname "$0")/../kb_sync"
ZIP="$(mktemp -d)/$FUNCTION.zip"
zip -q "$ZIP" lambda_function.py
unzip -l "$ZIP"
aws lambda update-function-code --profile "$PROFILE" --region "$REGION" \
  --function-name "$FUNCTION" --zip-file "fileb://$ZIP" --no-cli-pager --query "{Size:CodeSize,Update:LastUpdateStatus}"
aws lambda wait function-updated --profile "$PROFILE" --region "$REGION" --function-name "$FUNCTION"
echo "Deployed $FUNCTION"
