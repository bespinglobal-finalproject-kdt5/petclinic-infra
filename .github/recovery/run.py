"""Same-account recovery orchestration. Never destroy or replace a surviving database."""

import json
import os
from pathlib import Path
import re
import subprocess as sp
import tempfile
import time

import cluster
from data_check import fingerprint
from checkpoint import (
    ACCOUNT,
    DOMAIN,
    KUBE,
    Store,
    capture,
    client,
    database,
    digest,
    fetch,
    proof,
)

ROOT = Path("infra/envs/aws-prod").resolve()
DB_ADDR = "module.seoul_vpc1.aws_db_instance.petclinic"
ORIGIN = "module.cloudfront.aws_cloudfront_vpc_origin.eks[0]"
WRITER_ATTACHMENTS = {
    "module.seoul_vpc1.aws_lb_target_group_attachment.rds_writer",
    "module.seoul_vpc1.aws_lb_target_group_attachment.static_rds_writer[0]",
}
STATE_KEY = "petclinic/aws-prod/terraform.tfstate"
FOUNDATION = [
    "module.seoul_vpc1",
    "module.seoul_vpc2",
    "module.eks",
    "module.connectivity",
    "module.cloudfront.aws_acm_certificate_validation.alb",
    "module.cloudfront.aws_s3_bucket_versioning.static",
]


def inspect_changes(resources, snapshot, allow_detach=False, protect_database=False):
    changes = []
    for resource in resources:
        if resource["mode"] != "managed":
            continue
        addr, change = resource["address"], resource["change"]
        actions = change["actions"]
        if actions == ["no-op"]:
            continue
        if "delete" in actions and not (
            (addr == ORIGIN and allow_detach and actions == ["delete"])
            or (addr in WRITER_ATTACHMENTS and set(actions) == {"create", "delete"})
        ):
            raise ValueError(f"Refusing deletion or replacement of {addr}")
        if addr == DB_ADDR:
            if protect_database:
                raise ValueError(
                    "DB change during access preparation; preserving existing database"
                )
            if (
                "create" in actions
                and change["after"].get("snapshot_identifier") != snapshot
            ):
                raise ValueError("Refusing an empty DB creation")
            if actions == ["update"]:
                # Full recovery may encounter the production backup retention change.
                before, after = change["before"], change["after"]
                changed = {
                    k for k in before.keys() & after.keys() if before[k] != after[k]
                }
                if changed - {
                    "backup_retention_period",
                    "tags",
                    "tags_all",
                    "latest_restorable_time",
                }:
                    raise ValueError(
                        "Unexpected change to a surviving DB; review outside recovery"
                    )
        changes.append((addr, actions))
    return changes


class Terraform:
    def __init__(self, work, layout="legacy"):
        if layout not in ("legacy", "retained", "rebuild"):
            raise ValueError("Unknown recovery state")
        self.root = ROOT if layout == "legacy" else ROOT.with_name(f"aws-prod-{layout}")
        state_key = STATE_KEY if layout == "legacy" else f"petclinic/aws-prod/{layout}.tfstate"
        self.work = work
        self.inputs = work / "base.tfvars"
        self.inputs.write_text(os.environ["AWS_TF_VARS"])
        bucket = os.environ.get("STATE_BUCKET") or "petclinic-prod-tfstate-seoul"
        # Recovery assumes the retained mapping; creating resources against empty state is unsafe.
        client("s3").head_object(
            Bucket=bucket, Key=state_key, ExpectedBucketOwner=ACCOUNT
        )
        self.call(
            "init",
            "-input=false",
            "-lockfile=readonly",
            f"-backend-config=bucket={bucket}",
        )
        # An adopted rebuild key may be empty after an approved workload destroy.
        if layout != "rebuild" and not self.call("state", "list", quiet=True).strip():
            raise ValueError("Workload state is empty")

    def call(self, *args, quiet=False):
        result = sp.run(
            ["terraform", *args],
            cwd=self.root,
            check=True,
            stdout=sp.PIPE if quiet else None,
            text=True,
        )
        return result.stdout

    def outputs(self):
        return {
            k: v["value"]
            for k, v in json.loads(self.call("output", "-json", quiet=True)).items()
        }

    def stage(
        self,
        point,
        variables,
        *,
        targets=(),
        detach=False,
        preview=False,
        protect_database=False,
    ):
        overlay = self.work / "overlay.tfvars.json"
        overlay.write_text(json.dumps(variables))
        plan = self.work / "phase.tfplan"
        result = sp.run(
            [
                "terraform",
                "plan",
                "-input=false",
                "-lock-timeout=5m",
                "-no-color",
                f"-var-file={self.inputs}",
                f"-var-file={overlay}",
                f"-out={plan}",
                *["-target=" + t for t in targets],
            ],
            cwd=self.root,
            capture_output=True,
            text=True,
        )
        if result.returncode:
            # Do not print tfvars, plan data, user_data or sensitive diagnostic context.
            messages = re.findall(r"^Error: (.*)$", result.stderr, re.M)
            raise RuntimeError(
                f"Terraform plan failed: {', '.join(messages) or 'check permissions and inputs'}"
            )
        data = json.loads(self.call("show", "-json", str(plan), quiet=True))
        changes = inspect_changes(
            data.get("resource_changes", []),
            point["snapshot"],
            detach,
            protect_database,
        )
        for addr, actions in changes:
            print(f"  {'/'.join(actions)} {addr}", flush=True)
        if not preview:
            # Apply even no-op resource plans: imports and updated outputs can be present.
            result = sp.run(
                [
                    "terraform",
                    "apply",
                    "-input=false",
                    "-lock-timeout=5m",
                    "-no-color",
                    str(plan),
                ],
                cwd=self.root,
                capture_output=True,
                text=True,
            )
            if result.returncode:
                messages = re.findall(r"^Error: (.*)$", result.stderr, re.M)
                raise RuntimeError("Terraform apply failed: " + ", ".join(messages))
        plan.unlink()
        return data


def old_origin_arn(tf):
    # Read only this state's VPC origin, even if the old ALB has already disappeared.
    state = json.loads(tf.call("show", "-json", quiet=True))
    for module in (
        state.get("values", {}).get("root_module", {}).get("child_modules", [])
    ):
        for resource in module.get("resources", []):
            if resource["address"] == ORIGIN:
                return resource["values"]["vpc_origin_endpoint_config"][0]["arn"]
    return None


def waf_id():
    waf = client("wafv2", "us-east-1")
    options = {"Scope": "CLOUDFRONT"}
    while True:
        page = waf.list_web_acls(**options)
        for acl in page["WebACLs"]:
            if acl["Name"] == "CreatedByCloudFront-39992858":
                return f"{acl['Id']}/{acl['Name']}/CLOUDFRONT@us-east-1"
        if not page.get("NextMarker"):
            return None
        options["NextMarker"] = page["NextMarker"]


def verify_public(point):
    for _ in range(30):
        try:
            index, media = fetch(f"https://{DOMAIN}/petclinic/")
            if (
                media == "text/html"
                and digest(index) == point["site"]["index.html"]["sha256"]
                and proof(f"https://{DOMAIN}", point["owner_id"]) == point["owner_hash"]
            ):
                return
        except OSError:
            pass
        time.sleep(10)
    raise RuntimeError("Public SPA or restored owner fingerprint did not match")


def check_images(images, work):
    # Check that the retained GHCR digests can actually be pulled before recovery writes.
    config = work / "docker"
    config.mkdir(exist_ok=True)
    (config / "config.json").write_text(os.environ["GHCR_PULL_CONFIG"])
    for app in ("was", "web"):
        ref = images[app]
        if not re.fullmatch(
            rf"ghcr.io/bespinglobal-finalproject-kdt5/petclinic-{app}@sha256:[a-f0-9]{{64}}",
            ref,
        ):
            raise ValueError(f"Unexpected immutable {app} image reference")
        sp.run(
            ["docker", "--config", str(config), "buildx", "imagetools", "inspect", ref],
            check=True,
            stdout=sp.DEVNULL,
        )


def recover(store, tf, work, operation, rebuild=None):
    point = store.load(os.environ.get("CHECKPOINT") or "latest")
    print("Selected completed checkpoint", point["id"], flush=True)
    check_images(point["images"], work)
    for item in [*point["charts"].values(), *point["site"].values()]:
        store.read(item)
    if not re.fullmatch(r"[a-f0-9]{40}", point["kube_revision"]):
        raise ValueError("Invalid Kubernetes revision")
    sp.run(
        [
            "git",
            "-C",
            str(KUBE),
            "fetch",
            "--depth=1",
            "origin",
            point["kube_revision"],
        ],
        check=True,
    )
    sp.run(
        ["git", "-C", str(KUBE), "checkout", "--detach", point["kube_revision"]],
        check=True,
    )
    db = database()
    if db and db["DBInstanceStatus"] not in ("available", "backing-up"):
        raise ValueError("Existing DB is transitioning; wait and rerun")
    expected = point["snapshot"]
    base = {
        "db_master_password": os.environ["RDS_MASTER_PASSWORD"],
        "restore_snapshot_identifier": expected,
        "existing_waf_import_id": waf_id(),
        "cloudfront_enabled": False,
        "eks_alb_arn": None,
    }
    if db and operation == "restore":
        # The public edge can be broken or point at the wrong origin. Inspect the DB
        # directly before any workload or DB change, rebuilding only its access path.
        tf.stage(
            point,
            base,
            targets=["module.seoul_vpc2", "module.connectivity"],
            protect_database=True,
        )
        instance = tf.outputs()["management_instance_id"]
        if fingerprint(instance, db["Endpoint"]["Address"]) != point["table_hash"]:
            raise ValueError(
                "Surviving DB differs from checkpoint; DB and traffic preserved"
            )
    old = old_origin_arn(tf)
    targets = FOUNDATION
    if rebuild is not None:
        targets = [*FOUNDATION, "module.cloudfront.data.aws_ec2_managed_prefix_list.cloudfront_origin"]
    tf.stage(point, base, targets=targets, preview=operation == "preview")
    if operation == "preview":
        if rebuild is not None:
            rebuild.stage(point, {"retained": tf.outputs()["rebuild_inputs"]}, preview=True)
        return f"Verified checkpoint {point['id']} and foundation plan; cluster and edge are checked during restore."
    settings = tf.outputs()
    ec2 = client("ec2")
    prefix = ec2.describe_managed_prefix_lists(
        Filters=[
            {
                "Name": "prefix-list-name",
                "Values": ["com.amazonaws.global.cloudfront.origin-facing"],
            }
        ]
    )["PrefixLists"][0]["PrefixListId"]
    host = database()["Endpoint"]["Address"]
    if fingerprint(settings["management_instance_id"], host) != point["table_hash"]:
        raise ValueError(
            "Clinical database differs from checkpoint; app deployment and edge cutover stopped"
        )
    if rebuild is not None:
        rebuild.stage(point, {"retained": settings["rebuild_inputs"]})
        settings["eks_manual_values"] = rebuild.outputs()["eks_manual_values"]
    with cluster.connect(settings["management_instance_id"], work):
        arn = cluster.deploy(
            point,
            store,
            work,
            settings["eks_manual_values"],
            host,
            settings["seoul_alb_certificate_arn"],
            prefix,
        )
    store.restore_site(point["site"])
    if old and old != arn:
        # AWS requires distribution detachment before updating a VPC origin's endpoint.
        tf.stage(point, base, detach=True)
    tf.stage(
        point,
        {
            **base,
            "cloudfront_enabled": True,
            "eks_alb_arn": arn,
            "serve_static_from_s3": True,
            "serve_spa_from_s3": True,
        },
    )
    dist = tf.outputs()["cloudfront_distribution_id"]
    cf = client("cloudfront")
    cf.get_waiter("distribution_deployed").wait(
        Id=dist, WaiterConfig={"Delay": 30, "MaxAttempts": 100}
    )
    invalidation = cf.create_invalidation(
        DistributionId=dist,
        InvalidationBatch={
            "Paths": {"Quantity": 1, "Items": ["/*"]},
            "CallerReference": "recovery-"
            + os.environ["GITHUB_RUN_ID"]
            + "-"
            + os.environ["GITHUB_RUN_ATTEMPT"],
        },
    )["Invalidation"]["Id"]
    cf.get_waiter("invalidation_completed").wait(DistributionId=dist, Id=invalidation)
    verify_public(point)
    return (
        f"Recovered {point['id']}; public index.html and the checkpoint owner matched."
    )


def main():
    os.umask(0o077)
    operation = os.environ["OPERATION"]
    layout = os.environ.get("AWS_PROD_STATE_LAYOUT") or "legacy"
    if layout not in ("legacy", "split"):
        raise ValueError("Select legacy or split after state cutover")
    if (
        operation not in ("checkpoint", "preview", "restore")
        or os.environ["GITHUB_REF"] != "refs/heads/main"
    ):
        raise ValueError("Select a supported operation on main")
    if client("sts").get_caller_identity()["Account"] != ACCOUNT:
        raise ValueError("Wrong AWS account")
    if operation in ("restore", "preview") and not os.environ.get(
        "RDS_MASTER_PASSWORD"
    ):
        raise ValueError(
            "Set the intended RDS master credential for snapshot restoration"
        )
    if not os.environ.get("GHCR_PULL_CONFIG"):
        raise ValueError("Configure read-only GHCR pull credentials")
    if operation == "restore":
        for key in ("GHCR_PULL_CONFIG", "WAS_DB_USERNAME", "WAS_DB_PASSWORD"):
            if not os.environ.get(key):
                raise ValueError(f"Set {key} in the recovery Environment")
        if (
            not json.loads(os.environ["GHCR_PULL_CONFIG"])
            .get("auths", {})
            .get("ghcr.io")
        ):
            raise ValueError("Missing ghcr.io registry credentials")
    if operation in ("checkpoint", "restore") and not all(
        os.environ.get(k) for k in ("WAS_DB_USERNAME", "WAS_DB_PASSWORD")
    ):
        raise ValueError("Set the PetClinic DB credentials in the recovery Environment")
    store = Store()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        tf = Terraform(work, "retained" if layout == "split" else "legacy")
        if operation == "checkpoint":
            instance = tf.outputs()["management_instance_id"]
            with cluster.connect(instance, work):
                refs = cluster.images()
                releases = cluster.releases()
            check_images(refs, work)
            message = "Completed recovery point: " + capture(
                store, refs, releases, work, lambda host: fingerprint(instance, host)
            )
        else:
            rebuild = Terraform(work, "rebuild") if layout == "split" else None
            message = recover(store, tf, work, operation, rebuild=rebuild)
    print(message)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        summary.write(message + "\n")


if __name__ == "__main__":
    main()
