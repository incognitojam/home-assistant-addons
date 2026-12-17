"""Classify one Claude Code settings file the way Claude Code reads it.

Usage: python3 -I claude-settings.py FILE

Prints one line:
  absent              no such file
  blank               only whitespace, after one optional byte-order mark
                      (Claude reads it as no settings)
  dangling <target>   a symbolic link to nothing (Claude reads it as no
                      settings)
  empty               0 bytes (pauses the cleanup for the user settings only)
  unreadable <why>    a directory or other non-file, a link loop, JSON that
                      JSON.parse rejects, or not one JSON object; <why> reads
                      as a predicate ("isn't valid JSON")
  unset               a JSON object without cleanupPeriodDays
  value <days>        a cleanupPeriodDays Claude accepts, as a plain integer
  invalid <json>      a cleanupPeriodDays Claude rejects

Observed with Claude Code 2.1.351 run offline (tests/retention.sh repeats the
cases that matter): Claude drops one leading UTF-8 byte-order mark and treats
what is left as no settings when JavaScript's trim() leaves nothing, which
includes non-breaking and other Unicode spaces. Otherwise it parses the file
with JSON.parse, which allows only ASCII whitespace around the JSON and
rejects leading zeros (00030), NaN, comments and trailing commas. Any parse
failure, a value other than one object, a directory and a link loop make it
skip its transcript cleanup. cleanupPeriodDays must be a number with an
integer value from 1 to 2^53-1; 30.0 and 3e1 count, 0, -5, true, "30" and
2^53 don't. Invalid UTF-8 is read with replacement characters.
"""

import errno
import json
import math
import os
import sys

MAX_DAYS = 9007199254740991
BOM = "\ufeff"
# What JavaScript's String.prototype.trim() removes: ASCII whitespace, the
# Unicode space separators, the line and paragraph separators and the BOM.
JS_WHITESPACE = (
    "\t\n\v\f\r \u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005"
    "\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
)


def printable(text, limit=120):
    """Text safe for a single log line: no control characters, bounded."""
    text = "".join(ch if ch.isprintable() else "?" for ch in text)
    return text if len(text) <= limit else text[: limit - 3] + "..."


def reject_constant(name):
    raise ValueError(name)


def classify(path):
    if not os.path.lexists(path):
        return "absent"
    try:
        os.stat(path)
    except OSError as error:
        if error.errno == errno.ELOOP:
            return "unreadable is a symbolic link loop"
        if os.path.islink(path) and error.errno == errno.ENOENT:
            return "dangling " + printable(os.readlink(path))
        return "unreadable can't be read"
    if not os.path.isfile(path):
        return "unreadable isn't a file"
    try:
        with open(path, "rb") as handle:
            data = handle.read()
    except OSError:
        return "unreadable can't be read"
    if not data:
        return "empty"
    text = data.decode("utf-8", errors="replace")
    if text.startswith(BOM):
        text = text[1:]
    if not text.strip(JS_WHITESPACE):
        return "blank"
    try:
        settings = json.loads(text, parse_constant=reject_constant)
    except (ValueError, RecursionError):
        return "unreadable isn't valid JSON"
    if not isinstance(settings, dict):
        return "unreadable doesn't hold one JSON object"
    if "cleanupPeriodDays" not in settings:
        return "unset"
    days = settings["cleanupPeriodDays"]
    if (
        isinstance(days, (int, float))
        and not isinstance(days, bool)
        and math.isfinite(days)
        and days == math.floor(days)
        and 1 <= days <= MAX_DAYS
    ):
        return "value %d" % int(days)
    return "invalid " + printable(json.dumps(days, ensure_ascii=False), 48)


def main():
    if hasattr(sys, "set_int_max_str_digits"):
        sys.set_int_max_str_digits(0)
    if len(sys.argv) != 2:
        print("usage: claude-settings.py FILE", file=sys.stderr)
        return 2
    print(classify(sys.argv[1]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
