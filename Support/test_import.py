"""Offline checks for both desktop clients' importer contracts."""

import importlib
import io
import json
import sys
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

helper = importlib.import_module("import")
NODE = {"name": "测试", "type": "http", "server": "example.invalid", "port": 8080}


class ImportTests(unittest.TestCase):
    def parse(self, *args, **config):
        output = io.StringIO()
        with (
            patch.object(sys, "argv", ["import.py", *args]),
            patch.object(
                helper, "download", return_value={"proxies": [NODE], **config}
            ),
            redirect_stdout(output),
        ):
            helper.main()
        return json.loads(output.getvalue())

    def test_windows_returns_only_nodes(self):
        self.assertEqual(self.parse(rules=["MATCH,DIRECT"]), [NODE])

    def test_mac_converts_known_groups(self):
        result = self.parse(
            "--mac", rules=["MATCH,选路"], **{"proxy-groups": [{"name": "选路"}]}
        )
        self.assertEqual(result["rules"], ["MATCH,Route"])

    def test_invalid_optional_rules_preserve_nodes(self):
        for rules in [[None], ["MATCH,unknown"], [42], {"MATCH,DIRECT": 1}]:
            with self.subTest(rules=rules):
                result = self.parse("--mac", rules=rules)
                self.assertTrue(result["unsupported"])
                self.assertEqual(result["nodes"], [NODE])
                self.assertNotIn("rules", result)

    def test_bad_row_does_not_hide_valid_nodes(self):
        self.assertEqual(self.parse(proxies=[None, NODE]), [NODE])

    def test_invalid_nodes_rejected_on_both_platforms(self):
        for args in [(), ("--mac",)]:
            for nodes in [[], [None], [dict(NODE, name=" ")], [dict(NODE, server=42)]]:
                with (
                    self.subTest(args=args, nodes=nodes),
                    self.assertRaises(SystemExit) as error,
                ):
                    self.parse(*args, proxies=nodes)
                self.assertEqual(error.exception.code, 4)

    def test_input_limit_is_inclusive(self):
        self.assertEqual(helper.read_limited(io.BytesIO(b"abc"), 3), b"abc")
        with self.assertRaises(ValueError):
            helper.read_limited(io.BytesIO(b"abcd"), 3)

    def test_traffic_fits_signed_64_bit(self):
        fields = dict(upload=2**63, download=-1, total=str(2**63 - 1), reset=" 12 ")
        self.assertEqual(helper.traffic(fields), dict(total=2**63 - 1, reset=12))


if __name__ == "__main__":
    unittest.main()
