import base64
import gzip
import json
import os

import boto3

firehose = boto3.client("firehose")
AUDIT_PREFIX = "kube-apiserver-audit"
AUDIT_STREAM = os.environ["AUDIT_FIREHOSE"]
OTHER_STREAM = os.environ["OTHER_FIREHOSE"]


def handler(event, _context):
    raw = gzip.decompress(base64.b64decode(event["awslogs"]["data"]))
    message = json.loads(raw)
    stream_name = message.get("logStream", "")
    target = AUDIT_STREAM if stream_name.startswith(AUDIT_PREFIX) else OTHER_STREAM
    records = []
    for item in message.get("logEvents", []):
        line = item.get("message", "")
        if not line.endswith("\n"):
            line += "\n"
        records.append({"Data": line.encode("utf-8")})
    for start in range(0, len(records), 500):
        response = firehose.put_record_batch(
            DeliveryStreamName=target,
            Records=records[start : start + 500],
        )
        failed = response.get("FailedPutCount", 0)
        if failed:
            raise RuntimeError(f"Firehose rejected {failed} records for {target}")
    return {"logStream": stream_name, "records": len(records)}
