"""Publish the verified F1 FINAL-r1 archive to the new, empty production site."""
import os
from pathlib import Path
import tempfile

import release

TAG = "refs/tags/g19-direct-production-f1-final-r1"
PROJECT = "goleszan19"
DOMAIN = "goleszan19.pages.dev"
URL = "https://" + DOMAIN + "/"
SUPABASE = "https://iinwifftthtkazcpinni.supabase.co"
TEST_DEPLOYMENT = "e3073a2b-ca5a-4046-9587-ba4f90ab9389"
CANDIDATE = Path("direct-prod-candidate")


def test_snapshot():
    project, domain = release.PROJECT, release.DOMAIN
    try:
        release.PROJECT = "goleszan-19-preview"
        release.DOMAIN = "goleszan-19-preview.pages.dev"
        return release.snapshot()
    finally:
        release.PROJECT, release.DOMAIN = project, domain


def main():
    release.require(os.environ["GITHUB_REF"] == TAG, "Unexpected release ref")
    release.PROJECT, release.DOMAIN, release.SUPABASE = PROJECT, DOMAIN, SUPABASE
    manifest = release.read_json(CANDIDATE / "manifest.json")
    build = release.read_json(CANDIDATE / "build.json")
    release.require(manifest["supabase_url"] == SUPABASE, "Unexpected Supabase")
    files = release.verify_zip(CANDIDATE, build, manifest)
    before_test = test_snapshot()
    release.require(before_test["production_id"] == TEST_DEPLOYMENT, "Unexpected TEST deployment")
    baseline = release.snapshot(allow_empty=True)
    release.require(baseline["url"] == URL and baseline["production_id"] is None
                    and release.cf("/deployments?per_page=1") == [],
                    "PROD project must have no prior deployments")
    record = {"run_id": int(os.environ["GITHUB_RUN_ID"]), "source_sha": manifest["source_sha"],
              "artifact_sha256": build["artifact_sha256"], "baseline": baseline,
              "test_before": before_test, "status": "preflight-passed"}
    release.save(record)
    with tempfile.TemporaryDirectory() as directory:
        release.require(release.snapshot(allow_empty=True) == baseline, "PROD state changed")
        record["deployment"] = release.deploy(Path(directory), files, manifest,
                                               baseline["production_branch"], "production", record)
    release.save(record)
    deployed = record["deployment"]
    release.require(deployed["url"] == URL, "Unexpected canonical URL")
    release.verify_release_assets(deployed, files, baseline,
                                  environment="production", manifest=manifest)
    after_test = test_snapshot()
    release.require(after_test == before_test, "TEST project changed")
    record.update(status="success", verified_files=len(release.published_assets(files)),
                  uploaded_files=len(files), test_after=after_test)
    release.save(record)
    print(f"Deployment {deployed['id']}: {record['verified_files']} verified files at {URL}")


if __name__ == "__main__":
    main()
