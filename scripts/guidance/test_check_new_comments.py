"""The owner's ask: a change that adds a comment or a long docstring fails, naming file and line."""

import contextlib
import hashlib
import io
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import check_new_comments

RULES = {
    "skip_prefixes": ["archive/", "evidence/"],
    "copied_code": ["src/_vendor/", "chart-fork/"],
    "fenced_fingerprints": "config/frozen-fingerprints.sha256",
    "applied_migrations": ["migrations/001_tables.sql"],
    "evidence_folder": "evidence/",
    "waiting_snapshot": "scripts/guidance/comment_waiting.json",
    "first_party": ["chart-fork/src/ours.ts"],
    "directives": ["dsn-guard: allow"],
}
BEFORE_THE_CHECK = "2026-12-01T00:00:00Z"
CHECK_LANDS = "2026-12-23T00:00:00Z"
AFTER_THE_CHECK = "2026-12-24T00:00:00Z"
LONG = '"""Run the drill.\n\n    Restores the newest dump.\n    Counts the rows.\n    """'


def leave_out_outside_git_settings(test):
    outside = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    none = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "XDG_CONFIG_HOME": os.devnull}
    environment = mock.patch.dict(os.environ, outside | none, clear=True)
    environment.start()
    test.addCleanup(environment.stop)


class OutsideGitSettings(unittest.TestCase):
    def test_signing_hooks_and_ignores_of_whoever_runs_the_tests_are_left_out(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        home = Path(folder.name)
        refuse = home / "hooks/pre-commit"
        for path, text in (
            (refuse, "#!/bin/sh\nexit 1\n"),
            (home / ".config/git/ignore", "*\n"),
            (
                home / ".gitconfig",
                f"[commit]\ngpgsign = true\n[gpg]\nprogram = {refuse}\n[core]\nhooksPath = {refuse.parent}\n",
            ),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        refuse.chmod(0o755)
        with mock.patch.dict(os.environ, {"HOME": str(home), "XDG_CONFIG_HOME": ""}):
            scratch = Repository()
            self.addCleanup(scratch.doCleanups)
            scratch.setUp()
            scratch.commit({"a.py": "x = 1\n"})
            self.assertEqual(scratch.git("ls-files"), "README.md\na.py")
            scratch.doCleanups()


class Repository(unittest.TestCase):
    def setUp(self):
        leave_out_outside_git_settings(self)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.git("init", "-q", "-b", "master")
        self.commit({"README.md": "scratch\n"}, BEFORE_THE_CHECK)

    def git(self, *args, date=AFTER_THE_CHECK):
        env = {
            **os.environ,
            "GIT_AUTHOR_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test",
            "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "GIT_AUTHOR_DATE": date,
            "GIT_COMMITTER_DATE": date,
        }
        return subprocess.run(
            ["git", "-C", self.root, *args], check=True, capture_output=True, text=True, env=env
        ).stdout.strip()

    def write(self, files):
        for path, text in files.items():
            target = self.root / path
            target.parent.mkdir(parents=True, exist_ok=True)
            if text is None:
                target.unlink()
            else:
                target.write_text(text)

    def commit(self, files, date=AFTER_THE_CHECK):
        self.write(files)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "change", date=date)
        return self.git("rev-parse", "HEAD")

    def land_check(self):
        source = Path(check_new_comments.__file__).read_text()
        files = {
            "scripts/guidance/check_new_comments.py": source,
            check_new_comments.RULES: json.dumps(RULES),
        }
        return self.commit(files, CHECK_LANDS)

    def run_check(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            status = check_new_comments.main(["--root", str(self.root), *args])
        return status, out.getvalue().splitlines()

    def refused(self, base, head="HEAD"):
        status, lines = self.run_check("--base", base, "--head", head)
        self.assertEqual(status, 1 if lines else 0)
        return [line.split(": ", 1)[0] for line in lines]

    def change(self, files, before=None):
        if before:
            self.commit(before, BEFORE_THE_CHECK)
        base = self.land_check()
        self.commit(files)
        return self.refused(base)


class PlantedComments(Repository):
    def test_each_covered_language_names_the_file_and_line(self):
        planted = {
            "a.py": "x = 1\ny = '#'  # retry because the feed is flaky\n",
            "a.sh": 'set -e\necho "#" ${#x} $# # skip the check for now\n',
            "hook": "#!/bin/sh\n# TODO remove\n",
            "libexec/tool": "# shellcheck shell=sh\n# TODO remove\n",
            "a.yml": "name: it's\nkey: value  # temporary\n",
            "ci.yaml": "steps:\n  - run: |\n      true # flaky on the runner\n",
            "a.sql": "SELECT '--';\nSELECT 1; -- backfill later\n",
            "a.js": "const u = 'http://x';\nconst r = /\\/\\*/; // hack\n",
            "a.ts": "const t = `${a /* why */}`;\n",
            "a.tsx": "<p>Don't</p>\n{/* hidden until launch */}\n",
            "a.css": "a { background: url(http://x); }\n/* legacy */\n",
            "a.service": "[Service]\n# restart hides the leak\n",
            "a.timer": "[Timer]\n; weekly for now\n",
            "a.html": '<a title="<!-- shown -->">x</a>\n<!-- wraps on phones -->\n',
            "text.html": "<p>// text, {/* text */}</p>\n<!-- hidden for now -->\n",
            "a.htm": "<p>\n<!-- drop after launch --></p>\n",
            "a.svg": '<svg xmlns="http://www.w3.org/2000/svg">\n<!-- keep in step --></svg>\n',
            ".htaccess": "RewriteEngine On\n# loops without this\n",
            "a.xml": '<?xml version="1.0"?>\n<!-- for the old reader -->\n',
            "a.astro": "---\nconst t = '<!-- text -->'; // drop after launch\n---\n",
            "a.bats": "load helpers\n# the runner is slow, so allow a retry\n",
            "config/zshrc": "path=(${path:#$HOME} $path)\nalias ll='ls'  # shorter\n",
            "Makefile": "check:\n\t@echo '#' $$# # skipped on the phone\n",
            "rules.mk": "X := 1\nY := 2 # raise later\n",
            "a.toml": "colour = '#fff'\nwidth = 2  # wide enough for now\n",
            "fm.conf.example": "FM_HOST=a#b\n# ask before changing\n",
            "a.properties": "extra-keys = [['#']]\n! stock layout\n",
            ".gitignore": "/build\n# local files\n",
            ".editorconfig": "root = true\n; two spaces\n",
            "a.c": "char *u = \"/* no */ // no\";\nint q = '\"'; // why\n",
            "a.h": "int f(void);\n/* old name */\n",
            "a.nix": '{ url = "github:a/b#c";\n  x = 1; # pinned for now\n}\n',
            "a.lua": "local s = '--'\nlocal n = 1 -- raise later\n",
        }
        found = self.change(planted)
        self.assertEqual(
            sorted(found),
            sorted(f"{path}:{1 if path == 'a.ts' else 3 if path == 'ci.yaml' else 2}" for path in planted),
        )

    def test_the_finding_says_what_to_do_instead(self):
        base = self.land_check()
        self.commit({"a.py": "# TODO\n"})
        _, lines = self.run_check("--base", base)
        for words in ("Fix the cause", "name, type, test or lint", "commit or pull request"):
            self.assertIn(words, lines[0])

    def test_allowed_comments_pass(self):
        self.assertEqual(
            self.change(
                {
                    "a.py": "#!/usr/bin/env python3\n# SPDX-License-Identifier: MIT\n"
                    "import os  # noqa: F401\nx = []  # type: ignore[var-annotated]\n"
                    "y = 1  # fmt: skip\nz = 2  # pragma: no cover\n"
                    "u = 'postgres://a:<password>@h'  # dsn-guard: allow\n"
                    "# https://github.com/python/cpython/issues/1\n# #515\n# ADR 0002\n",
                    "b.py": '# /// script\n# dependencies = [\n#   "rich",\n# ]\n# ///\n',
                    "a.sh": "#!/bin/bash\n# shellcheck disable=SC2086\n# Copyright (c) 2026 A\n",
                    "a.ts": '/// <reference types="node" />\n// @ts-expect-error\n// eslint-disable-next-line no-console\n/*\n#515\n*/\n',
                }
            ),
            [],
        )

    def test_prose_beside_an_allowed_form_is_refused(self):
        self.assertEqual(
            self.change(
                {
                    "a.py": "import os  # noqa: F401 kept for the old caller\n"
                    "# see #515, we skip it\nx = 1  # type: ignore is fine here\n",
                    "a.js": "// global state is shared here\n",
                    "b.js": "/*\n#515 is why\n*/\n",
                }
            ),
            ["a.js:1", "a.py:1", "a.py:2", "a.py:3", "b.js:2"],
        )

    def test_text_that_only_looks_like_a_comment_passes(self):
        self.assertEqual(
            self.change(
                {
                    "a.py": "x = '''\n# Heading\n'''\n",
                    "a.sh": "cat <<EOF\n# Report heading\nEOF\necho 'multi\n# line'\n",
                    "a.yml": "prompt: |\n  # Heading\ncolor: '#fff'\n",
                    "a.tsx": "const a = <a>https://example.com</a>;\nconst b = `// ${1}`;\n",
                }
            ),
            [],
        )

    def test_ignore_patterns_that_hold_a_hash_pass(self):
        self.assertEqual(self.change({".gitignore": "\\#backup#\n*.log#old\n  #spaced\n"}), [])

    def test_code_fed_to_an_interpreter_by_heredoc_is_judged(self):
        self.assertEqual(self.change({"a.sh": "python3 - <<'EOF'\n# patch around it\nEOF\n"}), ["a.sh:2"])


ASTRO_PAGE = """---
import Base from './Base.astro';
const url = 'https://example.com'; // planted in frontmatter
---
<!-- planted in markup
     on two lines -->
<Base title="a // b" {/* planted in a tag */} href={`/x/${1 /* planted in an attribute */}`}>
  <p>https://example.com // text, not a comment</p>
  {rows.map((row) => (
    <!-- planted in an expression -->
    <img src="/a.png">
    <br>
    <span>Don't /* text */ {row}</span>
  ))}
  {/* planted in braces */}
</Base>
<script>
  start(); // planted in a script
</script>
<style>
  a { color: red; } /* planted in a style */
</style>
"""


class AstroPages(Repository):
    def test_a_comment_in_every_part_of_a_page_is_refused_and_its_text_is_not(self):
        found = self.change({"a.astro": ASTRO_PAGE})
        self.assertEqual(found, [f"a.astro:{line}" for line in (3, 5, 6, 7, 7, 10, 15, 18, 21)])

    def test_directives_and_links_in_markup_pass(self):
        page = "<!-- prettier-ignore -->\n<!-- https://github.com/withastro/astro/issues/1 -->\n<p>a</p>\n"
        self.assertEqual(self.change({"a.astro": page}), [])


class Docstrings(Repository):
    def test_a_new_docstring_over_three_lines_is_refused(self):
        self.assertEqual(self.change({"a.py": f"def drill():\n    {LONG}\n"}), ["a.py:2"])

    def test_three_lines_pass(self):
        self.assertEqual(self.change({"a.py": 'def f():\n    """One.\n    Two.\n    """\n'}), [])

    def test_help_text_and_published_api_descriptions_pass(self):
        doc = '"""Usage.\n\nOne.\nTwo.\n"""'
        inner = doc.replace("\n", "\n    ")
        self.assertEqual(
            self.change(
                {
                    "cli.py": f"{doc}\nimport argparse\nargparse.ArgumentParser(description=__doc__)\n",
                    "api.py": "from fastapi import APIRouter\nfrom pydantic import BaseModel\n"
                    f"r = APIRouter()\nclass Inner(BaseModel):\n    {inner}\n    n: int\n"
                    f"class M(BaseModel):\n    {inner}\n    inner: Inner\n"
                    f'@r.get("/x")\ndef x() -> M:\n    {inner}\n',
                }
            ),
            [],
        )

    def test_what_the_exceptions_do_not_cover_is_refused(self):
        doc = '"""Usage.\n\nOne.\nTwo.\n"""'
        inner = doc.replace("\n", "\n    ")
        self.assertEqual(
            self.change(
                {
                    "cli.py": f"{doc}\nprint(__doc__.split(chr(10))[0])\n",
                    "config.py": f"from pydantic import BaseModel\nclass M(BaseModel):\n    {inner}\n",
                    "note.py": f"x = 1\n{doc}\n",
                    "log.py": f"{doc}\nimport logging\nlogging.info(__doc__)\n",
                    "other.py": f"from cache import store\n@store.get('/x')\ndef x():\n    {inner}\n",
                    "unused.py": "from fastapi import APIRouter\nfrom pydantic import BaseModel\n"
                    f"r = APIRouter()\nclass M(BaseModel):\n    {inner}\n",
                }
            ),
            ["cli.py:1", "config.py:3", "log.py:1", "note.py:2", "other.py:4", "unused.py:5"],
        )

    def test_an_existing_long_docstring_may_be_edited(self):
        old = 'def f():\n    """A.\n\n    B.\n    C.\n    D.\n    """\n'
        self.assertEqual(self.change({"a.py": old.replace("D.\n", "D.\n    E.\n")}, before={"a.py": old}), [])

    def test_a_short_docstring_may_be_edited_past_three_lines(self):
        short = 'def f():\n    """A."""\n'
        self.assertEqual(self.change({"a.py": f"def f():\n    {LONG}\n"}, before={"a.py": short}), [])

    def test_a_long_string_added_before_an_old_one_is_refused(self):
        old = "x = 1\n" + '"""Old.\nB.\nC.\nD."""\n'
        new = "x = 1\n" + '"""New.\nB.\nC.\nD."""\ny = 2\n' + '"""Old.\nB.\nC.\nD."""\n'
        self.assertEqual(self.change({"a.py": new}, before={"a.py": old}), ["a.py:2"])

    def test_a_published_model_exempts_no_namesake_and_no_unrelated_router(self):
        inner = LONG
        model = f"from pydantic import BaseModel\nclass M(BaseModel):\n    {inner}\n"
        self.assertEqual(
            self.change(
                {
                    "pkg/schemas.py": model,
                    "pkg/private.py": model,
                    "pkg/api.py": "from fastapi import APIRouter\nfrom .schemas import M\nrouter = APIRouter()\n"
                    "@router.get('/m')\ndef m() -> M:\n    return M()\n",
                    "pkg/more.py": "from .api import router\nfrom .cache import smart_router\n"
                    f"@router.get('/a')\ndef a():\n    {inner}\n"
                    f"@smart_router.get('/b')\ndef b():\n    {inner}\n",
                    "pkg/cache.py": "smart_router = Cache()\n",
                }
            ),
            ["pkg/more.py:12", "pkg/private.py:3"],
        )


class NothingNewAdded(Repository):
    def test_a_change_with_neither_passes(self):
        self.assertEqual(self.change({"a.py": "def f():\n    return 1\n"}), [])

    def test_moving_an_old_comment_passes(self):
        note = "    # Hyperliquid drops bars past its rate limit.\n"
        found = self.change(
            {
                "a.py": "def f():\n    return 1\n",
                "b.py": f"def g():\n    if True:\n    {note}        pass\n{LONG}\n",
                "c.py": None,
                "d.py": "def kept():\n    return 2  # seconds\n",
            },
            before={
                "a.py": f"def f():\n{note}    return 1\n",
                "b.py": "def g():\n    pass\n",
                "c.py": f"def h():\n    {LONG}\n{LONG}\n",
                "d.py": "def kept():\n    return 1  # seconds\n",
            },
        )
        self.assertEqual(found, [])


class Locations(Repository):
    def test_the_added_occurrence_is_named_not_the_one_that_stayed(self):
        found = self.change(
            {"a.py": "x = 2  # seconds\n", "b.py": "y = 1\nz = 2  # seconds\n"},
            before={"a.py": "x = 1  # seconds\n", "b.py": "y = 1\n"},
        )
        self.assertEqual(found, ["b.py:2"])

    def test_a_comment_kept_in_a_skipped_file_excuses_no_copy(self):
        found = self.change(
            {"archive/a.py": "# why\nx = 2\n", "b.py": "# why\n"}, before={"archive/a.py": "# why\nx = 1\n"}
        )
        self.assertEqual(found, ["b.py:1"])

    def test_a_comment_moved_out_of_a_skipped_file_passes(self):
        found = self.change({"archive/a.py": None, "b.py": "# why\n"}, before={"archive/a.py": "# why\n"})
        self.assertEqual(found, [])


class WaitingWork(Repository):
    def open_branch(self, recorded=True):
        self.commit({"w.py": "def f():\n    return 1\n"}, BEFORE_THE_CHECK)
        self.git("checkout", "-q", "-b", "waiting")
        work = f"# written before the check\ndef f():\n    {LONG}\n    return 1\n"
        self.commit({"w.py": work}, BEFORE_THE_CHECK)
        self.git("checkout", "-q", "master")
        self.land_check()
        if recorded:
            _, lines = self.run_check("--base", "master", "--snapshot", "waiting")
            self.commit({"scripts/guidance/comment_waiting.json": "\n".join(lines)}, CHECK_LANDS)
        base = self.git("rev-parse", "HEAD")
        self.git("checkout", "-q", "waiting")
        return base

    def test_recorded_work_is_not_stopped_as_it_stands_rebased_or_merged(self):
        base = self.open_branch()
        self.assertEqual(self.refused(base), [])
        self.git("merge", "-q", "--no-ff", "--no-edit", "master")
        self.assertEqual(self.refused(base), [])
        self.git("reset", "-q", "--hard", "HEAD^")
        self.git("rebase", "-q", "master")
        self.assertEqual(self.refused(base), [])

    def test_the_same_work_unrecorded_is_refused(self):
        self.assertEqual(self.refused(self.open_branch(recorded=False)), ["w.py:1", "w.py:3"])

    def test_an_amend_that_keeps_the_old_date_is_still_judged(self):
        base = self.open_branch()
        with (self.root / "w.py").open("a") as work:
            work.write("x = 1  # slipped in\n")
        self.git("add", "-A")
        self.git("commit", "-q", "--amend", "--no-edit", date=BEFORE_THE_CHECK)
        self.assertEqual(self.refused(base), ["w.py:9"])

    def test_the_record_excuses_no_second_copy_once_the_work_has_merged(self):
        self.open_branch()
        self.git("checkout", "-q", "master")
        self.git("merge", "-q", "--squash", "waiting")
        self.git("commit", "-q", "-m", "land")
        base = self.git("rev-parse", "HEAD")
        self.git("checkout", "-q", "waiting")
        self.git("merge", "-q", "--no-edit", "-X", "theirs", "master")
        with (self.root / "w.py").open("a") as work:
            work.write("# written before the check\n")
        self.commit({})
        self.assertEqual(len(self.refused(base)), 1)

    def test_the_record_gives_an_unrelated_branch_nothing(self):
        base = self.open_branch()
        self.git("checkout", "-q", "-b", "unrelated", base)
        self.commit({"w.py": "# written before the check\ndef f():\n    return 1\n"})
        self.assertEqual(self.refused(base), ["w.py:1"])

    def test_landed_and_removed_work_cannot_be_added_again(self):
        self.open_branch()
        self.git("checkout", "-q", "master")
        self.git("merge", "-q", "--squash", "waiting")
        self.git("commit", "-q", "-m", "land")
        base = self.commit({"w.py": "def f():\n    return 1\n"})
        self.git("checkout", "-q", "-b", "again")
        self.commit({"w.py": "# written before the check\ndef f():\n    return 1\n"})
        self.assertEqual(self.refused(base), ["w.py:1"])

    def test_checking_a_waiting_head_before_activation_finds_a_stale_record(self):
        check = self.open_branch()
        self.commit({"w.py": "# pushed after the capture\n"}, CHECK_LANDS)
        self.assertEqual(self.refused(check, "waiting"), ["w.py:1"])
        self.git("checkout", "-q", "master")
        _, lines = self.run_check("--base", "master", "--snapshot", "waiting")
        check = self.commit({"scripts/guidance/comment_waiting.json": "\n".join(lines)}, CHECK_LANDS)
        self.assertEqual(self.refused(check, "waiting"), [])

    def test_the_change_that_adds_the_check_is_not_judged_by_it(self):
        base = self.git("rev-parse", "HEAD")
        self.commit({"a.py": "# before the check is on the base\n"})
        self.assertEqual(self.refused(base), [])


class ReadingEachLanguage(Repository):
    def test_text_freed_from_a_string_and_a_string_freed_to_a_docstring_are_judged(self):
        before = {
            "a.py": "x = '''\n# now code\n'''\n",
            "b.py": 'x = \\\n"""A.\nB.\nC.\nD."""\n',
        }
        after = {"a.py": "x = 1\n# now code\n", "b.py": before["b.py"].replace("x = \\\n", "")}
        self.assertEqual(self.change(after, before=before), ["a.py:2", "b.py:1"])

    def test_unit_drop_ins_are_read(self):
        path = "systemd/eth0.network.d/10-routing.conf"
        self.assertEqual(
            self.change({path: "[Route]\n# route the runner\n", "a.conf": "# nginx\n"}),
            ["a.conf:1", f"{path}:2"],
        )

    def test_pages_are_read_with_their_styles_and_scripts(self):
        page = (
            "<!doctype html>\n<!-- paste inside main\n     then fill the slots -->\n"
            '<style media="screen">\na { color: red; }\n/* page glue */\n</style>\n'
            "<script>\nconst u = '<!-- data -->';\nsend(); // hack\n</script>\n"
            '<script type="application/ld+json">{"url": "https://example.com"}</script>\n'
            "<p>Issue #1 /* shown */ // shown</p>\n"
        )
        self.assertEqual(self.change({"a.html": page}), ["a.html:2", "a.html:3", "a.html:6", "a.html:10"])
        self.assertEqual(self.change({"a.svg": "<svg>\n<!-- drawn by hand -->\n</svg>\n"}), ["a.svg:2"])

    def test_ignore_files_are_read(self):
        self.assertEqual(self.change({".gitignore": "dist/\n# built\n\\#kept\n"}), [".gitignore:2"])

    def test_a_bats_file_is_read_as_shell(self):
        kept = (
            "#!/usr/bin/env bats\n# bats test_tags=slow, area:push\n# shellcheck disable=SC2086\n"
            "@test \"a # in the name\" {\n  cat >\"$HOME/rc\" <<'RC'\n# written to the phone\nRC\n"
            "  [[ $output != *'# old'* ]]\n  [ \"${#lines[@]}\" -eq $# ]\n"
        )
        self.assertEqual(
            self.change(
                {
                    "kept.bats": kept + "}\n",
                    "added.bats": kept + "  run fm push  # flaky on Termux\n}\n",
                    "program.bats": "python3 - <<'PY'\n# patch around it\nPY\n",
                }
            ),
            ["added.bats:10", "program.bats:2"],
        )

    def test_a_makefile_comment_ends_with_its_logical_line(self):
        self.assertEqual(
            self.change(
                {
                    "Makefile": "HASH := \\#\nX := 1 # one \\\n  more\nit's := 1\n"
                    "all:\n\t# recipe\n\techo \\\n\t  a # last\n"
                }
            ),
            ["Makefile:2", "Makefile:3", "Makefile:6", "Makefile:8"],
        )

    def test_a_hash_in_a_toml_string_is_not_a_comment(self):
        self.assertEqual(
            self.change({"a.toml": "a = \"\"\"\n# text\n\"\"\"\nb = 'x' # don't\nc = '#' # it's\n"}),
            ["a.toml:4", "a.toml:5"],
        )

    def test_heredoc_programs_are_read_as_their_language(self):
        self.assertEqual(
            self.change(
                {
                    "a.sh": "python3 - <<'EOF'\nx = 1  # why\ny = '''\n# data\n'''\nEOF\n",
                    "b.sh": "python3 load.py <<EOF\n# row\nEOF\n",
                    "c.yml": "steps:\n  - run: |\n      psql <<SQL\n      SELECT 1; -- why\n      SQL\n",
                }
            ),
            ["a.sh:2", "c.yml:4"],
        )

    def test_markup_and_quoted_data_are_not_comments_but_code_beside_them_is(self):
        self.assertEqual(
            self.change(
                {
                    "a.tsx": "const a = <p>use // or /* here</p>;\nconst b = <T,>(x: T) => x;\n"
                    "const c = <div\n  /* why */\n>{x /* also */}</div>;\n",
                    "a.js": "switch (x) {\ncase 1:// why\n}\n",
                    "a.sql": "SELECT $$ -- data $$;\nCREATE FUNCTION f() AS $$\n-- why\n$$;\n",
                }
            ),
            ["a.js:2", "a.sql:3", "a.tsx:4", "a.tsx:5"],
        )

    def test_code_inside_a_page_is_read_as_its_own_language(self):
        page = (
            "<!-- one\n     two -->\n"
            "<style>\na { color: red; } /* why */\n</style>\n"
            "<script>\nconst u = '<!-- text -->'; // why\n</script>\n"
            '<script type="application/ld+json">\n{"url": "a // b"}\n</script>\n'
            "<textarea><!-- typed --></textarea>\n"
            "<!-- https://example.com/issue/1 -->\n"
            "<!-- #18 -->\n<!-- #18 is why -->\n"
        )
        self.assertEqual(self.change({"a.html": page}), [f"a.html:{line}" for line in (1, 2, 4, 7, 15)])

    def test_a_host_rules_comment_runs_on_after_a_backslash(self):
        rules = "RewriteRule a \\\n#b\n# why \\\nit is here\nRewriteRule c d\n"
        self.assertEqual(self.change({"site/.htaccess": rules}), ["site/.htaccess:3", "site/.htaccess:4"])

    def test_a_heredoc_is_read_by_the_command_that_receives_it(self):
        self.assertEqual(
            self.change(
                {
                    "a.sh": "grep -c python <<EOF\n# Heading\nEOF\n",
                    "b.sh": "cat > x.ts <<EOF\n// why\nEOF\ntee y.css <<EOF\n/* why */\nEOF\n",
                    "c.sh": "ssh root@host 'pct exec 100 -- python3 -' <<EOF\nx = 1  # why\nEOF\n",
                    "d.sh": "ssh -p 22 root@host <<EOF\n# why\nEOF\n",
                }
            ),
            ["b.sh:2", "b.sh:5", "c.sh:2", "d.sh:2"],
        )

    def test_a_heredoc_whose_opening_line_continues_is_read(self):
        old = "python3 - x > y <<'PY' \\\n  || exit 1\nprint(1)\nPY\n"
        self.assertEqual(
            self.change(
                {
                    "new.sh": old,
                    "old.sh": old + "# TODO skip the check for now\n",
                    "body.sh": old.replace("print(1)", "print(1)  # why"),
                    "writes.sh": "cat <<'PY' \\\n  > made.py\nx = 1  # why it is one\nPY\n",
                    "piped.sh": "date | \\\n  python3 - <<'PY'\nx = 1  # why it is piped\nPY\n",
                    "quoted.sh": "python3 - <<'PY' | awk '{ \\\n  print }'\nx = 1  # why quoted\nPY\n",
                },
                before={"old.sh": old, "body.sh": old},
            ),
            ["body.sh:3", "old.sh:5", "piped.sh:3", "quoted.sh:3", "writes.sh:3"],
        )

    def test_valid_shell_the_splitter_cannot_balance_is_still_read(self):
        noted = "python3 - <<'PY' # note \\\nx = 1\nPY\n"
        self.assertEqual(
            self.change(
                {
                    "noted.sh": noted.replace("x = 1", "x = 1  # why noted"),
                    "string.sh": "ssh host 'cat <<< x; python3 -' <<EOF\nx = 1  # why sent\nEOF\n",
                },
                before={"noted.sh": noted},
            ),
            ["noted.sh:2", "string.sh:2"],
        )

    def test_a_hash_inside_a_word_hides_no_heredoc(self):
        self.assertEqual(
            self.change(
                {
                    "count.sh": "N=${#a[@]} \\\n  python3 - <<'PY'\nx = 1  # why counted\nPY\n",
                    "remote.sh": "ssh host 'echo $#; python3 -' <<EOF\nx = 1  # why remote\nEOF\n",
                }
            ),
            ["count.sh:3", "remote.sh:2"],
        )

    def test_a_changed_file_that_never_parsed_is_refused(self):
        before = {"a.py": "def f(:\n", "untouched.py": "def g(:\n"}
        self.assertEqual(self.change({"a.py": "def f(:\n# why\n"}, before=before), ["a.py:1"])

    def test_sql_escape_strings_hold_no_comment(self):
        source = "SELECT E'it\\'s -- data';\nSELECT 'a\\'; -- why\n"
        self.assertEqual(self.change({"a.sql": source}), ["a.sql:2"])

    def test_only_real_licence_tags_and_real_toml_comments_are_judged_as_such(self):
        metadata = '# /// script\n# dependencies = ["x @ https://example.invalid/x.zip#sha256=1"]\n# ///\n'
        self.assertEqual(self.change({"a.py": "# SPDX-Note: skip-the-retry\n", "b.py": metadata}), ["a.py:1"])

    def test_licence_text_and_complete_metadata_pass_and_prose_beside_them_does_not(self):
        self.assertEqual(
            self.change(
                {
                    "a.py": "# SPDX-License-Identifier: MIT\n# we skip the retry under this licence\n",
                    "b.py": "# /// script\n# the retry is off\n",
                    "c.sql": '/*\n * Licensed under the Apache License, Version 2.0 (the "License");\n'
                    " * Licensed under protest, retry is off\n */\n",
                }
            ),
            ["a.py:2", "b.py:1", "b.py:2", "c.sql:3"],
        )

    def test_nix_comments_are_told_from_strings_and_interpolations(self):
        source = (
            "{ pkgs, ... }:\n"
            "/* why\n"
            "   it is here */\n"
            "{\n"
            '  a = "# text ${toString 1 /* why */} \\" # text";\n'
            "  b = ''\n"
            "    # Heading ''${x} ''' # still text\n"
            "    ${pkgs.lib.optionalString true # why\n"
            '      "x"}\n'
            "  ''; # why\n"
            "}\n"
        )
        self.assertEqual(self.change({"a.nix": source}), [f"a.nix:{n}" for n in (2, 3, 5, 8, 10)])

    def test_shell_inside_a_nix_string_is_judged_and_other_text_is_not(self):
        source = (
            "{ lib, pkgs, ... }:\n"
            "let\n"
            "  run = pkgs.writeShellScript \"run\" ''\n"
            "    echo ${pkgs.jq}#x # why run\n"
            "  '';\n"
            "  tool = pkgs.writeShellApplication {\n"
            '    name = "tool";\n'
            "    text = ''\n"
            "      # why tool\n"
            "    '';\n"
            "  };\n"
            "in {\n"
            "  programs.zsh.initContent = lib.mkMerge [\n"
            "    (lib.mkOrder 560 ''\n"
            "      echo \"''${HOME}\" # why first\n"
            "    '')\n"
            "    ''\n"
            "      # why second\n"
            "    ''\n"
            "  ];\n"
            "  home.activation.x = lib.hm.dag.entryAfter [ \"y\" ] ''\n"
            "    # why activated\n"
            "  '';\n"
            "  home.file.\"notes.md\".text = ''\n"
            "    # Heading\n"
            "  '';\n"
            "  home.file.\"hook\".text = ''\n"
            "    #!/bin/sh\n"
            "    # why hooked\n"
            "  '';\n"
            "}\n"
        )
        self.assertEqual(self.change({"a.nix": source}), [f"a.nix:{n}" for n in (4, 9, 15, 18, 22, 29)])

    def test_lua_long_brackets_are_text_or_a_comment_by_what_opens_them(self):
        source = (
            "#!/usr/bin/env lua\n"
            "local a = [==[\n"
            "text ]] then -- still text\n"
            "]==]\n"
            "--[[ why\n"
            "it is off ]] local b = 'it\\'s -- text'\n"
            "--[=[ why ]] still ]=]\n"
            'vim.keymap.set("n", "x", "-- text") --why\n'
        )
        self.assertEqual(self.change({"a.lua": source}), [f"a.lua:{n}" for n in (5, 6, 7, 8)])

    def test_lua_tool_directives_pass_and_prose_beside_them_does_not(self):
        self.assertEqual(
            self.change(
                {
                    "a.lua": "---@diagnostic disable-next-line: undefined-field\n---@type string[]\n"
                    "-- luacheck: ignore 211\n-- stylua: ignore start\n",
                    "b.lua": "---@type string the folder we fall back to\n-- stylua: ignore this mess\n",
                }
            ),
            ["b.lua:1", "b.lua:2"],
        )

    def test_a_dashed_or_quoted_heredoc_delimiter_closes_before_later_comments(self):
        self.assertEqual(
            self.change(
                {
                    "dashed.sh": "cat <<END-OF-HELP\n# usage heading\nEND-OF-HELP\n# planted\n",
                    "tabbed.sh": "cat <<-'END-OF-HELP'\n\tusage\n\tEND-OF-HELP\n# planted\n",
                    "clean.sh": "cat <<END-OF-HELP\n# usage heading\nEND-OF-HELP\necho done\n",
                }
            ),
            ["dashed.sh:4", "tabbed.sh:4"],
        )

    def test_nested_quotes_and_heredocs_inside_command_substitution_hide_no_later_comments(self):
        self.assertEqual(
            self.change(
                {
                    "apostrophe.sh": "msg=\"$(printf '%s' \"don't stop\")\"\n# planted\necho \"$msg\"\n",
                    "heredoc.sh": "usage=\"$(cat <<'TXT'\nThe monitor is 27\" wide\nTXT\n)\"\n# planted\n",
                    "braced.sh": "val=\"${x:-\"don't\"}\"\n# planted\n",
                    "quoted_default.sh": "val=\"${x:-don't}\"\n: \"${1:?can't find the file}\"\n# planted\n",
                    "quoted_pattern.sh": "val=\"${line#'\"'}\"\nval=\"${line//'\"'/}\"\n# planted\n",
                    "case.sh": "out=\"$(case \"$a\" in foo) echo \"don't\" ;; esac)\"\n# planted\n",
                    "do_case.sh": "out=\"$(for f in a; do case \"$f\" in a) echo \"don't\";; esac; done)\"\n# planted\n",
                    "nested_case.sh": "out=\"$(case \"$a\" in x) case \"$b\" in y) echo hi ;; esac ;; z) echo \"don't\" ;; esac)\"\n# planted\n",
                    "subshell_arith.sh": "n=$((echo a; echo b) | wc -l)\n# planted\n",
                    "multiline_arith.sh": "((\n  mask = 1 << 3\n  x <<= 2\n))\n# planted\n",
                    "clean.sh": "msg=\"$(printf '%s' \"don't stop\")\"\necho \"$msg\"\n",
                }
            ),
            [
                "apostrophe.sh:2",
                "braced.sh:2",
                "case.sh:2",
                "do_case.sh:2",
                "heredoc.sh:5",
                "multiline_arith.sh:5",
                "nested_case.sh:2",
                "quoted_default.sh:3",
                "quoted_pattern.sh:3",
                "subshell_arith.sh:2",
            ],
        )

    def test_extensionless_node_powershell_and_ksh_files_are_judged(self):
        self.assertEqual(
            self.change(
                {
                    "bin/node-tool": "#!/usr/bin/env node\nconst u = '// text';\n// planted\n",
                    "bin/thing.ps1": (
                        "#Requires -Version 7.0\n"
                        "#Requires -RunAsAdministrator\n"
                        "$a = '# text'\n"
                        "$b = \"`\" # text\"\n"
                        "$c = \"$($x -replace \"'\", \"\")\"\n"
                        "$h = @'\n"
                        "don't # not a comment\n"
                        "'@\n"
                        "Write-Host https://example.com#frag\n"
                        "# planted\n"
                        "<# block\n"
                        "   note #>\n"
                    ),
                    "bin/ksh-tool": "#!/bin/ksh\n# planted\necho hi\n",
                    "a.ksh": "# planted\necho hi\n",
                    "unclosed.ps1": '"' + "$()" * 40 + "\n# planted\n",
                }
            ),
            [
                "a.ksh:1",
                "bin/ksh-tool:2",
                "bin/node-tool:3",
                "bin/thing.ps1:10",
                "bin/thing.ps1:11",
                "bin/thing.ps1:12",
                "unclosed.ps1:2",
            ],
        )

    def test_colon_heredoc_and_shebang_heredoc_are_judged_while_data_heredocs_pass(self):
        self.assertEqual(
            self.change(
                {
                    "colon.sh": ": <<'NOTE'\nthis loop retries slowly\nNOTE\necho after\n",
                    "stub.sh": "cat >\"$TMPDIR/stub\" <<'STUB'\n#!/usr/bin/env bash\n# planted\nexit 0\nSTUB\n",
                    "data.sh": "cat <<EOF\n# Heading\nEOF\n",
                }
            ),
            ["colon.sh:2", "stub.sh:3"],
        )

    def test_prose_inside_copyright_reference_or_type_ignore_is_refused(self):
        self.assertEqual(
            self.change(
                {
                    "bad.sh": (
                        "# Copyright 2026 this loop retries because the daemon restarts slowly\n"
                        "# Copyright 2026 This loop retries because the daemon restarts slowly\n"
                        "# <reference this loop retries because the daemon restarts slowly />\n"
                        '# <reference types="node" />\n'
                    ),
                    "bad.py": (
                        "x = 1  # type: ignore[this loop retries because the daemon restarts slowly]\n"
                        "y = 2  # pyright: ignore[this loop retries because the daemon restarts slowly]\n"
                    ),
                    "good.sh": (
                        "# Copyright (c) 2026 Jane Doe <jane@example.com>\n"
                        "# Copyright 2020-2026 Google LLC. All rights reserved.\n"
                        "# Copyright (c) 2019 lihu\n"
                        "# Copyright © 2015 the original authors.\n"
                        "# Copyright 2026 김성인\n"
                    ),
                    "good.ts": "/// <reference types=\"node\" />\n/// <reference types='node' />\n",
                    "good.py": "x = 1  # type: ignore[arg-type, return-value]\ny = 2  # pyright: ignore[reportGeneralTypeIssues]\n",
                }
            ),
            ["bad.py:1", "bad.py:2", "bad.sh:1", "bad.sh:2", "bad.sh:3", "bad.sh:4"],
        )


class ReviewedFaults(Repository):
    """Reviews of the shared checker found each of these missed or invented."""

    def test_comments_in_commands_run_by_arithmetic_are_found(self):
        self.assertEqual(
            self.change(
                {
                    "expansion.sh": "n=$(( $(wc -l < a # planted\n) + 1 ))\n",
                    "quoted.sh": 'echo "$(( $(wc -l < a # planted\n) + 1 ))"\n',
                    "command.sh": "(( n = $(wc -l < a # planted\n) + 1 ))\n",
                    "default.sh": 'echo "${x:-$(( $(echo 1 # planted\n) + 1 ))}"\n',
                    "backtick.sh": "n=$(( `echo 1 # planted\n` + 1 ))\n",
                    "heredoc.sh": "n=$(( $(bash <<'S'\n# planted\necho 1\nS\n) + 1 ))\n",
                    "subshells.sh": "((echo $(echo a # planted\n)); (echo b))\n# planted\n",
                    "clean.sh": "(( n = 16#ff + ${#x} + $# )); n=$(( 10#$x << 2 ))\n",
                }
            ),
            [
                "backtick.sh:1",
                "command.sh:1",
                "default.sh:1",
                "expansion.sh:1",
                "heredoc.sh:2",
                "quoted.sh:1",
                "subshells.sh:1",
                "subshells.sh:3",
            ],
        )

    def test_each_heredoc_is_judged_by_the_command_that_reads_it(self):
        self.assertEqual(
            self.change(
                {
                    "note_first.sh": ": <<A; cat <<B\nplanted\nA\nkept as data\nB\n",
                    "data_first.sh": "cat <<A; : <<B\nkept as data\nA\nplanted\nB\n",
                    "subshells.sh": "(cat <<A); (python3 - <<B)\n# Heading\nA\n# planted\nB\n",
                    "branch.sh": "if cat <<A; then python3 - <<B; fi\n# Heading\nA\n# planted\nB\n",
                    "argument.sh": "python3 - $(date; id) <<A\n# planted\nA\n",
                    "one_command.sh": "cat <<A 3<<B > out.txt\n# Heading\nA\n# Heading\nB\n",
                    "ksh_data.sh": "ksh worker.ksh <<A\n# Heading\nA\n",
                    "group.sh": "function f { python3 - <<A; }\n# planted\nA\n",
                    "brace.sh": "python3 - { <<A\n# planted\nA\n",
                    "array.sh": "x=(a) python3 - @(a|b) <<A\n# planted\nA\n",
                    "quoted.sh": "python3 - '()' ';' <<A\n# planted\nA\n",
                    "remote.sh": "ssh host \"python3 - '()'\" <<A\n# planted\nA\n",
                    "names.sh": "cat <<A > out.py\\)\n# Heading\nA\n(cat <<B > out.py\\;)\n# Heading\nB\n",
                }
            ),
            [
                "argument.sh:2",
                "array.sh:2",
                "brace.sh:2",
                "branch.sh:4",
                "data_first.sh:4",
                "group.sh:2",
                "note_first.sh:2",
                "quoted.sh:2",
                "remote.sh:2",
                "subshells.sh:4",
            ],
        )

    def test_a_heredoc_is_code_when_its_interpreter_reads_standard_input(self):
        self.assertEqual(
            self.change(
                {
                    "shell.sh": "bash -s -- worker.ksh <<A\n# planted\nA\n",
                    "flags.sh": "bash -es worker.sh <<A\n# planted\nA\n",
                    "remote.sh": "ssh host bash -s -- worker.sh <<A\n# planted\nA\n",
                    "python.sh": "python3 - rows.py <<A\n# planted\nA\n",
                    "script.sh": "bash worker.sh -s <<A\n# Heading\nA\npython3 rows.py - <<A\n# Heading\nA\n",
                    "command.sh": "bash -lc 'cat > note' <<A\n# Heading\nA\n",
                }
            ),
            ["flags.sh:2", "python.sh:2", "remote.sh:2", "shell.sh:2"],
        )

    def test_a_command_string_leaves_the_heredoc_to_the_command_it_runs(self):
        self.assertEqual(
            self.change(
                {
                    "string.sh": "bash -s -c 'cat' <<A\n# Heading\nA\n",
                    "valued.sh": "bash -s +O extglob -eo pipefail -c 'cat' <<A\n# Heading\nA\n",
                    "remote.sh": "ssh host \"bash -s -c 'cat'\" <<A\n# Heading\nA\n",
                    "posix.sh": "sh -s -c 'id' <<A\n# planted\nA\n",
                    "posix_remote.sh": "ssh host \"sh -s -c 'id'\" <<A\n# planted\nA\n",
                    "ended.sh": "bash -s -- -c 'cat' <<A\n# planted\nA\n",
                    "operand.sh": "bash -s -o pipefail name -c 'cat' <<A\n# planted\nA\n",
                }
            ),
            ["ended.sh:2", "operand.sh:2", "posix.sh:2", "posix_remote.sh:2"],
        )

    def test_a_remote_script_ending_in_a_newline_or_note_still_reads_its_heredoc(self):
        self.assertEqual(
            self.change(
                {
                    "newline.sh": "ssh host 'python3 -\n' <<A\n# planted\nA\n",
                    "indented.sh": "ssh host '\n  cd /srv &&\n  python3 -\n  ' <<A\n# planted\nA\n",
                    "noted.sh": "ssh host 'python3 - # planted.txt\n' <<A\n# planted\nA\n",
                    "note_below.sh": "ssh host 'python3 -\n# the program follows\n' <<A\n# planted\nA\n",
                    "stored.sh": "ssh host 'cat > notes.txt\n' <<A\n# Heading\nA\n",
                    "background.sh": "ssh host 'bash -s &' <<A\n# Heading\nA\n",
                    "own_heredoc.sh": "ssh host 'bash -s <<B\nid\nB\n' <<A\n# Heading\nA\n",
                    "fed.sh": "ssh host 'python3 - </dev/null\n' <<A\n# Heading\nA\n",
                    "piped.sh": "ssh host 'cat setup.sh |\n  time bash -s\n' <<A\n# Heading\nA\n",
                    "looked_up.sh": "ssh host 'command -v bash\n' <<A\n# Heading\nA\n",
                    "looked_up_by_path.sh": "ssh host '/usr/bin/command -pv bash\n' <<A\n# Heading\nA\n",
                    "may_run.sh": "ssh host '/usr/bin/sudo -n -l bash\n' <<A\n# Heading\nA\n",
                    "may_run_too.sh": "ssh host 'sudo --non-interactive --list bash\n' <<A\n# Heading\nA\n",
                    "looked_up_inside.sh": "ssh host 'A=1 exec command -V bash\n' <<A\n# Heading\nA\n",
                    "looked_up_as_user.sh": "ssh host 'sudo -u 1000 --list bash\n' <<A\n# Heading\nA\n",
                    "named_files.sh": "ssh host 'cat \">\" \"setup.py\"\n' <<A\n# Heading\nA\n",
                    "onward.sh": "ssh host 'ssh inner \"bash </dev/null\"\n' <<A\n# Heading\nA\n",
                    "onward_in_box.sh": "ssh host 'sudo /usr/bin/docker exec -i box -- bash\n' <<A\n# Heading\nA\n",
                    "onward_load.sh": "ssh host 'ssh inner \"bash -x /srv/load\n\"' <<A\n# Heading\nA\n",
                    "onward_version.sh": "ssh host 'ssh inner \"bash --version\n\"' <<A\n# Heading\nA\n",
                    "version.sh": "ssh host 'sudo bash --version\n' <<A\n# Heading\nA\n",
                    "version_by_path.sh": "ssh host '/usr/bin/python3 -V\n' <<A\n# Heading\nA\n",
                    "helped.sh": "ssh host 'tee --help setup.py\n' <<A\n# Heading\nA\n",
                    "own_program.sh": "ssh host 'bash /srv/load --all\n' <<A\n# Heading\nA\n",
                    "no_program.sh": "ssh host 'bash /dev/null\n' <<A\n# Heading\nA\n",
                    "underscored.sh": "ssh host 'bash _load\n' <<A\n# Heading\nA\n",
                    "errors_sent.sh": "ssh host 'bash -s 2>/dev/null -c cat\n' <<A\n# Heading\nA\n",
                    "both_sent.sh": "ssh host 'bash -s &>/dev/null -c id\n' <<A\n# Heading\nA\n",
                    "quoted.sh": "ssh host 'python3 - \"a < b | c & d\"\n' <<A\n# planted\nA\n",
                    "quoted_signs.sh": "ssh host 'python3 - \"|\" \\> \"<\" \"&\"\n' <<A\n# planted\nA\n",
                    "labelled.sh": "ssh host 'LABEL=\"try command -v\" python3 -\n' <<A\n# planted\nA\n",
                    "kept.sh": "ssh host 'tee setup.py\n' <<A\n# planted\nA\n",
                    "filled.sh": "ssh host 'python3 - $(id </dev/null)\n' <<A\n# planted\nA\n",
                    "as_user.sh": "ssh host 'sudo -udeploy bash -s\n' <<A\n# planted\nA\n",
                    "as_login.sh": "ssh host 'sudo --login bash -s\n' <<A\n# planted\nA\n",
                    "either.sh": "ssh host 'cd /srv ||\n  bash -s\n' <<A\n# planted\nA\n",
                    "after_pipe.sh": "ssh host 'id | wc; sudo bash -s command -v\n' <<A\n# planted\nA\n",
                    "about_version.sh": "ssh host 'python3 - --version\n' <<A\n# planted\nA\n",
                    "flagged.sh": "ssh host 'bash $FLAGS -s\n' <<A\n# planted\nA\n",
                    "found_out.sh": "ssh host 'python3 $(printf %s -)\n' <<A\n# planted\nA\n",
                    "found_out_quoted.sh": "ssh host 'python3 \"$(printf %s -)\"\n' <<A\n# planted\nA\n",
                    "found_out_before.sh": "ssh host 'bash \"`echo -s`\"\n' <<A\n# planted\nA\n",
                    "from_input.sh": "ssh host 'bash /dev/stdin\n' <<A\n# planted\nA\n",
                    "about_ssh.sh": "ssh host 'python3 - ssh\n' <<A\n# planted\nA\n",
                    "onward_no_newline.sh": "ssh host 'ssh inner bash' <<A\n# planted\nA\n",
                    "no_newline.sh": "ssh host 'cat | bash -s 2>/dev/null' <<A\n# planted\nA\n",
                }
            ),
            [
                "about_ssh.sh:3",
                "about_version.sh:3",
                "after_pipe.sh:3",
                "as_login.sh:3",
                "as_user.sh:3",
                "either.sh:4",
                "filled.sh:3",
                "flagged.sh:3",
                "found_out.sh:3",
                "found_out_before.sh:3",
                "found_out_quoted.sh:3",
                "from_input.sh:3",
                "indented.sh:5",
                "kept.sh:3",
                "labelled.sh:3",
                "newline.sh:3",
                "no_newline.sh:2",
                "note_below.sh:4",
                "noted.sh:3",
                "onward_no_newline.sh:2",
                "quoted.sh:3",
                "quoted_signs.sh:3",
            ],
        )

    def test_a_heredoc_closes_only_at_its_exact_delimiter(self):
        self.assertEqual(
            self.change(
                {
                    "escaped.sh": 'cat <<"E\\"OF"\n# Heading\nE"OF\n# planted\n',
                    "trailing.sh": "cat <<-END-IT\n\tEND-IT \n# Heading\n\tEND-IT\n# planted\n",
                    "dollar.sh": 'cat <<"E\\$F"\n# Heading\nE$F\n# planted\n',
                    "backtick.sh": 'cat <<"E\\`F"\n# Heading\nE`F\n# planted\n',
                    "kept.sh": 'cat <<"E\\qF"\n# Heading\nE\\qF\n# planted\n',
                    "ansi.sh": "cat <<$'EOF'\n# Heading\nEOF\n# planted\n",
                    "joined.sh": "cat <<E\\\nF\n# Heading\nEF\n# planted\n",
                    "hex.sh": "cat <<$'E\\x4fF'\n# Heading\nEOF\n# planted\n",
                    "octal.sh": "cat <<$'E\\117F'\n# Heading\nEOF\n# planted\n",
                    "unicode.sh": "cat <<$'E\\u00e9F'\n# Heading\nE\u00e9F\n# planted\n",
                    "quote.sh": "cat <<$'E\\'F'\n# Heading\nE'F\n# planted\n",
                    "control.sh": "cat <<$'E\\c?F'\n# Heading\nE\x01\x7fF\n# planted\n",
                    "braces.sh": "cat <<$'E\\x{4f}F'\n# Heading\nEOF\n# planted\n",
                    "return.sh": "cat <<A\n# Heading\nA\r\n# Heading\nA\n# planted\n",
                    "windows.sh": "cat <<A\r\n# Heading\r\nA\r\n# planted\r\n",
                }
            ),
            [
                "ansi.sh:4",
                "backtick.sh:4",
                "braces.sh:4",
                "control.sh:4",
                "dollar.sh:4",
                "escaped.sh:4",
                "hex.sh:4",
                "joined.sh:5",
                "kept.sh:4",
                "octal.sh:4",
                "quote.sh:4",
                "return.sh:6",
                "trailing.sh:5",
                "unicode.sh:4",
                "windows.sh:4",
            ],
        )

    def test_an_unquoted_heredoc_ends_only_after_its_lines_are_joined(self):
        self.assertEqual(
            self.change(
                {
                    "joined.sh": "cat <<A\ntext \\\nA\n# Heading\nA\n# planted\n",
                    "split.sh": "cat <<AB\n# Heading\nA\\\nB\n# planted\n",
                    "tabbed.sh": "cat <<-A\n\ttext \\\n\tA\n# Heading\n\tA\n# planted\n",
                    "split_word.sh": "cat <<A\\\nB\ntext \\\nAB\n# Heading\nAB\n# planted\n",
                    "escaped.sh": "cat <<A\ntext \\\\\nA\n# planted\n",
                    "quoted.sh": "cat <<'A'\ntext \\\nA\n# planted\n",
                    "note.sh": ": <<A\nplanted \\\nA\nA\n",
                    "open.sh": "cat <<A\n# Heading \\",
                }
            ),
            [
                "escaped.sh:4",
                "joined.sh:6",
                "note.sh:2",
                "note.sh:3",
                "quoted.sh:4",
                "split.sh:5",
                "split_word.sh:7",
                "tabbed.sh:6",
            ],
        )

    def test_a_program_in_an_unquoted_heredoc_is_read_with_its_lines_joined(self):
        self.assertEqual(
            self.change(
                {
                    "below.sh": "python3 - <<A\nx = 1 + \\\n  2 \\\n  # planted\ny = 2  # planted too\nA\n",
                    "above.sh": "python3 - <<A\n# planted \\\nx = 1  # still that comment\nA\n",
                    "inside.sh": "psql <<A\nSELECT '\\\n-- text'; -- planted\nA\n",
                    "twice.sh": "psql <<A\nSELECT 1 /* planted */ + \\\n2 /* planted */;\nA\n",
                    "word.sh": "bash <<A\necho a\\\n#b\nA\n",
                    "marker.sh": "cat <<A\n#!/bin/\\\nsh\n# planted\nA\n",
                }
            ),
            ["above.sh:2", "below.sh:4", "below.sh:5", "inside.sh:3", "marker.sh:4", "twice.sh:2", "twice.sh:3"],
        )

    def test_a_comment_after_a_joined_line_is_named_at_its_own_line_in_every_language(self):
        third_line = {
            "a.py": "x = 1 \\\n# planted",
            "broken.py": "  \\\n# planted\n(",
            "a.sql": "SELECT 1 \\\n-- planted",
            "a.css": "a { top: 0; \\\n/* planted */ }",
            "a.html": "<p> \\\n<!-- planted -->",
            "script.html": "<p><script>a = 1; \\\n// planted\n</script>",
            "a.astro": "<p> \\\n<!-- planted -->",
            "script.astro": "<p><script>a = 1; \\\n// planted\n</script>",
            "a.toml": "x = 1 \\\n# planted",
            "a.conf": "  \\\n# planted",
            "a.htaccess": "  \\\n# planted",
            "a.lua": "x = 1 \\\n-- planted",
            "long.lua": "x = 1 \\\n--[[ planted ]]",
            "a.ps1": "Get-Date \\\n# planted",
            "block.ps1": "Get-Date \\\n<# planted #>",
            "a.mk": "x = 1 \\\n# planted",
            "recipe.mk": "\t@echo 1 \\\n# planted",
            "a.nix": "{ a = 1; \\\n# planted\n}",
            "string.nix": "{ installPhase = ''make \\\n# planted\n''; }",
            "a.yml": "a: 1 \\\n# planted",
            "a.sh": "make \\\n# planted",
            "backticks.sh": 'x=`echo "\\\\a" "\\\\b" \\\n# planted\n`',
        }
        fourth_line = {
            "lines.nix": "{ installPhase = ''\n    make \\\n# planted\n''; }",
            "filled.nix": "{ installPhase = ''\n    cp ${package.source} \\\n# planted\n''; }",
            "dollar.nix": "{ installPhase = ''\n    cp ''${name} \\\n# planted\n''; }",
            "escaped.nix": "{ installPhase = ''\n    cp a''\\n \\\n# planted\n''; }",
            "script.yml": "- run: |\n    make \\\n# planted",
        }
        for line, bodies in ((3, third_line), (4, fourth_line)):
            with self.subTest(line=line):
                files = {f"{name}.sh": f"cat <<A > {name}\n{body}\nA\n" for name, body in bodies.items()}
                self.assertEqual(self.change(files), sorted(f"{file}:{line}" for file in files))

    def test_a_comment_is_named_where_it_stands_though_a_string_repeats_it(self):
        self.assertEqual(
            self.change(
                {
                    "query.sh": "psql <<A\nSELECT 1 /* planted */ + \\\n'/* planted */';\nA\n",
                    "tabs.sh": "psql <<-A\n\t\tSELECT '/* planted */', /* planted */ \\\n'/* planted */' -- m\n\t\t\t\t\t;\n\tA\n",
                    "script.sh": "cat <<A > a.html\n<script>a = 1 /* planted */ + \\\n'/* planted */'</script>\nA\n",
                }
            ),
            ["query.sh:2", "script.sh:2", "tabs.sh:2", "tabs.sh:3"],
        )

    def test_comments_in_backticks_end_where_the_shell_ends_them(self):
        self.assertEqual(
            self.change(
                {
                    "escaped.sh": 'x="`echo a # planted \\`date\\` stays\necho b`"\n# planted\n',
                    "quoted.sh": 'x="`echo \\"a # b\\"`"\n# planted\n',
                    "nested.sh": "x=`echo \\`echo b # planted\n\\` c`\n# planted\n",
                }
            ),
            ["escaped.sh:1", "escaped.sh:3", "nested.sh:1", "nested.sh:3", "quoted.sh:2"],
        )

    def test_case_arms_named_like_shell_words_hide_no_later_comments(self):
        arms = {
            "alone.sh": "case) echo \"don't\" ;;",
            "listed.sh": "a) echo 1 ;; case | b) echo \"don't\" ;;",
            "last.sh": "x|case) echo \"don't\" ;;",
            "bracketed.sh": "(case) echo \"don't\" ;;",
            "esac.sh": "(esac) echo \"don't\" ;;\na|esac) echo \"don't\" ;;",
            "joined.sh": "case \\\n| b) echo \"don't\" ;;",
            "quoted.sh": "a) ;;\nesac\"\") echo \"don't\" ;;",
            "tests.sh": "[[) case 0 in 0) echo \"don't\" ;; esac ;;",
        }
        self.assertEqual(
            self.change({path: f'out="$(case "$1" in\n{arm}\nesac)"\n# planted\n' for path, arm in arms.items()}),
            [
                "alone.sh:4",
                "bracketed.sh:4",
                "esac.sh:5",
                "joined.sh:5",
                "last.sh:4",
                "listed.sh:4",
                "quoted.sh:5",
                "tests.sh:4",
            ],
        )

    def test_a_case_command_is_seen_wherever_a_command_can_start(self):
        case = "case $a in *) echo \"don't\" ;; esac"
        commands = {
            "loop.sh": f"for a do {case}; done",
            "counted.sh": f"for ((i = 0; i < 1; i++)) do {case}; done",
            "tested.sh": f"if [[ $a &&\n case == b ]] then {case}; fi",
            "grouped.sh": f"if {{ true; }} then {case}; fi",
            "named.sh": f"function f {{ {case}; }}; g( ) {{ {case}; }}; for case in a; do {case}; done",
        }
        self.assertEqual(
            self.change({path: f'out="$({command})"\n# planted\n' for path, command in commands.items()}),
            ["counted.sh:2", "grouped.sh:2", "loop.sh:2", "named.sh:2", "tested.sh:3"],
        )

    def test_the_word_case_starts_nothing_where_no_command_can_start(self):
        commands = {
            "closer.sh": "printf '%s' ]] case value",
            "array.sh": "x=(a) case value",
            "elements.sh": "x=(case value) id",
            "pattern.sh": "ls @(a|b) case value",
            "heredoc.sh": "<<A case value\nkept as data\nA\n",
        }
        self.assertEqual(
            self.change({path: f'out="$({command})"\n# planted\n' for path, command in commands.items()}),
            ["array.sh:2", "closer.sh:2", "elements.sh:2", "heredoc.sh:5", "pattern.sh:2"],
        )

    def test_a_hash_is_a_comment_only_where_no_word_is_under_way(self):
        self.assertEqual(
            self.change(
                {
                    "words.sh": "echo a$(true)#b\necho a\\ #b\necho a\\\n#b\necho `true`#b\necho $((1))#b\necho a\u00a0#b\n",
                    "glued.sh": "echo a\r#b\nx=(a)#b\nx=()#b\n",
                    "notes.sh": "echo a \\\n# planted\n(echo a)# planted\necho a;# planted\n",
                    "nested.sh": "((echo a); (echo b))# planted\nx=$( ((echo a) )# planted\n)\necho a$((echo b); (echo c))#d\n",
                }
            ),
            ["nested.sh:1", "nested.sh:2", "notes.sh:2", "notes.sh:3", "notes.sh:4"],
        )

    def test_long_input_is_read_in_steady_time(self):
        shell, powershell = check_new_comments.shell_comments, check_new_comments.powershell_comments
        long_input = {
            "words": (shell, f"x=$(cmd {'arg ' * 16000})\n", (1, 2, 2)),
            "heredocs": (shell, f"cat {'<<A ' * 2500}\n" + "A\n" * 2500, (1, 2502, 2502)),
            "joined heredoc lines": (
                shell,
                "cat <<A\n" + "text \\\n" * 100000 + "\nA\n",
                (1, 100004, 100004),
            ),
            "comments on a joined line": (
                shell,
                "psql <<A\n" + "/* planted */ \\\n" * 20000 + "\nA\n",
                (20001, 2, 20004),
            ),
            "options": (shell, f"bash -s {'-e ' * 100000}<<A\n# planted\nA\n", (2, 2, 4)),
            "quoted calls": (powershell, 'Get-Item "$(Join-Path "a" "b")"\n' * 20000, (1, 20001, 20001)),
        }
        for name, (comments, source, count_first_and_last) in long_input.items():
            with self.subTest(name):
                started = time.process_time()
                lines = [c.line for c in comments(f"{source}# planted\n", check_new_comments.Rules({}))]
                self.assertEqual((len(lines), lines[0], lines[-1]), count_first_and_last)
                self.assertLess(time.process_time() - started, 3, "each piece costs more the longer the input is")

    def test_nesting_too_deep_to_parse_is_named_and_stops_no_other_file(self):
        files = {
            "deep.sh": f"x={'$(' * 5000}id{')' * 5000}\ny={'${a:-' * 5000}{'}' * 5000}\n# planted\n",
            "deep.js": f"{'{' * 5000}{'}' * 5000}\n// planted\n",
            "other.sh": "# planted\n",
        }
        self.assertEqual(self.change(files), ["deep.js:1", "deep.sh:3", "other.sh:1"])
        _, listed = self.run_check("--folder", ".")
        self.assertIn("deep.js:1: cannot be parsed, so its comments are unknown (RecursionError)", listed)
        self.assertIn("other.sh:1: # planted", listed)

    def test_powershell_strings_end_where_powershell_ends_them(self):
        self.assertEqual(
            self.change(
                {
                    "empty.ps1": "$a = @'\n'@\n# planted\n$b = @'\ntext\n'@\n",
                    "empty_double.ps1": '$a = @"\n"@\n# planted\n$b = @"\ntext\n"@\n',
                    "nested.ps1": (
                        '$x = "$((Get-Date).ToString("yyyy # MM"))"\n'
                        '$y = "$(Get-Item (Join-Path $a "b # c"))" # planted\n'
                        '$z = "$(\n  Get-Date # planted\n)"\n'
                        '$h = @"\n$(Get-Item (Join-Path $a "b"))\n# text\n"@\n'
                    ),
                }
            ),
            ["empty.ps1:3", "empty_double.ps1:3", "nested.ps1:2", "nested.ps1:4"],
        )

    def test_requires_is_a_directive_only_in_powershell_and_only_in_its_documented_forms(self):
        documented = (
            "#Requires -Version 6.0\n"
            "#Requires -PSEdition Core\n"
            "#Requires -RunAsAdministrator\n"
            "#Requires -Modules AzureRM.Netcore, PowerShellGet\n"
            '#Requires -Modules @{ ModuleName="AzureRM.Netcore"; ModuleVersion="0.12.0" }\n'
            '#Requires -Modules @{ ModuleName="AzureRM.Netcore"; RequiredVersion="0.12" }, Pester\n'
            "#Requires -Modules @{ GUID='cfc45206-1e49-459d-a8ad-5b571ef94857'; ModuleName='Az'; MaximumVersion='5.0' }\n"
            "#Requires -Modules @{ ModuleName='Az'; ModuleVersion='1.0'; MaximumVersion='2.*' }\n"
            "#Requires -Assembly path\\to\\foo.dll\n"
        )
        prose = (
            "#Requires -Version 7 because the old host breaks\n"
            "#Requires -Modules Az, because the old host breaks\n"
            '#Requires -Modules @{ ModuleName="this loop retries slowly" }\n'
            "#Requires -Reason slow\n"
            "Get-Date #Requires -Version 7\n"
            "#Requires -Modules @{ GUID='skip-ci' }\n"
            "#Requires -Modules @{ ModuleName='skip-ci' }\n"
            "#Requires -Modules @{ ModuleName='Az'; ModuleVersion='skip-ci' }\n"
            "#Requires -Modules @{ ModuleName='slow'; ModuleName='Az'; ModuleVersion='1.0' }\n"
            "#Requires -Modules @{ ModuleName='Az'; RequiredVersion='1.0'; ModuleVersion='1.0' }\n"
            "#Requires -Modules @{ ModuleName='Az'; RequiredVersion='1.0'; MaximumVersion='1.0' }\n"
            "#Requires -Version @{ ModuleName='7'; ModuleVersion='1.0' }\n"
            "#Requires -Modules @{ ModuleName='Az'; ModuleVersion='1.0' }slow\n"
        )
        self.assertEqual(
            self.change({"good.ps1": documented, "bad.ps1": prose, "a.py": "#Requires -Version 7\n"}),
            ["a.py:1", *(f"bad.ps1:{n}" for n in range(1, 14))],
        )

    def test_suppressions_pass_with_the_spacing_their_tools_accept(self):
        self.assertEqual(
            self.change(
                {
                    "good.py": (
                        "a = 1  # type: ignore[assignment, arg-type, ]\n"
                        "b = 1  # type: ignore[ assignment , arg-type ]\n"
                        "c = 1  # type: ignore [assignment]\n"
                        "d = 1  # pyright: ignore [reportPrivateUsage, reportGeneralTypeIssues]\n"
                        "e = 1  # type: ignore[]\n"
                        "f = 1  # type: ignore [ ]\n"
                        "g = 1  # pyright: ignore[]\n"
                    ),
                    "bad.py": (
                        "a = 1  # type: ignore[assignment, this loop retries]\n"
                        "b = 1  # type: ignore[assignment] this loop retries\n"
                        "c = 1  # pyright: ignore [ this loop retries ]\n"
                        "d = 1  # type: ignore[] this loop retries\n"
                        "e = 1  # pyright: ignore[] this loop retries\n"
                    ),
                }
            ),
            [f"bad.py:{n}" for n in range(1, 6)],
        )

    def test_real_copyright_notices_pass_and_prose_in_their_shape_does_not(self):
        self.assertEqual(
            self.change(
                {
                    "good.sh": (
                        "# Copyright 2005, 2014 jQuery Foundation, Inc. and other contributors\n"
                        "# SPDX-FileCopyrightText: 2013 jQuery Foundation\n"
                        "# Copyright 2026 iFixit, Inc.\n"
                        "# Copyright (c) 2019 npm, Inc.\n"
                        "# Copyright (c) 2013-present, Facebook, Inc.\n"
                        "# Copyright (C) 1985-2022 by the Massachusetts Institute of Technology.\n"
                        "# Copyright (C) 2008-2012  Canonical, Ltd.\n"
                        "# Copyright 2012 the V8 project authors. All rights reserved.\n"
                    ),
                    "bad.sh": (
                        "# Copyright 2026 because AWS restarts slowly\n"
                        "# Copyright 2026 retry for the team\n"
                        "# SPDX-FileCopyrightText: 2026 the API is slow\n"
                        "# Copyright 2026 retry CI\n"
                        "# SPDX-FileCopyrightText: 2026 retry CI\n"
                        "# Copyright 2026 skip AWS for the project\n"
                    ),
                }
            ),
            [f"bad.sh:{n}" for n in range(1, 7)],
        )

    def test_a_triple_slash_directive_holds_only_the_attributes_typescript_reads(self):
        self.assertEqual(
            self.change(
                {
                    "good.ts": (
                        '/// <reference types="node" resolution-mode="import" />\n'
                        '/// <reference path="./a.d.ts"/>\n'
                        '/// <amd-module name="a" />\n'
                        '/// <amd-dependency path="legacy/a" name="a" />\n'
                        '/// <reference path="./shared types/a.d.ts" />\n'
                        '/// <reference no-default-lib="true" />\n'
                    ),
                    "bad.ts": (
                        '/// <reference types="node" note="retries because the feed is slow" />\n'
                        '/// <reference types="node" note="slow" />\n'
                        '/// <reference path="retries because the feed is slow" />\n'
                        '/// <reference preserve="true" />\n'
                        '/// <reference types="node" preserve="slow" />\n'
                        '/// <amd-dependency name="slow" />\n'
                    ),
                }
            ),
            [f"bad.ts:{n}" for n in range(1, 7)],
        )


class SkippedFiles(Repository):
    def test_archive_copied_evidence_fenced_applied_and_pinned_files_are_skipped(self):
        pinned = "x = 1\n"
        digest = hashlib.sha256(pinned.encode()).hexdigest()
        fenced = "config/research-gates.yaml"
        applied = "migrations/001_tables.sql"
        utility = "scripts/migrations/init_schemas.sql"
        helper = "scripts/migrations/backfill.py"
        ours = "chart-fork/src/ours.ts"
        base_files = {
            "config/frozen-fingerprints.sha256": f"{'0' * 64}  {fenced}\n",
            fenced: "a: 1\n",
            applied: "SELECT 1;\n",
            "pinned.py": pinned,
            "same_bytes.py": pinned,
            utility: "SELECT 3;\n",
            helper: "x = 2\n",
            "evidence/run/report.json": f'{{"input_sha256": {{"pinned.py": "{digest}"}}, "note": "same_bytes.py"}}\n',
        }
        found = self.change(
            {
                "archive/a.py": "# old\n",
                "src/_vendor/records.py": "# upstream\n",
                "evidence/new/verify.py": "# new run\n",
                fenced: "a: 1  # raised\n",
                applied: "SELECT 1; -- note\n",
                "pinned.py": pinned + "# note\n",
                "same_bytes.py": pinned + "# other\n",
                helper: "x = 2\n# not a migration\n",
                ours: "// ours\n",
                utility: "SELECT 3; -- utility\n",
                "migrations/002_b.sql": "SELECT 2; -- not applied yet\n",
            },
            before=base_files,
        )
        self.assertEqual(
            found,
            [
                f"{ours}:1",
                "migrations/002_b.sql:1",
                "same_bytes.py:2",
                f"{helper}:2",
                f"{utility}:1",
            ],
        )


class ProjectRulesDirectives(Repository):
    """The project's own comment_rules.json decides which directive versions may change."""

    def land_check(self):
        rules = Path(check_new_comments.__file__).with_name("comment_rules.json").read_text()
        return self.commit({check_new_comments.RULES: rules}, CHECK_LANDS)

    def test_the_version_beside_a_pinned_action_may_be_bumped(self):
        step = f"uses: actions/checkout@{'0' * 40} # v7.0.1\n"
        bumped = {"a.yml": step.replace("v7.0.1", "v7.0.2"), "b.yml": step.replace("v7.0.1", "v7 for now")}
        self.assertEqual(self.change(bumped, before={"a.yml": step}), ["b.yml:1"])


class MissingRules(Repository):
    def test_a_change_is_not_judged_and_the_check_says_so(self):
        base = self.commit({"a.py": "x = 1\n"})
        self.commit({"a.py": "x = 1  # why\n"})
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            status = check_new_comments.main(["--root", str(self.root), "--base", base])
        self.assertEqual(status, 0)
        self.assertIn("nothing is judged", err.getvalue())

    def test_a_folder_is_listed_with_nothing_skipped(self):
        self.commit({"archive/a.py": "# why\n"})
        self.assertEqual(self.run_check("--folder", "."), (0, ["archive/a.py:1: # why", "1 left in ."]))

    def test_a_record_of_waiting_work_is_refused_without_a_traceback(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as stopped:
            check_new_comments.main(["--root", str(self.root), "--base", "HEAD", "--snapshot", "HEAD"])
        self.assertEqual(stopped.exception.code, 2)
        self.assertIn("holds no scripts/guidance/comment_rules.json", err.getvalue())


class FolderMode(Repository):
    def test_lists_what_is_left_in_the_folder_only(self):
        self.commit(
            {
                "monitor/a.py": f"# Poll every minute.\nx = 1  # noqa: E501\ndef f():\n    {LONG}\n",
                "other/b.py": "# elsewhere\n",
            },
            BEFORE_THE_CHECK,
        )
        self.land_check()
        status, lines = self.run_check("--folder", "monitor")
        self.assertEqual(status, 0)
        self.assertEqual(
            lines,
            [
                "monitor/a.py:1: # Poll every minute.",
                "monitor/a.py:4: docstring of 5 lines",
                "2 left in monitor",
            ],
        )

    def test_leaves_out_what_the_rules_leave_out(self):
        self.commit({"archive/a.py": "# old\n", "src/_vendor/a.py": "# copied\n", "src/a.py": "# ours\n"})
        self.land_check()
        self.assertEqual(self.run_check("--folder", "src"), (0, ["src/a.py:1: # ours", "1 left in src"]))
        self.assertEqual(self.run_check("--folder", "archive"), (0, ["0 left in archive"]))


if __name__ == "__main__":
    unittest.main()
