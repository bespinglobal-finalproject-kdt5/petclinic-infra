"""Reach the private Kubernetes API through the existing management host over SSM."""

import base64
from contextlib import contextmanager
import json
import os
import re
import signal
import socket
import subprocess as sp
import time

import yaml

from checkpoint import CHARTS, CLUSTER, KUBE, NAMESPACE, REGION, client, proof


def kubectl(*args, data=None, capture=False):
    return sp.run(
        ["kubectl", *args],
        input=data,
        check=True,
        text=True,
        stdout=sp.PIPE if capture else None,
    ).stdout


def kuberesource(*args):
    return json.loads(kubectl(*args, "-o", "json", capture=True))


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


@contextmanager
def forwarding(command):
    with sp.Popen(
        command, stdout=sp.DEVNULL, stderr=sp.DEVNULL, start_new_session=True
    ) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=15)
            except sp.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)


def wait_management(instance):
    ssm = client("ssm")
    for _ in range(90):
        matches = ssm.describe_instance_information(
            Filters=[{"Key": "InstanceIds", "Values": [instance]}]
        )["InstanceInformationList"]
        if matches and matches[0]["PingStatus"] == "Online":
            break
        time.sleep(10)
    else:
        raise TimeoutError("Management instance did not come online in SSM")


@contextmanager
def connect(instance, work):
    eks = client("eks").describe_cluster(name=CLUSTER)["cluster"]
    host = eks["endpoint"].removeprefix("https://")
    local = port()
    wait_management(instance)
    path = work / "kubeconfig"
    os.environ["KUBECONFIG"] = str(path)
    sp.run(
        [
            "aws",
            "eks",
            "update-kubeconfig",
            "--name",
            CLUSTER,
            "--region",
            REGION,
            "--kubeconfig",
            str(path),
        ],
        check=True,
        stdout=sp.DEVNULL,
    )
    config = yaml.safe_load(path.read_text())
    config["clusters"][0]["cluster"].update(
        {"server": f"https://127.0.0.1:{local}", "tls-server-name": host}
    )
    path.write_text(yaml.safe_dump(config))
    args = {"host": [host], "portNumber": ["443"], "localPortNumber": [str(local)]}
    with forwarding(
        [
            "aws",
            "ssm",
            "start-session",
            "--target",
            instance,
            "--document-name",
            "AWS-StartPortForwardingSessionToRemoteHost",
            "--parameters",
            json.dumps(args),
        ]
    ) as tun:
        for _ in range(45):
            if tun.poll() is not None:
                raise RuntimeError(
                    "SSM tunnel stopped; check role and Session Manager plugin"
                )
            ready = sp.run(
                ["kubectl", "--request-timeout=4s", "get", "namespace", "kube-system"],
                stdout=sp.DEVNULL,
                stderr=sp.DEVNULL,
            )
            if ready.returncode == 0:
                break
            time.sleep(3)
        else:
            raise TimeoutError("Private EKS API did not authorize the recovery role")
        yield


def releases():
    installed = json.loads(
        sp.check_output(["helm", "list", "-n", "kube-system", "-o", "json"])
    )
    result = {}
    for chart in CHARTS:
        matches = [
            r
            for r in installed
            if r["chart"].startswith(chart + "-") and r["status"] == "deployed"
        ]
        if len(matches) != 1:
            raise ValueError(f"Expected one deployed {chart} Helm release")
        release = matches[0]
        version = release["chart"][len(chart) + 1 :]
        if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
            raise ValueError(f"Unexpected {chart} version")
        result[chart] = {"name": release["name"], "version": version}
    return result


def images():
    result = {}
    for app in ("was", "web"):
        pods = kuberesource("-n", NAMESPACE, "get", "pod", "-l", f"app={app}")["items"]
        refs = set()
        for pod in pods:
            for c in pod.get("status", {}).get("containerStatuses", []):
                if c["name"] == app and c.get("ready"):
                    image = c["imageID"].removeprefix("docker-pullable://")
                    # containerd may report just the digest.
                    digest = image.rsplit("@", 1)[-1].split("://")[-1]
                    if not re.fullmatch(r"sha256:[a-f0-9]{64}", digest):
                        raise ValueError(f"Missing immutable {app} image digest")
                    spec = next(
                        v["image"]
                        for v in pod["spec"]["containers"]
                        if v["name"] == app
                    )
                    repo = spec.split("@")[0].split(":")[0]
                    expected = f"ghcr.io/bespinglobal-finalproject-kdt5/petclinic-{app}"
                    if repo != expected:
                        raise ValueError(f"Unexpected {app} image repository")
                    # An immutable pod spec also identifies the pullable manifest when
                    # containerd reports its platform-specific configuration digest.
                    refs.add(spec if "@sha256:" in spec else f"{repo}@{digest}")
        if len(refs) != 1:
            raise ValueError(f"Need one ready image release for {app}")
        result[app] = refs.pop()
    return result


def apply(doc):
    kubectl(
        "apply",
        "--server-side",
        "--field-manager=petclinic-recovery",
        "--force-conflicts",
        "-f",
        "-",
        data=json.dumps(doc),
    )


def apply_file(relative):
    for doc in yaml.safe_load_all((KUBE / relative).read_text()):
        if doc:
            apply(doc)


def deploy(point, store, work, settings, endpoint, cert, prefix):
    for path in (
        "bootstrap/namespace.yaml",
        "addons/crds/gateway-api.yaml",
        "addons/crds/lbc-gateway.yaml",
    ):
        apply_file(path)
    kubectl(
        "wait",
        "--for=condition=Established",
        "--timeout=180s",
        "crd/gateways.gateway.networking.k8s.io",
        "crd/loadbalancerconfigurations.gateway.k8s.aws",
    )
    for chart, role in [
        ("aws-load-balancer-controller", "lbc_role"),
        ("cluster-autoscaler", "ca_role"),
    ]:
        path = work / f"{chart}.tgz"
        path.write_bytes(store.read(point["charts"][chart]))
        values = yaml.safe_load((KUBE / f"addons/{chart}/values.yaml").read_text())
        if role == "lbc_role":
            values.update(vpcId=settings["service_vpc"], clusterName=CLUSTER)
            account = values["serviceAccount"]
        else:
            values["autoDiscovery"]["clusterName"] = CLUSTER
            account = values["rbac"]["serviceAccount"]
        account["annotations"]["eks.amazonaws.com/role-arn"] = settings[role]
        overrides = work / f"{chart}.yaml"
        overrides.write_text(yaml.safe_dump(values))
        sp.run(
            [
                "helm",
                "upgrade",
                "--install",
                point["releases"][chart]["name"],
                str(path),
                "-n",
                "kube-system",
                "-f",
                str(overrides),
                "--wait",
                "--timeout",
                "12m",
            ],
            check=True,
        )
    for name, kind, values in [
        (
            "ghcr-pull",
            "kubernetes.io/dockerconfigjson",
            {".dockerconfigjson": os.environ["GHCR_PULL_CONFIG"]},
        ),
        (
            "was-rds-db",
            "Opaque",
            {
                "username": os.environ["WAS_DB_USERNAME"],
                "password": os.environ["WAS_DB_PASSWORD"],
            },
        ),
    ]:
        apply(
            {
                "apiVersion": "v1",
                "kind": "Secret",
                "metadata": {"name": name, "namespace": NAMESPACE},
                "type": kind,
                "data": {
                    k: base64.b64encode(v.encode()).decode() for k, v in values.items()
                },
            }
        )
    config = yaml.safe_load((KUBE / "apps/was/db-config.yaml").read_text())
    config["data"].update(
        SPRING_DATASOURCE_URL=f"jdbc:postgresql://{endpoint}:5432/petclinic?sslmode=require",
        SPRING_SQL_INIT_MODE="never",
        SPRING_JPA_HIBERNATE_DDL_AUTO="validate",
    )
    apply(config)
    apply_file("apps/web/configmap-nginx.yaml")
    for app in ("was", "web"):
        apply_file(f"apps/{app}/service.yaml")
        dep = yaml.safe_load((KUBE / f"apps/{app}/deployment.yaml").read_text())
        container = next(
            c for c in dep["spec"]["template"]["spec"]["containers"] if c["name"] == app
        )
        container["image"] = point["images"][app]
        apply(dep)
        kubectl(
            "-n", NAMESPACE, "rollout", "status", f"deployment/{app}", "--timeout=12m"
        )
        apply_file(f"scaling/{app}-hpa.yaml")
    # Validate the restored DB through the actual app before switching the edge.
    local = port()
    with forwarding(
        ["kubectl", "-n", NAMESPACE, "port-forward", "svc/was", f"{local}:9966"]
    ) as pf:
        for _ in range(20):
            if pf.poll() is not None:
                raise RuntimeError("WAS port-forward failed")
            try:
                value = proof(f"http://127.0.0.1:{local}", point["owner_id"])
                break
            except OSError:
                time.sleep(2)
        else:
            raise TimeoutError("WAS did not respond")
        if value != point["owner_hash"]:
            raise ValueError(
                "Restored owner fingerprint mismatch; edge cutover stopped"
            )
    apply_file("networking/shared/gateway-class.yaml")
    apply_file("networking/shared/target-group-configurations.yaml")
    for doc in yaml.safe_load_all(
        (KUBE / "networking/internal/gateway.yaml").read_text()
    ):
        if not doc:
            continue
        if doc["kind"] == "LoadBalancerConfiguration":
            spec = doc["spec"]
            spec["loadBalancerSubnets"] = [
                {"identifier": s} for s in settings["app_subnets"]
            ]
            spec["securityGroupPrefixes"] = [prefix]
            spec["listenerConfigurations"][0]["defaultCertificate"] = cert
        apply(doc)
    kubectl(
        "-n",
        NAMESPACE,
        "wait",
        "--for=condition=Programmed",
        "gateway/petclinic-internal",
        "--timeout=20m",
    )
    gw = kuberesource("-n", NAMESPACE, "get", "gateway", "petclinic-internal")
    hostname = gw["status"]["addresses"][0]["value"]
    elb = client("elbv2")
    lbs = [
        lb
        for page in elb.get_paginator("describe_load_balancers").paginate()
        for lb in page["LoadBalancers"]
        if lb["DNSName"] == hostname
    ]
    if (
        len(lbs) != 1
        or lbs[0]["Scheme"] != "internal"
        or lbs[0]["VpcId"] != settings["service_vpc"]
    ):
        raise ValueError("Gateway did not produce an internal ALB in the service VPC")
    arn = lbs[0]["LoadBalancerArn"]
    for _ in range(80):
        groups = elb.describe_target_groups(LoadBalancerArn=arn)["TargetGroups"]
        if any(
            t["TargetHealth"]["State"] == "healthy"
            for group in groups
            for t in elb.describe_target_health(TargetGroupArn=group["TargetGroupArn"])[
                "TargetHealthDescriptions"
            ]
        ):
            return arn
        time.sleep(10)
    raise TimeoutError("No healthy internal ALB targets")
