"""Publish or restore the canonical PROD Pages slot. Never writes TEST or Supabase."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

import rec01_release as release

PROJECT = "goleszan19"
DOMAIN = PROJECT + ".pages.dev"
ORIGIN = "https://" + DOMAIN + "/"
SUPABASE = "https://iinwifftthtkazcpinni.supabase.co"
ORIGINAL_ZIP = "481e7c4abd4d99eef9df51f1d40845d904c891c5ac066f0fed6fe2bb97f41114"
FRONTEND_CONFIG = "70a3204898939540fba5d56821f7807ea9e5eaf6a8ce622df66879751034b1a0"
READ = "CLOUDFLARE_READ_API_TOKEN"
WRITE = "CLOUDFLARE_PROD_DEPLOY_TOKEN"
CANDIDATE = Path("direct-prod-candidate")
PLAN = Path("rec01-release.json")
RECORD = Path("stage-record/record.json")
HEX = r"[0-9a-f]{64}"
GUARDS = {
    "GITHUB_REPOSITORY": "Axylion/sprzatanie-mieszkania",
    "GITHUB_ACTOR": "Axylion",
    "GITHUB_ACTOR_ID": "80595490",
    "GITHUB_EVENT_NAME": "push",
    "GITHUB_RUN_ATTEMPT": "1",
}


class Rejected(ValueError):
    """Controller failure with a non-sensitive reason code."""


def check(condition, code):
    if not condition:
        raise Rejected(code)


def endpoint(path, project=PROJECT):
    check(os.environ.get("CLOUDFLARE_ACCOUNT_ID") == release.ACCOUNT, "account_mismatch")
    return f"https://api.cloudflare.com/client/v4/accounts/{release.ACCOUNT}/pages/projects/{project}{path}"


def read_cf(path="", *, project=PROJECT):
    token = os.environ.get(READ)
    check(token, "pages_read_secret_missing")
    try:
        envelope = json.loads(release.http(endpoint(path, project), {"Authorization": f"Bearer {token}"}))
    except urllib.error.HTTPError as error:
        raise release.PublicationIdentityError(
            "pages_read_http_error", "Pages GET failed", http_status=error.code) from None
    check(envelope.get("success") is True, "pages_read_rejected")
    return envelope["result"]


def configure():
    # The shared TEST library keeps its original defaults in every other process.
    release.PROJECT, release.DOMAIN, release.SUPABASE = PROJECT, DOMAIN, SUPABASE
    release.cf = read_cf


def snapshot_test():
    project, domain, cf = release.PROJECT, release.DOMAIN, release.cf
    try:
        release.PROJECT = "goleszan-19-preview"
        release.DOMAIN = release.PROJECT + ".pages.dev"
        release.cf = lambda path="": read_cf(path, project="goleszan-19-preview")
        return release.snapshot()
    finally:
        release.PROJECT, release.DOMAIN, release.cf = project, domain, cf


def approved_inputs():
    plan = release.read_json(PLAN)
    check(all(os.environ.get(k) == v for k, v in GUARDS.items()), "github_context_mismatch")
    tag = plan["tag"]
    check(re.fullmatch(r"g19-direct-production-rec01-[a-z0-9][a-z0-9-]{0,62}", tag)
                    and os.environ.get("GITHUB_REF") == "refs/tags/" + tag,
                    "release_tag_mismatch")
    head = release.command("git", "rev-parse", "HEAD")
    check(re.fullmatch(release.SHA, head) and head == os.environ.get("GITHUB_SHA"),
                    "control_checkout_mismatch")
    mode = plan["mode"]
    check(mode in {"update", "restore-zip", "rollback"}, "unknown_operation")
    check(re.fullmatch(release.UUID, plan["active_id"])
                    and re.fullmatch(HEX, plan["config_sha256"])
                    and re.fullmatch(HEX, plan["archive_sha256"])
                    and re.fullmatch(release.SHA, plan["source_sha"]), "invalid_release_plan")
    fields = {"tag", "mode", "active_id", "config_sha256", "archive_sha256", "source_sha"}
    check(set(plan) == (fields | {"target_id"} if mode == "rollback" else fields),
          "unexpected_release_plan_fields")
    if mode == "rollback":
        check(re.fullmatch(release.UUID, plan["target_id"])
                        and plan["target_id"] != plan["active_id"], "invalid_rollback_target")
    elif mode == "restore-zip":
        check(plan["archive_sha256"] == ORIGINAL_ZIP, "original_zip_required")
    check(subprocess.run(["git", "merge-base", "--is-ancestor", plan["source_sha"], head],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0,
          "source_not_in_control_history")
    manifest = release.read_json(CANDIDATE / "manifest.json")
    build = release.read_json(CANDIDATE / "build.json")
    check(manifest["supabase_url"] == SUPABASE and manifest.get("frame_protection") is True,
                    "prod_manifest_mismatch")
    check(manifest["source_sha"] == plan["source_sha"]
                    and build["artifact_sha256"] == plan["archive_sha256"], "release_artifact_mismatch")
    files = release.verify_zip(CANDIDATE, build, manifest)
    check(release.digest(files["dyskusje/config.js"]) == FRONTEND_CONFIG,
                    "prod_frontend_configuration_changed")
    return plan, manifest, files, head


def checked_baseline(plan):
    state = release.snapshot()
    check(state["account"] == release.ACCOUNT and state["project"] == PROJECT
                    and state["url"] == ORIGIN and state["production_branch"] == "main",
                    "unexpected_prod_environment")
    check(state["production_id"] == plan["active_id"]
                    and state["config_sha256"] == plan["config_sha256"], "prod_baseline_changed")
    release.deployment(plan["active_id"], "production")
    return state


def check_rollback_target(plan, files):
    target = release.deployment(plan["target_id"], "production")
    metadata = target["deployment_trigger"]["metadata"]
    url = target["url"].rstrip("/") + "/"
    check(metadata.get("commit_hash") == plan["source_sha"] and metadata.get("branch") == "main"
                    and url == f"https://{plan['target_id'][:8]}.{DOMAIN}/",
                    "rollback_target_incompatible")
    release.check_served(url, release.published_assets(files))


def deploy_once(files, manifest, marker, token):
    with tempfile.TemporaryDirectory() as directory:
        disk = Path(directory) / "upload"
        for name, data in files.items():
            path = disk / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        wrangler = Path(__file__).resolve().parent / "node_modules/.bin/wrangler"
        env = {k: os.environ[k] for k in ("PATH", "HOME") if k in os.environ}
        env.update(CLOUDFLARE_API_TOKEN=token, CLOUDFLARE_ACCOUNT_ID=release.ACCOUNT,
                   WRANGLER_SEND_METRICS="false", CI="true")
        result = subprocess.run(
            [str(wrangler), "pages", "deploy", str(disk), "--project-name", PROJECT,
             "--branch", "main", "--commit-hash", manifest["source_sha"],
             "--commit-message", marker, "--commit-dirty=false"],
            cwd=directory, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
        return result.returncode


def rollback_once(target, token):
    request = urllib.request.Request(endpoint(f"/deployments/{target}/rollback"),
                                     headers={"Authorization": f"Bearer {token}"}, method="POST")
    with urllib.request.build_opener(release.NoRedirect).open(request, timeout=20) as response:
        return response.status


def current_result(plan, marker):
    snapshot = release.snapshot()
    check(snapshot["config_sha256"] == plan["config_sha256"]
                    and snapshot["production_branch"] == "main", "postflight_configuration_changed")
    active = snapshot["production_id"]
    if active == plan["active_id"]:
        return None
    deployment = release.deployment(active, "production")
    if plan["mode"] == "rollback":
        check(active == plan["target_id"], "unexpected_active_deployment")
    else:
        metadata = deployment["deployment_trigger"]["metadata"]
        check(metadata.get("commit_message") == marker
                        and metadata.get("commit_hash") == plan["source_sha"]
                        and metadata.get("branch") == "main", "unexpected_active_deployment")
    return active


def execute(phase):
    configure()
    plan, manifest, files, head = approved_inputs()
    marker = "g19-release-run-" + str(int(os.environ["GITHUB_RUN_ID"]))
    if phase == "preflight":
        checked_baseline(plan)
        snapshot_test()
        if plan["mode"] == "rollback":
            check_rollback_target(plan, files)
        print(json.dumps({"preflight": "passed", "control_sha": head, "plan": plan}, sort_keys=True))
        return
    if phase == "write":
        check(not RECORD.exists(), "write_attempt_already_recorded")
        token = os.environ.get(WRITE)
        check(token and token != os.environ.get(READ), "distinct_prod_deploy_secret_required")
        if plan["mode"] == "rollback":
            check_rollback_target(plan, files)
        test_before = snapshot_test()
        checked_baseline(plan)
        record = {"control_sha": head, "plan": plan, "marker": marker, "status": "write_started",
                  "test_before": test_before}
        release.save(record)
        try:
            if plan["mode"] == "rollback":
                status = rollback_once(plan["target_id"], token)
                record.update(write_outcome="response_received", http_status=status)
            else:
                status = deploy_once(files, manifest, marker, token)
                record.update(write_outcome="completed" if status == 0 else "uncertain", exit_code=status)
        except (OSError, subprocess.TimeoutExpired) as error:
            record.update(write_outcome="uncertain", error=type(error).__name__)
            if isinstance(error, urllib.error.HTTPError):
                record["http_status"] = error.code
        release.save(record)
        return

    record = release.read_json(RECORD)
    check(record["control_sha"] == head and record["plan"] == plan
                    and record["marker"] == marker and record["status"] == "write_started",
                    "verification_record_mismatch")
    # Only GETs are retried while waiting for the canonical slot to converge.
    for attempt in range(12):
        active = current_result(plan, marker)
        if active:
            break
        if attempt != 11:
            time.sleep(5)
    check(active, "write_result_uncertain_stop")
    release.verify_release_assets({"url": ORIGIN, "id": active}, files,
                                  {"config_sha256": plan["config_sha256"]},
                                  environment="production", manifest=manifest)
    check(current_result(plan, marker) == active, "postflight_identity_changed")
    check(snapshot_test() == record["test_before"], "test_snapshot_changed")
    record.update(status="verified", deployment=active, verified_files=len(release.published_assets(files)))
    release.save(record)
    print(f"Verified PROD deployment {active}: {record['verified_files']} public files.")


def main():
    phase = sys.argv[1] if len(sys.argv) == 2 else ""
    if phase not in {"preflight", "write", "verify"}:
        raise SystemExit("Expected preflight, write or verify")
    try:
        execute(phase)
    except Exception as error:
        # Keep server payloads, response bodies and child process output out of Actions logs.
        code = str(error) if isinstance(error, Rejected) else type(error).__name__
        detail = {"phase": phase, "reason": code}
        if isinstance(error, release.PublicationIdentityError):
            detail.update(reason=error.code, http_status=error.http_status)
        release.write_json(Path(f"stage-record/{phase}-error.json"), detail)
        raise SystemExit(json.dumps(detail)) from None


if __name__ == "__main__":
    main()
