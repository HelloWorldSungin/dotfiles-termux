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
from bisect import bisect_left, bisect_right
from collections import Counter
from collections.abc import Iterator
from difflib import SequenceMatcher
from itertools import dropwhile, takewhile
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

IGNORED_CODES = r"\s*\[\s*([\w\-]+(\s*,\s*[\w\-]+)*\s*,?\s*)?\]"
DIRECTIVES = (
    r"noqa(: ?[A-Z]+\d+([, ]+[A-Z]+\d+)*)?",
    r"(ruff|flake8): ?noqa(: ?[A-Z]+\d+([, ]+[A-Z]+\d+)*)?",
    rf"type:\s*ignore({IGNORED_CODES})?",
    rf"pyright:\s*(ignore({IGNORED_CODES})?|basic|strict|\w+=\w+)",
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
)
REFERENCE = (
    r"(https?://\S+|([\w.\-]+/[\w.\-]+)?#\d+|GH-\d+|issue #?\d+|ADR[ \-]?\d+"
    r"|\S*(adr|decisions)/\S+\.md)"
)
TRIPLE_SLASH_TAG = re.compile(
    r"""<(reference|amd-module|amd-dependency)((?:\s+[\w\-]+\s*=\s*(?:"[^"<>]+"|'[^'<>]+'))+)\s*/>"""
)
TRIPLE_SLASH_ATTRIBUTE = re.compile(r"""([\w\-]+)\s*=\s*(?:"([^"]+)"|'([^']+)')""")
TRIPLE_SLASH_VALUES = {
    "path": re.compile(r"\S+|[^\s/]*/.*|.*\.\w+"),
    "types": re.compile(r"\S+"),
    "lib": re.compile(r"\S+"),
    "name": re.compile(r"\S+"),
    "no-default-lib": re.compile("true"),
    "preserve": re.compile("true"),
    "resolution-mode": re.compile("import|require"),
}
TRIPLE_SLASH_SHAPES = {
    "reference": (
        ({"path"}, {"preserve"}),
        ({"types"}, {"preserve", "resolution-mode"}),
        ({"lib"}, {"preserve"}),
        ({"no-default-lib"}, set()),
    ),
    "amd-module": (({"name"}, set()),),
    "amd-dependency": (({"path"}, {"name"}),),
}
COPYRIGHT_YEARS = r"\d{4}(?:[-, ]+(?:\d{4}|present))*,?"
COPYRIGHT_NAME = r"(?:(?=[a-z_.\-&'(),]*[^\Wa-z_])[\w.\-&'(),]+|<[^<>\s]+>)"
COPYRIGHT_JOINER = r"(?:of|and|the|for|in|by|at|de|van|von|der|la|le|&)"
COPYRIGHT_NAMES = rf"{COPYRIGHT_NAME}(?: (?:{COPYRIGHT_NAME}|{COPYRIGHT_JOINER})){{0,8}}"
COPYRIGHT_OTHERS = (
    r"(?:,? (?:(?:and|and/or|&) (?:(?:its|the|all|other) )*(?:project )?"
    r"(?:others|affiliates|authors|contributors|developers|maintainers)|(?:project )?(?:authors|contributors)))"
)
COPYRIGHT_HOLDER = (
    r"(?:(?i:the original author(?:\(s\)|s| or authors))"
    rf"|[a-z][\w.\-&']*(?: <[^<>\s]+>|,? (?:Inc|LLC|Ltd|GmbH|Corp|Co)\.?{COPYRIGHT_OTHERS}?)?"
    rf"|{COPYRIGHT_NAMES}{COPYRIGHT_OTHERS}?[.,]?"
    rf"|(?:by the|by|the) (?:{COPYRIGHT_NAME}{COPYRIGHT_OTHERS}"
    rf"|(?=(?:[A-Z][\w.&]* ){{0,2}}[\w.]*[^\Wa-z_]\w*[a-z]){COPYRIGHT_NAMES}{COPYRIGHT_OTHERS}?)[.,]?)"
)
LICENCE_LINE = re.compile(
    r"(?i:SPDX-License-Identifier: ?[\w.\-+()]+( (AND|OR|WITH) [\w.\-+()]+)*)"
    r"|(?i:SPDX-(?:File|Snippet)CopyrightText: ?(?:Copyright )?(?:\(c\) |© )?|Copyright(?: \(c\)| ©)? )"
    rf"{COPYRIGHT_YEARS}(?: {COPYRIGHT_HOLDER})?\.?(?i: All rights reserved\.)?"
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
    column: int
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


def fits(pairs: list[tuple[str, str]], shapes: tuple, values: dict[str, re.Pattern]) -> bool:
    """Whether the names, each given once, make up one of the shapes, and each value is one its name takes."""
    given = {name for name, _ in pairs}
    return (
        len(given) == len(pairs)
        and any(needed <= given <= needed | optional for needed, optional in shapes)
        and all(values[name].fullmatch(value) for name, value in pairs)
    )


def is_typescript_directive(tag: str) -> bool:
    """Whether a triple-slash tag names one thing TypeScript reads, with only the attributes that go with it."""
    parts = TRIPLE_SLASH_TAG.fullmatch(tag)
    if not parts:
        return False
    pairs = [(name.lower(), one or other) for name, one, other in TRIPLE_SLASH_ATTRIBUTE.findall(parts[2])]
    return fits(pairs, TRIPLE_SLASH_SHAPES[parts[1]], TRIPLE_SLASH_VALUES)


class Rules:
    def __init__(self, data: dict) -> None:
        self.data = data
        alternatives = [*DIRECTIVES, *data.get("directives", [])]
        self.directive = re.compile("|".join(f"(?:{d})" for d in alternatives))
        self.reference = re.compile(rf"{REFERENCE}([,; ]+{REFERENCE})*\.?", re.I)

    def allows(self, raw: str) -> bool:
        stripped = raw.strip()
        body = MARKER.sub("", stripped).strip()
        if stripped.startswith("///") and is_typescript_directive(body):
            return True
        words = " ".join(body.split())
        if self.reference.fullmatch(body) or LICENCE_LINE.fullmatch(words):
            return True
        if len(words) > 3 and words in LICENCE_TEXT:
            return True
        parts = re.split(r"\s+(?:#|//)\s*", body)
        return all(self.directive.fullmatch(part.strip()) for part in parts)


def newlines_in(source: str) -> list[int]:
    return [m.start() for m in re.finditer("\n", source)]


def unix_lines(source: str) -> str:
    """The source without Windows line ends, when all its lines have them; a lone carriage return is text."""
    lines = source.split("\n")
    if len(lines) == 1 or not all(line.endswith("\r") for line in lines[:-1]):
        return source
    return "\n".join(line.removesuffix("\r") for line in lines)


def place(newlines: list[int], position: int) -> tuple[int, int]:
    """The line of a position, and how many characters stand before it there."""
    before = bisect_left(newlines, position)
    return before + 1, position - (newlines[before - 1] + 1 if before else 0)


def moved(comments: list[Comment], line: int, first: int, rest: int = 0) -> list[Comment]:
    """The comments of a text taken out of another, whose first line and other lines start at these columns."""
    return [
        c._replace(line=line + c.line - 1, column=c.column + (first if c.line == 1 else rest)) for c in comments
    ]


def at_origin(
    comments: list[Comment], text: str, shifts: list[tuple[int, int]], newlines: list[int]
) -> list[Comment]:
    """The comments of a text at their places in its source, given how far ahead of it the source is from where."""
    found, line_ends = [], [-1, *newlines_in(text)]
    for c in comments:
        position = line_ends[c.line - 1] + 1 + c.column
        _, ahead = shifts[bisect_right(shifts, (position, sys.maxsize)) - 1]
        line, column = place(newlines, position + ahead)
        found.append(c._replace(line=line, column=column))
    return found


def text_lines(raw: str, line: int = 1, column: int = 0) -> Iterator[tuple[int, int, str]]:
    """The line, column and text of each line that is not blank, for text starting at this line and column."""
    for number, part in enumerate(raw.split("\n"), line):
        if text := part.strip():
            yield number, column + len(part) - len(part.lstrip()), text
        column = 0


def block_pieces(line: int, column: int, raw: str, rules: Rules) -> list[Comment]:
    return [
        Comment(n, at, text, rules.allows(text)) for n, at, text in text_lines(raw, line, column) if text.strip("/* ")
    ]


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
            found.append(Comment(*token.start, text, allowed))
    metadata = script_metadata_lines(found)
    return [c._replace(allowed=True) if c.line in metadata else c for c in found]


HEREDOC = re.compile(
    r"""<<-?(?:[ \t]|\\\n)*((?:\$'(?:\\.|[^'\\\n])*'|'[^'\n]*'|"(?:\\[\s\S]|[^"\\\n])*"|\\[\s\S]|[^ \t\n;|&()<>"'\\])+)"""
)
DELIMITER_QUOTES = re.compile(r"""\$'((?:\\.|[^'\\])*)'|'([^']*)'|\$?"((?:\\.|[^"\\])*)"|\\(.)""")
ANSI_ESCAPE = re.compile(
    rb"\\(?:x(\{[\da-fA-F]*\}?|[\da-fA-F]{1,2})|([0-7]{1,3})|u([\da-fA-F]{1,4})|U([\da-fA-F]{1,8})|c(\\\\|.)|(.))",
    re.DOTALL,
)
ANSI_CONTROLS = {name.encode(): code.encode() for name, code in zip("abeEfnrtv", "\a\b\x1b\x1b\f\n\r\t\v")}
INTERPRETER = re.compile(r"(python3?(\.\d+)?|bash|sh|zsh|ksh|psql)$")
WRAPPERS = {"sudo", "env", "exec", "time", "timeout", "nohup", "command"}
REMOTE = {"ssh", "pct", "docker", "kubectl"}
RUNS_OTHER = {"python": re.compile(r"-[A-Za-z]*[cm]"), "shell": re.compile(r"-[A-Za-z]*c[A-Za-z]*")}
READS_STDIN = {"python": re.compile("-"), "shell": re.compile(r"-[A-Za-z]*s[A-Za-z]*")}
SHELL_OPTIONS = re.compile(r"[-+][A-Za-z]+")


def shell_words(command: str) -> list[str]:
    for text in (command, re.sub(r"[\"'\\]", " ", command)):
        lexer = shlex.shlex(text, posix=True, punctuation_chars=True)
        lexer.whitespace, lexer.whitespace_split, lexer.commenters = " \t\n", True, ""
        try:
            return list(lexer)
        except ValueError:
            continue
    return []


def written_language(words: list[str]) -> str | None:
    targets = [after for word, after in zip(words, words[1:]) if word in (">", ">>")]
    if words and PurePosixPath(words[0]).name == "tee":
        targets += [w for w in words[1:] if not w.startswith(("-", "<", ">"))]
    for target in targets:
        if language := LANGUAGES.get(PurePosixPath(target).suffix[1:].lower()):
            return language
    return None


def runs_command_string(arguments: list[str], n: int) -> bool:
    """Whether -c is among Bash's options from the nth word on, where each o or O takes a word of its own."""
    while n < len(arguments) and SHELL_OPTIONS.fullmatch(arguments[n]):
        if RUNS_OTHER["shell"].fullmatch(arguments[n]):
            return True
        n += 1 + arguments[n].lower().count("o")
    return False


def is_wrapper(word: str) -> bool:
    return PurePosixPath(word).name in WRAPPERS or re.match(r"[A-Za-z_]\w*=|-|\d", word) is not None


def run_language(words: list[str], onward: bool = False) -> str | None:
    words = list(dropwhile(is_wrapper, words))
    if not words:
        return None
    name, arguments = PurePosixPath(words[0]).name, words[1:]
    arguments = arguments[: next((i for i, w in enumerate(arguments) if w[:1] in "<>"), len(arguments))]
    if name in REMOTE:
        if name != "ssh":
            remote = arguments[arguments.index("--") + 1 :] if "--" in arguments else None
        else:
            while arguments and arguments[0].startswith("-"):
                arguments = arguments[2 if re.fullmatch(r"-[bcDEeFIiJLlmOopQRSWw]", arguments[0]) else 1 :]
            remote = arguments[1:]
        if not remote:
            return None if remote is None else "shell"
        return RemoteScript(" ".join(remote), onward).stdin_language()
    if not INTERPRETER.match(name):
        return None
    if name == "psql":
        return "sql"
    language = "python" if name.startswith("python") else "shell"
    for n, argument in enumerate(arguments):
        if RUNS_OTHER[language].fullmatch(argument):
            return None
        if READS_STDIN[language].fullmatch(argument):
            return None if name == "bash" and runs_command_string(arguments, n) else language
        if LANGUAGES.get(PurePosixPath(argument).suffix[1:]) == language:
            return None
    return language


def ansi_text(quoted: str) -> str:
    """The text $'...' stands for in bash."""

    def decoded(escape: re.Match) -> bytes:
        byte, octal, short, long, control, other = escape.groups()
        if short or long:
            return chr(min(int(short or long, 16), sys.maxunicode)).encode("utf-8", "surrogatepass")
        if control:
            return b"\x7f" if control == b"?" else bytes([control[0] & 31])
        if other:
            return ANSI_CONTROLS.get(other, other if other in b"\\'\"?" else b"\\" + other)
        return bytes([(int(byte.strip(b"{}") or b"0", 16) if byte else int(octal, 8)) & 255])

    return ANSI_ESCAPE.sub(decoded, quoted.encode()).partition(b"\0")[0].decode("utf-8", "replace")


def heredoc_delimiter(raw: str) -> str:
    """The delimiter as the shell compares it, once its quotes and escapes are gone."""

    def unquoted(part: re.Match) -> str:
        ansi, single, double, escaped = part.groups()
        if escaped:
            return escaped
        text = ansi_text(ansi) if ansi else single or re.sub(r'\\([$`"\\])', r"\1", double or "")
        return re.sub(r"[\x01\x7f]", "\x01\\g<0>", text)

    return DELIMITER_QUOTES.sub(unquoted, raw.replace("\\\n", ""))


PLAIN_LINE = re.compile(r"[^\n]*")
JOINED_LINE = re.compile(r"[^\\\n]*(?:\\[\s\S][^\\\n]*)*\\?")


class HeredocBody(NamedTuple):
    """A heredoc's text as the shell reads it, its shifts from the source, its last line's end and what follows."""

    text: str
    shifts: list[tuple[int, int]]
    end: int
    after: int


def is_discarded_heredoc(words: list[str]) -> bool:
    return bool(words) and words[0] == ":" and not any(w in (">", ">>") for w in words[1:])


def heredoc_comments(body: str, language: str, rules: Rules) -> list[Comment]:
    try:
        return comments_in(language, body, rules)
    except (SyntaxError, ValueError, tokenize.TokenError):
        return [Comment(n, at, text, rules.allows(text)) for n, at, text in text_lines(body) if text.startswith("#")]


EXPANSION = r"\$\(\(?|\$\{"
SHELL_OPENERS = {
    "commands": re.compile(rf'{EXPANSION}|"|[<>]\(|\(\(?'),
    "braced": re.compile(rf'{EXPANSION}|"'),
    "quoted": re.compile(EXPANSION),
    "arithmetic": re.compile(EXPANSION),
}
SHELL_KINDS = {'"': "quoted", "${": "braced", "((": "arithmetic", "$((": "arithmetic"}
SHELL_CLOSERS = {"": "", '"': '"', "${": "}", "((": "))", "$((": "))"}
SHELL_LITERAL = re.compile(r"'[^']*'?|\$'(?:\\[\s\S]|[^'\\])*'?")
SHELL_WORD = re.compile(r"""[^ \t\n\\$'"`();&|<>#](?:\\\n|[^ \t\n\\$'"`();&|<>])*""")
SHELL_REDIRECT = re.compile(r"<<<|[<>]&|&>|>\|")
BACKTICKS = re.compile(r"`((?:\\[\s\S]|[^`\\])*)`?")
CASE_SUBJECT = re.compile(r"(?:[ \t]|\\\n)+(?:[^ \t\n|)\\]|\\[^\n])")
FUNCTION_PARENS = re.compile(r"(?<!=)\([ \t]*\)")
QUOTED_WORD_OP = re.compile(r"(?:[A-Za-z_]\w*|\d+|[*@#?$!-]):?[-=?+]")
WORD_GOES_ON = {"'", '"', "$", "`", "\\"}
KEYWORDS = {"{", "!", "if", "while", "until", "do", "then", "else", "elif", "time", "coproc"}
COMPOUND_ENDS = {"}", "fi", "done", "esac"}
COMMAND_STARTS = {"\n", ";", "&", "|", ")", "]]"} | KEYWORDS | COMPOUND_ENDS
BEFORE_A_NAME = {"for", "select", "function"}


class Nest:
    """One quote, expansion or list of commands that is still open."""

    def __init__(self, opener: str, start: int, found: int, follows: str = "\n") -> None:
        self.opener, self.start, self.found, self.follows = opener, start, found, follows
        self.quoted = self.literal = self.in_word = self.condition = False
        self.kind = SHELL_KINDS.get(opener, "commands")
        self.closer = SHELL_CLOSERS.get(opener, ")")
        self.command, self.after = start + len(opener), "\n"
        self.substitutions: list[tuple[int, int]] = []
        self.heredocs: list[int] = []
        self.inner = 0


class ShellScanner:
    """Comments in shell, with every open quote and substitution on one stack."""

    def __init__(self, source: str, rules: Rules) -> None:
        self.source, self.rules = unix_lines(source), rules
        self.found: list[Comment] = []
        self.open = [Nest("", 0, 0)]
        self.heredocs: list[tuple[int, re.Match]] = []
        self.readers: dict[int, tuple[bool, str | None]] = {}
        self.not_arithmetic: set[int] = set()
        self.newlines = newlines_in(self.source)

    def scan(self) -> list[Comment]:
        source, i = self.source, 0
        while i < len(source) or (i := self.reread_arithmetic(0)) < len(source):
            top, char = self.open[-1], source[i]
            if char == "\\":
                top.after = top.after if source.startswith("\n", i + 1) else "word"
                i += 2
            elif char == "`":
                i = self.backticks(top, i)
            elif top.closer and not top.inner and source.startswith(top.closer, i):
                i = self.close(i + len(top.closer))
            elif top.kind in ("commands", "braced") and not top.literal and (text := SHELL_LITERAL.match(source, i)):
                i, top.after = text.end(), "word"
            elif opener := SHELL_OPENERS[top.kind].match(source, i):
                i = self.enter(opener[0], i)
            elif top.kind == "commands":
                i = self.command(top, i)
            elif top.kind == "arithmetic" and char in "()":
                top.inner += 1 if char == "(" else -1
                i = i + 1 if top.inner >= 0 else self.reread_arithmetic(len(self.open) - 1)
            else:
                i += 1
        return self.found

    def backticks(self, top: Nest, i: int) -> int:
        """Past the backticks at i, whose text is a script of its own once one level of escapes is gone."""
        text = BACKTICKS.match(self.source, i)
        escape = re.compile(r'\\([$`"\\])' if top.quoted else r"\\([$`\\])")
        script = " " + escape.sub(r"\1", text[1])
        escapes = enumerate(escape.finditer(text[0]))
        shifts = [(0, i), *((at.start() - before, i + before + 1) for before, at in escapes)]
        self.found += at_origin(shell_comments(script, self.rules), script, shifts, self.newlines)
        top.substitutions.append((i, text.end()))
        top.after = "word"
        return text.end()

    def enter(self, opener: str, i: int) -> int:
        top = self.open[-1]
        if i in self.not_arithmetic:
            opener = opener[:-1]
        nest = Nest(opener, i, len(self.found), top.after)
        nest.in_word = opener == "(" and top.after == "word" and not FUNCTION_PARENS.match(self.source, i)
        i += len(opener)
        nest.quoted = opener == '"' or (top.quoted and opener in SHELL_KINDS)
        nest.literal = opener == "${" and top.quoted and QUOTED_WORD_OP.match(self.source, i) is not None
        self.open.append(nest)
        top.after = "word"
        return i

    def close(self, end: int) -> int:
        nest = self.open.pop()
        self.next_command(nest, end - len(nest.closer), end, "")
        top = self.open[-1]
        if nest.opener in ("(", "((") and not nest.in_word:
            self.next_command(top, end, end, ")")
        elif nest.opener == '"':
            top.substitutions += nest.substitutions
        else:
            top.substitutions.append((nest.start, end))
        return end

    def reread_arithmetic(self, first: int) -> int:
        """Back to the (( at this depth or above, which opened subshells and not arithmetic."""
        wrong = [n for n in range(first, len(self.open)) if self.open[n].kind == "arithmetic"]
        if not wrong:
            return len(self.source)
        nest = self.open[wrong[0]]
        self.not_arithmetic.update(self.open[n].start for n in wrong)
        del self.open[wrong[0] :], self.found[nest.found :]
        self.open[-1].after = nest.follows
        del self.heredocs[bisect_left(self.heredocs, (nest.start,)) :]
        return nest.start

    def command(self, top: Nest, i: int) -> int:
        source, char = self.source, self.source[i]
        if char == "\n":
            self.next_command(top, i, i, char)
            i = top.command = self.heredoc_bodies(i)
        elif char == "#" and top.after != "word":
            end = self.comment(i)
            self.next_command(top, i, end, " ")
            i = end
        elif redirect := SHELL_REDIRECT.match(source, i):
            i = redirect.end()
        elif opened := HEREDOC.match(source, i):
            self.heredocs.append((i, opened))
            top.heredocs.append(i)
            i, top.after = opened.end(), "word"
        elif char in ";&|)":
            top.condition = top.condition and char != ")"
            self.next_command(top, i, i + 1, char)
            i += 1
        elif word := SHELL_WORD.match(source, i):
            i = word.end()
            self.word(top, word[0].replace("\\\n", ""), i)
        else:
            i += 1
            if char not in " \t":
                top.after = "word"
            elif top.after == "word":
                top.after = " "
        return i

    def word(self, top: Nest, word: str, end: int) -> None:
        can_start = top.after in COMMAND_STARTS and not (top.in_word or top.condition)
        starts = can_start and self.source[end : end + 1] not in WORD_GOES_ON
        if starts and word == "case" and CASE_SUBJECT.match(self.source, end):
            top.inner += 1
        elif starts and word == "esac" and top.after != "|" and top.inner:
            top.inner -= 1
        if starts and word in KEYWORDS:
            self.next_command(top, end, end, word)
        elif (starts and word in COMPOUND_ENDS | BEFORE_A_NAME) or (word == "]]" and top.condition):
            top.after, top.condition = word, False
        else:
            top.after = ")" if top.after in BEFORE_A_NAME else "word"
            top.condition = top.condition or (starts and word == "[[")

    def next_command(self, top: Nest, stop: int, start: int, after: str) -> None:
        """Names the reader of each heredoc in the command that ends at stop, and starts the next command."""
        if top.heredocs:
            words = self.words(top.command, stop, top.substitutions)
            reader = is_discarded_heredoc(words), written_language(words) or run_language(words)
            self.readers.update(dict.fromkeys(top.heredocs, reader))
        top.command, top.after, top.substitutions, top.heredocs = start, after, [], []

    def words(self, at: int, stop: int, substitutions: list[tuple[int, int]], blank: str = "_") -> list[str]:
        """The words of the command between two places, with a blank for each of its substitutions."""
        pieces = []
        for first, end in substitutions:
            pieces += [self.source[at:first], blank]
            at = end
        return shell_words("".join([*pieces, self.source[at:stop]]).replace("\\\n", ""))

    def comment(self, i: int) -> int:
        end = self.source.find("\n", i)
        end = len(self.source) if end < 0 else end
        text = self.source[i:end].strip()
        allowed = self.rules.allows(text) or (i == 0 and text.startswith("#!"))
        self.found.append(Comment(*place(self.newlines, i), text, allowed))
        return end

    def heredoc_bodies(self, i: int) -> int:
        """Past the bodies that follow the newline at i, each judged by the command that reads it."""
        i += 1
        if not self.heredocs:
            return i
        inside = next(n.start for n in reversed(self.open) if n.opener != "(")
        first_ready = bisect_left(self.heredocs, (inside,))
        ready = self.heredocs[first_ready:]
        del self.heredocs[first_ready:]
        for at, opened in ready:
            body = self.heredoc_body(i, opened)
            discarded, language = self.readers.get(at, (False, None))
            if discarded:
                self.found += [
                    Comment(*at, text, self.rules.allows(text))
                    for *at, text in text_lines(self.source[i : body.end], *place(self.newlines, i))
                ]
            elif language := language or language_of("", body.text):
                comments = heredoc_comments(body.text, language, self.rules)
                self.found += at_origin(comments, body.text, body.shifts, self.newlines)
            i = body.after
        return i

    def heredoc_body(self, i: int, opened: re.Match) -> HeredocBody:
        source, lines, shifts, size = self.source, [], [(0, i)], 0
        delimiter = heredoc_delimiter(opened[1])
        quoted = DELIMITER_QUOTES.search(opened[1].replace("\\\n", ""))
        line = PLAIN_LINE if quoted else JOINED_LINE
        while i < len(source):
            raw = line.match(source, i)[0]
            joined = raw.replace("\\\n", "")
            text = joined.lstrip("\t") if opened[0].startswith("<<-") else joined
            if text == delimiter:
                return HeredocBody("\n".join(lines), shifts, i, i + len(raw) + 1)
            start = size - (len(joined) - len(text))
            for piece in raw.split("\\\n"):
                if i - start != shifts[-1][1]:
                    shifts.append((max(start, size), i - start))
                start += len(piece)
                i += len(piece) + 2
            i -= 1
            lines.append(text)
            size += len(text) + 1
        return HeredocBody("\n".join(lines), shifts, len(source), i)


def shell_comments(source: str, rules: Rules) -> list[Comment]:
    return ShellScanner(source, rules).scan()


ONE_SIGN = re.compile(r"([|&])(?!\1)")
SUDO_LOOKUP = r"sudo(\0[-\d][^\0]*)*\0-([ABEHKNPSbikns]*[lvV]|-(list|validate|version)\b)"
LOOKUP = re.compile(rf"\b(command(\0-p)*\0-p?[vV]|{SUDO_LOOKUP})")
PRINTS_ONLY = r"[^\0]*\0--(version|help)\b|([^\0]*/)?(python[\d.]*\0-(V+|h|\?)|psql\0-[Vl?])(\0|$)"
OWN_INPUT = r"/(dev/(stdin|fd/0)|proc/self/fd/0)(\0|$)"
ONWARD_OR_FILE = rf"([^\0]*/)?(({'|'.join(sorted(REMOTE))})(\0|$)|(python[\d.]*|\w*sh)\0(?!{OWN_INPUT})[^-+$`\0])"
NO_SCRIPT = re.compile(rf"{PRINTS_ONLY}|{ONWARD_OR_FILE}")


class RemoteScript(ShellScanner):
    """A script another computer or a container runs, whose last command reads a heredoc sent to it."""

    def __init__(self, source: str, onward: bool) -> None:
        super().__init__(source, Rules({}))
        self.onward = onward
        self.reader: list[str] = []
        self.fed = False

    def stdin_language(self) -> str | None:
        self.scan()
        self.next_command(self.open[0], len(self.source), len(self.source), "")
        return written_language(self.reader) or run_language(self.reader, onward=True)

    def command(self, top: Nest, i: int) -> int:
        self.fed |= top is self.open[0] and self.source.startswith(("<", ">", "&>"), i)
        return super().command(top, i)

    def next_command(self, top: Nest, stop: int, start: int, after: str) -> None:
        """Before a newline, a note or a sign, only a command that plainly reads the script's own input counts."""
        blank = "$_" if stop < len(self.source) else "_"
        words = self.words(top.command, stop, top.substitutions, blank) if top is self.open[0] else []
        if words and after not in KEYWORDS:
            sign = ONE_SIGN.match(self.source, stop)
            if stop < len(self.source):
                wrappers, program = ("\0".join(part(is_wrapper, words)) for part in (takewhile, dropwhile))
                other = self.onward or self.fed or sign or LOOKUP.search(wrappers) or NO_SCRIPT.match(program)
                words = [] if other else [re.sub("^[<>]", "_", word) for word in words]
            self.reader = words
            self.fed = bool(sign) and sign[1] == "|"
        super().next_command(top, stop, start, after)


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
                found.append(Comment(n + 1, i, comment, rules.allows(comment)))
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
            script = "\n".join(b[margin:] for b in body)
            found += moved(shell_comments(script, rules), start + 1, margin, margin)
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
        self.newlines = newlines_in(source)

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
        self.found += block_pieces(*place(self.newlines, i), source[i:end], self.rules)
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
        for line, column, text in text_lines(source[i:end], *place(self.newlines, i)):
            if words := re.sub(r"^<!--|-->$", "", text).strip():
                self.found.append(Comment(line, column, text, self.rules.allows(words)))
        return end

    def embedded(self, language: str, start: int, end: int) -> None:
        inner = Scanner(self.source[start:end], self.rules, language, jsx=False)
        inner.code(0)
        self.found += moved(inner.found, *place(self.newlines, start))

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
    newlines = newlines_in(source)
    for token in MARKUP_TOKEN.finditer(source):
        if token["comment"] is not None:
            for *at, text in text_lines(token["comment"], *place(newlines, token.start("comment"))):
                found.append(Comment(*at, text, rules.allows(text)))
            continue
        element = (token["raw"] or "").lower()
        if element == "style":
            language = "css"
        elif element == "script":
            language = "script"
        else:
            continue
        found += moved(comments_in(language, token["body"], rules), *place(newlines, token.start("body")))
    return found


def apache_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    continues = in_comment = False
    for line, text in enumerate(source.split("\n"), 1):
        in_comment = in_comment if continues else text.lstrip().startswith("#")
        if in_comment and text.strip():
            found.append(Comment(line, len(text) - len(text.lstrip()), text.strip(), rules.allows(text)))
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
        self.newlines = newlines_in(source)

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
                self.found.append(Comment(*place(self.newlines, i), text, allowed))
                i = end
            elif source.startswith("/*", i):
                end = source.find("*/", i + 2)
                end = len(source) if end < 0 else end + 2
                self.found += block_pieces(*place(self.newlines, i), source[i:end], self.rules)
                i = end
            elif char == '"':
                i, _, _ = self.string(i + 1, '"')
                head += '""'
            elif source.startswith("''", i):
                i, body, shifts = self.string(i + 2, "''")
                self.embedded(body, shifts, self.holds_shell(head, script_set))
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

    def string(self, i: int, closer: str) -> tuple[int, str, list[tuple[int, int]]]:
        """Past the string whose text starts at i, that text with each ${...} as one word, and its shifts."""
        source, body, shifts = self.source, "", [(0, i)]
        while i < len(source):
            if closer == "''" and source.startswith(("'''", "''$"), i):
                body += "''" if source[i + 2] == "'" else "$"
                i += 3
                shifts.append((len(body), i - len(body)))
            elif closer == "''" and source.startswith("''\\", i):
                body += "\n" if source[i + 3 : i + 4] == "\n" else " "
                i += 4
                shifts.append((len(body), i - len(body)))
            elif source.startswith(closer, i):
                return i + len(closer), body, shifts
            elif closer == '"' and source[i] == "\\":
                i += 2
            elif source.startswith("$$", i):
                body += "$$"
                i += 2
            elif source.startswith("${", i):
                end = self.code(i + 2, "}")
                body += "_" + "\n" * source.count("\n", i, end)
                i = end
                shifts.append((len(body), i - len(body)))
            else:
                body += source[i]
                i += 1
        return i, body, shifts

    def embedded(self, body: str, shifts: list[tuple[int, int]], shell: bool) -> None:
        lines, first = body.split("\n"), 1
        while lines and not lines[0].strip():
            lines, first = lines[1:], first + 1
        margin = min((len(b) - len(b.lstrip()) for b in lines if b.strip()), default=0)
        text = "\n".join(b[margin:] for b in lines)
        language = "shell" if shell else language_of("", text)
        if language:
            comments = moved(heredoc_comments(text, language, self.rules), first, margin, margin)
            self.found += at_origin(comments, body, shifts, self.newlines)


def nix_comments(source: str, rules: Rules) -> list[Comment]:
    scanner = NixScanner(source, rules)
    scanner.code(0)
    return scanner.found


LUA_LONG = re.compile(r"\[(=*)\[")
LUA_QUOTED = re.compile(r"""(["'])(\\z\s*|\\[\s\S]|(?!\1)[^\\\n])*\1""")


def lua_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    newlines = newlines_in(source)
    i = 0
    if source.startswith("#"):
        i = source.find("\n")
        i = len(source) if i < 0 else i
        found.append(Comment(1, 0, source[:i].strip(), source.startswith("#!")))
    while i < len(source):
        noted = source.startswith("--", i)
        if opened := LUA_LONG.match(source, i + 2 if noted else i):
            end = source.find(f"]{opened[1]}]", opened.end())
            end = len(source) if end < 0 else end
            if noted:
                for *at, text in text_lines(source[opened.end() : end], *place(newlines, opened.end())):
                    found.append(Comment(*at, text, rules.allows(text)))
            i = end + len(opened[0])
        elif noted:
            end = source.find("\n", i)
            end = len(source) if end < 0 else end
            text = source[i:end].strip()
            found.append(Comment(*place(newlines, i), text, rules.allows(text)))
            i = end
        elif quoted := LUA_QUOTED.match(source, i):
            i = quoted.end()
        else:
            i += 1
    return found


def gitignore_comments(source: str, rules: Rules) -> list[Comment]:
    lines = enumerate(source.split("\n"), 1)
    return [Comment(n, 0, text.strip(), rules.allows(text)) for n, text in lines if text.startswith("#")]


def toml_comments(source: str, rules: Rules) -> list[Comment]:
    newlines = newlines_in(source)
    return [
        Comment(*place(newlines, found.start()), found[0].strip(), rules.allows(found[0]))
        for found in re.finditer(rf"{TOML_STRING.pattern}|#[^\n]*", source)
        if found[0].startswith("#")
    ]


def make_comments(source: str, rules: Rules) -> list[Comment]:
    """Comments in a makefile, whose recipe lines are shell."""
    found: list[Comment] = []
    newlines = newlines_in(source)
    for logical in re.finditer(r"(?:[^\n]*\\\n)*[^\n]*\n?", source):
        text = logical[0].rstrip("\n")
        if prefix := re.match(r"\t[@+\- \t]*", text):
            recipe = shell_comments(text[prefix.end() :], rules)
            found += moved(recipe, *place(newlines, logical.start() + prefix.end()))
        elif hash_at := re.search(r"(?<!\\)#", text):
            at = place(newlines, logical.start() + hash_at.start())
            found += block_pieces(*at, text[hash_at.start() :], rules)
    return found


POWERSHELL_CODE = re.compile(
    r"""@'[ \t]*\r?\n[\s\S]*?^'@|'(?:''|[^'])*+'|`[\s\S]"""
    r"""|(?P<open>@"[ \t]*\r?\n|"|\()|(?P<close>\))"""
    r"""|(?P<block><#[\s\S]*?(?:#>|\Z))"""
    r"""|(?P<line>(?:^|(?<=[\s;|(){}]))#[^\n]*)""",
    re.MULTILINE,
)
POWERSHELL_TEXT = {
    '"': re.compile(r"""`[\s\S]|""|(?P<open>\$\()|(?P<close>")"""),
    '@"': re.compile(r"""`.|(?P<open>\$\()|(?P<close>^"@)""", re.MULTILINE),
}
MODULE_NAME = re.compile(r"[\w.\-\\/:]+")
MODULE_VERSION = re.compile(r"\d+(?:\.\d+){0,3}")
MODULE_VALUES = {
    "modulename": MODULE_NAME,
    "guid": re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"),
    "moduleversion": MODULE_VERSION,
    "maximumversion": re.compile(rf"{MODULE_VERSION.pattern}(?:\.\*)?"),
    "requiredversion": MODULE_VERSION,
}
MODULE_SHAPES = (
    ({"modulename", "moduleversion"}, {"maximumversion", "guid"}),
    ({"modulename", "maximumversion"}, {"guid"}),
    ({"modulename", "requiredversion"}, {"guid"}),
)
MODULE_TABLE = re.compile(r"@\{([^{}]*)\}")
MODULE_FIELD = re.compile(r"""\s*(\w+)\s*=\s*(?:"([^"]*)"|'([^']*)')\s*""")
POWERSHELL_MODULE = (
    rf"""(?:{MODULE_NAME.pattern}|"{MODULE_NAME.pattern}"|'{MODULE_NAME.pattern}'|{MODULE_TABLE.pattern})"""
)
POWERSHELL_REQUIRES = re.compile(
    r"#requires(?:\s+-(?:Version\s+\d+(?:\.\d+)*|PSEdition\s+(?:Core|Desktop)|RunAsAdministrator"
    r"|(?:PSSnapin|ShellId)\s+[\w.\-]+"
    r"""|Assembly\s+(?:[^\s"']+|"[\w.]+(?:,\s*\w+=[\w.]+)*")"""
    rf"|Modules\s+{POWERSHELL_MODULE}(?:\s*,\s*{POWERSHELL_MODULE})*))+",
    re.IGNORECASE,
)


def names_a_module(table: str) -> bool:
    """Whether a module table holds one name and a set of versions PowerShell takes together."""
    fields = [MODULE_FIELD.fullmatch(field) for field in table.split(";") if field.strip()]
    if not all(fields):
        return False
    return fits([(f[1].lower(), f[2] or f[3] or "") for f in fields], MODULE_SHAPES, MODULE_VALUES)


def is_requires(text: str) -> bool:
    return POWERSHELL_REQUIRES.fullmatch(text) is not None and all(map(names_a_module, MODULE_TABLE.findall(text)))


def powershell_comments(source: str, rules: Rules) -> list[Comment]:
    found: list[Comment] = []
    nests: list[tuple[str, int, int]] = []
    unclosed: set[int] = set()
    newlines = newlines_in(source)
    i = 0
    while True:
        token = POWERSHELL_TEXT.get(nests[-1][0] if nests else "", POWERSHELL_CODE).search(source, i)
        if token is None:
            strings = [n for n in nests if n[0] in POWERSHELL_TEXT]
            if not strings:
                return found
            _, start, count = strings[0]
            unclosed.update(n[1] for n in strings)
            del nests[nests.index(strings[0]) :], found[count:]
            i = start + 1
            continue
        kind, start, i = token.lastgroup, token.start(), token.end()
        if kind == "open" and start in unclosed:
            i = start + 1
        elif kind == "open":
            nests.append((token[0].rstrip(), start, len(found)))
        elif kind == "close" and nests:
            nests.pop()
        elif kind == "block":
            for *at, text in text_lines(token[0], *place(newlines, start)):
                if body := re.sub(r"^<#|#>$", "", text).strip():
                    found.append(Comment(*at, text, rules.allows(body)))
        elif kind == "line":
            text = token[0].strip()
            leads = not source[source.rfind("\n", 0, start) + 1 : start].strip()
            allowed = leads and is_requires(text)
            shebang = start == 0 and text.startswith("#!")
            found.append(Comment(*place(newlines, start), text, allowed or shebang or rules.allows(text)))


def line_comments(source: str, rules: Rules, markers: tuple[str, ...]) -> list[Comment]:
    return [
        Comment(n, at, text, rules.allows(text) or (n == 1 and text.startswith("#!")))
        for n, at, text in text_lines(source)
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
    except (SyntaxError, ValueError, RecursionError, tokenize.TokenError) as err:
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
