#!/usr/bin/env python3
"""Fail-closed safety guard and behavioral tests for Type's performance measurement harness."""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest

PERF_DIR = os.path.dirname(os.path.abspath(__file__))
if PERF_DIR not in sys.path:
    sys.path.insert(0, PERF_DIR)

import mklib
import mkprefs
import safety
import table


def _make_fake_app(
    root: str,
    bundle_id: str,
    *,
    with_doc_types: bool = False,
    exe_body: str = "#!/bin/sh\nexit 0\n",
) -> str:
    app = os.path.join(root, "FakeType.app")
    contents = os.path.join(app, "Contents")
    macos_dir = os.path.join(contents, "MacOS")
    os.makedirs(macos_dir, exist_ok=True)
    plist: dict = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "Type"}
    if with_doc_types:
        plist["CFBundleDocumentTypes"] = [{"CFBundleTypeName": "Markdown"}]
    with open(os.path.join(contents, "Info.plist"), "wb") as fh:
        plistlib.dump(plist, fh)
    exe = os.path.join(macos_dir, "Type")
    with open(exe, "w", encoding="utf-8") as fh:
        fh.write(exe_body)
    os.chmod(exe, os.stat(exe).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return app


class SafetyModuleTests(unittest.TestCase):
    def test_alpha_guard_accepts_safe_values(self):
        for ok in (0.0, 0.01, 0.02, 0.05, "0.02", "0.05", "0.0"):
            val = safety.validate_alpha(ok)
            self.assertLessEqual(val, 0.05)
            self.assertGreaterEqual(val, 0.0)

    def test_alpha_guard_refuses_unsafe_values(self):
        for bad in (0.051, 0.06, 0.5, 1.0, -0.01, "-0.1", "-0.0", "0.2", "nan", "inf", "abc", "", " 0.02"):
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

    def test_scratch_path_refuses_documents_home_root_temp_roots_and_checkout(self):
        home = os.path.expanduser("~")
        forbidden = [
            "",
            "/",
            home,
            "/tmp",
            "/private/tmp",
            "/var/tmp",
            tempfile.gettempdir(),
            os.path.join(home, "Documents"),
            os.path.join(home, "Documents", "Type"),
            os.path.join(home, "documents", "type"),
            os.path.join(home, "Documents", "Type", "Notebook"),
            "~/Documents/Type",
            safety.REPO_ROOT,
            os.path.join(safety.REPO_ROOT, "Type"),
            "/Applications/Type.app",
        ]
        for path in forbidden:
            for req_tmp in (False, True):
                with self.subTest(path=path, require_tmp=req_tmp):
                    with self.assertRaises(safety.SafetyError):
                        safety.validate_scratch_path(path, label="library", require_tmp=req_tmp)

    def test_safety_cli_refuses_temp_root_itself(self):
        for bad in ("/tmp", "/private/tmp", "/var/tmp", os.path.expanduser("~")):
            with self.subTest(path=bad):
                res = subprocess.run(
                    [sys.executable, os.path.join(PERF_DIR, "safety.py"), "scratch-path", bad, "--require-tmp"],
                    capture_output=True,
                    text=True,
                )
                self.assertNotEqual(res.returncode, 0)
                self.assertIn("SAFETY REFUSAL", res.stderr)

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

    def test_notebook_name_and_relative_page_path_guards(self):
        for bad_nb in ("", " ", ".", "..", "../escaped", "a/b", r"a\b", ".hidden"):
            with self.subTest(notebook=bad_nb):
                with self.assertRaises(safety.SafetyError):
                    safety.validate_notebook_name(bad_nb)

        base = tempfile.mkdtemp(prefix="type-perf-relpage-test-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            os.makedirs(os.path.join(lib, "Extra"))
            outside = os.path.join(base, "outside")
            os.makedirs(outside)
            os.symlink(outside, os.path.join(lib, "Linked"))

            for bad_page in (
                "",
                "../outside.md",
                "Extra/../../outside.md",
                "/tmp/outside.md",
                "~/Documents/Type/a.md",
                "just-a-file.md",
                "Extra//file.md",
                r"Extra\file.md",
                "Linked/escape.md",
            ):
                with self.subTest(page=bad_page):
                    with self.assertRaises(safety.SafetyError):
                        safety.validate_relative_page_path(bad_page, lib)

            rel, real = safety.validate_relative_page_path("Extra/Perf 200 KB.md", lib)
            self.assertEqual(rel, "Extra/Perf 200 KB.md")
            self.assertTrue(real.endswith("/Extra/Perf 200 KB.md"))
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_derived_data_refuses_build_directories(self):
        checkout_build = os.path.join(safety.REPO_ROOT, "build")
        for bad in ("build", "build-release", "/tmp/build/pr2", "/tmp/build-release/pr2", checkout_build):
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

    def test_library_tree_refuses_symlinks_leading_out(self):
        base = tempfile.mkdtemp(prefix="type-perf-tree-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            os.makedirs(os.path.join(lib, "Large"))
            os.makedirs(os.path.join(base, "outside"))
            os.symlink("Large", os.path.join(lib, "Inside"))
            safety.validate_library_tree(lib)
            link = os.path.join(lib, "Large", "Out")
            os.symlink(os.path.join(base, "outside"), link)
            with self.assertRaises(safety.SafetyError):
                safety.validate_library_tree(lib)
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_output_json_never_overwrites_an_input(self):
        base = tempfile.mkdtemp(prefix="type-perf-out-", dir="/tmp")
        try:
            lib, script = os.path.join(base, "lib"), os.path.join(base, "s.json")
            os.mkdir(lib)
            open(script, "w").close()
            for bad in (script, os.path.join(lib, "o.json"), os.path.join(base, "o.txt"), base):
                with self.subTest(out=bad), self.assertRaises(safety.SafetyError):
                    safety.validate_output_json(bad, lib, [script])
            ok = os.path.join(base, "o.json")
            self.assertEqual(safety.validate_output_json(ok, lib, [script, ""]), ok)
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_verify_app_bundle_refuses_symlinked_executable_escaping_bundle(self):
        base = tempfile.mkdtemp(prefix="type-perf-appcheck-", dir="/tmp")
        try:
            app = _make_fake_app(base, "com.ajm.type.perf.valid")
            self.assertEqual(
                safety.validate_app_bundle_path(app, require_verified_executable=True),
                os.path.abspath(app),
            )

            # Replace Contents/MacOS/Type with a symlink escaping the bundle.
            exe = os.path.join(app, "Contents", "MacOS", "Type")
            os.remove(exe)
            os.symlink("/bin/sh", exe)
            with self.assertRaises(safety.SafetyError):
                safety.validate_app_bundle_path(app, require_verified_executable=True)
        finally:
            shutil.rmtree(base, ignore_errors=True)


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

    def test_mklib_refuses_traversal_notebook_names_and_writes_nothing_outside(self):
        base = tempfile.mkdtemp(prefix="type-perf-mklib-trav-", dir="/tmp")
        try:
            dst = os.path.join(base, "lib")
            escaped = os.path.join(base, "escaped")
            res = self._run(
                [
                    sys.executable,
                    os.path.join(PERF_DIR, "mklib.py"),
                    "--dst",
                    dst,
                    "--extra-name",
                    "../escaped",
                ]
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("SAFETY REFUSAL", res.stderr)
            self.assertFalse(os.path.exists(escaped))
            self.assertFalse(os.path.exists(dst))
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_mklib_refuses_overlapping_source_and_destination_without_wiping_source(self):
        base = tempfile.mkdtemp(prefix="type-perf-mklib-overlap-", dir="/tmp")
        try:
            src = os.path.join(base, "src")
            mklib.generate_synthetic(
                src, count=5, small_count=2, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )
            sentinel = os.path.join(src, "Large", "sentinel.md")
            with open(sentinel, "w", encoding="utf-8") as fh:
                fh.write("# Keep Me\n")

            for bad_dst in (src, os.path.join(src, "nested"), base):
                with self.subTest(dst=bad_dst):
                    res = self._run(
                        [
                            sys.executable,
                            os.path.join(PERF_DIR, "mklib.py"),
                            "--source",
                            src,
                            "--notebook",
                            "Large",
                            "--dst",
                            bad_dst,
                            "--count",
                            "10",
                        ]
                    )
                    self.assertNotEqual(res.returncode, 0)
                    self.assertIn("SAFETY REFUSAL", res.stderr)
                    self.assertTrue(os.path.isfile(sentinel), "source library was wiped!")
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_mklib_refuses_wiping_unowned_nonempty_directory(self):
        # Create a non-empty dir under /tmp WITHOUT a type-perf-* prefix and WITHOUT marker.
        unrelated = tempfile.mkdtemp(prefix="unrelated-dir-", dir="/tmp")
        try:
            keep = os.path.join(unrelated, "important.txt")
            with open(keep, "w", encoding="utf-8") as fh:
                fh.write("do not delete\n")
            res = self._run(
                [sys.executable, os.path.join(PERF_DIR, "mklib.py"), "--dst", unrelated, "--count", "3"]
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("SAFETY REFUSAL", res.stderr)
            self.assertTrue(os.path.isfile(keep))
        finally:
            shutil.rmtree(unrelated, ignore_errors=True)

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

    def test_render_script_refuses_traversal_and_absolute_page_200kb(self):
        base = tempfile.mkdtemp(prefix="type-perf-render-trav-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            mklib.generate_synthetic(
                lib, count=4, small_count=2, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )
            tpl = os.path.join(base, "tpl.json")
            out = os.path.join(base, "out.json")
            with open(tpl, "w", encoding="utf-8") as fh:
                json.dump([{"do": "type", "page": "{{PAGE_200KB}}"}], fh)

            for bad_200kb in ("../outside.md", "/tmp/outside.md", "Extra/../../outside.md"):
                with self.subTest(page_200kb=bad_200kb):
                    res = self._run(
                        [
                            sys.executable,
                            os.path.join(PERF_DIR, "render-script.py"),
                            tpl,
                            lib,
                            out,
                            "--page-200kb",
                            bad_200kb,
                        ]
                    )
                    self.assertNotEqual(res.returncode, 0)
                    self.assertIn("SAFETY REFUSAL", res.stderr)
                    self.assertFalse(os.path.exists(out))
        finally:
            shutil.rmtree(base, ignore_errors=True)


class HarnessScriptGuardTests(unittest.TestCase):
    def _run(self, args: list[str], env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        merged = os.environ.copy()
        if env:
            merged.update(env)
        return subprocess.run(args, capture_output=True, text=True, env=merged)

    def test_install_driver_refuses_repo_checkout_and_git_worktree(self):
        # Always refuses REPO_ROOT even on a clean git-archive export with NO .git directory.
        res_repo = self._run([sys.executable, os.path.join(PERF_DIR, "install-driver.py"), safety.REPO_ROOT, "pr2"])
        self.assertNotEqual(res_repo.returncode, 0)
        self.assertIn("SAFETY REFUSAL", res_repo.stderr)

        tmp_git = tempfile.mkdtemp(prefix="type-perf-install-git-", dir="/tmp")
        try:
            os.mkdir(os.path.join(tmp_git, ".git"))
            res = self._run([sys.executable, os.path.join(PERF_DIR, "install-driver.py"), tmp_git, "pr2"])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("SAFETY REFUSAL", res.stderr)
        finally:
            shutil.rmtree(tmp_git, ignore_errors=True)

    def test_install_driver_refuses_symlinked_staging_targets_without_mutating_checkout(self):
        base = tempfile.mkdtemp(prefix="type-perf-symlink-stage-", dir="/tmp")
        try:
            fake_checkout = os.path.join(base, "checkout")
            os.makedirs(os.path.join(fake_checkout, "Type", "App"))
            os.makedirs(os.path.join(fake_checkout, "Type", "Library"))
            os.makedirs(os.path.join(fake_checkout, "Type.xcodeproj"))

            orig_app = "struct TypeApp {\n    init() {\n    }\n}\n"
            orig_win = "struct LibraryWindow {\n    func f() {\n        state.editor = controller\n    }\n}\n"
            with open(os.path.join(fake_checkout, "Type", "App", "TypeApp.swift"), "w", encoding="utf-8") as fh:
                fh.write(orig_app)
            with open(os.path.join(fake_checkout, "Type", "Library", "LibraryWindow.swift"), "w", encoding="utf-8") as fh:
                fh.write(orig_win)
            with open(os.path.join(fake_checkout, "Type", "Info.plist"), "wb") as fh:
                plistlib.dump({"CFBundleDocumentTypes": [{"CFBundleTypeName": "MD"}]}, fh)
            with open(os.path.join(fake_checkout, "Type.xcodeproj", "project.pbxproj"), "w", encoding="utf-8") as fh:
                fh.write("PRODUCT_BUNDLE_IDENTIFIER = com.ajm.type;\nDebugSnapshot.swift\n")

            stage = os.path.join(base, "stage")
            os.makedirs(stage)
            os.symlink(os.path.join(fake_checkout, "Type"), os.path.join(stage, "Type"))
            shutil.copytree(os.path.join(fake_checkout, "Type.xcodeproj"), os.path.join(stage, "Type.xcodeproj"))

            res = self._run([sys.executable, os.path.join(PERF_DIR, "install-driver.py"), stage, "pr2"])
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("SAFETY REFUSAL", res.stderr)
            with open(os.path.join(fake_checkout, "Type", "App", "TypeApp.swift"), encoding="utf-8") as fh:
                self.assertEqual(fh.read(), orig_app)
            self.assertFalse(os.path.exists(os.path.join(fake_checkout, "Type", "App", "PerfDriver.swift")))
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_install_driver_succeeds_on_clean_staging_copy_and_verifies_mutations(self):
        base = tempfile.mkdtemp(prefix="type-perf-clean-stage-", dir="/tmp")
        try:
            stage = os.path.join(base, "stage")
            os.makedirs(os.path.join(stage, "Type", "App"))
            os.makedirs(os.path.join(stage, "Type", "Library"))
            os.makedirs(os.path.join(stage, "Type.xcodeproj"))

            shutil.copyfile(
                os.path.join(safety.REPO_ROOT, "Type", "App", "TypeApp.swift"),
                os.path.join(stage, "Type", "App", "TypeApp.swift"),
            )
            shutil.copyfile(
                os.path.join(safety.REPO_ROOT, "Type", "Library", "LibraryWindow.swift"),
                os.path.join(stage, "Type", "Library", "LibraryWindow.swift"),
            )
            shutil.copyfile(
                os.path.join(safety.REPO_ROOT, "Type", "Info.plist"),
                os.path.join(stage, "Type", "Info.plist"),
            )
            shutil.copyfile(
                os.path.join(safety.REPO_ROOT, "Type.xcodeproj", "project.pbxproj"),
                os.path.join(stage, "Type.xcodeproj", "project.pbxproj"),
            )

            res = self._run([sys.executable, os.path.join(PERF_DIR, "install-driver.py"), stage, "unitstage"])
            self.assertEqual(res.returncode, 0, res.stderr)

            self.assertTrue(os.path.isfile(os.path.join(stage, "Type", "App", "PerfDriver.swift")))
            with open(os.path.join(stage, "Type.xcodeproj", "project.pbxproj"), encoding="utf-8") as fh:
                pbx = fh.read()
            self.assertNotIn("PRODUCT_BUNDLE_IDENTIFIER = com.ajm.type;", pbx)
            self.assertIn("PRODUCT_BUNDLE_IDENTIFIER = com.ajm.type.perf.unitstage;", pbx)
            self.assertIn("PerfDriver.swift", pbx)
            with open(os.path.join(stage, "Type", "Info.plist"), "rb") as fh:
                plist = plistlib.load(fh)
            self.assertNotIn("CFBundleDocumentTypes", plist)

            # A second run changes nothing; a project with an unexpected number of matches is refused.
            install = [sys.executable, os.path.join(PERF_DIR, "install-driver.py"), stage, "unitstage"]
            self.assertEqual(self._run(install).returncode, 0)
            pbx_path = os.path.join(stage, "Type.xcodeproj", "project.pbxproj")
            with open(pbx_path, encoding="utf-8") as fh:
                self.assertEqual(fh.read(), pbx)
            with open(pbx_path, "a", encoding="utf-8") as fh:
                fh.write("PRODUCT_BUNDLE_IDENTIFIER = com.ajm.type;\n")
            r_extra = self._run(install)
            self.assertNotEqual(r_extra.returncode, 0)
            self.assertIn("expected 2", r_extra.stderr)
        finally:
            shutil.rmtree(base, ignore_errors=True)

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

    def test_run_live_refuses_alpha_bundle_doctypes_documents_installed_app_and_traversal_pages(self):
        run_sh = os.path.join(PERF_DIR, "run-live.sh")
        base = tempfile.mkdtemp(prefix="type-perf-run-guard-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            os.makedirs(os.path.join(lib, "Large"))
            script = os.path.join(base, "s.json")
            with open(script, "w", encoding="utf-8") as fh:
                json.dump([{"do": "go"}], fh)
            out = os.path.join(base, "out.json")
            good_app = _make_fake_app(os.path.join(base, "good"), "com.ajm.type.perf.guard", with_doc_types=False)
            real_bid_app = _make_fake_app(os.path.join(base, "realbid"), "com.ajm.type", with_doc_types=False)
            doctypes_app = _make_fake_app(os.path.join(base, "doctypes"), "com.ajm.type.perf.guard", with_doc_types=True)

            # Opacity > 0.05 and negative (env and CLI)
            for args, env in (
                ([run_sh, lib, script, out, "--app", good_app], {"LIVE_ALPHA": "0.06"}),
                ([run_sh, lib, script, out, "--app", good_app, "--alpha", "0.2"], None),
                ([run_sh, lib, script, out, "--app", good_app, "--alpha", "-0.1"], None),
            ):
                r = self._run(args, env=env)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn("SAFETY REFUSAL", r.stderr)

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

            # Relative traversal and absolute --page-200kb must fail with zero files created outside
            outside_rel = os.path.join(base, "outside.md")
            outside_abs = os.path.join(base, "abs-outside.md")
            r7 = self._run([run_sh, lib, script, out, "--app", good_app, "--page-200kb", "../outside.md", "--no-lock"])
            self.assertNotEqual(r7.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r7.stderr)
            self.assertFalse(os.path.exists(outside_rel))

            r8 = self._run([run_sh, lib, script, out, "--app", good_app, "--page-200kb", outside_abs, "--no-lock"])
            self.assertNotEqual(r8.returncode, 0)
            self.assertIn("SAFETY REFUSAL", r8.stderr)
            self.assertFalse(os.path.exists(outside_abs))
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_run_live_behavioral_strict_exit_codes_and_arg_passing(self):
        run_sh = os.path.join(PERF_DIR, "run-live.sh")
        base = tempfile.mkdtemp(prefix="type-perf-run-behav-", dir="/tmp")
        bid = f"com.ajm.type.perf.behav{os.getpid()}"
        try:
            lib = os.path.join(base, "lib")
            mklib.generate_synthetic(
                lib, count=4, small_count=2, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )
            script = os.path.join(base, "s.json")
            with open(script, "w", encoding="utf-8") as fh:
                json.dump([{"do": "go", "page": "{{LARGE_PAGE}}"}], fh)

            # Fake app that records argv and writes controlled JSON based on FAKE_MODE.
            argv_log = os.path.join(base, "argv.json")
            fake_exe = f"""#!/usr/bin/env python3
import json, os, sys
argv = sys.argv[1:]
with open({argv_log!r}, "w") as fh:
    json.dump(argv, fh)
mode = os.environ.get("FAKE_MODE", "ok")
if mode == "crash":
    sys.stderr.write("simulated crash\\n")
    raise SystemExit(7)
out_idx = argv.index("-TypePerfOut") + 1
out_path = argv[out_idx]
payload = {{
    "meta": {{
        "hz": 120.0,
        "visibleAtEnd": mode != "invisible",
        "key": False,
        "menusFollow": True,
        "frontmost": False,
        "coveredTimes": 1 if mode == "covered" else 0,
        "done": mode != "incomplete",
        "window": "{{{{0, 0}}, {{1200, 800}}}}",
        "pages": {{"Large": 4}},
    }},
    "launch": {{"appInit": 10, "settled": 100, "work": {{"busy": 20, "longest": 5}}, "footprint": 50}},
    "results": [
        {{
            "label": "Open",
            "kind": "action",
            "footprint": 55,
            "samples": [
                {{"first": 5, "busy": 4, "longest": 3, "dropped": 0, "hitch": 0, "visible": 0 if mode == "hidden" else 1}}
            ],
        }}
    ],
}}
with open(out_path, "w") as fh:
    json.dump(payload, fh)
raise SystemExit(0)
"""
            app = _make_fake_app(base, bid, with_doc_types=False, exe_body=fake_exe)
            out = os.path.join(base, "out.json")

            # 1. Valid run succeeds and passes -libraryPath and -TypePerfAlpha <= 0.05.
            r_ok = self._run([run_sh, lib, script, out, "--app", app, "--no-lock"], env={"FAKE_MODE": "ok"})
            self.assertEqual(r_ok.returncode, 0, r_ok.stderr)
            with open(argv_log, encoding="utf-8") as fh:
                passed = json.load(fh)
            self.assertIn("-libraryPath", passed)
            self.assertIn("-TypePerfAlpha", passed)
            self.assertLessEqual(float(passed[passed.index("-TypePerfAlpha") + 1]), 0.05)
            # Cleanup removed leftover prefs plist.
            self.assertFalse(os.path.exists(os.path.expanduser(f"~/Library/Preferences/{bid}.plist")))

            # 2. Crashing, incomplete, covered, and hidden runs all exit non-zero!
            for bad_mode in ("crash", "incomplete", "covered", "hidden", "invisible"):
                with self.subTest(mode=bad_mode):
                    r_bad = self._run(
                        [run_sh, lib, script, out, "--app", app, "--no-lock"],
                        env={"FAKE_MODE": bad_mode},
                    )
                    self.assertNotEqual(r_bad.returncode, 0, f"mode {bad_mode} unexpectedly exited 0")
                    self.assertFalse(os.path.exists(os.path.expanduser(f"~/Library/Preferences/{bid}.plist")))
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_run_live_stops_only_its_child_and_cleans_up_when_signalled(self):
        """TERM, INT and HUP, sent to lock.py (which run-live.sh execs) twice, still clean everything up."""
        base = tempfile.mkdtemp(prefix="type-perf-signal-", dir="/tmp")
        bid = f"com.ajm.type.perf.sig{os.getpid()}"
        plist = os.path.expanduser(f"~/Library/Preferences/{bid}.plist")
        procs: list[subprocess.Popen] = []
        try:
            lib = os.path.join(base, "lib")
            mklib.generate_synthetic(
                lib, count=2, small_count=1, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )
            script = os.path.join(base, "s.json")
            with open(script, "w", encoding="utf-8") as fh:
                json.dump([{"do": "go"}], fh)
            started = os.path.join(base, "started.json")
            exe = f"""#!/usr/bin/env python3
import json, os, sys, time
with open({started + ".tmp"!r}, "w") as fh:
    json.dump([os.getpid(), sys.argv[sys.argv.index("-libraryPath") + 1]], fh)
os.rename({started + ".tmp"!r}, {started!r})
time.sleep(60)
"""
            app = _make_fake_app(base, bid, exe_body=exe)
            bystander = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
            procs.append(bystander)
            env = {**os.environ, "PERF_LOCK_FILE": os.path.join(base, "lock")}
            for sig, code in ((signal.SIGTERM, 143), (signal.SIGINT, 130), (signal.SIGHUP, 143)):
                with self.subTest(signal=sig.name):
                    run = subprocess.Popen(
                        [os.path.join(PERF_DIR, "run-live.sh"), lib, script, os.path.join(base, "o.json"), "--app", app],
                        env=env,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                    procs.append(run)
                    deadline = time.time() + 30
                    while not os.path.exists(started) and time.time() < deadline:
                        time.sleep(0.05)
                    with open(started, encoding="utf-8") as fh:
                        pid, run_lib = json.load(fh)
                    os.remove(started)
                    run.send_signal(sig)
                    time.sleep(0.1)
                    if run.poll() is None:
                        run.send_signal(sig)
                    self.assertEqual(run.wait(timeout=20), code)
                    with self.assertRaises(ProcessLookupError):
                        os.kill(pid, 0)
                    self.assertFalse(os.path.exists(os.path.dirname(run_lib)), "run directory left behind")
                    self.assertFalse(os.path.exists(plist), "preferences left behind")
            self.assertIsNone(bystander.poll(), "an unrelated process was stopped")
        finally:
            for p in procs:
                if p.poll() is None:
                    p.kill()
                p.wait()
            shutil.rmtree(base, ignore_errors=True)

    def test_cleanup_perf_refuses_an_app_with_another_bundle_id(self):
        base = tempfile.mkdtemp(prefix="type-perf-clean-bid-", dir="/tmp")
        try:
            app = _make_fake_app(base, "com.ajm.type.perf.someoneelse")
            r = self._run([os.path.join(PERF_DIR, "cleanup-perf.sh"), "guardnone", app])
            self.assertEqual(r.returncode, 2, r.stderr)
            self.assertIn("SAFETY REFUSAL", r.stderr)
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

    def test_table_strict_validation_and_perfect_120hz_300ms_window(self):
        base = tempfile.mkdtemp(prefix="type-perf-table-test-", dir="/tmp")
        try:
            def _write(name: str, payload: dict) -> str:
                p = os.path.join(base, name)
                with open(p, "w", encoding="utf-8") as fh:
                    json.dump(payload, fh)
                return p

            # Perfect 120 Hz motion fixture (50 buckets, moving from bucket 2 onward).
            period = 1000.0 / 120.0
            exact_refs = [[k * period, 1.0, 1 if k >= 2 else 0] for k in range(50)]
            rounded_refs = [[round(k * 8.33, 2), 1.0, 1 if k >= 2 else 0] for k in range(50)]
            for label, refs in (("exact", exact_refs), ("rounded", rounded_refs)):
                sample = {
                    "firstMove": refs[2][0] + 0.5,
                    "settled": refs[-1][0],
                    "delivered": 48,
                    "expected": 48,
                    "longestWait": 8.3,
                    "longest": 2.0,
                    "busy": 30.0,
                    "visible": 1,
                    "refreshes": refs,
                }
                pct = table.compute_first_300ms_pct(sample, 120.0)
                self.assertEqual(pct, 100.0, f"{label} fixture gave {pct}%")

            good_json = _write(
                "good.json",
                {
                    "meta": {"hz": 120.0, "visibleAtEnd": True, "key": False, "menusFollow": True, "frontmost": False, "coveredTimes": 0, "done": True, "window": "w", "pages": {"Large": 10}},
                    "launch": {"appInit": 10, "settled": 50, "work": {"busy": 10, "longest": 2}, "footprint": 40},
                    "results": [
                        {
                            "label": "Toggle",
                            "kind": "motion",
                            "footprint": 45,
                            "samples": [
                                {
                                    "firstMove": exact_refs[2][0] + 0.5,
                                    "settled": exact_refs[-1][0],
                                    "delivered": 48,
                                    "expected": 48,
                                    "longestWait": 8.3,
                                    "longest": 2.0,
                                    "busy": 30.0,
                                    "visible": 1,
                                    "refreshes": exact_refs,
                                }
                            ],
                        }
                    ],
                },
            )
            r_good = self._run([sys.executable, os.path.join(PERF_DIR, "table.py"), good_json])
            self.assertEqual(r_good.returncode, 0, r_good.stderr)
            self.assertIn("first 300 ms 100%", r_good.stdout)
            self.assertNotIn("103%", r_good.stdout)

            # All-hidden sample must fail non-zero and NEVER fall back to hidden stats.
            hidden_json = _write(
                "hidden.json",
                {
                    "meta": {"hz": 120.0, "visibleAtEnd": True, "key": False, "menusFollow": True, "frontmost": False, "coveredTimes": 0, "done": True, "window": "w", "pages": {"Large": 10}},
                    "launch": {"appInit": 10, "settled": 50, "work": {"busy": 10, "longest": 2}, "footprint": 40},
                    "results": [
                        {
                            "label": "HiddenStep",
                            "kind": "action",
                            "footprint": 45,
                            "samples": [{"first": 99.0, "busy": 50.0, "longest": 25.0, "dropped": 1, "hitch": 8.0, "visible": 0}],
                        }
                    ],
                },
            )
            r_hidden = self._run([sys.executable, os.path.join(PERF_DIR, "table.py"), hidden_json])
            self.assertNotEqual(r_hidden.returncode, 0)
            self.assertIn("0/1 visible samples", r_hidden.stdout)
            self.assertNotIn("99.0", r_hidden.stdout)

            # Missing evidence is not a pass: no coveredTimes, no per-sample visibility, no results.
            for drop in ("coveredTimes", "visible", "results"):
                with self.subTest(missing=drop):
                    with open(good_json, encoding="utf-8") as fh:
                        d = json.load(fh)
                    if drop == "coveredTimes":
                        del d["meta"]["coveredTimes"]
                    elif drop == "visible":
                        del d["results"][0]["samples"][0]["visible"]
                    else:
                        d["results"] = []
                    r_drop = self._run([sys.executable, os.path.join(PERF_DIR, "table.py"), _write("drop.json", d)])
                    self.assertNotEqual(r_drop.returncode, 0)

            # done=False must fail non-zero by default, pass only with --allow-incomplete.
            incomplete_json = _write(
                "incomplete.json",
                {
                    "meta": {"hz": 120.0, "visibleAtEnd": True, "key": False, "menusFollow": True, "frontmost": False, "coveredTimes": 0, "done": False, "window": "w", "pages": {"Large": 10}},
                    "launch": {"appInit": 10, "settled": 50, "work": {"busy": 10, "longest": 2}, "footprint": 40},
                    "results": [],
                },
            )
            r_inc = self._run([sys.executable, os.path.join(PERF_DIR, "table.py"), incomplete_json])
            self.assertNotEqual(r_inc.returncode, 0)
            r_inc_allow = self._run([sys.executable, os.path.join(PERF_DIR, "table.py"), "--allow-incomplete", incomplete_json])
            self.assertEqual(r_inc_allow.returncode, 0, r_inc_allow.stderr)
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


@unittest.skipUnless(os.environ.get("PERF_TEST_APP"), "PERF_TEST_APP not set")
class CompiledPerfBinaryGuardTests(unittest.TestCase):
    def _run(self, args: list[str]) -> subprocess.CompletedProcess[str]:
        return subprocess.run(args, capture_output=True, text=True, timeout=60)

    def _verified_exe(self) -> str:
        raw_app = os.environ["PERF_TEST_APP"]
        app = safety.validate_app_bundle_path(raw_app, require_verified_executable=True)
        return os.path.join(app, "Contents", "MacOS", "Type")

    def test_compiled_binary_refuses_zero_args_bad_paths_and_invalid_alpha(self):
        exe = self._verified_exe()
        base = tempfile.mkdtemp(prefix="type-perf-bin-guard-", dir="/tmp")
        try:
            script = os.path.join(base, "s.json")
            out = os.path.join(base, "out.json")
            with open(script, "w", encoding="utf-8") as fh:
                json.dump([], fh)

            # 0. Zero arguments MUST exit 2 immediately (never fall through to ~/Documents/Type).
            r_zero = self._run([exe])
            self.assertEqual(r_zero.returncode, 2, r_zero.stderr)
            self.assertIn("PERF SAFETY REFUSAL", r_zero.stderr)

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

            # 3. Symlink pointing into ~/Documents must exit 2 immediately.
            docs_link = os.path.join(base, "docs-link")
            os.symlink(os.path.expanduser("~/Documents"), docs_link)
            r_sym = self._run(
                [
                    exe,
                    "-libraryPath",
                    docs_link,
                    "-TypePerfScript",
                    script,
                    "-TypePerfOut",
                    out,
                    "-TypePerfAlpha",
                    "0.02",
                ]
            )
            self.assertEqual(r_sym.returncode, 2, r_sym.stderr)
            self.assertIn("PERF SAFETY REFUSAL", r_sym.stderr)

            # 3b. A missing library, and one holding a link that leads out of it, exit 2.
            linked = os.path.join(base, "linked")
            os.mkdir(linked)
            os.symlink("/usr/share", os.path.join(linked, "Out"))
            for bad_lib in (os.path.join(base, "nowhere"), linked):
                with self.subTest(library=bad_lib):
                    r_lib = self._run([exe, "-libraryPath", bad_lib, "-TypePerfScript", script, "-TypePerfOut", out])
                    self.assertEqual(r_lib.returncode, 2, r_lib.stderr)
                    self.assertIn("PERF SAFETY REFUSAL", r_lib.stderr)

            good_lib = os.path.join(base, "good-lib")
            os.mkdir(good_lib)
            # 4. Negative, NaN, Inf, non-numeric, and >0.05 alpha must all exit 2 immediately.
            for bad_alpha in ("-0.1", "nan", "inf", "abc", "0.051", "0.08"):
                with self.subTest(alpha=bad_alpha):
                    r_alpha = self._run(
                        [
                            exe,
                            "-libraryPath",
                            good_lib,
                            "-TypePerfScript",
                            script,
                            "-TypePerfOut",
                            out,
                            "-TypePerfAlpha",
                            bad_alpha,
                        ]
                    )
                    self.assertEqual(r_alpha.returncode, 2, r_alpha.stderr)
                    self.assertIn("PERF SAFETY REFUSAL", r_alpha.stderr)
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_compiled_binary_enforces_first_order_window_protections_and_page_containment(self):
        exe = self._verified_exe()
        base = tempfile.mkdtemp(prefix="type-perf-bin-probe-", dir="/tmp")
        try:
            lib = os.path.join(base, "lib")
            mklib.generate_synthetic(
                lib, count=3, small_count=2, large_name="Large", small_name="Small", extra_name="Extra", seed=1
            )

            # 1. Probe first-order window protections BEFORE visibility.
            probe_script = os.path.join(base, "probe.json")
            probe_out = os.path.join(base, "probe-out.json")
            probe_trash = os.path.join(base, "trash")
            with open(probe_script, "w", encoding="utf-8") as fh:
                json.dump([], fh)

            r_probe = self._run(
                [
                    exe,
                    "-ApplePersistenceIgnoreState",
                    "YES",
                    "-libraryPath",
                    lib,
                    "-TypePerfScript",
                    probe_script,
                    "-TypePerfOut",
                    probe_out,
                    "-TypePerfTrash",
                    probe_trash,
                    "-TypePerfAlpha",
                    "0.02",
                ]
            )
            self.assertEqual(r_probe.returncode, 0, r_probe.stderr)
            with open(probe_out, encoding="utf-8") as fh:
                data = json.load(fh)
            meta = data["meta"]
            self.assertTrue(meta.get("done"))
            self.assertFalse(meta.get("frontmost"))
            self.assertFalse(meta.get("key"))
            self.assertFalse(meta.get("canBecomeKey"))
            self.assertFalse(meta.get("canBecomeMain"))
            self.assertTrue(meta.get("ignoresMouseEvents"))
            self.assertLessEqual(meta.get("alpha", 1.0), 0.05)

            first_order = meta.get("firstOrder")
            self.assertIsInstance(first_order, dict, "firstOrder probe telemetry missing")
            self.assertFalse(first_order["wasVisible"], "protections must apply BEFORE window becomes visible")
            self.assertLessEqual(first_order["alpha"], 0.05)
            self.assertTrue(first_order["ignoresMouseEvents"])
            self.assertFalse(first_order["canBecomeKey"])
            self.assertFalse(first_order["canBecomeMain"])

            # 2. Traversal page path in script must be refused with exit 2.
            trav_script = os.path.join(base, "trav.json")
            trav_out = os.path.join(base, "trav-out.json")
            with open(trav_script, "w", encoding="utf-8") as fh:
                json.dump([{"do": "go", "page": "../outside.md"}], fh)
            r_trav = self._run(
                [
                    exe,
                    "-ApplePersistenceIgnoreState",
                    "YES",
                    "-libraryPath",
                    lib,
                    "-TypePerfScript",
                    trav_script,
                    "-TypePerfOut",
                    trav_out,
                    "-TypePerfTrash",
                    probe_trash,
                    "-TypePerfAlpha",
                    "0.02",
                ]
            )
            self.assertEqual(r_trav.returncode, 2, r_trav.stderr)
            self.assertIn("PERF SAFETY REFUSAL", r_trav.stderr)
        finally:
            shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
