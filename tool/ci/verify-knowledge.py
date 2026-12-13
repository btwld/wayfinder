#!/usr/bin/env python3
"""Judge `knowledge/` against the Profile packages of this checkout.

Adds no rule and no verdict: `wayfinder validate` decides. A binding cannot
name the commit it ships in, so this binds a copy in a temporary directory.
Why: knowledge/ways-of-working/judge-the-bundle-against-its-own-checkout.md

Usage:
    python3 tool/ci/verify-knowledge.py          # read-only; exit is Wayfinder's
    python3 tool/ci/verify-knowledge.py --fix    # also writes generated index.md files

Exit status: 0 gate PASS, 1 gate FAIL, 2 gate INCOMPLETE or the run could not start.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import traceback
from pathlib import Path

from bitwild_example import cli_json, synthetic_source, with_git

ROOT = Path(__file__).resolve().parents[2]
BUNDLE = "knowledge"
CONFIG = "wayfinder.json"
PACKAGE = "wayfinder-profile.json"
WAYFINDER = ("dart", "run", "wayfinder_cli:wayfinder")


class GateDidNotRun(Exception):
    """The binding could not be built, or Wayfinder printed no report."""


def _json(path: Path) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise GateDidNotRun(f"{path}: {error}") from error


def chain_paths(root: Path, config: dict) -> tuple[str, ...]:
    """Each `source.path` in `wayfinder.json`, then each package's `extends.path`.

    A source or parent in another repository is refused: it would need a fetch.
    """
    paths: list[str] = []
    for profile_id, entry in config["profiles"].items():
        source = entry["source"]
        if source["git"] != ".":
            raise GateDidNotRun(
                f"{CONFIG}: Profile {profile_id} names the source {source['git']}; "
                "this gate binds only packages of this repository."
            )
        # Check the tracked binding before replacing it with a synthetic commit.
        if source.get("ref") != "main":
            raise GateDidNotRun(
                f"{CONFIG}: Profile {profile_id} must name source.ref 'main'."
            )
        path = source["path"]
        while path not in paths:
            paths.append(path)
            parent = _json(root / path / PACKAGE).get("extends")
            if parent is None:
                break
            if "git" in parent:
                raise GateDidNotRun(
                    f"{path}/{PACKAGE}: extends names the repository {parent['git']}; "
                    "this gate binds only packages of this repository."
                )
            path = parent["path"]
    return tuple(paths)


def bind_working_tree(work: Path) -> Path:
    """Commit the working tree's packages once and bind a copy of `knowledge/` to them.

    Returns the copy's root. The tracked `wayfinder.json` is never rewritten.
    """
    if not (ROOT / BUNDLE).is_dir():
        raise GateDidNotRun(f"{BUNDLE}/ does not exist.")
    config = _json(ROOT / CONFIG)
    source_repo, commit = synthetic_source(work, list(chain_paths(ROOT, config)))
    project = work / "project"
    project.mkdir()
    shutil.copytree(ROOT / BUNDLE, project / BUNDLE)
    for entry in config["profiles"].values():
        entry["source"]["git"] = str(source_repo)
        entry["source"]["ref"] = commit
    (project / CONFIG).write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")
    return project


def judge(project: Path, *, fix: bool) -> tuple[dict, int]:
    """Run `get`, then `validate --output=json`; return the report and its exit code.

    `WAYFINDER_DATA_DIR` stays inside the temporary directory. A package that
    does not parse stops `get`, which is exit 2.
    """
    env = with_git(
        {**os.environ, "WAYFINDER_DATA_DIR": str(project.parent / "data")}
    )

    def run(*args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [*WAYFINDER, *args], cwd=ROOT, env=env, text=True, capture_output=True
        )

    got = run("get", str(project))
    if got.returncode != 0:
        raise GateDidNotRun(f"wayfinder get failed ({got.returncode})\n{got.stderr}")
    validated = run(
        "validate",
        str(project / BUNDLE),
        "--output=json",
        *(["--fix"] if fix else []),
    )
    if "{" not in validated.stdout:
        raise GateDidNotRun(
            f"wayfinder validate printed no report ({validated.returncode})\n"
            f"{validated.stderr}"
        )
    return cli_json(validated.stdout), validated.returncode


def copy_back(project: Path, report: dict) -> None:
    """Copy each generated `index.md` that `--fix` wrote into the real `knowledge/`."""
    for path in report.get("fix", {}).get("written", ()):
        if Path(path).name == "index.md":
            shutil.copyfile(project / BUNDLE / path, ROOT / BUNDLE / path)
            print(f"wrote {BUNDLE}/{path}")


def describe(report: dict) -> list[str]:
    """One line per error finding and diagnostic, counts of the rest, then the gate.

    The last line names the chain: `Gate: PASS (bitwild-profile 2026.3, current-truth 1)`.
    """
    gate = report["gate"]["state"]
    profile = report["profile"]
    findings = report["okf"]["report"]["findings"] + profile.get("findings", [])
    lines = []
    for finding in findings:
        if finding["severity"] != "error":
            continue
        lines.append(
            f"{BUNDLE}/{finding['location']['path']}: {finding['id']}: {finding['message']}"
        )
        if "help_uri" in finding:
            lines.append(f"  {finding['help_uri']}")
    for diagnostic in report["diagnostics"]:
        if diagnostic["level"] == "error":
            lines.append(f"{diagnostic['id']}: {diagnostic['message']}")
    advisories = sum(finding["severity"] == "advisory" for finding in findings)
    notes = len(profile.get("summary", [])) + sum(
        diagnostic["level"] == "note" for diagnostic in report["diagnostics"]
    )
    if advisories or notes:
        lines.append(f"Not listed: advisories {advisories}, notes {notes}.")
    chain = ", ".join(
        f"{package['id']} {package['release']}" for package in profile.get("chain", [])
    )
    lines.append(f"Gate: {gate} ({chain or 'no Profile resolved'})")
    return lines


def main(argv: list[str]) -> int:
    if argv not in ([], ["--fix"]):
        print(__doc__.split("Usage:\n", 1)[1], file=sys.stderr)
        return 2
    try:
        with tempfile.TemporaryDirectory(prefix="wayfinder-knowledge-") as tmp:
            project = bind_working_tree(Path(tmp))
            report, exit_code = judge(project, fix=bool(argv))
            copy_back(project, report)
        lines = describe(report)
    except GateDidNotRun as error:
        print(error, file=sys.stderr)
        return 2
    except Exception:
        # Exit 1 is Wayfinder's FAIL. A missing `dart`, a failed `git commit` or
        # an unexpected report stops the gate without a verdict, so it is 2.
        traceback.print_exc()
        return 2
    print("\n".join(lines))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
