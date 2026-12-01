"""Publish a recovery point only after its database and release files are available."""

import hashlib
import json
import os
import re
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from urllib.request import Request, urlopen

import boto3
from botocore.exceptions import ClientError

ACCOUNT = "723926525504"
REGION = "ap-northeast-2"
DOMAIN = "mission-critical.site"
STATIC = "petclinic-prod-static"
DB = "petclinic-db"
CLUSTER = "petclinic-prod-eks"
NAMESPACE = "petclinic"
PREFIX = "petclinic/recovery/v1"
ID_PATTERN = r"pc-[0-9]{8}-[0-9]{6}-[0-9]+-[0-9]+"
KUBE = Path(os.environ.get("KUBE_REPO", "kubernetes")).resolve()
CHARTS = {
    "aws-load-balancer-controller": "https://aws.github.io/eks-charts",
    "cluster-autoscaler": "https://kubernetes.github.io/autoscaler",
}


def client(name, region=REGION):
    return boto3.client(name, region_name=region)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def fetch(url):
    request = Request(
        url, headers={"Cache-Control": "no-cache", "Accept-Encoding": "identity"}
    )
    with urlopen(request, timeout=25) as response:
        return response.read(), response.headers.get_content_type()


def proof(base_url, owner_id):
    raw, media = fetch(f"{base_url}/petclinic/api/owners/{owner_id}")
    if media != "application/json":
        raise ValueError("The owner endpoint did not return JSON")
    owner = json.loads(raw)
    if owner.get("id") != owner_id or not owner.get("lastName"):
        raise ValueError("Expected owner record is missing")

    # Relational collection order can vary between queries; compare every returned field.
    def canonical(value):
        if isinstance(value, dict):
            return {k: canonical(v) for k, v in value.items()}
        if isinstance(value, list):
            return sorted(
                (canonical(v) for v in value),
                key=lambda v: json.dumps(v, sort_keys=True),
            )
        return value

    return digest(
        json.dumps(canonical(owner), sort_keys=True, ensure_ascii=False).encode()
    )


class Store:
    def __init__(self):
        self.s3 = client("s3")
        self.bucket = os.environ["RECOVERY_BUCKET"]
        if self.bucket == STATIC or not self.bucket:
            raise ValueError("Use a retained recovery bucket outside the workload")
        check = self.s3.get_bucket_versioning(
            Bucket=self.bucket, ExpectedBucketOwner=ACCOUNT
        )
        if check.get("Status") != "Enabled":
            raise ValueError("Recovery bucket versioning must be Enabled")

    def write(self, key, data):
        result = self.s3.put_object(
            Bucket=self.bucket,
            Key=key,
            Body=data,
            IfNoneMatch="*",
            ExpectedBucketOwner=ACCOUNT,
        )
        return {"key": key, "version": result["VersionId"], "sha256": digest(data)}

    def read(self, item):
        obj = self.s3.get_object(
            Bucket=self.bucket,
            Key=item["key"],
            VersionId=item["version"],
            ExpectedBucketOwner=ACCOUNT,
        )
        raw = obj["Body"].read()
        if digest(raw) != item["sha256"]:
            raise ValueError("Recovery file checksum mismatch")
        return raw

    def versions(self):
        items = {}
        pager = self.s3.get_paginator("list_object_versions")
        for page in pager.paginate(Bucket=STATIC, ExpectedBucketOwner=ACCOUNT):
            for item in page.get("Versions", []):
                if item["IsLatest"]:
                    items[item["Key"]] = item["VersionId"]
        if "index.html" not in items or not any(k.endswith(".js") for k in items):
            raise ValueError("Incomplete static release in S3")
        return items

    def capture_site(self, point_id):
        sources = self.versions()
        result = {}
        for key, version in sources.items():
            obj = self.s3.get_object(
                Bucket=STATIC, Key=key, VersionId=version, ExpectedBucketOwner=ACCOUNT
            )
            data = obj["Body"].read()
            item = self.write(f"{PREFIX}/objects/{point_id}/site/{key}", data)
            item["headers"] = {
                k: obj[k]
                for k in (
                    "ContentType",
                    "CacheControl",
                    "ContentEncoding",
                    "ContentLanguage",
                    "ContentDisposition",
                    "Metadata",
                )
                if k in obj
            }
            result[key] = item
        if sources != self.versions():
            raise ValueError("Website changed during capture. Run checkpoint again.")
        return result

    def restore_site(self, site):
        # Publish the entry page only after every referenced release file.
        for key in sorted(site, key=lambda k: k == "index.html"):
            item = site[key]
            self.s3.put_object(
                Bucket=STATIC,
                Key=key,
                Body=self.read(item),
                ExpectedBucketOwner=ACCOUNT,
                **item["headers"],
            )

    def load(self, selected):
        folder = f"{PREFIX}/completed/"
        if selected == "latest":
            pages = self.s3.get_paginator("list_objects_v2").paginate(
                Bucket=self.bucket, Prefix=folder, ExpectedBucketOwner=ACCOUNT
            )
            ids = [
                i["Key"][len(folder) : -5]
                for page in pages
                for i in page.get("Contents", [])
                if i["Key"].endswith(".json")
            ]
            selected = max((i for i in ids if re.fullmatch(ID_PATTERN, i)), default="")
        if not re.fullmatch(ID_PATTERN, selected):
            raise ValueError("No matching completed checkpoint")
        point = json.loads(
            self.s3.get_object(
                Bucket=self.bucket,
                Key=folder + selected + ".json",
                ExpectedBucketOwner=ACCOUNT,
            )["Body"].read()
        )
        if point["id"] != selected or point["account"] != ACCOUNT:
            raise ValueError("Checkpoint identity mismatch")
        validate_snapshot(point)
        return point


def validate_snapshot(point):
    snap = client("rds").describe_db_snapshots(DBSnapshotIdentifier=point["snapshot"])[
        "DBSnapshots"
    ][0]
    if not (
        snap["Status"] == "available"
        and snap["SnapshotType"] == "manual"
        and snap["DBInstanceIdentifier"] == DB
        and snap["Engine"] == "postgres"
        and snap["Encrypted"]
        and snap["DbiResourceId"] == point["source_db_resource_id"]
        and snap["DBSnapshotIdentifier"] == point["id"]
        and snap["DBSnapshotArn"]
        == f"arn:aws:rds:{REGION}:{ACCOUNT}:snapshot:{point['id']}"
    ):
        raise ValueError(
            "Snapshot must be the available encrypted PetClinic checkpoint"
        )


def database():
    try:
        return client("rds").describe_db_instances(DBInstanceIdentifier=DB)[
            "DBInstances"
        ][0]
    except ClientError as e:
        if e.response["Error"]["Code"] == "DBInstanceNotFound":
            return None
        raise


def capture(store, images, releases, work, db_fingerprint):
    db = database()
    if not db or db["DBInstanceStatus"] != "available" or not db["StorageEncrypted"]:
        raise ValueError("Source DB is not ready for checkpoint")
    owner_id = int(os.environ.get("OWNER_ID") or "1")
    if owner_id < 1:
        raise ValueError("Use the ID of a real, existing owner")
    basis = f"https://{DOMAIN}"
    fingerprint = proof(basis, owner_id)
    table_hash = db_fingerprint(db["Endpoint"]["Address"])
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
    name = (
        f"pc-{stamp}-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}"
    )
    rds = client("rds")
    snap = rds.create_db_snapshot(
        DBInstanceIdentifier=DB,
        DBSnapshotIdentifier=name,
        Tags=[{"Key": "Purpose", "Value": "petclinic-recovery"}],
    )["DBSnapshot"]
    point = {
        "id": name,
        "account": ACCOUNT,
        "snapshot": snap["DBSnapshotArn"],
        "source_db_resource_id": db["DbiResourceId"],
        "table_hash": table_hash,
        "owner_id": owner_id,
        "owner_hash": fingerprint,
        "images": images,
        "releases": releases,
        "kube_revision": subprocess.check_output(
            ["git", "-C", str(KUBE), "rev-parse", "HEAD"], text=True
        ).strip(),
    }
    point["site"] = store.capture_site(name)
    point["charts"] = {}
    for chart, url in CHARTS.items():
        version = releases[chart]["version"]
        subprocess.run(
            [
                "helm",
                "pull",
                chart,
                "--repo",
                url,
                "--version",
                version,
                "--destination",
                str(work),
            ],
            check=True,
        )
        data = (work / f"{chart}-{version}.tgz").read_bytes()
        point["charts"][chart] = store.write(
            f"{PREFIX}/objects/{name}/{chart}.tgz", data
        )
    rds.get_waiter("db_snapshot_available").wait(
        DBSnapshotIdentifier=name, WaiterConfig={"Delay": 30, "MaxAttempts": 180}
    )
    validate_snapshot(point)
    if table_hash != db_fingerprint(db["Endpoint"]["Address"]):
        raise ValueError("Database changed during checkpoint; retry in a write pause")
    if fingerprint != proof(basis, owner_id):
        raise ValueError("Owner verification record changed during checkpoint")
    store.write(f"{PREFIX}/completed/{name}.json", json.dumps(point).encode())
    return name
