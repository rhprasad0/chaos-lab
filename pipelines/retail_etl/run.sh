#!/usr/bin/env bash
set -uo pipefail
export STARTED_AT="$(date -u +%FT%TZ)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
log="$work/run.log"
{
  aws s3 cp --only-show-errors "$PACKAGE_URI" "$work/etl.zip" &&
    unzip -q "$work/etl.zip" -d "$work/package" &&
    cd "$work/package" &&
    timeout "$RUN_TIMEOUT" spark-submit job.py
} 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
if ((status == 0)); then
  aws cloudwatch put-metric-data --namespace "$METRIC_NAMESPACE" --metric-name Succeeded --value 1
  exit 0
fi
aws cloudwatch put-metric-data --namespace "$METRIC_NAMESPACE" --metric-name Failed --value 1
python3 - "$status" "$log" >"$work/event.json" <<'PY'
import json, os, sys
from datetime import datetime, timezone
tail = open(sys.argv[2], "rb").read()[-12000:].decode("utf-8", "replace")
detail = {
    "exit_code": int(sys.argv[1]),
    "command_id": os.environ.get("SSM_COMMAND_ID", ""),
    "instance_id": os.environ.get("AWS_SSM_INSTANCE_ID", ""),
    "started_at": os.environ["STARTED_AT"],
    "failed_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "log_group": os.environ["LOG_GROUP"],
    "log_tail": tail,
}
print(json.dumps([{"Source": os.environ["EVENT_SOURCE"], "DetailType": "Retail ETL Run Failed", "Detail": json.dumps(detail)}]))
PY
failed="$(aws events put-events --entries "file://$work/event.json" --query FailedEntryCount --output text)"
[[ "$failed" == 0 ]] || echo "put-events rejected the failure event: $failed" >&2
exit "$status"
