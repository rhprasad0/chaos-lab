import json
import os
import subprocess
import zipfile
from pathlib import Path

import pytest

RUN = Path(__file__).parents[1] / "retail_etl" / "run.sh"

AWS = """#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "$1 $2" in
  "s3 cp") cp "$PACKAGE_ZIP" "${@: -1}" ;;
  "events put-events") cp "${4#file://}" "$EVENTS"; echo 0 ;;
esac
"""

SPARK_SUBMIT = """#!/usr/bin/env bash
test -f "$1" || { echo "no $1 in $PWD"; exit 2; }
echo "starting $1"
if [[ -n "$FAIL_WITH" ]]; then
  echo "step=transform failed: KeyError: 'Price'" >&2
  exit "$FAIL_WITH"
fi
echo "cleaned=10 loaded=10"
"""


def run(tmp_path, fail_with):
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name, body in (("aws", AWS), ("spark-submit", SPARK_SUBMIT)):
        (bin_dir / name).write_text(body)
        (bin_dir / name).chmod(0o755)
    package = tmp_path / "etl.zip"
    with zipfile.ZipFile(package, "w") as archive:
        archive.writestr("job.py", "")
    env = {
        **os.environ,
        "PATH": f"{bin_dir}:{os.environ['PATH']}",
        "CALLS": str(tmp_path / "calls"),
        "EVENTS": str(tmp_path / "events.json"),
        "PACKAGE_ZIP": str(package),
        "PACKAGE_URI": "s3://artifacts/etl.zip",
        "RUN_TIMEOUT": "60",
        "METRIC_NAMESPACE": "ChaosLab/test",
        "EVENT_SOURCE": "chaos-lab.test",
        "LOG_GROUP": "/chaos-lab/test",
        "FAIL_WITH": fail_with,
        "SSM_COMMAND_ID": "6c9316b6-1272-4779-b56d-99ab5054e6d9",
        "AWS_SSM_INSTANCE_ID": "i-0123456789abcdef0",
    }
    result = subprocess.run(["bash", str(RUN)], env=env, capture_output=True, text=True)
    return result, (tmp_path / "calls").read_text().splitlines()


def test_success_reports_succeeded_and_no_event(tmp_path):
    result, calls = run(tmp_path, "")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "cleaned=10 loaded=10" in result.stdout
    assert calls[-1] == "cloudwatch put-metric-data --namespace ChaosLab/test --metric-name Succeeded --value 1"
    assert not (tmp_path / "events.json").exists()


@pytest.mark.parametrize("code", ["1", "137"])
def test_failure_reports_failed_and_sends_the_output_tail(tmp_path, code):
    result, calls = run(tmp_path, code)
    assert result.returncode == int(code)
    assert "cloudwatch put-metric-data --namespace ChaosLab/test --metric-name Failed --value 1" in calls
    [entry] = json.loads((tmp_path / "events.json").read_text())
    assert entry["Source"] == "chaos-lab.test"
    assert entry["DetailType"] == "Retail ETL Run Failed"
    detail = json.loads(entry["Detail"])
    assert detail["exit_code"] == int(code)
    assert detail["log_group"] == "/chaos-lab/test"
    assert detail["command_id"] == "6c9316b6-1272-4779-b56d-99ab5054e6d9"
    assert detail["instance_id"] == "i-0123456789abcdef0"
    assert detail["started_at"] <= detail["failed_at"]
    assert detail["failed_at"].endswith("Z")
    assert "step=transform failed: KeyError: 'Price'" in detail["log_tail"]
