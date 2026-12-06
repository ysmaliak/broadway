#!/usr/bin/env python3
import argparse
import ast
import io
import re
import sys
import tokenize
from pathlib import Path

from copy_lint import literal

ROOT = Path(__file__).resolve().parent.parent
BASELINE = ROOT / "Tests" / "comments-baseline.txt"
FOLDERS = ("Sources", "Tests")
SHEBANG = re.compile(r"#!|#.*coding[:=]")


def swift_comment_lines(text):
    lines = set()
    i = 0
    line = 1
    n = len(text)
    while i < n:
        c = text[i]
        if c == "\n":
            line += 1
            i += 1
        elif text.startswith("//", i):
            lines.add(line)
            end = text.find("\n", i)
            i = n if end < 0 else end
        elif text.startswith("/*", i):
            end = text.find("*/", i + 2)
            end = n if end < 0 else end + 2
            spanned = text.count("\n", i, end)
            lines.update(range(line, line + spanned + 1))
            line += spanned
            i = end
        elif c == '"' or (c == "#" and re.match(r'#+"', text[i:i + 8])):
            _, i, crossed = literal(text, i)
            line += crossed
        else:
            i += 1
    return lines


def python_comment_lines(text):
    lines = set()
    try:
        for token in tokenize.generate_tokens(io.StringIO(text).readline):
            if token.type == tokenize.COMMENT and not (token.start[0] <= 2 and SHEBANG.match(token.string)):
                lines.add(token.start[0])
    except (tokenize.TokenError, SyntaxError, IndentationError):
        pass
    try:
        tree = ast.parse(text)
    except SyntaxError:
        return lines
    for node in ast.walk(tree):
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant) and isinstance(node.value.value, str):
            lines.update(range(node.lineno, (node.end_lineno or node.lineno) + 1))
    return lines


def comment_lines(path):
    text = path.read_text(errors="replace")
    if path.suffix == ".swift":
        return swift_comment_lines(text)
    return python_comment_lines(text)


def files(root):
    for folder in FOLDERS:
        base = root / folder
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*")):
            if path.suffix in (".swift", ".py") and path.is_file() and "__pycache__" not in path.parts:
                yield path


def read_baseline(path):
    allowed = {}
    if path.exists():
        for row in path.read_text().splitlines():
            count, _, name = row.partition(" ")
            if name:
                allowed[name] = int(count)
    return allowed


def write_baseline(path, allowed):
    rows = [f"{count} {name}" for name, count in sorted(allowed.items()) if count > 0]
    path.write_text("\n".join(rows) + "\n" if rows else "")


def main():
    parser = argparse.ArgumentParser(description="Fails when a Swift or Python file under Sources or Tests has more comment lines than Tests/comments-baseline.txt allows it.")
    parser.add_argument("--root", default=str(ROOT))
    parser.add_argument("--baseline", default=str(BASELINE))
    parser.add_argument("--shrink", action="store_true", help="lower the list to what the files hold now, never raise it")
    parser.add_argument("--count", action="store_true", help="print how many files were read")
    options = parser.parse_args()
    root = Path(options.root).resolve()
    baseline = Path(options.baseline)
    allowed = read_baseline(baseline)
    found = {path.relative_to(root).as_posix(): (path, comment_lines(path)) for path in files(root)}
    if options.count:
        print(f"{len(found)} files")
        return 0
    if options.shrink:
        write_baseline(baseline, {name: min(count, len(found[name][1])) for name, count in allowed.items() if name in found})
        return 0
    grown = []
    stale = []
    for name, (path, lines) in found.items():
        limit = allowed.get(name, 0)
        if len(lines) > limit:
            grown.append((name, path, sorted(lines), limit))
        elif len(lines) < limit:
            stale.append(name)
    stale += [name for name in allowed if name not in found]
    for name, path, lines, limit in grown:
        text = path.read_text(errors="replace").splitlines()
        print(f"{name}: {len(lines)} comment lines, {limit} allowed")
        for number in lines[:12]:
            print(f"{name}:{number}: {text[number - 1].strip()[:100]}")
    if grown:
        print("Broadway code carries no comments, docstrings or # noqa (CONTRIBUTING.md, Rules of the code). "
              "Delete them: say it with a name (a type, a function, a test), and put the why in the commit message. "
              "Tests/comments-baseline.txt lists what older files may keep, and it only ever shrinks. "
              "A file moved or split keeps the comments it already had: move its line in the list with it.")
    if stale:
        print(f"Tests/comments-baseline.txt allows more than {', '.join(sorted(stale)[:8])} now hold. "
              "Run python3 Tests/no_comments.py --shrink to lower it.")
    return 1 if grown or stale else 0


if __name__ == "__main__":
    sys.exit(main())
