#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import unittest

SPEC = importlib.util.spec_from_file_location("ci_test_summary", Path(__file__).resolve().parents[1] / "ci-test-summary.py")
SUMMARY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SUMMARY)


class TestSummaryTests(unittest.TestCase):
    def sample_payload(self, extra_skipped=False):
        children = [
            {"nodeType": "Test Case", "nodeIdentifier": "Suite/testFast()", "result": "Passed", "durationInSeconds": 0.012},
            {"nodeType": "Test Case", "nodeIdentifier": "Suite/testSlow()", "result": "Passed", "duration": "2.45s"},
        ]
        if extra_skipped:
            children.append({"nodeType": "Test Case", "nodeIdentifier": "Suite/testSkipped()", "result": "Skipped", "durationInSeconds": 0.001})
        return {
            "testNodes": [{
                "nodeType": "Test Plan",
                "children": [{
                    "nodeType": "Unit test bundle",
                    "children": [{"nodeType": "Test Suite", "children": children}],
                }],
            }]
        }

    def test_extracts_cases_and_identifies_slow_tests(self):
        cases = SUMMARY.extract_cases_from_payload(self.sample_payload())
        self.assertEqual(len(cases), 2)
        md, failed, skipped, slow = SUMMARY.format_summary("Mac tests", cases, warn_threshold=2.0)
        self.assertEqual(failed, [])
        self.assertEqual(skipped, [])
        self.assertEqual([c["name"] for c in slow], ["Suite/testSlow()"])
        self.assertIn("2 passed, 0 failed, 0 skipped", md)
        self.assertIn("Suite/testSlow()", md)

    def test_detects_unexpected_skips_and_missing_required_passed(self):
        cases = SUMMARY.extract_cases_from_payload(self.sample_payload(extra_skipped=True))
        _, failed, skipped, _ = SUMMARY.format_summary("Mac tests", cases, warn_threshold=2.0)
        self.assertEqual(failed, [])
        self.assertEqual([c["name"] for c in skipped], ["Suite/testSkipped()"])
        self.assertEqual(
            SUMMARY.missing_required_passed(cases, ["Suite/testFast()", "Suite/testSkipped()", "Suite/testMissing()"]),
            ["Suite/testSkipped()", "Suite/testMissing()"],
        )

    def test_failed_tests_appear_in_summary(self):
        payload = self.sample_payload()
        payload["testNodes"][0]["children"][0]["children"][0]["children"].append(
            {"nodeType": "Test Case", "nodeIdentifier": "Suite/testBroken()", "result": "Failed", "durationInSeconds": 0.05}
        )
        cases = SUMMARY.extract_cases_from_payload(payload)
        md, failed, _, _ = SUMMARY.format_summary("Mac tests", cases, warn_threshold=2.0)
        self.assertEqual([c["name"] for c in failed], ["Suite/testBroken()"])
        self.assertIn("Failed tests", md)
        self.assertIn("Suite/testBroken()", md)

    def test_shortcut_failures_show_only_the_stage_and_position(self):
        payload = {"testNodes": [{
            "nodeType": "Test Case", "nodeIdentifier": "Suite/testShortcuts()", "result": "Failed",
            "children": [
                {"nodeType": "Failure Message", "name": "XCTAssertTrue failed - [shortcut folded 4 detail] raw label"},
                {"nodeType": "Failure Message", "name": "[shortcut unfolded order] raw frame"},
                {"nodeType": "Failure Message", "name": "[shortcut folded 4 private]"},
            ],
        }]}
        cases = SUMMARY.extract_cases_from_payload(payload)
        md, failed, _, _ = SUMMARY.format_summary("Mac", cases, warn_threshold=2.0)
        self.assertEqual(len(failed), 1)
        self.assertIn("folded 4 detail", md)
        self.assertIn("unfolded order", md)
        self.assertNotIn("raw", md)
        self.assertNotIn("private", md)


if __name__ == "__main__":
    unittest.main()
