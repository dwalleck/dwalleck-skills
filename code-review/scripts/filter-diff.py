#!/usr/bin/env python3
"""Keep only the file sections of a unified git diff that pass include/exclude globs.

Usage: filter-diff.py IN OUT [--exclude GLOB ...] [GLOB ...]

`gh pr diff` has no include filter, so the code-review skill uses this to honor
a scope restriction such as "only Rust files" (`'*.rs'`) or "skip
package-lock.json and *.png" (`--exclude '*package-lock.json' --exclude
'*.png'`). Bare GLOB arguments are includes; `--exclude GLOB` (or
`--exclude=GLOB`, repeatable) adds an exclude. At least one include or exclude
is required. A file section starts at a line beginning with `diff --git `. Its
path is taken from the `b/` side (the `a/` side for a deleted file). A glob
matches when fnmatch matches the full path or the basename; fnmatch `*` also
matches `/`, so `'*-snapshots/*'` excludes a folder. A section is kept when
there are no includes or it matches one, and it matches no exclude.

Prints `kept K of N files` and exits 0. Exits 2 on a usage error or when IN has
no `diff --git` header. Bytes are preserved (ESC sequences included).
"""
import fnmatch
import os
import re
import sys

HEADER = "diff --git "
# `diff --git a/<path> b/<path>`; paths with spaces still split on " b/".
HEADER_RE = re.compile(r"^diff --git (?:\"?a/(?P<a>.*?)\"?) (?:\"?b/(?P<b>.*?)\"?)$")


def section_path(header, body):
    """Return the repository-relative path a file section changes."""
    for line in body:
        if line.startswith("+++ "):
            target = line[4:].rstrip("\n")
            if target.startswith("b/"):
                return target[2:]
            break  # "+++ /dev/null": deleted file, use the a/ side below
    for line in body:
        if line.startswith("--- "):
            source = line[4:].rstrip("\n")
            if source.startswith("a/"):
                return source[2:]
            break
    m = HEADER_RE.match(header.rstrip("\n"))
    if m:
        return m.group("b") or m.group("a")
    return header[len(HEADER):].rstrip("\n")


def matches(path, base, globs):
    """Return whether any glob matches the full path or the basename."""
    return any(fnmatch.fnmatch(path, g) or fnmatch.fnmatch(base, g) for g in globs)


def parse_globs(args):
    """Split arguments into (includes, excludes); return None on a usage error."""
    includes, excludes = [], []
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--exclude":
            if i + 1 >= len(args):
                return None
            excludes.append(args[i + 1])
            i += 2
            continue
        if arg.startswith("--exclude="):
            value = arg[len("--exclude="):]
            if not value:
                return None
            excludes.append(value)
        else:
            includes.append(arg)
        i += 1
    if not includes and not excludes:
        return None
    return includes, excludes


def main(argv):
    parsed = parse_globs(argv[3:]) if len(argv) >= 3 else None
    if parsed is None:
        sys.stderr.write(__doc__.split("\n\n")[1] + "\n")
        return 2
    src, dst = argv[1], argv[2]
    includes, excludes = parsed
    with open(src, "rb") as fh:
        text = fh.read().decode("utf-8", "surrogateescape")
    lines = text.splitlines(keepends=True)

    preamble, sections, current = [], [], None
    for line in lines:
        if line.startswith(HEADER):
            current = [line]
            sections.append(current)
        elif current is None:
            preamble.append(line)
        else:
            current.append(line)
    if not sections:
        sys.stderr.write("filter-diff: no 'diff --git' header in %s\n" % src)
        return 2

    kept = []
    for section in sections:
        path = section_path(section[0], section[1:])
        base = os.path.basename(path)
        if includes and not matches(path, base, includes):
            continue
        if matches(path, base, excludes):
            continue
        kept.append(section)

    out = "".join(preamble) + "".join("".join(s) for s in kept)
    with open(dst, "wb") as fh:
        fh.write(out.encode("utf-8", "surrogateescape"))
    print("kept %d of %d files" % (len(kept), len(sections)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
