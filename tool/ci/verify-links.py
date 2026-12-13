#!/usr/bin/env python3
"""Every link, anchor, self URL and code path in the repository's own text resolves.

Standard library, no Dart, no network. Semantics are GitHub's: a relative
target resolves from the page, and a leading `/` from the repository root.
Why: knowledge/ways-of-working/judge-the-bundle-against-its-own-checkout.md

Exit status: 0 no issue, 1 at least one issue.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path, PurePosixPath
from typing import Iterable, Iterator, NamedTuple
from urllib.parse import unquote

SELF_URL = "https://github.com/btwld/wayfinder/blob/main/"
# A page, a directory (a pubspec `repository`) and raw bytes (the install one-liners).
SELF_PREFIXES = (
    SELF_URL,
    "https://github.com/btwld/wayfinder/tree/main/",
    "https://raw.githubusercontent.com/btwld/wayfinder/main/",
)

# Sources no rule reads. A target inside one must still exist.
UNCHECKED = (
    # Fixtures deliberately hold invalid bundles and dead links.
    r"(^|/)(test|tests|fixtures|goldens)/",
    # Immutable snapshots; versions/README.md says their links may not resolve.
    r"^profiles/[^/]+/versions/",
    # Vendored upstream bytes.
    r"^skills/author-knowledge-bundle/references/OKF-0\.2\.md$",
    # Illustrative bundles hold a deliberate planned link.
    r"^examples/[^/]+/knowledge/",
    # Installed copies of another revision.
    r"(^|/)\.(claude|agents)/skills/",
)

TEXT_SUFFIXES = frozenset({".md", ".dart", ".json", ".py", ".sh", ".ps1", ".yaml", ".yml"})
PROFILE_PACKAGE = "wayfinder-profile.json"
CODE_PATH_SOURCES = "knowledge/"

_FENCE = re.compile(r"^\s*(`{3,}|~{3,})(.*)$")
_LIST_ITEM = re.compile(r"(?:[-+*]|[0-9]{1,9}[.)]) {1,4}")
_INLINE_CODE = re.compile(r"(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)", re.S)
_INLINE_LINK = re.compile(
    r"""\]\(\s*(?:<([^>\n]*)>|([^)\s]+))(?:\s+(?:"[^"]*"|'[^']*'))?\s*\)"""
)
_DEFINITION = re.compile(r"^[ \t]{0,3}\[(?!\^)[^\]\n]+\]:\s*<?([^\s>]+)", re.M)
_SCHEME = re.compile(r"[a-zA-Z][a-zA-Z0-9+.-]*:|//")
_HEADING = re.compile(r"^ {0,3}#{1,6}[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$")
_LINK_TEXT = re.compile(r"!?\[([^\]]*)\]\([^)]*\)")
_SELF = re.compile(
    "(?:" + "|".join(map(re.escape, SELF_PREFIXES)) + ")" + r"""([^\s"'`<>()\[\]{}#\\]*)(?:#([\w.%-]*))?"""
)
_CODE_SPAN = re.compile(r"(?<!`)`([^`\s<>*…{$:]+)`(?!`)")


@dataclass(frozen=True)
class Tree:
    """Tracked files plus untracked files Git does not ignore, and their directories."""

    root: Path
    paths: frozenset[str]
    directories: frozenset[str]

    @classmethod
    def holding(cls, root: Path, paths: Iterable[str]) -> Tree:
        held = frozenset(paths)
        parents = (parent.as_posix() for path in held for parent in PurePosixPath(path).parents)
        return cls(root, held, frozenset(parent for parent in parents if parent != "."))

    def text(self, path: str) -> str | None:
        try:
            return (self.root / path).read_text(encoding="utf-8")
        except UnicodeDecodeError:
            return None


class Reference(NamedTuple):
    """One thing a file points at. `target` is None when it climbs out of the repository."""

    source: str
    line: int
    written: str
    target: str | None
    fragment: str | None


class Issue(NamedTuple):
    rule: str
    source: str
    line: int
    message: str


def read_tree(root: Path) -> Tree:
    listed = subprocess.run(
        ["git", "ls-files", "-co", "--exclude-standard", "-z"],
        cwd=root, check=True, text=True, capture_output=True,
    ).stdout.split("\0")
    # The index still lists a file deleted in the working tree.
    return Tree.holding(root, (path for path in listed if (root / path).is_file()))


def _unchecked(path: str) -> bool:
    return any(re.search(pattern, path) for pattern in UNCHECKED)


def _prose_lines(text: str) -> Iterator[tuple[int, str]]:
    """Numbered lines outside fenced code, whatever the fence's indentation."""
    fence = None
    for number, line in enumerate(text.splitlines(), start=1):
        match = _FENCE.match(line)
        if fence is None:
            if match:
                fence = match.group(1)
            else:
                yield number, line
        elif (
            match
            and match.group(1)[0] == fence[0]
            and len(match.group(1)) >= len(fence)
            and not match.group(2).strip()
        ):
            fence = None


def _resolve(source: str, written: str) -> tuple[str | None, str | None]:
    """The repository path and fragment a GitHub reader of `source` lands on."""
    location, hash_mark, fragment = written.partition("#")
    location = unquote(location.partition("?")[0])
    if not location:
        target = source
    else:
        base = "" if location.startswith("/") else PurePosixPath(source).parent.as_posix()
        target = _normalize(f"{base}/{location}")
    return target, unquote(fragment) if hash_mark else None


def _normalize(path: str) -> str | None:
    parts: list[str] = []
    for part in path.split("/"):
        if part in ("", "."):
            continue
        if part != "..":
            parts.append(part)
        elif parts:
            parts.pop()
        else:
            return None
    return "/".join(parts)


def _prose_blocks(text: str) -> Iterator[tuple[int, str]]:
    """Keep soft breaks in prose, never join across fences or empty lines."""
    lines = []
    start = 0
    margins = [0]
    for number, line in _prose_lines(text):
        if lines and (not line.strip() or number != start + len(lines)):
            yield start, "\n".join(lines)
            lines = []
        if not line.strip():
            continue
        # A blank line can start another paragraph in a list item. Indented
        # code starts four columns beyond the item's content margin.
        line = line.expandtabs(4)
        indent = len(line) - len(line.lstrip(" "))
        while indent < margins[-1]:
            margins.pop()
        margin = margins[-1]
        if not lines:
            if indent >= margin + 4:
                continue
            start = number
        if marker := _LIST_ITEM.match(line, indent):
            margins.append(marker.end())
        lines.append(line[margin:])
    if lines:
        yield start, "\n".join(lines)


def markdown_references(path: str, text: str) -> Iterator[Reference]:
    """Inline links, reference definitions and images outside code, without a URI scheme."""
    for start, block in _prose_blocks(text):
        prose = _INLINE_CODE.sub(lambda code: re.sub(r"[^\n]", " ", code[0]), block)
        for pattern in (_INLINE_LINK, _DEFINITION):
            number, cursor = start, 0
            for match in pattern.finditer(prose):
                number += prose.count("\n", cursor, match.start())
                cursor = match.start()
                written = match[1] or match[2]
                if written and not _SCHEME.match(written):
                    target, fragment = _resolve(path, written)
                    yield Reference(path, number, written, target, fragment)


def self_url_references(path: str, text: str) -> Iterator[Reference]:
    """Every URL under `SELF_PREFIXES` in any text file, without trailing punctuation."""
    for number, line in enumerate(text.splitlines(), start=1):
        for match in _SELF.finditer(line):
            written = match.group(0).rstrip(".,;:!?")
            path_start = match.start(1) - match.start(0)
            target, fragment = _resolve("", "/" + written[path_start:])
            yield Reference(path, number, written, target, fragment)


def help_link_references(path: str, text: str) -> Iterator[Reference]:
    """One reference per rule of a Profile package whose `docs` starts with `SELF_URL`.

    This is the link the engine prints as a finding's `help_uri` (guide §5.4).
    """
    try:
        package = json.loads(text)
    except ValueError:
        return
    docs = package.get("docs") if isinstance(package, dict) else None
    if not isinstance(docs, str) or not docs.startswith(SELF_URL):
        return
    page = docs.partition("#")[0]
    target, _ = _resolve("", "/" + page[len(SELF_URL):])
    lines = text.splitlines()
    rules = package.get("rules")
    for rule in rules if isinstance(rules, list) else []:
        # `wayfinder get` reports a malformed package; this only skips it.
        rule_id = rule.get("id") if isinstance(rule, dict) else None
        if not isinstance(rule_id, str):
            continue
        declared = f'"id": "{rule_id}"'
        number = next((n for n, line in enumerate(lines, start=1) if declared in line), 1)
        yield Reference(path, number, f"{page}#{rule_id}", target, rule_id)


def code_path_references(path: str, text: str, top: frozenset[str]) -> Iterator[Reference]:
    """Inline code outside fences that reads as a repository path: no space or
    placeholder, and its first segment is a top-level entry of the tree."""
    for number, line in _prose_lines(text):
        for match in _CODE_SPAN.finditer(line):
            written = match.group(1)
            if "..." in written:
                continue
            if written.split("/", 1)[0] in top:
                target, _ = _resolve("", "/" + written.partition("#")[0])
                yield Reference(path, number, written, target, None)


def heading_slugs(text: str) -> frozenset[str]:
    """GitHub's anchor for every ATX heading outside fenced code.

    `### 5.6 Rules and builtins` gives `56-rules-and-builtins`; a repeated
    slug gains `-1`, `-2`.
    """
    slugs: set[str] = set()
    seen: dict[str, int] = {}
    for _, line in _prose_lines(text):
        heading = _HEADING.match(line)
        if not heading:
            continue
        shown = _LINK_TEXT.sub(r"\1", heading.group(1)).lower()
        slug = "".join(
            character for character in shown
            if character.isalnum() or character in " -_"
        ).replace(" ", "-")
        repeats = seen.get(slug, 0)
        seen[slug] = repeats + 1
        slugs.add(slug if repeats == 0 else f"{slug}-{repeats}")
    return frozenset(slugs)


@lru_cache(maxsize=None)
def _readable_slugs(tree: Tree, target: str | None) -> frozenset[str] | None:
    if (
        target is None
        or target not in tree.paths
        or not target.endswith(".md")
        or _unchecked(target)
    ):
        return None
    text = tree.text(target)
    return None if text is None else heading_slugs(text)


def _names_a_heading(tree: Tree, reference: Reference) -> bool:
    """False only when the fragment can be checked and no heading has that slug."""
    slugs = _readable_slugs(tree, reference.target)
    if slugs is None or not reference.fragment:
        return True
    return reference.fragment.lower() in slugs


def _exists(tree: Tree, target: str | None) -> bool:
    return target is not None and (
        target == "" or target in tree.paths or target in tree.directories
    )


def checked_sources(tree: Tree) -> list[str]:
    return sorted(
        path for path in tree.paths
        if PurePosixPath(path).suffix in TEXT_SUFFIXES and not _unchecked(path)
    )


def check(tree: Tree) -> list[Issue]:
    """Apply every rule to every checked source, ordered by source, line, rule."""
    top = frozenset(path.split("/", 1)[0] for path in tree.paths)
    issues: list[Issue] = []

    def report(rule: str, reference: Reference, message: str) -> None:
        issues.append(Issue(rule, reference.source, reference.line, message))

    for path in checked_sources(tree):
        text = tree.text(path)
        if text is None:
            continue
        if path.endswith(".md"):
            # link-resolves, anchor-names-a-heading: a relative Markdown link
            # names a path the tree holds, and its fragment a heading there.
            for ref in markdown_references(path, text):
                if not _exists(tree, ref.target):
                    reason = (
                        "leaves the repository" if ref.target is None
                        else f"names {ref.target}, which does not exist"
                    )
                    report("link-resolves", ref, f"{ref.written} {reason}")
                elif not _names_a_heading(tree, ref):
                    report("anchor-names-a-heading", ref,
                           f"{ref.written}: {ref.target} has no heading #{ref.fragment}")
            # code-path-exists: a repository path written as inline code in
            # knowledge/ exists.
            if path.startswith(CODE_PATH_SOURCES):
                for ref in code_path_references(path, text, top):
                    if not _exists(tree, ref.target):
                        report("code-path-exists", ref,
                               f"`{ref.written}` names a path that does not exist")
        # self-url-resolves: a URL of this repository's `main` names an
        # existing path, and a page's fragment a heading. These ship in
        # artifacts nobody can repair after release.
        for ref in self_url_references(path, text):
            if not _exists(tree, ref.target):
                report("self-url-resolves", ref, f"{ref.written} names a path that does not exist")
            elif not _names_a_heading(tree, ref):
                report("self-url-resolves", ref,
                       f"{ref.written} names a heading {ref.target} does not have")
        # rule-help-link-lands: every rule id of an in-repository Profile
        # package is a heading of the page its `docs` names.
        if PurePosixPath(path).name == PROFILE_PACKAGE:
            for ref in help_link_references(path, text):
                if not _names_a_heading(tree, ref):
                    report("rule-help-link-lands", ref,
                           f"rule {ref.fragment} is not a heading of {ref.target}")
    return sorted(
        issues, key=lambda issue: (issue.source, issue.line, issue.rule, issue.message)
    )


def main(argv: list[str]) -> int:
    """Print `<source>:<line>: <rule>: <message>` per issue, then a count."""
    if argv:
        print("usage: python3 tool/ci/verify-links.py", file=sys.stderr)
        return 2
    tree = read_tree(Path(__file__).resolve().parents[2])
    issues = check(tree)
    for issue in issues:
        print(f"{issue.source}:{issue.line}: {issue.rule}: {issue.message}")
    print(f"{len(issues)} issue(s) in {len(checked_sources(tree))} files")
    return 1 if issues else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
