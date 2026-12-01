"""One-use UI-03-r3 TEST preflight. The only Cloudflare method is GET."""
import hashlib
import json
import os
from pathlib import Path
import urllib.error
import urllib.request

ACCOUNT = "6c1ff8f43cd435c244a2f03a7650fe4e"
PROJECT = "goleszan-19-preview"
DOMAIN = f"{PROJECT}.pages.dev"
ROOT = f"https://api.cloudflare.com/client/v4/accounts/{ACCOUNT}/pages/projects/{PROJECT}"
ACTIVE = "584b6ab4-1537-4eb5-9da1-f3d4baa818c9"
CONFIG = "3940565a07e51ac389ad5d799a6361ee6b77366203538aaba7b2d48d443dc474"
ROLLBACK = {
    "active_r2": ACTIVE,
    "previous_final_r1": "e3073a2b-ca5a-4046-9587-ba4f90ab9389",
    "previous_test_baseline": "f153c335-a88d-4728-a802-6a05f0fa5a8c",
    "ui8": "c4bcf201-9463-4f6a-94f3-f80a0462ce43",
}
UI8_SHA = "e8b0bf30b5cb8b14b5600502fb973ac6b8fb2de3"


def require(condition, message):
    if not condition:
        raise ValueError(message)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def read_test(token):
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    def get(suffix=""):
        require(suffix in {"", *("/deployments/" + value for value in ROLLBACK.values())},
                "Unexpected API path")
        req = urllib.request.Request(ROOT + suffix, method="GET",
                                     headers={"Authorization": f"Bearer {token}", "Accept": "application/json"})
        with opener.open(req, timeout=15) as response:
            data = json.loads(response.read(4 * 1024 * 1024))
        require(data.get("success") is True, "Cloudflare API did not report success")
        return data["result"]

    return get


def project_state(project):
    require(project["name"] == PROJECT and project["subdomain"] == DOMAIN
            and set(project.get("domains") or []) <= {DOMAIN}
            and project.get("source") is None and not project.get("uses_functions")
            and project["production_branch"] == "main", "Unexpected TEST project configuration")
    active = project["canonical_deployment"]
    require(active["id"] == ACTIVE and active["environment"] == "production",
            "Unexpected canonical TEST deployment")
    config = {key: project.get(key) for key in
              ("id", "name", "subdomain", "domains", "source", "uses_functions",
               "production_branch", "build_config", "deployment_configs", "framework", "framework_version")}
    config["domains"] = sorted(config["domains"] or [])
    fingerprint = hashlib.sha256(json.dumps(config, sort_keys=True).encode()).hexdigest()
    require(fingerprint == CONFIG, "Unexpected TEST configuration fingerprint")
    return {"account": ACCOUNT, "project": PROJECT, "url": f"https://{DOMAIN}/",
            "active_id": active["id"], "production_branch": project["production_branch"],
            "config_sha256": fingerprint, "git_integration": False}


def inspect(get, evidence):
    evidence["before"] = project_state(get())
    evidence["deployments"] = {}
    for name, identifier in ROLLBACK.items():
        deployment = get("/deployments/" + identifier)
        stage = deployment["latest_stage"]
        require(deployment["id"] == identifier and deployment["environment"] == "production"
                and stage["name"] == "deploy" and stage["status"] == "success",
                f"Expected successful TEST deployment: {name}")
        if name == "ui8":
            require(deployment["deployment_trigger"]["metadata"]["commit_hash"] == UI8_SHA,
                    "Unexpected UI8 rollback source")
        evidence["deployments"][name] = {"id": identifier, "environment": "production",
                                          "stage": "deploy", "status": "success"}
    evidence["after"] = project_state(get())
    require(evidence["before"] == evidence["after"], "TEST state changed during preflight")


def main():
    evidence = {"run_id": os.environ["GITHUB_RUN_ID"], "api_control_sha": os.environ["GITHUB_SHA"],
                "tag": os.environ["GITHUB_REF_NAME"], "method": "GET", "result": "failed"}
    try:
        require(os.environ.get("CLOUDFLARE_ACCOUNT_ID") == ACCOUNT and os.environ.get("CLOUDFLARE_API_TOKEN"),
                "Expected account or API credential unavailable")
        inspect(read_test(os.environ["CLOUDFLARE_API_TOKEN"]), evidence)
        evidence["result"] = "passed"
    except urllib.error.HTTPError as error:
        evidence["error"] = f"Cloudflare HTTP {error.code}"
    except Exception:
        evidence["error"] = "TEST preflight assertion or request failed"
    finally:
        path = Path("stage-record/ui03-r3-api-only.json")
        path.parent.mkdir(exist_ok=True)
        path.write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
    print(f"UI-03-r3 API-only preflight: {evidence['result']}")
    return int(evidence["result"] != "passed")


if __name__ == "__main__":
    raise SystemExit(main())
