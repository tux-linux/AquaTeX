#!/usr/bin/env python3
"""Rewrite C99 for-loop declarations as C89 declarations.

`for (TYPE name = init; ...)` becomes `TYPE name;` at the top of the
enclosing block plus `for (name = init; ...)`.  Scope semantics change
slightly (name stays visible after the loop), which is fine for these
engine sources and must be reviewed in the diff.
"""
import re
import sys

PAT = re.compile(
    r"for \((int|int32_t|int64_t|uint32_t|unsigned int|size_t|ssize_t|pool_pointer|long) (\w+) = ")


def line_start(text, pos):
    return text.rfind("\n", 0, pos) + 1


def enclosing_brace(text, pos):
    depth = 0
    i = pos - 1
    while i >= 0:
        c = text[i]
        if c == "}":
            depth += 1
        elif c == "{":
            if depth == 0:
                return i
            depth -= 1
        i -= 1
    raise RuntimeError("no brace")


def process(path):
    while True:
        text = open(path).read()
        m = PAT.search(text)
        if not m:
            return
        typ, name = m.group(1), m.group(2)
        brace = enclosing_brace(text, m.start())
        brace_indent = text[line_start(text, brace):brace]
        indent = " " * (len(brace_indent) + 2)
        decl = indent + typ + " " + name + ";\n"
        ins = text.find("\n", brace) + 1
        text = text[:m.start()] + "for (" + name + " = " + text[m.end():]
        text = text[:ins] + decl + text[ins:]
        open(path, "w").write(text)


for f in sys.argv[1:]:
    process(f)
print("done")
