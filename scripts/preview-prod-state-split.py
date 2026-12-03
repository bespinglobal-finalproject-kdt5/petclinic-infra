#!/usr/bin/env python3
"""Plan both roots on a private local copy and print only resource addresses."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[1]


def inventory(snapshot):
    resources = json.loads(snapshot.read_text())["resources"]
    addresses = set()
    for resource in resources:
        if resource["mode"] != "managed":
            continue
        prefix = resource.get("module", "")
        addr = ".".join(filter(None, [prefix, resource["type"], resource["name"]]))
        for instance in resource["instances"]:
            key = instance.get("index_key")
            suffix = "" if key is None else "[" + json.dumps(key, ensure_ascii=False) + "]"
            if instance.get("deposed") or addr + suffix in addresses:
                raise RuntimeError("Resolve deposed or duplicate objects before partitioning")
            addresses.add(addr + suffix)
    return addresses


def local_plan(cwd, env, inputs, scratch, name, destroy=False):
    plan = scratch / f"{name}.plan"
    command = ["terraform", "plan", "-input=false", "-no-color", f"-out={plan}"]
    if destroy:
        command.append("-destroy")
    command.extend(f"-var-file={path}" for path in inputs)
    # CLI errors can contain secret inputs. Only print diagnostic titles.
    with tempfile.TemporaryFile() as errors:
        result = subprocess.run(command, cwd=cwd, env=env, stdout=subprocess.DEVNULL, stderr=errors)
        if result.returncode:
            errors.seek(0)
            for line in errors.read().decode(errors="replace").splitlines():
                if line.startswith("Error:"):
                    print(line, flush=True)
            raise RuntimeError(f"{name} plan failed")
    document = json.loads(subprocess.check_output(
        ["terraform", "show", "-json", str(plan)], cwd=cwd, env=env
    ))
    changes = {}
    for resource in document.get("resource_changes", []):
        if resource["mode"] == "managed":
            changes[resource["address"]] = resource["change"]["actions"]
    counts = Counter(action for actions in changes.values() for action in actions if action != "no-op")
    print(name, dict(counts), flush=True)
    for addr, actions in sorted(changes.items()):
        if actions != ["no-op"]:
            print(" ", "/".join(actions), addr, flush=True)
    for resource in document.get("resource_changes", []):
        c = resource["change"]
        if c["actions"] == ["update"]:
            before, after = c["before"] or {}, c["after"] or {}
            fields = sorted(k for k in before.keys() | after.keys() if before.get(k) != after.get(k))
            print("  changed fields:", resource["address"], ", ".join(fields), flush=True)
    if not destroy and any("delete" in actions for actions in changes.values()):
        raise RuntimeError(f"{name} proposes deletion or replacement before cutover")
    return document["planned_values"].get("outputs", {}), changes


def preview(source, inputs, scratch):
    states = scratch / "states"
    subprocess.run([str(REPO / "scripts/partition-prod-state.sh"), str(source), str(states)], check=True)
    # Copy the entire infra tree to preserve relative module, policy and template paths.
    infra = scratch / "infra"
    shutil.copytree(REPO / "infra", infra, symlinks=True,
                    ignore=shutil.ignore_patterns(".terraform", "*.tfstate*", "*.zip", "*.tfplan", "terraform.tfvars*"))
    roots = {}
    for name in ("retained", "rebuild"):
        cwd = infra / "envs" / f"aws-prod-{name}"
        (cwd / "backend.tf").write_text('terraform {\n  backend "local" {}\n}\n')
        shutil.copyfile(states / f"{name}.tfstate", cwd / "terraform.tfstate")
        env = dict(os.environ, TF_DATA_DIR=str(scratch / f"data-{name}"), TF_WORKSPACE="default")
        subprocess.run(["terraform", "init", "-input=false", "-lockfile=readonly", "-no-color"],
                       cwd=cwd, env=env, stdout=subprocess.DEVNULL, check=True)
        roots[name] = (cwd, env)
    outputs, _ = local_plan(*roots["retained"], [inputs], scratch, "retained")
    passed = scratch / "retained.tfvars.json"
    passed.write_text(json.dumps({"retained": outputs["rebuild_inputs"]["value"]}))
    rebuild_vars = [inputs, passed]
    _, desired = local_plan(*roots["rebuild"], rebuild_vars, scratch, "rebuild")
    _, changes = local_plan(*roots["rebuild"], rebuild_vars, scratch, "rebuild-destroy", destroy=True)
    expected = inventory(states / "rebuild.tfstate")
    retained = inventory(states / "retained.tfstate")
    deleted = {addr for addr, actions in changes.items() if actions == ["delete"]}
    if deleted != expected or deleted & retained or any(actions != ["delete"] for actions in changes.values()):
        raise RuntimeError("Destroy plan differs from the partitioned inventory")
    # Simulate the next apply without deleting any AWS object: only the temporary local state is cleared.
    (roots["rebuild"][0] / "terraform.tfstate").unlink()
    _, cold = local_plan(*roots["rebuild"], rebuild_vars, scratch, "rebuild-from-empty")
    if {addr for addr, actions in cold.items() if actions == ["create"]} != set(desired):
        raise RuntimeError("Cold rebuild does not create the configured rebuild set")
    print(f"Rebuild deletes {len(deleted)} managed instances; {len(retained)} retained; overlap 0.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("tfvars", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    for key in list(os.environ):
        if key.startswith("TF_CLI_ARGS") or key in {"TF_WORKSPACE", "TF_DATA_DIR"}:
            del os.environ[key]
    with tempfile.TemporaryDirectory(prefix="petclinic-split-preview-") as tmp:
        preview(args.snapshot.resolve(strict=True), args.tfvars.resolve(strict=True), Path(tmp))
