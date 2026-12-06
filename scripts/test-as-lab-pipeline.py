#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Run two built CLIs through an OS pipe against a scripted loopback IRRd peer."""

import argparse
import json
import select
import socket
import subprocess
import sys
import unittest
from contextlib import ExitStack
from pathlib import Path

HOST = "127.0.0.1"
TIMEOUT = 8
DEFAULT_FIXTURE = (Path(__file__).resolve().parents[1] / ".build/checkouts"
                   / "swift-irrd-client/Tests/Fixtures/AS-LAB")


def frame(text):
    payload = (text + "\n").encode("ascii")
    return f"A{len(payload)}\n".encode("ascii") + payload + b"C\n"


def fixture_data(path):
    # The peer derives its replies from LABA objects, not the expected CLI output.
    sets, origins = {}, {}
    for record in path.read_text(encoding="ascii").strip().split("\n\n"):
        fields = dict(line.split(":", 1) for line in record.splitlines())
        fields = {name: value.strip() for name, value in fields.items()}
        if fields.get("source") != "LABA":
            continue
        if "as-set" in fields:
            sets[fields["as-set"]] = [v.strip() for v in fields["members"].split(",")]
        for key in ("route", "route6"):
            if key in fields:
                origins.setdefault((key, fields["origin"]), []).append(fields[key])

    def expand(member):
        if member not in sets:
            return [member]
        return [asn for child in sets[member] for asn in expand(child)]

    return frame(" ".join(expand("AS-LAB"))), origins


class PipelineTests(unittest.TestCase):
    def setUp(self):
        self.listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.addCleanup(self.listener.close)
        self.listener.bind((HOST, 0))
        self.listener.listen(2)
        self.listener.settimeout(TIMEOUT)
        self.endpoint = ["--host", HOST, "--port", str(self.listener.getsockname()[1]),
                         "--sources", "LABA"]

    def serve(self, client, queries, *, quit=True):
        connection, _ = self.listener.accept()
        with connection, connection.makefile("rb") as stream:
            connection.settimeout(TIMEOUT)
            commands = [("!!", None), ("!n " + client, b"C\n"),
                        ("!s-lc", frame("ALT,LABA")), ("!sLABA", b"C\n"), *queries]
            if quit:
                commands.append(("!q", None))
            for command, reply in commands:
                self.assertEqual(stream.readline(512), (command + "\n").encode("ascii"))
                if reply is not None:
                    connection.sendall(reply)
            self.assertEqual(stream.read(1), b"", "unexpected trailing IRRd command")

    def no_more_connections(self):
        self.assertFalse(select.select([self.listener], [], [], 0)[0], "unexpected connection")

    def pipeline(self, family, members, queries=(), *, rejected=False):
        # Close the parent's copy of the pipe; only the producer supplies downstream stdin.
        with ExitStack() as stack:
            def start(args, stdin):
                child = stack.enter_context(subprocess.Popen(
                    args, stdin=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE))
                stack.callback(child.kill)  # Ensure context exit cannot hang on a failed assertion.
                return child

            producer = start([self.resolver, "as-set", *self.endpoint, "AS-LAB"], subprocess.DEVNULL)
            consumer = start([self.routes, family, "--stdin", *self.endpoint], producer.stdout)
            producer.stdout.close()
            self.serve("irrresolve", [("!iAS-LAB,1", members)], quit=not rejected)
            if queries:
                self.serve("asroutes", queries)
            stdout, stderr = consumer.communicate(timeout=TIMEOUT)
            producer_code = producer.wait(timeout=TIMEOUT)
            producer_stderr = producer.stderr.read()
            if rejected:
                self.assertNotEqual(producer_code, 0)
                self.assertIn(b"denied", producer_stderr)
            else:
                self.assertEqual((producer_code, producer_stderr), (0, b""))
            self.assertEqual((consumer.returncode, stderr), (0, b""))
            self.no_more_connections()
            return stdout

    def check_family(self, family, command, key, filename):
        members, origins = fixture_data(self.fixture / "LABA.rpsl")
        expected = self.fixture / "expected"
        asns = (expected / "asns.txt").read_text(encoding="ascii").splitlines()
        queries = [(command + asn, frame(" ".join(origins[key, asn]))) for asn in asns]
        self.assertEqual(self.pipeline(family, members, queries), (expected / filename).read_bytes())

    def test_ipv4_pipeline(self):
        self.check_family("-4", "!g", "route", "ipv4.txt")

    def test_ipv6_pipeline(self):
        self.check_family("-6", "!6", "route6", "ipv6.txt")

    def test_empty_stdin_all_formats(self):
        for output in ("--raw", "--grouped", "--json"):
            with self.subTest(output=output):
                result = subprocess.run([self.routes, output, "--stdin", *self.endpoint],
                                        input=b"", capture_output=True, timeout=TIMEOUT)
                self.assertEqual((result.returncode, result.stderr), (0, b""))
                if output == "--json":
                    self.assertEqual(json.loads(result.stdout), [])
                else:
                    self.assertEqual(result.stdout, b"")
                self.no_more_connections()

    def test_empty_set_and_upstream_failure_never_open_origin_session(self):
        self.assertEqual(self.pipeline("-4", b"D\n"), b"")
        self.assertEqual(self.pipeline("-6", b"F denied\n", rejected=True), b"")

    def test_malformed_input_never_connects_or_writes_routes(self):
        result = subprocess.run([self.routes, "--stdin", *self.endpoint],
                                input=b"AS64496\ninvalid\n", capture_output=True, timeout=TIMEOUT)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"line 2", result.stderr.lower())
        self.assertEqual(result.stdout, b"")
        self.no_more_connections()

    def test_old_stdin_option_is_not_an_alias(self):
        result = subprocess.run([self.routes, "--asns-from", "-", *self.endpoint],
                                input=b"", capture_output=True, timeout=TIMEOUT)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"--asns-from", result.stderr)
        self.assertEqual(result.stdout, b"")
        self.no_more_connections()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("irrresolve", type=Path, help="built irrresolve executable")
    parser.add_argument("asroutes", type=Path, help="built asroutes executable")
    parser.add_argument("--fixture", type=Path, default=DEFAULT_FIXTURE,
                        help="AS-LAB directory (default: swift-irrd-client SwiftPM checkout)")
    args = parser.parse_args()
    PipelineTests.resolver = str(args.irrresolve.resolve(strict=True))
    PipelineTests.routes = str(args.asroutes.resolve(strict=True))
    PipelineTests.fixture = args.fixture.resolve(strict=True)
    unittest.main(argv=[sys.argv[0]], verbosity=2)
