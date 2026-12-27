#!/usr/bin/env python3
"""Refuse new comments and new docstrings over three lines.

  check_new_comments.py --base REV [--head REV]     judge a change
  check_new_comments.py --base REV --snapshot REV... record work waiting to merge
  check_new_comments.py --folder PATH               list what a folder still holds

Licences, shebangs, tool directives and a bare link, issue number or decision
record are allowed. Paths this project skips are in comment_rules.json.
"""

from __future__ import annotations

import argparse
import ast
import hashlib
import io
import json
import os
import re
import shlex
import subprocess
import sys
import tokenize
import tomllib
from collections import Counter
from difflib import SequenceMatcher
from pathlib import PurePosixPath
from typing import NamedTuple

RULES = "scripts/guidance/comment_rules.json"
ADVICE = (
    "Fix the cause, or say it with a name, type, test or lint;"
    " put the why in the commit or pull request."
)
MAX_DOCSTRING_LINES = 3

LANGUAGES = {
    **dict.fromkeys(("py", "pyi"), "python"),
    **dict.fromkeys(("sh", "bash", "zsh", "ksh", "bats", "zshrc"), "shell"),
    **dict.fromkeys(("yml", "yaml"), "yaml"),
    **dict.fromkeys(("js", "jsx", "mjs", "cjs", "ts", "tsx"), "script"),
    **dict.fromkeys(
        ("service", "timer", "socket", "mount", "path", "target", "network", "netdev", "link"),
        "systemd",
    ),
    **dict.fromkeys(("html", "htm", "svg", "xml"), "markup"),
    **dict.fromkeys(("c", "h"), "c"),
    **dict.fromkeys(("conf", "editorconfig"), "settings"),
    "properties": "properties",
    "gitignore": "gitignore",
    "htaccess": "apache",
    "toml": "toml",
    "mk": "make",
    "astro": "astro",
    "nix": "nix",
    "lua": "lua",
    "sql": "sql",
    "css": "css",
    "ps1": "powershell",
}
WHOLE_NAMES = {"makefile": "make", "zshrc": "shell"}
READABLE_AS_TEMPLATE = {"shell", "yaml", "systemd", "settings", "properties", "gitignore", "toml", "make"}
LINE_MARKERS = {"systemd": ("#", ";"), "settings": ("#", ";"), "properties": ("#", "!")}

DIRECTIVES = (
    r"noqa(: ?[A-Z]+\d+([, ]+[A-Z]+\d+)*)?",
    r"(ruff|flake8): ?noqa(: ?[A-Z]+\d+([, ]+[A-Z]+\d+)*)?",
    r"type: ?ignore(\[[\w\-]+(, ?[\w\-]+)*\])?",
    r"pyright: ?(ignore(\[[\w\-]+(, ?[\w\-]+)*\])?|basic|strict|\w+=\w+)",
    r"mypy: ?(ignore-errors|(enable|disable)-error-code=[\w\-,]+)",
    r"pylint: ?(disable|enable)(-next)?=[\w\-,]+",
    r"(fmt|isort): ?(off|on|skip|skip_file)",
    r"pragma: ?(no (cover|branch|mutate)|allowlist secret)",
    r"nosec( B\d+(, ?B\d+)*)?",
    r"-\*- (coding|mode): ?[\w\-]+ -\*-",
    r"(syntax|escape)=\S+",
    r"shellcheck( (disable|enable|source|source-path|shell)=[\w,./\-]+)+",
    r"bats (test|file)_tags=[\w\-:]+(, ?[\w\-:]+)*",
    r"yamllint (disable|enable)(-line|-file)?( rule:[\w\-]+)*",
    r"yaml-language-server: ?\$schema=\S+",
    r"eslint-(disable|enable)(-next-line|-line)?( [\w@/\-]+(, ?[\w@/\-]+)*)?",
    r"(eslint-env|globals?) [\w$]+(: ?\w+)?(, ?[\w$]+(: ?\w+)?)*",
    r"(prettier|stylelint)-(ignore|disable|enable)[\w\-]*( [\w@/\-]+(, ?[\w@/\-]+)*)?",
    r"@ts-(expect-error|ignore|nocheck|check)",
    r"[@#]__(PURE|NO_SIDE_EFFECTS)__|@vite-ignore|webpack\w+: ?\S+",
    r"[#@] ?sourceMappingURL=\S+",
    r"(istanbul|c8|v8) ignore( (next|if|else|file|start|stop))?( \d+)?",
    r"@(jsx|jsxImportSource|jsxRuntime|vitest-environment|jest-environment) \S+",
    r"-@diagnostic (disable|enable)(-next-line|-line)?(: ?[\w\-]+(, ?[\w\-]+)*)?",
    r"-@type [\w.|?<>\[\],]+",
    r"luacheck: ?(ignore|globals|push|pop)( [\w/]+)*",
    r"stylua: ?ignore( (start|end))?",
    r"(?i:requires)( -[A-Za-z]+( [\w.\-:@{}=,;\"']+)?)+",
)
REFERENCE = (
    r"(https?://\S+|([\w.\-]+/[\w.\-]+)?#\d+|GH-\d+|issue #?\d+|ADR[ \-]?\d+"
    r"|\S*(adr|decisions)/\S+\.md)"
)
TRIPLE_SLASH_DIRECTIVE = re.compile(r"""<(reference|amd-\w+)( [\w\-]+=(?:"[^"<>]+"|'[^'<>]+'))+ ?/>""")
COPYRIGHT_HOLDER = (
    r"(?:"
    r"(?i:the original author(?:\(s\)|s| or authors))"
    r"|[a-z][\w.\-]*"
    r"|[^\Wa-z_][\w.\-&'(),]*(?: (?:[^\Wa-z_][\w.\-&'(),]*|<[^<>\s]+>|of|and|the|for|in|by|de|van|von|der|la|le|&)){0,7}"
    r")"
)
LICENCE_LINE = re.compile(
    r"(?i:SPDX-License-Identifier: ?[\w.\-+()]+( (AND|OR|WITH) [\w.\-+()]+)*)"
    rf"|(?i:SPDX-(?:File|Snippet)CopyrightText: ?(?:Copyright )?(?:\(c\) |© )?)\d{{4}}(?:[-, ]+\d{{4}})*,?(?: {COPYRIGHT_HOLDER})?\.?"
    rf"|(?i:Copyright(?: \(c\)| ©)?) \d{{4}}(?:[-, ]+\d{{4}})*,?(?: {COPYRIGHT_HOLDER})?\.?(?i: All rights reserved\.)?"
    r"|(?i:MIT License|All rights reserved\.)",
)
LICENCE_TEXT = " ".join(
    """Permission is hereby granted, free of charge, to any person obtaining a copy of this
software and associated documentation files (the "Software"), to deal in the Software without
restriction, including without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions: The above copyright notice
and this permission notice shall be included in all copies or substantial portions of the
Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR
ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE. Licensed under the Apache License, Version 2.0 (the "License"); you may not use this
file except in compliance with the License. You may obtain a copy of the License at
http://www.apache.org/licenses/LICENSE-2.0 Unless required by applicable law or agreed to in
writing, software distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the License for the
specific language governing permissions and limitations under the License.""".split()
)
HELP_CALLS = {"ArgumentParser", "add_parser", "print", "exit", "SystemExit", "write"}
MARKER = re.compile(r"^(///|//|#(?!\d)|--|;|/\*+|\*+(?!/))\s*|\s*\*+/$")
ROUTE_METHODS = {"get", "post", "put", "patch", "delete", "head", "options", "trace", "api_route"}


class Comment(NamedTuple):
    line: int
    text: str
    allowed: bool


class Docstring(NamedTuple):
    line: int
    end: int
    name: str
    text: str
    exempt: bool
    model: str = ""

    @property
    def lines(self) -> int:
        return self.end - self.line + 1


class Rules:
    def __init__(self, data: dict) -> None:
        self.data = data
        alternatives = [*DIRECTIVES, *data.get("directives", [])]
        self.directive = re.compile("|".join(f"(?:{d})" for d in alternatives))
        self.reference = re.compile(rf"{REFERENCE}([,; ]+{REFERENCE})*\.?", re.I)

    def allows(self, raw: str) -> bool:
        stripped = raw.strip()
        body = MARKER.sub("", stripped).strip()
        if stripped.startswith("///") and TRIPLE_SLASH_DIRECTIVE.fullmatch(body):
            return True
        if self.reference.fullmatch(body) or LICENCE_LINE.fullmatch(body):
            return True
        words = " ".join(body.split())
        if len(words) > 3 and words in LICENCE_TEXT:
            return True
        parts = re.split(r"\s+(?:#|//)\s*", body)
        return all(self.directive.fullmatch(part.strip()) for part in parts)


def block_pieces(line: int, raw: str, rules: Rules) -> list[Comment]:
    pieces = []
    for offset, part in enumerate(raw.split("\n")):
        text = part.strip()
        if text.strip("/* "):
            pieces.append(Comment(line + offset, text, rules.allows(text)))
    return pieces


TOML_STRING = re.compile(r'"""[\s\S]*?"""|\'\'\'[\s\S]*?\'\'\'|"(\\.|[^"\\\n])*"|\'[^\'\n]*\'')


def script_metadata_lines(comments: list[Comment]) -> set[int]:
    """Lines of each closed PEP 723 block that holds nothing but metadata."""
    found: set[int] = set()
    block: list[Comment] = []
    for comment in comments:
        if comment.text == "# /// script":
            block = [comment]
            continue
        if not block or comment.line != block[-1].line + 1:
            block = []
            continue
        block.append(comment)
        if comment.text != "# ///":
            continue
        body = [c.text[2:] for c in block[1:-1]]
        try:
            keys = set(tomllib.loads("\n".join(body)))
        except tomllib.TOMLDecodeError:
            keys = {""}
        unquoted = TOML_STRING.sub("", "\n".join(body))
        if keys <= {"dependencies", "requires-python", "tool"} and "#" not in unquoted:
            found.update(c.line for c in block)
        block = []
    return found


def python_comments(source: str, rules: Rules) -> list[Comment]:
    found = []
    for token in tokenize.generate_tokens(io.StringIO(source).readline):
        if token.type == tokenize.COMMENT:
            line, text = token.start[0], token.string.strip()
            allowed = rules.allows(text) or (line == 1 and text.startswith("#!"))
            found.append(Comment(line, text, allowed))
    metadata = script_metadata_lines(found)
    return [c._replace(allowed=True) if c.line in metadata else c for c in found]


HEREDOC = re.compile(r"""<<-?[ \t]*((?:'[^'\n]*'|"[^"\n]*"|\\[^\n]|[^\s;|&()<>"'\\#])+)""")
COMMAND_BEFORE = re.compile(r"(?:^|[\n;&|({)]|(?:^|[\s;&|({)])(?:do|then|else|elif|!))[ \t]*$")
QUOTED_WORD_OP = re.compile(r"(?:[A-Za-z_]\w*|\d+|[*@#?$!-]):?[-=?+]")
CASE_START = re.compile(r"case(?=[\s;|&()])")
CASE_END = re.compile(r"esac(?=$|[\s;|&)])")
INTERPRETER = re.compile(r"(python3?(\.\d+)?|bash|sh|zsh|ksh|psql)$")
WRAPPERS = {"sudo", "env", "exec", "time", "timeout", "nohup", "command"}
SEPARATORS = {"|", "||", "&&", ";", "&", "(", ")", "|&", ";;"}


def shell_words(command: str) -> list[str]:
    lexer = shlex.shlex(command, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    lexer.commenters = ""
    return list(lexer)


def heredoc_owner(command: str) -> list[str]:
    """The words of the simple command that reads the heredoc."""
    try:
        words = shell_words(command)
    except ValueError:
        words = shell_words(re.sub(r"[\"'\\]", " ", command))
    segment: list[str] = []
    owns = False
    for word in words:
        if word in SEPARATORS:
            if owns:
                break
            segment = []
            continue
        owns = owns or word == "<<"
        segment.append(word)
    return segment


def written_language(words: list[str]) -> str | None:
    targets = [after for word, after in zip(words, words[1:]) if word in (">", ">>")]
    if words and PurePosixPath(words[0]).name == "tee":
        targets += [w for w in words[1:] if not w.startswith(("-", "<", ">"))]
    for target in targets:
        if language := LANGUAGES.get(PurePosixPath(target).suffix[1:].lower()):
            return language
    return None


def run_language(words: list[str]) -> str | None:
    while words and (PurePosixPath(words[0]).name in WRAPPERS or re.match(r"[A-Za-z_]\w*=|-|\d", words[0])):
        words = words[1:]
    if not words:
        return None
    name, arguments = PurePosixPath(words[0]).name, words[1:]
    arguments = arguments[: next((i for i, w in enumerate(arguments) if w[:1] in "<>"), len(arguments))]
    if name in ("ssh", "pct", "docker", "kubectl"):
        if "--" in arguments:
            remote = arguments[arguments.index("--") + 1 :]
        elif name != "ssh":
            return None
        else:
            while arguments and arguments[0].startswith("-"):
                arguments = arguments[2 if re.fullmatch(r"-[bcDEeFIiJLlmOopQRSWw]", arguments[0]) else 1 :]
            remote = arguments[1:]
        if not remote:
            return "shell"
        inner = heredoc_owner(f"{' '.join(remote)} <<_")
        return written_language(inner) or run_language(inner[: inner.index("<<")])
    if not INTERPRETER.match(name):
        return None
    if name.startswith("python"):
        runs_other = any(a in ("-c", "-m") or a.endswith(".py") for a in arguments)
        return None if runs_other else "python"
    if name == "psql":
        return "sql"
    return None if any(a == "-c" or a.endswith(".sh") for a in arguments) else "shell"


def heredoc_delimiter(raw: str) -> str:
    try:
        return shlex.split(raw)[0]
    except ValueError:
        return raw.strip("'\"")


def is_discarded_heredoc(words: list[str]) -> bool:
    return bool(words) and words[0] == ":" and not any(w in (">", ">>") for w in words[1:])


def heredoc_language(command: str) -> str | None:
    """The language a heredoc's body is, or None when it is data."""
    words = heredoc_owner(command)
    return written_language(words) or run_language(words)


def heredoc_comments(body: list[str], language: str, first_line: int, rules: Rules) -> list[Comment]:
    try:
        found = comments_in(language, "\n".join(body), rules)
    except (SyntaxError, ValueError, tokenize.TokenError):
        found = [
            Comment(n, text.strip(), rules.allows(text))
            for n, text in enumerate(body, 1)
            if text.strip().startswith("#")
        ]
    return [c._replace(line=first_line + c.line - 1) for c in found]


def scan_arithmetic(source: str, i: int, line: int) -> tuple[int, int] | None:
    depth = 0
    while i < len(source):
        if source.startswith("))", i) and depth == 0:
            return i + 2, line
        char = source[i]
        if char == "\n":
            line += 1
        elif char == "(":
            depth += 1
        elif char == ")":
            if depth == 0:
                return None
            depth -= 1
        i += 1
    return None


def scan_braced_expansion(
    source: str,
    i: int,
    line: int,
    rules: Rules,
    found: list[Comment],
    outer_quote: str = "",
) -> tuple[int, int]:
    quote = ""
    literal_single = outer_quote == '"' and QUOTED_WORD_OP.match(source, i) is not None
    while i < len(source):
        char = source[i]
        if char == "\n":
            line += 1
            i += 1
            continue
        if char == "\\" and quote != "'":
            if source[i + 1 : i + 2] == "\n":
                line += 1
            i += 2
            continue
        if quote in ("'", "$'"):
            if char == "'":
                quote = ""
            i += 1
            continue
        if source.startswith("$((", i) and (arith := scan_arithmetic(source, i + 3, line)) is not None:
            i, line = arith
            continue
        if source.startswith("$(", i):
            i, line = scan_shell(source, i + 2, line, rules, found, stop_at_rparen=True)
            continue
        if source.startswith("${", i):
            i, line = scan_braced_expansion(source, i + 2, line, rules, found, quote or outer_quote)
            continue
        if quote:
            if char == quote:
                quote = ""
            i += 1
            continue
        if char == "}":
            return i + 1, line
        if not literal_single:
            if source.startswith("$'", i):
                quote, i = "$'", i + 2
                continue
            if char == "'":
                quote = "'"
                i += 1
                continue
        if char == '"':
            quote = '"'
        i += 1
    return i, line


def scan_shell(
    source: str,
    i: int,
    line: int,
    rules: Rules,
    found: list[Comment],
    stop_at_rparen: bool = False,
) -> tuple[int, int]:
    quote, line_start, paren_depth, case_depth = "", i, 0, 0
    pending: list[tuple[str, bool]] = []
    while i < len(source):
        char = source[i]
        if char == "\n":
            command = source[line_start:i].replace("\\\n", "")
            i, line = i + 1, line + 1
            while pending and not quote:
                delimiter, strip_tabs = pending.pop(0)
                body, first_line = [], line
                while i < len(source):
                    end = source.find("\n", i)
                    end = len(source) if end < 0 else end
                    text = source[i:end].lstrip("\t") if strip_tabs else source[i:end]
                    i, line = end + 1, line + 1
                    if text.rstrip() == delimiter:
                        break
                    body.append(text)
                if is_discarded_heredoc(heredoc_owner(command)):
                    found += [
                        Comment(first_line + offset, text.strip(), rules.allows(text))
                        for offset, text in enumerate(body)
                        if text.strip()
                    ]
                elif language := heredoc_language(command) or language_of("", "\n".join(body)):
                    found += heredoc_comments(body, language, first_line, rules)
            if not pending:
                line_start = i
            continue
        if char == "\\" and quote != "'":
            if source[i + 1 : i + 2] == "\n":
                line += 1
            i += 2
            continue
        if quote in ("'", "$'"):
            if char == "'":
                quote = ""
            i += 1
            continue
        if source.startswith("$((", i) and (arith := scan_arithmetic(source, i + 3, line)) is not None:
            i, line = arith
            continue
        if source.startswith("$(", i):
            i, line = scan_shell(source, i + 2, line, rules, found, stop_at_rparen=True)
            continue
        if source.startswith("${", i):
            i, line = scan_braced_expansion(source, i + 2, line, rules, found, quote)
            continue
        if quote:
            if char == quote[-1]:
                quote = ""
        elif source.startswith("$'", i):
            quote, i = "$'", i + 1
        elif char in "'\"":
            quote = char
        elif char == "#" and (i == 0 or source[i - 1] in " \t\n;&|()"):
            end = source.find("\n", i)
            end = len(source) if end < 0 else end
            text = source[i:end].strip()
            found.append(Comment(line, text, rules.allows(text) or (i == 0 and text.startswith("#!"))))
            i = end
            continue
        elif source.startswith("<<<", i):
            i += 3
            continue
        elif source.startswith("((", i) and (arith := scan_arithmetic(source, i + 2, line)) is not None:
            i, line = arith
            continue
        elif opened := HEREDOC.match(source, i):
            pending.append((heredoc_delimiter(opened[1]), source.startswith("<<-", i)))
            i = opened.end()
            continue
        elif char == "(":
            paren_depth += 1
        elif char == ")":
            if paren_depth > 0:
                paren_depth -= 1
            elif stop_at_rparen and case_depth == 0:
                return i + 1, line
        elif stop_at_rparen and (i == line_start or source[i - 1] in " \t\n;&|({)"):
            if COMMAND_BEFORE.search(source[line_start:i]):
                if m := CASE_START.match(source, i):
                    case_depth += 1
                    i = m.end()
                    continue
                if case_depth > 0 and (m := CASE_END.match(source, i)):
                    case_depth -= 1
                    i = m.end()
                    continue
        i += 1
    return i, line


def shell_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    scan_shell(source, 0, 1, rules, found)
    return found


YAML_SCRIPT_KEY = re.compile(r"(run|script|command|shell_command|entrypoint)\s*:")
YAML_BLOCK = re.compile(r"(^|[:\-])(\s+[&!]\S+)*\s+[|>][0-9+\-]*\s*$")


def yaml_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    lines = source.split("\n")
    quote, n = "", 0
    while n < len(lines):
        text, code_end = lines[n], len(lines[n])
        i = 0
        while i < len(text):
            char = text[i]
            if quote:
                if char == "\\" and quote == '"':
                    i += 1
                elif char == quote:
                    quote = ""
            elif char in "'\"" and re.search(r"(^\s*(-\s+)*|[:?]\s+|[\[{,]\s*)$", text[:i]):
                quote = char
            elif char == "#" and (i == 0 or text[i - 1] in " \t"):
                comment = text[i:].strip()
                found.append(Comment(n + 1, comment, rules.allows(comment)))
                code_end = i
                break
            i += 1
        code = text[:code_end]
        n += 1
        if quote or not YAML_BLOCK.search(code):
            continue
        indent = len(re.match(r"\s*(-\s+)*", code)[0])
        start = n
        while n < len(lines) and (not lines[n].strip() or len(lines[n]) - len(lines[n].lstrip()) > indent):
            n += 1
        if YAML_SCRIPT_KEY.match(code.lstrip(" -")):
            body = lines[start:n]
            margin = min((len(b) - len(b.lstrip()) for b in body if b.strip()), default=0)
            found += [
                Comment(start + c.line, c.text, c.allowed)
                for c in shell_comments("\n".join(b[margin:] for b in body), rules)
            ]
    return found


REGEX_AFTER = re.compile(
    r"(^|[(,=:\[!&|?{};+\-*%~^>]|\b(return|typeof|case|do|else|in|of|new|delete|void|throw|yield|await))$"
)
QUOTED = {q: re.compile(rf"{q}(\\.|[^{q}\\\n])*{q}", re.DOTALL) for q in "'\""}
ESCAPE_PREFIX = re.compile(r"(?<![\w$])[Ee]$")
QUOTED_ESCAPES = re.compile(r"'(\\.|''|[^'\\])*'", re.DOTALL)
REGEX_LITERAL = re.compile(r"/(\\.|\[(\\.|[^\]\\\n])*\]|[^/\\\[\n])+/")
JSX_START = re.compile(r"<(>|[A-Za-z][\w.\-:]*(?![\w.\-:])(?!\s*,|\s+extends\b))")
URL_SCHEME = re.compile(r"\b(https?|wss?|ftp|file):$")
DOLLAR_QUOTE = re.compile(r"\$([A-Za-z_]\w*)?\$")
EXECUTABLE_BODY = re.compile(r"\b(as|do(\s+language\s+\w+)?)\s*$", re.IGNORECASE)


class Scanner:
    """Comments in JavaScript, TypeScript, CSS, C and SQL."""

    def __init__(self, source: str, rules: Rules, language: str, jsx: bool) -> None:
        self.source, self.rules, self.language, self.jsx = source, rules, language, jsx
        self.found: list[Comment] = []

    def comment(self, i: int) -> int | None:
        """Where the comment starting at i ends, or None when none starts there."""
        source = self.source
        marker = {"sql": "--", "script": "//", "c": "//"}.get(self.language)
        if source.startswith("/*", i):
            end = source.find("*/", i + 2)
            end = len(source) if end < 0 else end + 2
        elif marker and source.startswith(marker, i) and not URL_SCHEME.search(source[max(i - 6, 0) : i]):
            end = source.find("\n", i)
            end = len(source) if end < 0 else end
        else:
            return None
        self.found += block_pieces(source.count("\n", 0, i) + 1, source[i:end], self.rules)
        return end

    def code(self, i: int, closer: str = "") -> int:
        source, significant, bodies = self.source, "", []
        while i < len(source):
            char = source[i]
            if (end := self.comment(i)) is not None:
                i = end
                continue
            if char == closer:
                return i + 1
            if char in "'\"":
                if self.language == "sql":
                    if char == "'" and ESCAPE_PREFIX.search(source[max(i - 2, 0) : i]):
                        closed = QUOTED_ESCAPES.match(source, i)
                        i = closed.end() if closed else len(source)
                    else:
                        end = source.find(char, i + 1)
                        i = len(source) if end < 0 else end + 1
                else:
                    closed = QUOTED[char].match(source, i)
                    i = closed.end() if closed else i + 1
                significant = char
                continue
            if self.language == "sql" and char == "$" and (quoted := DOLLAR_QUOTE.match(source, i)):
                if bodies and bodies[-1] == quoted[0]:
                    bodies.pop()
                elif EXECUTABLE_BODY.search(source[max(i - 80, 0) : i]):
                    bodies.append(quoted[0])
                else:
                    end = source.find(quoted[0], quoted.end())
                    i = len(source) if end < 0 else end + len(quoted[0])
                    continue
                i = quoted.end()
                continue
            if self.language == "script":
                if char == "`":
                    i, significant = self.template(i + 1), "`"
                    continue
                if char == "{":
                    i, significant = self.code(i + 1, "}"), "}"
                    continue
                if (
                    self.jsx
                    and char == "<"
                    and REGEX_AFTER.search(significant)
                    and JSX_START.match(source, i)
                ):
                    i, significant = self.element(i), ")"
                    continue
                if (
                    char == "/"
                    and source[i + 1 : i + 2] != ">"
                    and significant != "}"
                    and REGEX_AFTER.search(significant)
                    and (literal := REGEX_LITERAL.match(source, i))
                ):
                    significant, i = ")", literal.end()
                    continue
            if not char.isspace():
                word = char.isalnum() and significant[-1:].isalnum() and source[i - 1 : i].isalnum()
                significant = significant + char if word else char
            i += 1
        return i

    def template(self, i: int) -> int:
        source = self.source
        while i < len(source):
            if source[i] == "\\":
                i += 2
            elif source[i] == "`":
                return i + 1
            elif source.startswith("${", i):
                i = self.code(i + 2, "}")
            else:
                i += 1
        return i

    def element(self, i: int) -> int:
        """Past the JSX element at i; only its braces and tag interiors hold comments."""
        source = self.source
        i = JSX_START.match(source, i).end()
        if source[i - 1] != ">":
            while i < len(source) and source[i] != ">":
                if (end := self.comment(i)) is not None:
                    i = end
                elif source.startswith("/>", i):
                    return i + 2
                elif source[i] == "{":
                    i = self.code(i + 1, "}")
                elif source[i] in "'\"<":
                    end = source.find(">" if source[i] == "<" else source[i], i + 1)
                    i = len(source) if end < 0 else end + 1
                else:
                    i += 1
            i += 1
        while i < len(source):
            if source.startswith("</", i):
                end = source.find(">", i)
                return len(source) if end < 0 else end + 1
            if source[i] == "{":
                i = self.code(i + 1, "}")
            elif JSX_START.match(source, i):
                i = self.element(i)
            else:
                i += 1
        return i


FRONTMATTER = re.compile(r"\s*---[ \t]*\n([\s\S]*?)^---[ \t]*$", re.MULTILINE)
TAG = re.compile(r"<([A-Za-z][\w.:\-]*)")
VOID_TAGS = frozenset("area base br col embed hr img input link meta source track wbr".split())


class AstroScanner(Scanner):
    """Comments in an Astro page: its frontmatter, markup, expressions, scripts and styles."""

    def scan(self) -> list[Comment]:
        i = 0
        if fence := FRONTMATTER.match(self.source):
            self.embedded("script", fence.start(1), fence.end(1))
            i = fence.end()
        while i < len(self.source):
            i = self.markup(i)
        return self.found

    def comment(self, i: int) -> int | None:
        end = self.markup_comment(i)
        return super().comment(i) if end is None else end

    def markup_comment(self, i: int) -> int | None:
        source = self.source
        if not source.startswith("<!--", i):
            return None
        end = source.find("-->", i + 4)
        end = len(source) if end < 0 else end + 3
        first = source.count("\n", 0, i) + 1
        for offset, part in enumerate(source[i:end].split("\n")):
            words = re.sub(r"^\s*<!--|-->\s*$", "", part).strip()
            if words:
                self.found.append(Comment(first + offset, part.strip(), self.rules.allows(words)))
        return end

    def embedded(self, language: str, start: int, end: int) -> None:
        inner = Scanner(self.source[start:end], self.rules, language, jsx=False)
        inner.code(0)
        above = self.source.count("\n", 0, start)
        self.found += [c._replace(line=c.line + above) for c in inner.found]

    def markup(self, i: int) -> int:
        """Past the comment, tag, expression or single character at i."""
        if (end := self.markup_comment(i)) is not None:
            return end
        if self.source[i] == "{":
            return self.code(i + 1, "}")
        if tag := TAG.match(self.source, i):
            return self.tag(tag)[0]
        return i + 1

    def tag(self, tag: re.Match) -> tuple[int, bool]:
        """Where the opening tag ends, with any script or style body, and whether it awaits a closing tag."""
        source, i = self.source, tag.end()
        while i < len(source) and source[i] != ">":
            if source.startswith("/>", i):
                return i + 2, False
            if (end := self.comment(i)) is not None:
                i = end
            elif source[i] == "{":
                i = self.code(i + 1, "}")
            elif source[i] == "`":
                i = self.template(i + 1)
            elif source[i] in "'\"":
                end = source.find(source[i], i + 1)
                i = len(source) if end < 0 else end + 1
            else:
                i += 1
        i += 1
        if tag[1] not in ("script", "style"):
            return i, tag[1] not in VOID_TAGS
        close = re.compile(rf"</{tag[1]}\s*>", re.IGNORECASE).search(source, i)
        end = close.start() if close else len(source)
        self.embedded("css" if tag[1] == "style" else "script", i, end)
        return close.end() if close else end, False

    def element(self, i: int) -> int:
        source, depth = self.source, 0
        while i < len(source):
            if source.startswith("</", i):
                end = source.find(">", i)
                i, depth = len(source) if end < 0 else end + 1, depth - 1
            elif source.startswith("<>", i):
                i, depth = i + 2, depth + 1
            elif tag := TAG.match(source, i):
                i, opened = self.tag(tag)
                depth += opened
            else:
                i = self.markup(i)
                continue
            if depth <= 0:
                return i
        return i


def astro_comments(source: str, rules: Rules) -> list[Comment]:
    return AstroScanner(source, rules, "script", jsx=True).scan()


MARKUP_TOKEN = re.compile(
    r"""<!--(?P<comment>.*?)(?:--!?>|\Z)
    |<(?P<raw>script|style|textarea|title)\b(?:[^>"']|"[^"]*"|'[^']*')*>
        (?P<body>.*?)(?:</(?P=raw)\b|\Z)
    |</?[a-z](?:[^>"']|"[^"]*"|'[^']*')*>""",
    re.DOTALL | re.IGNORECASE | re.VERBOSE,
)


def markup_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    for token in MARKUP_TOKEN.finditer(source):
        if token["comment"] is not None:
            first_line = source.count("\n", 0, token.start()) + 1
            for line, text in enumerate(token["comment"].split("\n"), first_line):
                if text.strip():
                    found.append(Comment(line, text.strip(), rules.allows(text)))
            continue
        element = (token["raw"] or "").lower()
        if element == "style":
            language = "css"
        elif element == "script":
            language = "script"
        else:
            continue
        lines_before = source.count("\n", 0, token.start("body"))
        inner = comments_in(language, token["body"], rules)
        found += [c._replace(line=c.line + lines_before) for c in inner]
    return found


def apache_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    continues = in_comment = False
    for line, text in enumerate(source.split("\n"), 1):
        in_comment = in_comment if continues else text.lstrip().startswith("#")
        if in_comment and text.strip():
            found.append(Comment(line, text.strip(), rules.allows(text)))
        continues = text.endswith("\\")
    return found


NIX_WORD = re.compile(r"[A-Za-z_][\w'\-]*")
NIX_BOUND_NAME = re.compile(r"([\w'\-]+)\s*=(?!=)")
NIX_SHELL_OPTION = re.compile(
    r"script|shellHook|buildCommand|initContent|completionInit"
    r"|(init|env|profile|login|logout|bashrc)Extra|((interactive|login)S|s)hellInit"
    r"|(pre|post)(Start|Stop)|\w+Phase|(pre|post)(Unpack|Patch|Configure|Build|Check|Install|Fixup)"
)
NIX_SHELL_CALL = re.compile(r"\b(writeShell\w*|runCommand\w*|entry(After|Before|Between|Anywhere))\b")


class NixScanner:
    """Comments in Nix, and in the shell its indented strings hold."""

    def __init__(self, source: str, rules: Rules) -> None:
        self.source, self.rules = source, rules
        self.found: list[Comment] = []

    def line(self, i: int) -> int:
        return self.source.count("\n", 0, i) + 1

    def code(self, i: int, closer: str = "", script_set: bool = False) -> int:
        source, head = self.source, ""
        outer: list[str] = []
        while i < len(source):
            char = source[i]
            if char == closer:
                return i + 1
            if char == "#":
                end = source.find("\n", i)
                end = len(source) if end < 0 else end
                text = source[i:end].strip()
                allowed = self.rules.allows(text) or (i == 0 and text.startswith("#!"))
                self.found.append(Comment(self.line(i), text, allowed))
                i = end
            elif source.startswith("/*", i):
                end = source.find("*/", i + 2)
                end = len(source) if end < 0 else end + 2
                self.found += block_pieces(self.line(i), source[i:end], self.rules)
                i = end
            elif char == '"':
                i, _ = self.string(i + 1, '"')
                head += '""'
            elif source.startswith("''", i):
                opened = self.line(i)
                i, body = self.string(i + 2, "''")
                self.embedded(body, opened, self.holds_shell(head, script_set))
                head += '""'
            elif char == "{":
                i = self.code(i + 1, "}", "writeShellApplication" in head)
                head += "{}"
            elif word := NIX_WORD.match(source, i):
                i = word.end()
                if word[0] == "let":
                    outer.append(head)
                elif word[0] == "in":
                    head = outer.pop() if outer else ""
                else:
                    head += word[0]
            else:
                i += 1
                if char == "(":
                    outer.append(head)
                elif char == ")":
                    head = outer.pop() if outer else ""
                head = "" if char == ";" else head + char
        return i

    def holds_shell(self, head: str, script_set: bool) -> bool:
        names = NIX_BOUND_NAME.findall(head)
        named = bool(names) and (
            NIX_SHELL_OPTION.fullmatch(names[-1]) is not None or (script_set and names[-1] == "text")
        )
        return named or NIX_SHELL_CALL.search(head) is not None

    def string(self, i: int, closer: str) -> tuple[int, str]:
        """Past the string whose text starts at i, and that text with each ${...} as one word."""
        source, body = self.source, ""
        while i < len(source):
            if closer == "''" and source.startswith(("'''", "''$"), i):
                body += "''" if source[i + 2] == "'" else "$"
                i += 3
            elif closer == "''" and source.startswith("''\\", i):
                body += "\n" if source[i + 3 : i + 4] == "\n" else " "
                i += 4
            elif source.startswith(closer, i):
                return i + len(closer), body
            elif closer == '"' and source[i] == "\\":
                i += 2
            elif source.startswith("$$", i):
                body += "$$"
                i += 2
            elif source.startswith("${", i):
                end = self.code(i + 2, "}")
                body += "_" + "\n" * source.count("\n", i, end)
                i = end
            else:
                body += source[i]
                i += 1
        return i, body

    def embedded(self, body: str, opened: int, shell: bool) -> None:
        lines = body.split("\n")
        while lines and not lines[0].strip():
            lines, opened = lines[1:], opened + 1
        margin = min((len(b) - len(b.lstrip()) for b in lines if b.strip()), default=0)
        lines = [b[margin:] for b in lines]
        language = "shell" if shell else language_of("", "\n".join(lines))
        if language:
            self.found += heredoc_comments(lines, language, opened, self.rules)


def nix_comments(source: str, rules: Rules) -> list[Comment]:
    scanner = NixScanner(source, rules)
    scanner.code(0)
    return scanner.found


LUA_LONG = re.compile(r"\[(=*)\[")
LUA_QUOTED = re.compile(r"""(["'])(\\z\s*|\\[\s\S]|(?!\1)[^\\\n])*\1""")


def lua_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    i = 0
    if source.startswith("#"):
        i = source.find("\n")
        i = len(source) if i < 0 else i
        found.append(Comment(1, source[:i].strip(), source.startswith("#!")))
    while i < len(source):
        noted = source.startswith("--", i)
        line = source.count("\n", 0, i) + 1 if noted else 0
        if opened := LUA_LONG.match(source, i + 2 if noted else i):
            end = source.find(f"]{opened[1]}]", opened.end())
            end = len(source) if end < 0 else end
            if noted:
                for offset, part in enumerate(source[opened.end() : end].split("\n")):
                    if text := part.strip():
                        found.append(Comment(line + offset, text, rules.allows(text)))
            i = end + len(opened[0])
        elif noted:
            end = source.find("\n", i)
            end = len(source) if end < 0 else end
            text = source[i:end].strip()
            found.append(Comment(line, text, rules.allows(text)))
            i = end
        elif quoted := LUA_QUOTED.match(source, i):
            i = quoted.end()
        else:
            i += 1
    return found


def gitignore_comments(source: str, rules: Rules) -> list[Comment]:
    lines = enumerate(source.split("\n"), 1)
    return [Comment(n, text.strip(), rules.allows(text)) for n, text in lines if text.startswith("#")]


def toml_comments(source: str, rules: Rules) -> list[Comment]:
    return [
        Comment(source.count("\n", 0, found.start()) + 1, found[0].strip(), rules.allows(found[0]))
        for found in re.finditer(rf"{TOML_STRING.pattern}|#[^\n]*", source)
        if found[0].startswith("#")
    ]


def make_comments(source: str, rules: Rules) -> list[Comment]:
    """Comments in a makefile, whose recipe lines are shell."""
    found: list[Comment] = []
    for logical in re.finditer(r"(?:[^\n]*\\\n)*[^\n]*\n?", source):
        first_line, text = source.count("\n", 0, logical.start()) + 1, logical[0].rstrip("\n")
        if text.startswith("\t"):
            recipe = re.sub(r"^\t[@+\- \t]*", "", text)
            found += [c._replace(line=first_line + c.line - 1) for c in shell_comments(recipe, rules)]
        elif hash_at := re.search(r"(?<!\\)#", text):
            line = first_line + text.count("\n", 0, hash_at.start())
            found += block_pieces(line, text[hash_at.start() :], rules)
    return found


POWERSHELL_TOKEN = re.compile(
    r"""@'[ \t]*\r?\n[\s\S]*?\r?\n'@"""
    r"""|@"[ \t]*\r?\n[\s\S]*?\r?\n"@"""
    r"""|'(?:''|[^'])*+'"""
    r'''|"(?:`[\s\S]|\$\((?:'(?:''|[^'])*+'|"(?:`[\s\S]|[^`"])*+"|[^)])*+\)|[^`"])*+"'''
    r"""|(?P<block><#[\s\S]*?(?:#>|\Z))"""
    r"""|(?P<line>(?:^|(?<=[\s;|(){}]))#[^\n]*)""",
    re.MULTILINE,
)


def powershell_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    for match in POWERSHELL_TOKEN.finditer(source):
        if match["block"] is not None:
            first_line = source.count("\n", 0, match.start()) + 1
            for offset, part in enumerate(match["block"].split("\n")):
                body = re.sub(r"^\s*<#|#>\s*$", "", part).strip()
                if body:
                    found.append(Comment(first_line + offset, part.strip(), rules.allows(body)))
        elif match["line"] is not None:
            line = source.count("\n", 0, match.start()) + 1
            text = match["line"].strip()
            found.append(Comment(line, text, rules.allows(text) or (match.start() == 0 and text.startswith("#!"))))
    return found


def line_comments(source: str, rules: Rules, markers: tuple[str, ...]) -> list[Comment]:
    return [
        Comment(n, text, rules.allows(text) or (n == 1 and text.startswith("#!")))
        for n, text in enumerate((line.strip() for line in source.split("\n")), 1)
        if text.startswith(markers)
    ]


def language_of(path: str, source: str) -> str | None:
    name = PurePosixPath(path).name
    stem = re.sub(r"\.(template|example)$", "", name)
    suffix = stem.rpartition(".")[2].lower()
    language = LANGUAGES.get(suffix) if "." in stem else WHOLE_NAMES.get(suffix)
    if language and (stem == name or language in READABLE_AS_TEMPLATE):
        return language
    shebang = source.split("\n", 1)[0]
    if shebang.startswith("#!"):
        if re.search(r"\b(ba|z|da|k|mk|a)?sh\b", shebang):
            return "shell"
        if "python" in shebang:
            return "python"
        if re.search(r"\b(node|nodejs|deno|bun)\b", shebang):
            return "script"
    if re.match(r"#\s*shellcheck\s+shell=", shebang):
        return "shell"
    return None


def comments_in(language: str, source: str, rules: Rules, path: str = "") -> list[Comment]:
    scanners = {
        "python": python_comments,
        "shell": shell_comments,
        "yaml": yaml_comments,
        "markup": markup_comments,
        "gitignore": gitignore_comments,
        "apache": apache_comments,
        "toml": toml_comments,
        "make": make_comments,
        "astro": astro_comments,
        "nix": nix_comments,
        "lua": lua_comments,
        "powershell": powershell_comments,
    }
    if language in LINE_MARKERS:
        return line_comments(source, rules, LINE_MARKERS[language])
    if language in scanners:
        return scanners[language](source, rules)
    scanner = Scanner(source, rules, language, path.endswith((".tsx", ".jsx", ".js")))
    scanner.code(0)
    return scanner.found


def dotted(node: ast.expr) -> str:
    if isinstance(node, ast.Attribute):
        return f"{dotted(node.value)}.{node.attr}"
    return node.id if isinstance(node, ast.Name) else ""


def last_name(node: ast.expr) -> str:
    return dotted(node.func if isinstance(node, ast.Call) else node).rsplit(".", 1)[-1]


API_MAKERS = {"FastAPI", "APIRouter"}


def made_here(tree: ast.Module) -> set[str]:
    found: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Assign, ast.AnnAssign)) and isinstance(node.value, ast.Call):
            if last_name(node.value) in API_MAKERS:
                targets = node.targets if isinstance(node, ast.Assign) else [node.target]
                found |= {dotted(t) for t in targets}
        elif isinstance(node, ast.arg) and node.annotation and last_name(node.annotation) in API_MAKERS:
            found.add(node.arg)
    return found


def published_route(node: ast.AST, objects: set[str]) -> ast.Call | None:
    """The route decorator that puts this function in the API description."""
    for call in getattr(node, "decorator_list", []):
        if not (isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute)):
            continue
        keywords = {k.arg: k.value for k in call.keywords}
        path = call.args[0] if call.args else keywords.get("path")
        hidden = getattr(keywords.get("include_in_schema"), "value", True) is False
        if (
            call.func.attr in ROUTE_METHODS
            and dotted(call.func.value) in objects
            and isinstance(path, (ast.Constant, ast.JoinedStr))
            and (isinstance(path, ast.JoinedStr) or str(path.value)[:1] in ("", "/"))
            and not hidden
        ):
            return call
    return None


def uses_docstring_as_help(tree: ast.Module) -> bool:
    for call in ast.walk(tree):
        if not (isinstance(call, ast.Call) and last_name(call) in HELP_CALLS):
            continue
        for argument in [*call.args, *(k.value for k in call.keywords)]:
            first_line_only = {
                id(inner)
                for node in ast.walk(argument)
                if isinstance(node, ast.Subscript) and getattr(node.slice, "value", None) == 0
                for inner in ast.walk(node.value)
            }
            if any(
                isinstance(n, ast.Name) and n.id == "__doc__" and id(n) not in first_line_only
                for n in ast.walk(argument)
            ):
                return True
    return False


def docstrings_in(source: str, objects: set[str] | None = None) -> list[Docstring]:
    """Docstrings, and bare strings standing where a comment would."""
    tree = ast.parse(source)
    objects = made_here(tree) if objects is None else objects
    found: list[Docstring] = []

    def visit(node: ast.AST, name: str) -> None:
        model = node.name if isinstance(node, ast.ClassDef) else ""
        bare = 0
        for field in ("body", "orelse", "finalbody"):
            block = getattr(node, field, None)
            if not isinstance(block, list):
                continue
            for index, child in enumerate(block):
                value = child.value if isinstance(child, ast.Expr) else None
                if not (isinstance(value, ast.Constant) and isinstance(value.value, str)):
                    continue
                first = (
                    index == 0
                    and field == "body"
                    and isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef))
                )
                route = published_route(node, objects) if first else None
                exempt = first and (
                    (isinstance(node, ast.Module) and uses_docstring_as_help(tree))
                    or (route is not None and all(k.arg != "description" for k in route.keywords))
                )
                text = "\n".join(line.strip() for line in value.value.strip().split("\n"))
                bare += not first
                label = name if first else f"{name}#{bare}"
                found.append(
                    Docstring(child.lineno, child.end_lineno, label, text, exempt, model if first else "")
                )
        for child in ast.iter_child_nodes(node):
            own = getattr(child, "name", None)
            visit(child, f"{name}.{own}" if isinstance(own, str) else name)

    visit(tree, "")
    return found


def names_in(annotation: ast.AST | None) -> set[str]:
    found: set[str] = set()
    for node in ast.walk(annotation) if annotation else ():
        if isinstance(node, (ast.Name, ast.Attribute)) and dotted(node):
            found.add(dotted(node))
        elif isinstance(node, ast.Constant) and isinstance(node.value, str):
            found |= set(re.findall(r"[A-Za-z_][\w.]*", node.value))
    return found


class Api:
    """The routes and published models of one commit, each tied to the module that defines it."""

    def __init__(self, repo: Repo, rev: str) -> None:
        self.repo, self.rev = repo, rev
        self.trees: dict[str, ast.Module] = {}
        self.suffixes: dict[str, list[str]] = {}
        self.names: dict[str, tuple[set[str], dict[str, list]]] = {}
        self.models: set[tuple[str, str]] | None = None

    def tree(self, path: str) -> ast.Module:
        if path not in self.trees:
            try:
                self.trees[path] = ast.parse(self.repo.read(self.rev, path))
            except (SyntaxError, ValueError):
                self.trees[path] = ast.Module([], [])
        return self.trees[path]

    def module(self, importer: str, module: str, level: int) -> str | None:
        parts = module.split(".") if module else []
        if level:
            parts = [*importer.split("/")[:-level], *parts]
        stem = "/".join(parts)
        found = self.by_suffix().get(stem, [])
        if level:
            found = [p for p in found if p in (f"{stem}.py", f"{stem}/__init__.py")]
        return max(found, key=lambda p: len(os.path.commonprefix([p, importer])), default=None)

    def by_suffix(self) -> dict[str, list[str]]:
        """Python files by every dotted-module spelling that can name them."""
        if not self.suffixes:
            for path in self.repo.files(self.rev):
                if path.endswith(".py"):
                    parts = path.removesuffix(".py").removesuffix("/__init__").split("/")
                    for start in range(len(parts)):
                        self.suffixes.setdefault("/".join(parts[start:]), []).append(path)
        return self.suffixes

    def lookup(self, path: str, name: str, seen: frozenset = frozenset()) -> tuple[str, ast.AST] | None:
        """The class or FastAPI object a name means in a module, following imports."""
        if (path, name) in seen:
            return None
        seen |= {(path, name)}
        head, _, rest = name.partition(".")
        made, bound = self.bindings(path)
        if not rest and head in made:
            return path, self.tree(path)
        for node, alias in bound.get(head, []):
            if isinstance(node, ast.ClassDef):
                if not rest:
                    return path, node
            elif isinstance(node, ast.ImportFrom):
                dot = "." if node.module else ""
                inner = self.module(path, f"{node.module or ''}{dot}{alias.name}", node.level)
                if inner and rest:
                    return self.lookup(inner, rest, seen)
                target = self.module(path, node.module or "", node.level)
                wanted = f"{alias.name}.{rest}" if rest else alias.name
                return self.lookup(target, wanted, seen) if target else None
            else:
                local = alias.asname or alias.name
                if name.startswith(f"{local}.") and (target := self.module(path, alias.name, 0)):
                    return self.lookup(target, name[len(local) + 1 :], seen)
        return None

    def bindings(self, path: str) -> tuple[set[str], dict[str, list]]:
        """The app objects a module makes, and what its classes and imports bind."""
        if path not in self.names:
            tree = self.tree(path)
            bound: dict[str, list] = {}
            for node in ast.walk(tree):
                if isinstance(node, ast.ClassDef):
                    bound.setdefault(node.name, []).append((node, None))
                elif isinstance(node, (ast.Import, ast.ImportFrom)):
                    for alias in node.names:
                        head = alias.asname or alias.name.split(".")[0]
                        bound.setdefault(head, []).append((node, alias))
            self.names[path] = made_here(tree), bound
        return self.names[path]

    def objects(self, path: str) -> set[str]:
        """Names in a module that hold a FastAPI app or router, imported ones included."""
        made, bound = self.bindings(path)
        found = set(made)
        for local, entries in bound.items():
            if any(isinstance(node, ast.ImportFrom) for node, _ in entries):
                resolved = self.lookup(path, local)
                if resolved and isinstance(resolved[1], ast.Module):
                    found.add(local)
        return found

    def is_model(self, path: str, node: ast.ClassDef, seen: frozenset = frozenset()) -> bool:
        if any(last_name(d) == "dataclass" for d in node.decorator_list):
            return True
        for base in node.bases:
            if last_name(base) == "BaseModel":
                return True
            found = self.lookup(path, dotted(base))
            if found and isinstance(found[1], ast.ClassDef) and found not in seen:
                if self.is_model(*found, seen | {found}):
                    return True
        return False

    def fields(self, path: str, node: ast.ClassDef, seen: frozenset) -> list[tuple[str, str]]:
        found = [
            (path, name)
            for statement in node.body
            if isinstance(statement, ast.AnnAssign)
            for name in names_in(statement.annotation)
        ]
        for base in node.bases:
            parent = self.lookup(path, dotted(base))
            if parent and isinstance(parent[1], ast.ClassDef) and parent not in seen:
                found += self.fields(*parent, seen | {parent})
        return found

    def published(self) -> set[tuple[str, str]]:
        """Models a route takes or returns, and the models their fields name."""
        if self.models is not None:
            return self.models
        pending: list[tuple[str, str]] = []
        paths = self.repo.grep_files(self.rev, "FastAPI|APIRouter", "*.py")
        self.repo.load([self.repo.files(self.rev)[p] for p in paths])
        for path in paths:
            objects = self.objects(path)
            for node in ast.walk(self.tree(path)):
                if not (route := published_route(node, objects)):
                    continue
                arguments = node.args
                names = names_in(node.returns)
                for argument in (*arguments.posonlyargs, *arguments.args, *arguments.kwonlyargs):
                    names |= names_in(argument.annotation)
                for keyword in route.keywords:
                    if keyword.arg in ("response_model", "responses"):
                        names |= names_in(keyword.value)
                pending += [(path, name) for name in names]
        self.models = set()
        while pending:
            found = self.lookup(*pending.pop())
            if not (found and isinstance(found[1], ast.ClassDef) and self.is_model(*found)):
                continue
            where = found[0], found[1].name
            if where not in self.models:
                self.models.add(where)
                pending += self.fields(*found, frozenset({found}))
        return self.models


class Repo:
    def __init__(self, root: str) -> None:
        self.root = root
        self.trees: dict[str, dict[str, str]] = {}
        self.blobs: dict[str, bytes] = {}

    def run(self, *args: str, data: bytes | None = None, ok: tuple[int, ...] = (0,)) -> bytes:
        done = subprocess.run(
            ["git", "-C", self.root, "-c", "core.quotepath=off", *args],
            input=data,
            capture_output=True,
            check=False,
        )
        if done.returncode not in ok:
            raise subprocess.CalledProcessError(done.returncode, done.args, stderr=done.stderr)
        return done.stdout

    def git(self, *args: str) -> str:
        return self.run(*args).decode("utf-8", "replace")

    def files(self, rev: str) -> dict[str, str]:
        """Path to blob id for every regular file in the commit."""
        if rev not in self.trees:
            records = self.git("ls-tree", "-r", "-z", "--full-tree", rev).split("\0")[:-1]
            split = (record.split("\t", 1) for record in records)
            self.trees[rev] = {p: meta.split()[2] for meta, p in split if meta.startswith("100")}
        return self.trees[rev]

    def load(self, ids: list[str]) -> None:
        wanted = sorted(set(ids) - self.blobs.keys())
        if not wanted:
            return
        out = self.run("cat-file", "--batch", data="".join(f"{i}\n" for i in wanted).encode())
        at = 0
        for blob in wanted:
            newline = out.index(b"\n", at)
            size = int(out[at:newline].split()[-1])
            self.blobs[blob] = out[newline + 1 : newline + 1 + size]
            at = newline + size + 2

    def data(self, rev: str, path: str) -> bytes:
        blob = self.files(rev)[path]
        self.load([blob])
        return self.blobs[blob]

    def read(self, rev: str, path: str) -> str:
        return self.data(rev, path).decode("utf-8", "replace")

    def grep_files(self, rev: str, pattern: str, pathspec: str) -> list[str]:
        out = self.run("grep", "-z", "-lIE", pattern, rev, "--", pathspec, ok=(0, 1))
        return [name.split(":", 1)[1] for name in out.decode("utf-8", "replace").split("\0") if name]

    def changed_paths(self, old: str, new: str) -> list[str]:
        return self.git("diff", "--name-only", "--no-renames", "-z", old, new).split("\0")[:-1]


PIN_BY_KEY = re.compile(r"""["']([^"'\n]+)["']\s*:\s*["']([0-9a-f]{64})["']""")
PIN_BY_PAIR = re.compile(
    r"""["'](\w*?)_?path["']\s*:\s*["']([^"'\n]+)["']\s*,\s*["']\1_?sha256["']\s*:\s*["']([0-9a-f]{64})["']"""
)
PIN_BY_SUM = re.compile(r"^([0-9a-f]{64}) [ *](\S+)$", re.MULTILINE)


class Skips:
    def __init__(self, repo: Repo, rules: Rules, base: str) -> None:
        self.repo, self.rules, self.base = repo, rules, base
        self.at_base = repo.files(base)
        fingerprints = rules.data.get("fenced_fingerprints")
        self.fenced = set()
        if fingerprints in self.at_base:
            for line in repo.read(base, fingerprints).split("\n"):
                if line.strip() and not line.startswith("#"):
                    self.fenced.add(line.split(None, 1)[1].strip())
        self.pins: set[tuple[str, str]] | None = None

    def recorded_pins(self) -> set[tuple[str, str]]:
        """Each path and digest that a dated run records together."""
        if self.pins is None:
            folder = self.rules.data.get("evidence_folder")
            found = self.repo.grep_files(self.base, "[0-9a-f]{64}", folder) if folder else []
            self.repo.load([self.at_base[p] for p in found])
            self.pins = set()
            for path in found:
                text = self.repo.read(self.base, path)
                self.pins.update((m[1], m[2]) for m in PIN_BY_KEY.finditer(text))
                self.pins.update((m[2], m[3]) for m in PIN_BY_PAIR.finditer(text))
                self.pins.update((m[2], m[1]) for m in PIN_BY_SUM.finditer(text))
        return self.pins

    def pinned(self, path: str) -> bool:
        digest = hashlib.sha256(self.repo.data(self.base, path)).hexdigest()
        if self.rules.data.get("pins_under_other_names", {}).get(path) == digest:
            return True
        return any(
            found == digest and (path == named or path.endswith(f"/{named}"))
            for named, found in self.recorded_pins()
        )

    def __call__(self, path: str) -> bool:
        data = self.rules.data
        if path in data.get("first_party", []):
            return False
        prefixes = tuple(data.get("skip_prefixes", []) + data.get("copied_code", []))
        if path.startswith(prefixes) or path in self.fenced:
            return True
        if path not in self.at_base:
            return False
        if path in data.get("applied_migrations", []):
            return True
        return self.pinned(path)


class Side(NamedTuple):
    comments: list[Comment]
    docstrings: list[Docstring]
    problem: str = ""
    lines: tuple[str, ...] = ()


def read_side(repo: Repo, rules: Rules, rev: str, path: str, api: Api) -> Side:
    if path not in repo.files(rev):
        return Side([], [])
    source = repo.read(rev, path)
    language = language_of(path, source)
    if not language:
        return Side([], [])
    try:
        docstrings = []
        if language == "python":
            objects = api.objects(path) if "import" in source else None
            docstrings = docstrings_in(source, objects)
        comments = comments_in(language, source, rules, path)
        return Side(comments, docstrings, lines=tuple(source.split("\n")))
    except (SyntaxError, ValueError, tokenize.TokenError) as err:
        return Side([], [], f"cannot be parsed, so its comments are unknown ({type(err).__name__})")


class Judge:
    """What a change holds that is judged: refused comments and long docstrings."""

    def __init__(self, repo: Repo, rules: Rules, skipped: Skips, head: str) -> None:
        self.repo, self.rules, self.skipped, self.head = repo, rules, skipped, head
        self.apis: dict[str, Api] = {}

    def api(self, rev: str) -> Api:
        if rev not in self.apis:
            self.apis[rev] = Api(self.repo, rev)
        return self.apis[rev]

    def side(self, rev: str, path: str) -> Side:
        return read_side(self.repo, self.rules, rev, path, self.api(rev))

    def long(self, path: str, side: Side) -> list[Docstring]:
        found = [d for d in side.docstrings if d.lines > MAX_DOCSTRING_LINES and not d.exempt]
        if any(d.model for d in found):
            published = self.api(self.head).published()
            found = [d for d in found if (path, d.model) not in published]
        return found

    def sides(self, old: str, new: str, paths: list[str]) -> dict[str, tuple[Side, Side]]:
        self.repo.load(
            [self.repo.files(rev)[p] for rev in (old, new) for p in paths if p in self.repo.files(rev)]
        )
        return {path: (self.side(old, path), self.side(new, path)) for path in paths}


Held = dict[str, Counter[tuple[str, str]]]


def refused(judge: Judge, path: str, side: Side) -> Counter[tuple[str, str]]:
    found = Counter(("comment", c.text) for c in side.comments if not c.allowed)
    found.update(("docstring", d.text) for d in judge.long(path, side))
    return found


def held_by_path(judge: Judge, sides: dict[str, tuple[Side, Side]]) -> tuple[Held, Held]:
    """What each side of a change holds: refused comments and new long docstrings."""
    before: Held = {}
    after: Held = {}
    for path, (old, new) in sides.items():
        if judge.skipped(path):
            removed = refused(judge, path, old) - refused(judge, path, new)
            before[path], after[path] = Counter() if new.problem else removed, Counter()
            continue
        names_old = {d.name for d in old.docstrings if "#" not in d.name}
        names_new = {d.name for d in new.docstrings if "#" not in d.name}
        before[path] = Counter(("comment", c.text) for c in old.comments if not c.allowed)
        before[path].update(("docstring", d.text) for d in judge.long(path, old) if d.name not in names_new)
        after[path] = Counter(("comment", c.text) for c in new.comments if not c.allowed)
        after[path].update(("docstring", d.text) for d in judge.long(path, new) if d.name not in names_old)
    return before, after


def work_commits(repo: Repo, base: str, head: str) -> set[str]:
    """Identities of a branch's own commits, which a rebase, merge or amend keeps."""
    out = repo.git("log", "--format=%ae%x09%at", f"{base}..{head}")
    return {hashlib.sha256(line.encode()).hexdigest()[:16] for line in out.splitlines()}


def snapshot_key(kind: str, text: str) -> str:
    return hashlib.sha256(f"{kind}\0{text}".encode()).hexdigest()[:16]


def beyond(before: Held, after: Held, waiting: list, commits: set[str]) -> Counter[tuple[str, str]]:
    """What the change adds over its merge base and over its own recorded work."""
    recorded = [work["holds"] for work in waiting if commits & set(work["commits"])]
    held: Counter[tuple[str, str]] = Counter()
    excused: Counter[tuple[str, str]] = Counter()
    for path, counts in after.items():
        held += counts
    for path, counts in before.items():
        for item in counts.keys() | after[path].keys():
            key = snapshot_key(*item)
            excused[item] += max([counts[item], *(holds.get(path, {}).get(key, 0) for holds in recorded)])
    return held - excused


def snapshot(repo: Repo, rules: Rules, base: str, heads: list[str]) -> list[dict]:
    """What each waiting head holds beyond the base branch, and the commits that made it."""
    works = []
    for head in heads:
        merge_base = repo.git("merge-base", base, head).strip()
        judge = Judge(repo, rules, Skips(repo, rules, base), head)
        before, after = held_by_path(
            judge, judge.sides(merge_base, head, repo.changed_paths(merge_base, head))
        )
        holds: dict[str, dict[str, int]] = {}
        for path, counts in after.items():
            for item, count in counts.items():
                if count > before[path][item]:
                    holds.setdefault(path, {})[snapshot_key(*item)] = count
        work = {"commits": sorted(work_commits(repo, merge_base, head)), "holds": holds}
        if holds and work not in works:
            works.append(work)
    return sorted(works, key=lambda work: work["commits"])


def kept_lines(old: Side, new: Side, was: list[int], now: list[int]) -> set[int]:
    """Lines of `now` that are occurrences the file already held at `was`."""
    matcher = SequenceMatcher(None, old.lines, new.lines, autojunk=False)
    moved = {a + i + 1: b + i + 1 for a, b, size in matcher.get_matching_blocks() for i in range(size)}
    kept = {moved[line] for line in was if moved.get(line) in now}
    for line in (line for line in was if moved.get(line) not in kept):
        text = old.lines[line - 1]
        free = [n for n in now if n not in kept]
        if free:
            kept.add(
                max(
                    free,
                    key=lambda n: (SequenceMatcher(None, text, new.lines[n - 1]).ratio(), -abs(n - line)),
                )
            )
    return kept


def load_rules(repo: Repo, rev: str) -> Rules:
    if RULES not in repo.files(rev):
        raise ValueError(f"{rev} holds no {RULES}")
    return Rules(json.loads(repo.read(rev, RULES)))


def check_change(repo: Repo, base: str, head: str, rules: Rules | None = None) -> list[str]:
    if rules is None:
        if RULES not in repo.files(base):
            print(f"{RULES} is not on the base branch yet; nothing is judged", file=sys.stderr)
            return []
        rules = load_rules(repo, base)
    judge = Judge(repo, rules, Skips(repo, rules, base), head)
    merge_base = repo.git("merge-base", base, head).strip()
    change = judge.sides(merge_base, head, repo.changed_paths(merge_base, head))
    record = rules.data.get("waiting_snapshot")
    waiting = json.loads(repo.read(base, record)) if record in repo.files(base) else []
    new = beyond(*held_by_path(judge, change), waiting, work_commits(repo, merge_base, head))

    def occurrences(path: str, side: Side) -> dict[tuple[str, str], list[int]]:
        found: dict[tuple[str, str], list[int]] = {}
        for comment in side.comments:
            if not comment.allowed:
                found.setdefault(("comment", comment.text), []).append(comment.line)
        for docstring in judge.long(path, side):
            found.setdefault(("docstring", docstring.text), []).append(docstring.line)
        return found

    standing: dict[tuple[str, str], list[tuple[bool, str, int]]] = {}
    lengths: dict[tuple[str, int], int] = {}
    found = []
    for path, (old, side) in change.items():
        if judge.skipped(path):
            continue
        if side.problem:
            found.append((path, 1, side.problem))
        was = occurrences(path, old)
        for item, lines in occurrences(path, side).items():
            kept = kept_lines(old, side, was.get(item, []), lines) if item in new else set()
            standing.setdefault(item, []).extend((line in kept, path, line) for line in lines)
        lengths.update({(path, d.line): d.lines for d in side.docstrings})
    for item, count in new.items():
        for _, path, line in sorted(standing[item])[:count]:
            message = f"new comment. {ADVICE}"
            if item[0] == "docstring":
                message = (
                    f"new docstring of {lengths[path, line]} lines;"
                    f" keep it to {MAX_DOCSTRING_LINES}. {ADVICE}"
                )
            found.append((path, line, message))
    return [f"{path}:{line}: {message}" for path, line, message in sorted(found)]


def list_folder(repo: Repo, rules: Rules, rev: str, folder: str) -> list[str]:
    prefix = "" if folder in (".", "") else folder.rstrip("/")
    files = repo.files(rev)
    skipped = Skips(repo, rules, rev)
    judge = Judge(repo, rules, skipped, rev)
    paths = [p for p in files if not prefix or p == prefix or p.startswith(f"{prefix}/")]
    repo.load([files[p] for p in paths])
    found = []
    for path in paths:
        if skipped(path):
            continue
        side = judge.side(rev, path)
        if side.problem:
            found.append(f"{path}:1: {side.problem}")
        found += [f"{path}:{c.line}: {c.text}" for c in side.comments if not c.allowed]
        found += [f"{path}:{d.line}: docstring of {d.lines} lines" for d in judge.long(path, side)]
    return found


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--root", default=".")
    parser.add_argument("--base")
    parser.add_argument("--head", default="HEAD")
    parser.add_argument("--folder")
    parser.add_argument("--snapshot", nargs="+", metavar="REV")
    args = parser.parse_args(argv)
    if (args.base is None) == (args.folder is None) or (args.snapshot and args.folder):
        parser.error("give either --base, with or without --snapshot, or --folder")
    if "" in (args.base, args.head):
        parser.error("--base and --head cannot be empty")
    repo = Repo(args.root)
    if args.folder is not None:
        rules = Rules({})
        if RULES in repo.files(args.head):
            rules = load_rules(repo, args.head)
        else:
            print(f"{args.head} holds no {RULES}; no file is skipped", file=sys.stderr)
        found = list_folder(repo, rules, args.head, args.folder)
        print(*found, f"{len(found)} left in {args.folder}", sep="\n")
        return 0
    if args.snapshot:
        try:
            record = snapshot(repo, load_rules(repo, args.head), args.base, args.snapshot)
        except ValueError as err:
            parser.error(str(err))
        print(json.dumps(record, indent=1))
        return 0
    found = check_change(repo, args.base, args.head)
    for finding in found:
        print(finding)
    if found:
        print(f"new-comment check failed: {len(found)} finding(s)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
