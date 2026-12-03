"""Publish the approved archive to the canonical slot of the test Pages project."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import release as release

SOURCE = "f7c4c0b7b51c212c3e53898408264ca77cb58ce7"
ARCHIVE = "5b01e46772c091dae845e972bb0ac51f7b4043c6f60f123713bb22fb39f2e6ed"
ACTIVE = "4e7742b4-5606-4df2-995a-8cfca0d6c3a0"
PREVIOUS = "aaf08227-6932-4186-9257-8ee1edf18296"
CONFIG = "3940565a07e51ac389ad5d799a6361ee6b77366203538aaba7b2d48d443dc474"
EXPECTED_REF = "refs/tags/g19-direct-test-ui-" + SOURCE[:7]
UI8 = "c4bcf201-9463-4f6a-94f3-f80a0462ce43"
URL = "https://goleszan-19-preview.pages.dev/"
MANIFEST = release.read_json(Path("direct-ui-candidate/manifest.json"))
REPORT = Path("stage-record/published-verification.json")


def artifact():
    candidate = Path("direct-ui-candidate")
    release.require(MANIFEST["source_sha"] == SOURCE, "Unexpected source SHA")
    build = release.read_json(candidate / "build.json")
    release.require(build["artifact_sha256"] == ARCHIVE, "Unexpected archive SHA-256")
    return release.verify_zip(candidate, build, MANIFEST)


def verify_in_worker(record, files):
    deployed = record["deployment"]
    baseline = record["baseline"]
    release.verify_release_assets(deployed, files, baseline,
                                  environment="production", manifest=MANIFEST)
    active = release.snapshot()
    release.stable(active, baseline, new_production=True)
    release.require(active["production_id"] == deployed["id"], "Active deployment changed during verification")
    release.deployment(ACTIVE, "production")
    release.deployment(PREVIOUS, "production")
    release.deployment(UI8, "production")
    release.require(release.snapshot() == active, "Active deployment changed during verification")


def verify_with_deadline(record, files):
    release.write_json(REPORT, {
        "result": "failed", "attempts": [], "expected_files": len(release.published_assets(files)),
        "expected_deployment_id": record["deployment"]["id"],
        "budget_seconds": release.VERIFY_BUDGET, "started_at": release.utc_now(),
    })
    try:
        subprocess.run([sys.executable, "-B", str(Path(__file__).resolve()), "--verify"],
                       timeout=release.VERIFY_BUDGET, check=True)
    except subprocess.TimeoutExpired:
        REPORT.with_suffix(".json.tmp").unlink(missing_ok=True)
        report = release.read_json(REPORT)
        report.update(result="budget_exhausted", finished_at=release.utc_now())
        release.write_json(REPORT, report)
        raise ValueError("Publication verification exceeded its time budget") from None
    except subprocess.CalledProcessError:
        report = release.read_json(REPORT)
        if report["result"] == "passed":
            report.update(result="postflight_failed", finished_at=release.utc_now())
            release.write_json(REPORT, report)
        raise ValueError("Publication verification failed") from None


def preflight():
    release.require(os.environ["GITHUB_REF"] == EXPECTED_REF,
                    "Unexpected release ref")
    files = artifact()
    baseline = release.snapshot()
    release.require(baseline["config_sha256"] == CONFIG, "Unexpected test project configuration")
    release.require(baseline["url"] == URL and baseline["production_branch"] == "main"
                    and baseline["production_id"] == ACTIVE, "Unexpected active test deployment")
    release.deployment(ACTIVE, "production")
    release.deployment(PREVIOUS, "production")
    rollback = release.deployment(UI8, "production")
    release.require(rollback["deployment_trigger"]["metadata"]["commit_hash"] ==
                    "e8b0bf30b5cb8b14b5600502fb973ac6b8fb2de3", "Unexpected rollback source SHA")
    return files, baseline


def main():
    files, baseline = preflight()
    record = {"run_id": int(os.environ["GITHUB_RUN_ID"]), "source_sha": SOURCE,
              "artifact_sha256": ARCHIVE, "baseline": baseline, "rollback": ACTIVE, "previous_rollback": PREVIOUS, "ui8_rollback": UI8,
              "status": "preflight-passed"}
    release.save(record)
    print(f"Active test deployment confirmed: {ACTIVE}; UI8 rollback confirmed: {UI8}", flush=True)
    with tempfile.TemporaryDirectory() as directory:
        release.stable(release.snapshot(), baseline)
        record["deployment"] = release.deploy(Path(directory), files, MANIFEST, "main",
                                               "production", record)
        release.save(record)
    deployed = record["deployment"]
    release.require(deployed["url"] == URL, "Unexpected canonical test URL")
    print(f"Cloudflare Deployment ID: {deployed['id']}", flush=True)
    verify_with_deadline(record, files)
    published_count = len(release.published_assets(files))
    record.update(status="success", verified_files=published_count, uploaded_files=len(files))
    release.save(record)
    print(f"HTTP 200 and SHA-256 verified for {published_count} files at {URL}", flush=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["--verify"]:
        release.require(os.environ["GITHUB_REF"] == EXPECTED_REF, "Unexpected release ref")
        record = release.read_json(Path("stage-record/record.json"))
        release.require(record["run_id"] == int(os.environ["GITHUB_RUN_ID"])
                        and record["source_sha"] == SOURCE and record["artifact_sha256"] == ARCHIVE
                        and record["deployment"]["url"] == URL, "Unexpected verification record")
        verify_in_worker(record, artifact())
    elif sys.argv[1:] == ["--preflight"]:
        _, state = preflight()
        print(f"TEST Pages Read preflight passed: {state['production_id']} {state['config_sha256']}")
    elif len(sys.argv) == 1:
        main()
    else:
        raise SystemExit("Unexpected verification argument")
