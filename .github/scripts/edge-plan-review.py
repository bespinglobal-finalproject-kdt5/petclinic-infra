"""Print only allowlisted CloudFront routing and bucket-policy facts."""
import json
import sys

changes = {item["address"]: item["change"] for item in json.load(sys.stdin)["resource_changes"]}
edge = changes["module.cloudfront.aws_cloudfront_distribution.edge"]
bucket = changes["module.cloudfront.aws_s3_bucket_policy.static"]
known_origins = {"internal-alb", "s3-static"}
known_paths = {"/petclinic/api", "/petclinic/api/*", "/assets/*", "/media/*", "/*.js", "/*.css", "/favicon.ico"}

def label(value, known):
    return value if value in known else "other"

def route(behavior):
    return {
        "origin": label(behavior.get("target_origin_id"), known_origins),
        "methods": sorted(set(behavior.get("allowed_methods", [])) & {"GET","HEAD","OPTIONS","POST","PUT","PATCH","DELETE"}),
        "compression": behavior.get("compress"),
        "viewer_function": bool(behavior.get("function_association")),
        "origin_request_policy": bool(behavior.get("origin_request_policy_id")),
    }

before, after = edge["before"], edge["after"]
changed = {k for k in before if before.get(k) != after.get(k)}
print("EDGE changed attribute names:", sorted(changed))
for name, vals in (("before", before), ("after", after)):
    print("EDGE", name, "enabled", vals.get("enabled"), "index.html", vals.get("default_root_object") == "index.html",
          "origins", sorted(label(o.get("origin_id"),known_origins) for o in vals.get("origin", [])),
          "default", route(vals["default_cache_behavior"][0]),
          "ordered", [(label(b.get("path_pattern"),known_paths), route(b)) for b in vals.get("ordered_cache_behavior", [])])
    for kind in ("default_cache_behavior","ordered_cache_behavior","origin"):
        match_key = {"ordered_cache_behavior":"path_pattern","origin":"origin_id"}.get(kind)
        for row in vals.get(kind, []):
            if name != "after":
                continue
            old = next((x for x in before.get(kind, []) if not match_key or x.get(match_key)==row.get(match_key)), None)
            if old:
                print("EDGE matched",kind,label(row.get(match_key),known_paths|known_origins) if match_key else "default",
                      sorted(k for k in set(row)|set(old) if row.get(k)!=old.get(k)))
print("S3 policy after unknown:", bucket.get("after_unknown", {}).get("policy",False))
for name in ("before","after"):
    raw = (bucket.get(name) or {}).get("policy")
    if not raw:
        continue
    doc = json.loads(raw)
    expected = {"Sid":"AllowCloudFrontServicePrincipalReadOnly","Effect":"Allow",
                "Action":"s3:GetObject","Resource":"arn:aws:s3:::"+bucket["before"]["bucket"]+"/*",
                "Principal":{"Service":"cloudfront.amazonaws.com"},
                "Condition":{"StringEquals":{"AWS:SourceArn":before["arn"]}}}
    print("S3",name,"matches single scoped CloudFront read grant:",doc.get("Statement")==[expected])
