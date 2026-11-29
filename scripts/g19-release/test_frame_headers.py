from email.message import Message
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch

import release as r


class FrameProtectionTests(unittest.TestCase):
    def test_only_exact_opted_in_root_file_allowed(self):
        r.scan_asset("_headers", r.FRAME_HEADERS_FILE, frame_protection=True)
        for name, data, opt_in in (("_headers", r.FRAME_HEADERS_FILE, False),
                                   ("_headers", b"unexpected", True),
                                   ("nested/_headers", r.FRAME_HEADERS_FILE, True),
                                   ("_redirects", b"/ /other 302", True)):
            with self.subTest(name=name, opt_in=opt_in), self.assertRaises(ValueError):
                r.scan_asset(name, data, frame_protection=opt_in)

    def test_manifest_must_match_the_archive_header_presence(self):
        for files, manifest in (({}, {"frame_protection": True}),
                                ({"_headers": r.FRAME_HEADERS_FILE}, {}),
                                ({"_headers": r.FRAME_HEADERS_FILE}, {"frame_protection": True})):
            with self.subTest(manifest=manifest), self.assertRaises(ValueError):
                r.check_app(files, manifest)

    def test_http_requires_both_enforced_headers(self):
        for current in (r.FRAME_HEADERS, {"X-Frame-Options": "DENY"},
                        {"X-Frame-Options": "DENY", "Content-Security-Policy-Report-Only":
                         "frame-ancestors 'none'"},
                        {"X-Frame-Options": "DENY", "Content-Security-Policy":
                         "frame-ancestors *; frame-ancestors 'none'"},
                        r.FRAME_HEADERS | {"X-Frame-Options": "SAMEORIGIN"}):
            headers = Message()
            for key, value in current.items():
                headers[key] = value
            response = Mock(headers=headers, status=200, read1=BytesIO(b"site").read1)
            with self.subTest(current=current), patch.object(r.urllib.request, "build_opener") as opener:
                opener.return_value.open.return_value.__enter__.return_value = response
                if current == r.FRAME_HEADERS:
                    self.assertEqual(r.http("https://example.invalid/", {}, frame_protection=True), b"site")
                else:
                    with self.assertRaises(r.HeaderMismatch):
                        r.http("https://example.invalid/", {}, frame_protection=True)

    def test_header_retry_and_public_hash_check(self):
        calls = [r.HeaderMismatch(), b"site"]
        with TemporaryDirectory() as temp, patch.object(r, "http", side_effect=calls):
            report = Path(temp) / "proof.json"
            r.verify_publication("https://example.invalid/", {"index.html": b"site"}, "test",
                                 lambda: "test", report, delays=(0, 0), frame_protection=True)
            result = r.read_json(report)
        self.assertEqual(result["attempts"][0]["files"][0]["error"], "frame_protection_missing")
        self.assertTrue(result["attempts"][1]["files"][0]["frame_protection"])
        self.assertEqual(result["result"], "passed")

    def test_release_includes_only_public_assets_in_served_verification(self):
        files = {"index.html": b"site", "_headers": r.FRAME_HEADERS_FILE}
        deployment = {"id": "fixture", "url": "https://example.invalid/"}
        with patch.object(r, "verify_publication") as verify:
            r.verify_release_assets(deployment, files, {}, environment="production",
                                    manifest={"frame_protection": True})
        self.assertEqual(verify.call_args.args[1], {"index.html": b"site"})
        self.assertEqual(verify.call_args.kwargs, {"frame_protection": True})


if __name__ == "__main__":
    unittest.main()
