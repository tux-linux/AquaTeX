#!/usr/bin/env python3
"""Move C99 mixed declarations to the top of their enclosing block.

Drives clang's -Wdeclaration-after-statement, one warning at a time, on the
given files.  Declarations are moved (with initializers) right after the
opening brace of the enclosing block.  Intended for a one-shot cleanup of
TeXpresso engine sources; the resulting diff must be reviewed by hand.
"""
import re
import subprocess
import sys

INC = [
    "-I/tmp/texp-include", "-Iinclude", "-Ilayout", "-Idpx",
    "-I/Users/nicolas/Development/AquaTeX/compat/icu-shim/include",
    "-I/opt/homebrew/include",
]
# pkg-config flags are passed by the caller through CFLAGS env-ish argument.
EXTRA = sys.argv[1].split() if len(sys.argv) > 1 else []
FILES = sys.argv[2:]


def find_stmt_end(text, start):
    """Return index just past the ';' ending the statement at/after start."""
    i = start
    depth = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c == '"' or c == "'":
            q = c
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text[i] == q:
                    i += 1
                    break
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            i = n if j < 0 else j + 1
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif c == ";" and depth == 0:
            return i + 1
        i += 1
    raise RuntimeError("unterminated statement")


def find_block_open(text, stmt_start):
    """Index of the '{' opening the block enclosing stmt_start."""
    i = stmt_start - 1
    depth = 0
    while i >= 0:
        c = text[i]
        if c == "/" and i > 0 and text[i - 1] == "*":
            j = text.rfind("/*", 0, i - 1)
            i = -1 if j < 0 else j - 1
            continue
        if c == "/" and i > 0 and text[i - 1] == "/":
            j = text.rfind("\n", 0, i - 1)
            i = -1 if j < 0 else j - 1
            continue
        if c in ")]}":
            depth += 1
        elif c in "([{":
            if depth == 0 and c == "{":
                return i
            depth -= 1
            if depth < 0:
                depth = 0
        i -= 1
    raise RuntimeError("no enclosing block")


def line_start(text, pos):
    return text.rfind("\n", 0, pos) + 1


def process(path):
    while True:
        p = subprocess.run(
            ["clang", "-std=gnu89", "-Wdeclaration-after-statement",
             "-fsyntax-only"] + INC + EXTRA + [path],
            capture_output=True, text=True)
        warns = [ln for ln in (p.stdout + p.stderr).splitlines()
                 if "declaration-after-statement" in ln]
        if not warns:
            return 0
        m = re.match(r"([^:]+):(\d+):(\d+):", warns[-1])
        if not m:
            return 1
        line = int(m.group(2))
        text = open(path).read()
        lines = text.splitlines(keepends=True)
        start = sum(len(x) for x in lines[:line - 1])
        end = find_stmt_end(text, start)
        stmt = text[start:end]
        if not stmt.endswith("\n"):
            stmt += "\n"
        brace = find_block_open(text, start)
        brace_line_end = text.find("\n", brace)
        if brace_line_end < 0:
            return 1
        region = text[brace_line_end:start]
        if any(ln.strip().startswith(("case ", "default:")) for ln in region.splitlines()):
            print("SKIP (switch body): %s:%d" % (path, line))
            return 1
        brace_indent = text[line_start(text, brace):brace]
        indent = " " * (len(brace_indent) + 2)
        body = stmt.strip()
        new = text[:start] + text[end:]
        ins = brace_line_end + 1
        new = new[:ins] + indent + body + "\n" + new[ins:]
        open(path, "w").write(new)


rc = 0
for f in FILES:
    rc |= process(f)
sys.exit(rc)
