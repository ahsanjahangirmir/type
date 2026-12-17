#!/usr/bin/env python3
"""Fail-closed safety guard tests for Type's performance measurement harness."""

from __future__ import annotations

import json
import os
import plistlib
import re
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


class HarnessScriptGuardTests(unittest.TestCase):
    def _run(self, args: list[str], env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        merged = os.environ.copy()
        if env:
            merged.update(env)
        return subprocess.run(args, capture_output=True, text=True, env=merged)

    def _make_fake_app(self, root: str, bundle_id: str, with_doc_types: bool = False) -> str:
        app = os.path.join(root, "FakeType.app")
        contents = os.path.join(app, "Contents")
        os.makedirs(contents, exist_ok=True)
        plist: dict = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "Type"}
        if with_doc_types:
            plist["CFBundleDocumentTypes"] = [{"CFBundleTypeName": "Markdown"}]
        with open(os.path.join(contents, "Info.plist"), "wb") as fh:
            plistlib.dump(plist, fh)
        return app

    def test_install_driver_refuses_main_checkout_and_git_worktree(self):
        repo_root = os.path.dirname(os.path.dirname(PERF_DIR))
        for target in ("/Users/ajm/Code/type", repo_root):
            with self.subTest(target=target):
                res = self._run([sys.executable, os.path.join(PERF_DIR, "install-driver.py"), target, "pr2"])
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("SAFETY REFUSAL", res.stderr)

        tmp_git = tempfile.mkdtemp(prefix="type-perf-install-git-", dir="/tmp")
        try:
            os.mkdir(os.path.join(tmp_git, ".git"))
            res = self._run([sys.executable, os.path.join(PERF_DIR, "install-driver.py"), tmp_git, "pr2"])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("SAFETY REFUSAL", res.stderr)
        finally:
            shutil.rmtree(tmp_git, ignore_errors=True)

    def test_build_perf_app_refuses_unsafe_derived_data_and_names(self):
        build_sh = os.path.join(PERF_DIR, "build-perf-app.sh")
        for bad_dd in ("build", "build-release", "~/Documents/dd"):
            with self.subTest(dd=bad_dd):
                res = self._run([build_sh, "pr2", "--derived-data", bad_dd])
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("SAFETY REFUSAL", res.stderr)

        res_bad_name = self._run([build_sh, "../escape"])
        self.assertNotEqual(res_bad_name.returncode, 0)
        self.assertIn("SAFETY REFUSAL", res_bad_name.stderr)

    def test_run_live_refuses_alpha_bundle_doctypes_documents_and_installed_app(self):
        run_sh = os.path.join(PERF_DIR, "run-live.sh")
        base = tempfile.mkdtemp(prefix="type-perf-run-guard-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            os.makedirs(os.path.join(lib, "Large"))
            script = os.path.join(base, "s.json")
            with open(script, "w", encoding="utf-8") as fh:
                json.dump([{"do": "go"}], fh)
            out = os.path.join(base, "out.json")
            good_app = self._make_fake_app(os.path.join(base, "good"), "com.ajm.type.perf.guard", False)
            real_bid_app = self._make_fake_app(os.path.join(base, "realbid"), "com.ajm.type", False)
            doctypes_app = self._make_fake_app(os.path.join(base, "doctypes"), "com.ajm.type.perf.guard", True)

            # Opacity > 0.05 (env and CLI)
            r1 = self._run([run_sh, lib, script, out, "--app", good_app], env={"LIVE_ALPHA": "0.06"})
            self.assertNotEqual(r1.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r1.stderr)

            r2 = self._run([run_sh, lib, script, out, "--app", good_app, "--alpha", "0.2"])
            self.assertNotEqual(r2.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r2.stderr)

            # ~/Documents/Type library path
            r3 = self._run([run_sh, "~/Documents/Type", script, out, "--app", good_app])
            self.assertNotEqual(r3.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r3.stderr)

            # /Applications/Type.app
            r4 = self._run([run_sh, lib, script, out, "--app", "/Applications/Type.app"])
            self.assertNotEqual(r4.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r4.stderr)

            # App declaring real bundle ID com.ajm.type
            r5 = self._run([run_sh, lib, script, out, "--app", real_bid_app])
            self.assertNotEqual(r5.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r5.stderr)

            # App that failed to strip CFBundleDocumentTypes
            r6 = self._run([run_sh, lib, script, out, "--app", doctypes_app])
            self.assertNotEqual(r6.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r6.stderr)
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_cleanup_perf_refuses_installed_app_and_invalid_name(self):
        cleanup_sh = os.path.join(PERF_DIR, "cleanup-perf.sh")
        r1 = self._run([cleanup_sh, "pr2", "/Applications/Type.app"])
        self.assertNotEqual(r1.returncode, 0)
        self.assertIn("SAFETY REFUSAL", r1.stderr)

        r2 = self._run([cleanup_sh, "com.ajm.type"])
        self.assertNotEqual(r2.returncode, 0)
        self.assertIn("SAFETY REFUSAL", r2.stderr)

    def test_render_script_substitutes_defaults_and_overrides(self):
        base = tempfile.mkdtemp(prefix="type-perf-render-test-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            mklib.generate_synthetic(
                lib, count=12, small_count=4, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )
            tpl = os.path.join(base, "tpl.json")
            out = os.path.join(base, "out.json")
            with open(tpl, "w", encoding="utf-8") as fh:
                json.dump(
                    [
                        {"do": "go", "page": "{{SMALL_PAGE}}"},
                        {"do": "go", "page": "{{LARGE_PAGE}}"},
                        {"do": "type", "page": "{{PAGE_200KB}}"},
                        {"do": "dropOnNotebook", "to": "{{EXTRA_NB}}"},
                    ],
                    fh,
                )
            res = self._run(
                [sys.executable, os.path.join(PERF_DIR, "render-script.py"), tpl, lib, out, "--print-200kb"]
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(res.stdout.strip(), "Extra/Perf 200 KB.md")
            with open(out, encoding="utf-8") as fh:
                rendered = json.load(fh)
            self.assertTrue(rendered[0]["page"].startswith("Small/"))
            self.assertTrue(rendered[1]["page"].startswith("Large/"))
            self.assertEqual(rendered[2]["page"], "Extra/Perf 200 KB.md")
            self.assertEqual(rendered[3]["to"], "Extra")
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_perf_driver_swift_enforces_all_safety_invariants(self):
        driver_path = os.path.join(PERF_DIR, "PerfDriver.swift")
        with open(driver_path, encoding="utf-8") as fh:
            src = fh.read()

        # Enforces bundle ID, opacity <= 0.05, explicit -libraryPath, ~/Documents refusal.
        self.assertIn('perfBundlePrefix = "com.ajm.type.perf."', src)
        self.assertIn("maxAllowedAlpha: Double = 0.05", src)
        self.assertIn('label: "-libraryPath"', src)
        self.assertIn('.appendingPathComponent("Documents")', src)
        self.assertIn("w.ignoresMouseEvents = true", src)
        self.assertIn("#selector(getter: NSWindow.canBecomeKey)", src)
        self.assertIn("#selector(getter: NSWindow.canBecomeMain)", src)
        self.assertIn("NSApp.setActivationPolicy(.accessory)", src)

        # Must NEVER call focus-stealing APIs.
        for forbidden in ("makeKey(", "makeKeyAndOrderFront(", "makeMain(", "NSApp.activate("):
            self.assertNotIn(forbidden, src, f"PerfDriver.swift must never call {forbidden}")

        # Must pass -libraryPath in run-live.sh.
        with open(os.path.join(PERF_DIR, "run-live.sh"), encoding="utf-8") as fh:
            run_src = fh.read()
        self.assertIn('-libraryPath "$RUN/lib"', run_src)

    def test_live_perf_binary_guards_when_app_provided(self):
        app = os.environ.get("PERF_TEST_APP")
        if not app:
            return
        exe = os.path.join(app, "Contents", "MacOS", "Type")
        self.assertTrue(os.path.isfile(exe), f"Executable not found: {exe}")

        base = tempfile.mkdtemp(prefix="type-perf-bin-guard-", dir="/tmp")
        try:
            script = os.path.join(base, "s.json")
            out = os.path.join(base, "out.json")
            with open(script, "w", encoding="utf-8") as fh:
                json.dump([{"do": "go"}], fh)

            # 1. Missing -libraryPath must exit 2 immediately.
            r_missing = self._run(
                [exe, "-TypePerfScript", script, "-TypePerfOut", out, "-TypePerfAlpha", "0.02"]
            )
            self.assertEqual(r_missing.returncode, 2, r_missing.stderr)
            self.assertIn("PERF SAFETY REFUSAL", r_missing.stderr)

            # 2. ~/Documents/Type libraryPath must exit 2 immediately.
            r_docs = self._run(
                [
                    exe,
                    "-libraryPath",
                    os.path.expanduser("~/Documents/Type"),
                    "-TypePerfScript",
                    script,
                    "-TypePerfOut",
                    out,
                    "-TypePerfAlpha",
                    "0.02",
                ]
            )
            self.assertEqual(r_docs.returncode, 2, r_docs.stderr)
            self.assertIn("PERF SAFETY REFUSAL", r_docs.stderr)

            # 3. Opacity > 0.05 must exit 2 immediately.
            r_alpha = self._run(
                [
                    exe,
                    "-libraryPath",
                    base,
                    "-TypePerfScript",
                    script,
                    "-TypePerfOut",
                    out,
                    "-TypePerfAlpha",
                    "0.08",
                ]
            )
            self.assertEqual(r_alpha.returncode, 2, r_alpha.stderr)
            self.assertIn("PERF SAFETY REFUSAL", r_alpha.stderr)
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_benchmark_templates_are_generic_and_render_cleanly(self):
        bench_dir = os.path.join(PERF_DIR, "benchmarks")
        self.assertTrue(os.path.isdir(bench_dir))
        files = sorted(f for f in os.listdir(bench_dir) if f.endswith(".json"))
        self.assertGreaterEqual(len(files), 3)

        allowed_tokens = {
            "{{SMALL_NB}}",
            "{{LARGE_NB}}",
            "{{EXTRA_NB}}",
            "{{SMALL_PAGE}}",
            "{{LARGE_PAGE}}",
            "{{PAGE_200KB}}",
        }
        base = tempfile.mkdtemp(prefix="type-perf-bench-test-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            mklib.generate_synthetic(
                lib, count=20, small_count=5, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )
            for fname in files:
                path = os.path.join(bench_dir, fname)
                with open(path, encoding="utf-8") as fh:
                    steps = json.load(fh)
                self.assertIsInstance(steps, list, fname)
                for step in steps:
                    for field in ("page", "notebook", "to"):
                        if field in step:
                            self.assertIn(
                                step[field],
                                allowed_tokens,
                                f"{fname} field {field!r} must use a generic placeholder, got {step[field]!r}",
                            )
                out = os.path.join(base, f"rendered-{fname}")
                res = self._run([sys.executable, os.path.join(PERF_DIR, "render-script.py"), path, lib, out])
                self.assertEqual(res.returncode, 0, res.stderr)
                with open(out, encoding="utf-8") as fh:
                    rendered_text = fh.read()
                self.assertNotIn("{{", rendered_text, f"Unreplaced placeholder in {fname}")
        finally:
            shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
