#!/usr/bin/env python3
"""Validate every plugin in this source repo and regenerate catalog.toml.

Usage:
  scripts/build-catalog.py            validate, then write catalog.toml and the README table
  scripts/build-catalog.py --check    validate, and fail if either file is out of date
  scripts/build-catalog.py --validate validate only

A plugin is any top-level directory holding a plugin.toml. Catalog format:
https://docs.noctalia.dev/noctalia/plugins/development/workflow/

Timestamps and [[plugin.release]] rows come from git history, so the catalog is only
complete for committed versions. CI regenerates it after every push to main.
"""

import json
import re
import subprocess
import sys
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "catalog.toml"
README = ROOT / "README.md"

ID_SEGMENT = r"[a-z0-9][a-z0-9._-]*"
ID_RE = re.compile(rf"^{ID_SEGMENT}/{ID_SEGMENT}$")
VERSION_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")
MAX_DESCRIPTION = 120
MAX_FILES = 200

# Catalog row fields, in output order. updated_at / added_at are inserted after version.
FIELDS = ["id", "name", "version", "author", "license", "icon", "description",
          "deprecated", "plugin_api", "tags", "dependencies"]

TABLE_START = "<!-- plugins:start -->"
TABLE_END = "<!-- plugins:end -->"


def git(*args: str) -> str | None:
    try:
        out = subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True, check=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    return out.stdout


def plugin_dirs() -> list[Path]:
    return sorted(p.parent for p in ROOT.glob("*/plugin.toml") if not p.parent.name.startswith("."))


def validate(path: Path) -> tuple[dict, list[str]]:
    errors: list[str] = []
    try:
        manifest = tomllib.loads((path / "plugin.toml").read_text())
    except tomllib.TOMLDecodeError as e:
        return {}, [f"plugin.toml does not parse: {e}"]

    for key in ("id", "name", "version", "plugin_api"):
        if key not in manifest:
            errors.append(f"missing required field '{key}'")

    pid = manifest.get("id", "")
    if pid and not ID_RE.match(pid):
        errors.append(f"id '{pid}' must be '<author>/<plugin>', lowercase [a-z0-9._-]")
    elif pid and pid.split("/", 1)[1] != path.name:
        errors.append(f"directory '{path.name}' must match the id after '/' ('{pid.split('/', 1)[1]}')")

    version = manifest.get("version", "")
    if version and not VERSION_RE.match(str(version)):
        errors.append(f"version '{version}' must be MAJOR.MINOR.PATCH without leading zeros")

    api = manifest.get("plugin_api")
    if api is not None and (not isinstance(api, int) or isinstance(api, bool) or api < 1):
        errors.append("plugin_api must be a positive integer")

    if len(manifest.get("description", "")) > MAX_DESCRIPTION:
        errors.append(f"description is longer than {MAX_DESCRIPTION} characters")

    for required in ("README.md", "translations/en.json"):
        if not (path / required).is_file():
            errors.append(f"missing {required}")

    if manifest.get("license", "MIT") != "MIT" and not (path / "LICENSE").is_file():
        errors.append("non-MIT license needs a LICENSE file in the plugin directory")

    files = [f for f in path.rglob("*") if f.is_file()]
    if len(files) > MAX_FILES:
        errors.append(f"{len(files)} files; the limit is {MAX_FILES}")

    return manifest, errors


def history(path: Path) -> list[tuple[str, int, dict]]:
    """(rev, commit time, manifest) for each commit touching the plugin, oldest first."""
    log = git("log", "--reverse", "--format=%H %ct", "--", f"{path.name}/")
    result = []
    for line in (log or "").splitlines():
        rev, ts = line.split()
        text = git("show", f"{rev}:{path.name}/plugin.toml")
        if text is None:
            continue
        try:
            result.append((rev, int(ts), tomllib.loads(text)))
        except tomllib.TOMLDecodeError:
            continue
    return result


def first_time_with(hist, version) -> int | None:
    return next((ts for _, ts, m in hist if m.get("version") == version), None)


def release_rows(hist, tip_api: int) -> list[dict]:
    """The last commit at each plugin_api level below the tip's, newest level first."""
    last: dict[int, tuple[str, dict]] = {}
    for rev, _, m in hist:
        api = m.get("plugin_api")
        if isinstance(api, int) and 0 < api < tip_api and VERSION_RE.match(str(m.get("version", ""))):
            last[api] = (rev, m)
    rows = []
    for api in sorted(last, reverse=True):
        rev, m = last[api]
        row = {"plugin_api": api, "version": m["version"]}
        ts = first_time_with(hist, m["version"])
        if ts is not None:
            row["updated_at"] = ts
        row["rev"] = rev
        rows.append(row)
    return rows


def toml_value(v) -> str:
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, list):
        return "[" + ", ".join(toml_value(x) for x in v) + "]"
    return json.dumps(str(v), ensure_ascii=False)


def table(header: str, row: dict) -> str:
    width = max(len(k) for k in row)
    return "\n".join([header] + [f"{k.ljust(width)} = {toml_value(v)}" for k, v in row.items()])


def catalog_row(path: Path, manifest: dict) -> tuple[dict, list[dict]]:
    row = {}
    for key in FIELDS:
        if key == "deprecated" and not manifest.get(key):
            continue
        if key in manifest:
            row[key] = manifest[key]
        if key == "version":
            hist = history(path)
            updated = first_time_with(hist, manifest["version"])
            if updated is not None:
                row["updated_at"] = updated
            if hist:
                row["added_at"] = hist[0][1]
    return row, release_rows(hist, manifest["plugin_api"])


def render_catalog(entries) -> str:
    parts = ["# Generated by scripts/build-catalog.py from each plugin's plugin.toml. Do not edit."]
    for row, releases in entries:
        parts.append(table("[[plugin]]", row))
        parts.extend(table("  [[plugin.release]]", r).replace("\n", "\n  ") for r in releases)
    return "\n\n".join(parts) + "\n"


def render_readme(entries) -> str | None:
    text = README.read_text()
    if TABLE_START not in text or TABLE_END not in text:
        return None
    lines = ["| Plugin | Version | Description |", "| --- | --- | --- |"]
    for row, _ in entries:
        name = row["id"].split("/", 1)[1]
        lines.append(f"| [{row['name']}]({name}/) (`{row['id']}`) | {row.get('version', '')} "
                     f"| {row.get('description', '')} |")
    before, rest = text.split(TABLE_START, 1)
    after = rest.split(TABLE_END, 1)[1]
    return f"{before}{TABLE_START}\n" + "\n".join(lines) + f"\n{TABLE_END}{after}"


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode not in ("", "--check", "--validate"):
        print(__doc__)
        return 2

    entries, ids, failed = [], set(), False
    for path in plugin_dirs():
        manifest, errors = validate(path)
        if manifest.get("id") in ids:
            errors.append(f"duplicate id '{manifest['id']}'")
        ids.add(manifest.get("id"))
        for e in errors:
            print(f"{path.name}: {e}", file=sys.stderr)
        failed |= bool(errors)
        if not errors:
            entries.append(catalog_row(path, manifest))

    if failed:
        return 1
    print(f"{len(entries)} plugin(s) valid")
    if mode == "--validate":
        return 0

    outputs = [(CATALOG, render_catalog(entries)), (README, render_readme(entries))]
    stale = []
    for target, content in outputs:
        if content is None:
            continue
        current = target.read_text() if target.exists() else ""
        if current != content:
            stale.append(target.name)
            if mode != "--check":
                target.write_text(content)

    if mode == "--check" and stale:
        print(f"out of date: {', '.join(stale)}; run scripts/build-catalog.py", file=sys.stderr)
        return 1
    if stale:
        print(f"wrote {', '.join(stale)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
