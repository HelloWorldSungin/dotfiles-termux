"""A small model of how Termux reads termux.properties, for the profile tests.

It is a consumer model, not Termux: it reads the file the way Android java.util.Properties
does (Termux calls Properties.load with a UTF-8 reader and the last duplicate
wins), then checks the keys, values and extra-keys layout against the lists in
termux-app's TermuxPropertyConstants.java and the Termux wiki's extra-keys
reference. Tests use it to assert what a rendered file would configure, instead
of grepping for the text that was written.

usage: termux_props.py [--strict] get FILE KEY   print the effective raw value (exit 1 if unset)
       termux_props.py [--strict] keys FILE      print the effective key names, sorted
       termux_props.py [--strict] layout FILE    print the extra-keys layout, one row per line
Invalid values for known keys and invalid layouts make every command fail with a
message. Termux ignores unknown keys, so only --strict (used on files fm itself
writes) rejects them.
"""

import sys
import unicodedata

BOOLEAN_KEYS = {
    "disable-file-share-receiver",
    "disable-file-view-receiver",
    "disable-hardware-keyboard-shortcuts",
    "disable-terminal-session-change-toast",
    "enforce-char-based-input",
    "extra-keys-text-all-caps",
    "hide-soft-keyboard-on-startup",
    "run-termux-am-socket-server",
    "terminal-onclick-url-open",
    "ctrl-space-workaround",
    "fullscreen",
    "use-fullscreen-workaround",
}
INT_KEYS = {
    "bell-character": None,
    "delete-tmpdir-files-older-than-x-days-on-exit": (-1, 100000),
    "terminal-cursor-blink-rate": None,
    "terminal-cursor-style": None,
    "terminal-margin-horizontal": (0, 100),
    "terminal-margin-vertical": (0, 100),
    "terminal-transcript-rows": None,
}
ENUMS = {
    "bell-character": {"vibrate", "beep", "ignore"},
    "terminal-cursor-style": {"block", "underline", "bar"},
    "back-key": {"back", "escape"},
    "volume-keys": {"virtual", "volume"},
    "night-mode": {"true", "false", "system"},
    "soft-keyboard-toggle-behaviour": {"show/hide", "enable/disable"},
    "extra-keys-style": {"default", "arrows-only", "arrows-all", "all", "none"},
}
OTHER_KEYS = {
    "default-working-directory",
    "extra-keys",
    "terminal-toolbar-height",
    "shortcut.create-session",
    "shortcut.next-session",
    "shortcut.previous-session",
    "shortcut.rename-session",
}
KNOWN_KEYS = BOOLEAN_KEYS | set(INT_KEYS) | set(ENUMS) | OTHER_KEYS
SPECIAL_KEYS = {"CTRL", "ALT", "FN", "SHIFT"}
NAMED_KEYS = SPECIAL_KEYS | {
    "SCROLL", "SPACE", "ESC", "TAB", "HOME", "END", "PGUP", "PGDN", "INS", "DEL",
    "BKSP", "UP", "LEFT", "RIGHT", "DOWN", "ENTER", "BACKSLASH", "QUOTE",
    "APOSTROPHE", "KEYBOARD", "DRAWER", "PASTE",
} | {"F%d" % n for n in range(1, 13)}


class ModelError(Exception):
    pass


def android_whitespace(char):
    return char in "\t\n\v\f\r\x1c\x1d\x1e\x1f" or (
        unicodedata.category(char) in {"Zs", "Zl", "Zp"}
        and char not in "\u00a0\u2007\u202f"
    )


def strip_whitespace(text):
    index = 0
    while index < len(text) and android_whitespace(text[index]):
        index += 1
    return text[index:]


def logical_lines(text):
    """Yield (line_number, logical line) the way Properties.load joins them."""
    pending = None
    start = 0
    for number, raw in enumerate(text.split("\n"), 1):
        if pending is not None:
            raw = strip_whitespace(raw)
            if not raw or (not pending and raw[0] in "#!"):
                continue
            current = pending + raw
        else:
            stripped = strip_whitespace(raw)
            if not stripped or stripped[0] in "#!":
                continue
            current = stripped
            start = number
        trailing = len(current) - len(current.rstrip("\\"))
        if trailing % 2 == 1:
            pending = current[:-1]
            continue
        pending = None
        current = strip_whitespace(current)
        if current:
            yield start, current
    if pending is not None and strip_whitespace(pending):
        yield start, strip_whitespace(pending)


def unescape(text):
    out = []
    i = 0
    while i < len(text):
        char = text[i]
        if char != "\\":
            out.append(char)
            i += 1
            continue
        i += 1
        if i >= len(text):
            break
        char = text[i]
        if char == "u":
            digits = text[i + 1:i + 5]
            if len(digits) != 4:
                raise ModelError("malformed unicode escape")
            out.append(chr(int(digits, 16)))
            i += 5
            continue
        out.append({"t": "\t", "n": "\n", "r": "\r", "f": "\f"}.get(char, char))
        i += 1
    return "".join(out)


def split_key_value(line):
    i = 0
    while i < len(line):
        char = line[i]
        if char == "\\":
            i += 2
            continue
        if char in "=:" or android_whitespace(char):
            break
        i += 1
    key = line[:i]
    rest = strip_whitespace(line[i:])
    if rest[:1] in ("=", ":"):
        rest = strip_whitespace(rest[1:])
    return unescape(key), unescape(rest)


def load(path):
    with open(path, encoding="utf-8", newline="") as handle:
        text = handle.read()
    properties = {}
    for _, line in logical_lines(text.replace("\r\n", "\n").replace("\r", "\n")):
        key, value = split_key_value(line)
        properties[key] = value
    return properties


def parse_lenient_json(text):
    """org.json style: single or double quotes, unquoted keys and strings."""
    pos = 0
    n = len(text)

    def skip():
        nonlocal pos
        while pos < n and text[pos].isspace():
            pos += 1

    def value():
        nonlocal pos
        skip()
        if pos >= n:
            raise ModelError("unexpected end of extra-keys")
        char = text[pos]
        if char == "[":
            pos += 1
            items = []
            skip()
            if text[pos] == "]":
                pos += 1
                return items
            while True:
                items.append(value())
                skip()
                if pos < n and text[pos] == ",":
                    pos += 1
                    continue
                if pos < n and text[pos] == "]":
                    pos += 1
                    return items
                raise ModelError("bad array in extra-keys at %d" % pos)
        if char == "{":
            pos += 1
            result = {}
            while True:
                skip()
                name = token()
                skip()
                if pos >= n or text[pos] not in ":=":
                    raise ModelError("bad object in extra-keys at %d" % pos)
                pos += 1
                result[name] = value()
                skip()
                if pos < n and text[pos] in ",;":
                    pos += 1
                    continue
                if pos < n and text[pos] == "}":
                    pos += 1
                    return result
                raise ModelError("bad object in extra-keys at %d" % pos)
        return token()

    def token():
        nonlocal pos
        skip()
        if pos >= n:
            raise ModelError("unexpected end of extra-keys")
        char = text[pos]
        if char in "'\"":
            end = text.find(char, pos + 1)
            if end < 0:
                raise ModelError("unterminated string in extra-keys")
            word = text[pos + 1:end]
            pos = end + 1
            return word
        start = pos
        while pos < n and text[pos] not in ",:;=]}[{" and not text[pos].isspace():
            pos += 1
        if start == pos:
            raise ModelError("empty token in extra-keys at %d" % pos)
        return text[start:pos]

    parsed = value()
    skip()
    if pos != n:
        raise ModelError("trailing text after extra-keys")
    return parsed


def key_name(word):
    if word in NAMED_KEYS or len(word) == 1:
        return word
    raise ModelError("unsupported extra key %r" % word)


def cell_text(cell, specials):
    if isinstance(cell, str):
        name = key_name(cell)
        if name in SPECIAL_KEYS:
            specials.append(name)
        return name
    if not isinstance(cell, dict):
        raise ModelError("bad extra-keys cell %r" % (cell,))
    if "macro" in cell:
        return "MACRO(%s)" % cell["macro"]
    name = key_name(cell["key"])
    if name in SPECIAL_KEYS:
        specials.append(name)
    popup = cell.get("popup")
    if popup is None:
        return name
    if isinstance(popup, dict):
        return "%s^MACRO(%s)" % (name, popup.get("macro", ""))
    return "%s^%s" % (name, key_name(popup))


def layout(properties):
    if "extra-keys" not in properties:
        raise ModelError("extra-keys is not set")
    rows = parse_lenient_json(properties["extra-keys"])
    if not isinstance(rows, list) or not rows or not all(isinstance(r, list) and r for r in rows):
        raise ModelError("extra-keys must be a non-empty list of non-empty rows")
    specials = []
    text_rows = [" ".join(cell_text(cell, specials) for cell in row) for row in rows]
    for special in SPECIAL_KEYS:
        if specials.count(special) > 1:
            raise ModelError("special key %s appears more than once" % special)
    return text_rows


def validate(properties, strict):
    for key, value in properties.items():
        if key not in KNOWN_KEYS:
            if strict:
                raise ModelError("unknown Termux property %r" % key)
            continue
        if key in BOOLEAN_KEYS and value not in ("true", "false"):
            raise ModelError("%s must be true or false, got %r" % (key, value))
        if key in ENUMS and value not in ENUMS[key]:
            raise ModelError("%s has unsupported value %r" % (key, value))
        if key in INT_KEYS and INT_KEYS[key] is not None:
            low, high = INT_KEYS[key]
            if not value.lstrip("-").isdigit() or not low <= int(value) <= high:
                raise ModelError("%s out of range: %r" % (key, value))
    if "extra-keys" in properties:
        layout(properties)


def main(argv):
    strict = len(argv) > 1 and argv[1] == "--strict"
    if strict:
        argv = argv[:1] + argv[2:]
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    command, path = argv[1], argv[2]
    try:
        properties = load(path)
        validate(properties, strict)
        if command == "get" and len(argv) == 4:
            if argv[3] not in properties:
                return 1
            print(properties[argv[3]])
        elif command == "keys" and len(argv) == 3:
            for key in sorted(properties):
                print(key)
        elif command == "layout" and len(argv) == 3:
            for row in layout(properties):
                print(row)
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except ModelError as error:
        print("model: %s" % error, file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
