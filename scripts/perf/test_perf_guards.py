#!/usr/bin/env python3
"""Fail-closed safety guard tests for Type's performance measurement harness."""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

PERF_DIR = os.path.dirname(os.path.abspath(__file__))
if PERF_DIR not in sys.path:
    sys.path.insert(0, PERF_DIR)

import mklib
import mkprefs
import safety


class SafetyModuleTests(unittest.TestCase):
    def test_alpha_guard_accepts_safe_values(self):
        for ok in (0.0, 0.01, 0.02, 0.05, "0.02", "0.05"):
            val = safety.validate_alpha(ok)
            self.assertLessEqual(val, 0.05)
            self.assertGreaterEqual(val, 0.0)

    def test_alpha_guard_refuses_unsafe_values(self):
        for bad in (0.051, 0.06, 0.5, 1.0, -0.01, "0.2", "nan", "inf", "abc"):
            with self.subTest(alpha=bad):
                with self.assertRaises(safety.SafetyError):
                    safety.validate_alpha(bad)

    def test_bundle_id_guard_refuses_real_app_and_invalid_ids(self):
        for bad in (
            "com.ajm.type",
            "com.ajm.type.tests",
            "com.ajm.type.perf",
            "com.ajm.type.perf.",
            "com.ajm.type.perf../bad",
            "com.example.other",
            "",
        ):
            with self.subTest(bundle_id=bad):
                with self.assertRaises(safety.SafetyError):
                    safety.validate_bundle_id(bad)

        self.assertEqual(safety.validate_bundle_id("com.ajm.type.perf.pr2"), "com.ajm.type.perf.pr2")

    def test_scratch_path_refuses_documents_home_root_and_main_checkout(self):
        home = os.path.expanduser("~")
        forbidden = [
            "",
            "/",
            home,
            os.path.join(home, "Documents"),
            os.path.join(home, "Documents", "Type"),
            os.path.join(home, "documents", "type"),
            os.path.join(home, "Documents", "Type", "Notebook"),
            "~/Documents/Type",
            "/Users/ajm/Code/type",
            "/Users/ajm/Code/type/Type",
            "/Applications/Type.app",
        ]
        for path in forbidden:
            with self.subTest(path=path):
                with self.assertRaises(safety.SafetyError):
                    safety.validate_scratch_path(path, label="library")

    def test_scratch_path_refuses_symlink_into_documents(self):
        tmp_dir = tempfile.mkdtemp(prefix="type-perf-symlink-test-", dir="/tmp")
        try:
            link = os.path.join(tmp_dir, "sneaky")
            os.symlink(os.path.expanduser("~/Documents"), link)
            with self.assertRaises(safety.SafetyError):
                safety.validate_scratch_path(link, label="library", require_tmp=True)
            with self.assertRaises(safety.SafetyError):
                safety.validate_scratch_path(
                    os.path.join(link, "Type"), label="library", require_tmp=True
                )
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)

    def test_derived_data_refuses_build_directories(self):
        for bad in ("build", "build-release", "/tmp/build/pr2", "/tmp/build-release/pr2", "/Users/ajm/Code/type/build"):
            with self.subTest(dd=bad):
                with self.assertRaises(safety.SafetyError):
                    safety.validate_derived_data_dir(bad)

        ok = safety.validate_derived_data_dir("/tmp/type-perf-dd/pr2")
        self.assertTrue(ok.endswith("/type-perf-dd/pr2"))

    def test_build_staging_refuses_git_checkout(self):
        tmp_dir = tempfile.mkdtemp(prefix="type-perf-git-test-", dir="/tmp")
        try:
            os.mkdir(os.path.join(tmp_dir, ".git"))
            with self.assertRaises(safety.SafetyError):
                safety.validate_build_staging_dir(tmp_dir)
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)


class HelperScriptGuardTests(unittest.TestCase):
    def _run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        return subprocess.run(args, capture_output=True, text=True)

    def test_mklib_refuses_documents_destination_and_source(self):
        res_dst = self._run([sys.executable, os.path.join(PERF_DIR, "mklib.py"), "--dst", "~/Documents/Type-bad"])
        self.assertNotEqual(res_dst.returncode, 0)
        self.assertIn("SAFETY REFUSAL", res_dst.stderr)

        res_src = self._run(
            [
                sys.executable,
                os.path.join(PERF_DIR, "mklib.py"),
                "--source",
                "~/Documents/Type",
                "--dst",
                "/tmp/type-perf-test-should-not-create",
            ]
        )
        self.assertNotEqual(res_src.returncode, 0)
        self.assertIn("SAFETY REFUSAL", res_src.stderr)
        self.assertFalse(os.path.exists("/tmp/type-perf-test-should-not-create"))

    def test_mklib_generates_synthetic_library_and_scales(self):
        base = tempfile.mkdtemp(prefix="type-perf-mklib-test-", dir="/tmp")
        try:
            synth = os.path.join(base, "synth")
            res = self._run(
                [
                    sys.executable,
                    os.path.join(PERF_DIR, "mklib.py"),
                    "--dst",
                    synth,
                    "--count",
                    "35",
                    "--small-count",
                    "6",
                ]
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(len(os.listdir(os.path.join(synth, "Large"))), 35)
            self.assertEqual(len(os.listdir(os.path.join(synth, "Small"))), 6)
            big_page = os.path.join(synth, "Extra", "Perf 200 KB.md")
            self.assertTrue(os.path.isfile(big_page))
            self.assertGreaterEqual(os.path.getsize(big_page), 190_000)

            scaled = os.path.join(base, "scaled")
            res2 = self._run(
                [
                    sys.executable,
                    os.path.join(PERF_DIR, "mklib.py"),
                    "--source",
                    synth,
                    "--notebook",
                    "Large",
                    "--dst",
                    scaled,
                    "--count",
                    "80",
                ]
            )
            self.assertEqual(res2.returncode, 0, res2.stderr)
            self.assertEqual(len(os.listdir(os.path.join(scaled, "Large"))), 80)

            prefs = mkprefs.build_synthetic_prefs(synth)
            self.assertEqual(prefs["libraryPath"], synth)
            self.assertTrue(prefs["pinnedPages"])
            self.assertTrue(prefs["pageTags"])
            self.assertEqual(prefs["notebookPageSorts"][os.path.join(synth, "Large")], "manual")
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_mkprefs_and_windowprefs_refuse_real_bundle_and_documents(self):
        for script in ("mkprefs.py", "windowprefs.py"):
            args = [sys.executable, os.path.join(PERF_DIR, script), "com.ajm.type"]
            if script == "mkprefs.py":
                args.append("/tmp/some-lib")
            res = self._run(args)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("SAFETY REFUSAL", res.stderr)

        res_docs = self._run(
            [
                sys.executable,
                os.path.join(PERF_DIR, "mkprefs.py"),
                "com.ajm.type.perf.guardtest",
                "~/Documents/Type",
            ]
        )
        self.assertNotEqual(res_docs.returncode, 0)
        self.assertIn("SAFETY REFUSAL", res_docs.stderr)

    def test_mkprefs_cloned_rewrites_paths_and_spreads_tags(self):
        base = tempfile.mkdtemp(prefix="type-perf-mkprefs-test-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            nb = os.path.join(lib, "Large")
            os.makedirs(nb)
            for name in ("Alpha.md", "Alpha v2.md"):
                with open(os.path.join(nb, name), "w", encoding="utf-8") as fh:
                    fh.write("# Alpha\n")

            src_plist = os.path.join(base, "src.plist")
            docs_type = os.path.expanduser("~/Documents/Type")
            with open(src_plist, "wb") as fh:
                plistlib.dump(
                    {
                        "libraryPath": docs_type,
                        "NSWindow Frame foo": "ignored",
                        "pageTags": {os.path.join(docs_type, "Large", "Alpha.md"): ["blue"]},
                    },
                    fh,
                )

            out = mkprefs.build_cloned_prefs(src_plist, lib)
            self.assertEqual(out["libraryPath"], lib)
            self.assertNotIn("NSWindow Frame foo", out)
            self.assertEqual(out["pageTags"][os.path.join(lib, "Large", "Alpha.md")], ["blue"])
            self.assertEqual(out["pageTags"][os.path.join(lib, "Large", "Alpha v2.md")], ["blue"])
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_lock_executes_command_and_propagates_status(self):
        lock_file = tempfile.mktemp(prefix="type-perf-lock-test-", dir="/tmp")
        try:
            res = self._run(
                [
                    sys.executable,
                    os.path.join(PERF_DIR, "lock.py"),
                    "exclusive",
                    "--lock-file",
                    lock_file,
                    "--",
                    sys.executable,
                    "-c",
                    "print('ok')",
                ]
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(res.stdout.strip(), "ok")
        finally:
            for p in (lock_file, lock_file + ".gate"):
                if os.path.exists(p):
                    os.remove(p)


if __name__ == "__main__":
    unittest.main()
