#!/usr/bin/env python3
"""Build an index and content-addressed recipe bundles without evaluating recipes."""

import argparse
from fnmatch import fnmatchcase
import gzip
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tarfile
import tempfile
import tomllib
from urllib.parse import urlsplit

NAME = re.compile(r"[A-Za-z0-9._+-]+")
POLICY = ("config/build-defaults.conf", "config/abi-exclusions.conf",
          "lib/cups-config", "lib/pgo.sh")
GROUPS = {"git", "stable", "core", "misc", "app", "build-tools"}
MODES = {"stable", "devel", "weekly-snapshot"}


def name_valid(value):
    return (isinstance(value, str) and NAME.fullmatch(value)
            and value not in {".", ".."})


def srcinfo(text, origin):
    base = {}
    section = base
    outputs = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        if not sep or not key.strip():
            raise ValueError(f"{origin}: malformed .SRCINFO line {raw!r}")
        key, value = key.strip(), value.strip()
        if key == "pkgname":
            if not name_valid(value) or value in outputs:
                raise ValueError(f"{origin}: invalid or duplicate pkgname {value!r}")
            section = outputs[value] = {}
        else:
            section.setdefault(key, []).append(value)
    if not outputs:
        raise ValueError(f"{origin}: missing pkgname")
    return {"base": base, "outputs": outputs}


def tracked_inputs(root):
    tree = subprocess.check_output(["git", "write-tree"], cwd=root, text=True).strip()
    listing = subprocess.check_output(
        ["git", "ls-tree", "-rtz", tree, "--", "packages", *POLICY], cwd=root
    )
    files, trees, blobs = {}, {}, {}
    for entry in listing.decode().split("\0"):
        if not entry:
            continue
        metadata, name = entry.split("\t", 1)
        mode, kind, oid = metadata.split()
        path = PurePosixPath(name)
        if kind == "tree":
            if len(path.parts) == 2 and path.parts[0] == "packages":
                trees[path] = oid
        else:
            files[path] = mode
            blobs[path] = oid
    return files, trees, blobs


def snapshot_inputs(root, snapshot, files, blobs):
    # Git diff can ignore assume-unchanged files or apply clean filters.
    for path, oid in blobs.items():
        source = root / path
        if source.is_symlink():
            mode = "120000"
            data = os.fsencode(os.readlink(source))
        else:
            mode = "100755" if source.stat().st_mode & 0o100 else "100644"
            data = regular_file(root, path, files[path]).read_bytes()
        digest = hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()
        if mode != files[path] or digest != oid:
            raise ValueError(f"{path}: stage changed catalog input before publishing")
        target = snapshot / path
        target.parent.mkdir(parents=True, exist_ok=True)
        if mode == "120000":
            target.symlink_to(os.fsdecode(data))
        else:
            target.write_bytes(data)


def regular_file(root, path, mode):
    resolved = root / path
    if mode not in {"100644", "100755"} or resolved.resolve() != resolved:
        raise ValueError(f"{path}: bundle inputs must be regular files without links")
    if not resolved.is_file():
        raise ValueError(f"{path}: bundle input is missing or not a regular file")
    return resolved


def bundle(root, directory, members):
    links = {}
    out = io.BytesIO()
    with gzip.GzipFile(fileobj=out, mode="wb", mtime=0) as compressed:
        with tarfile.open(fileobj=compressed, mode="w", format=tarfile.USTAR_FORMAT) as archive:
            for path, mode in sorted(members.items()):
                source = path
                if mode == "120000":
                    link = os.readlink(root / path)
                    source = PurePosixPath(os.path.normpath(path.parent / link))
                    mode = members.get(source)
                    if (mode not in {"100644", "100755"}
                            or link != os.path.relpath(source, path.parent)):
                        raise ValueError(f"{path}: link target must be a tracked file in this recipe "
                                         "using a canonical relative path without link chains")
                    links[path.relative_to(directory).as_posix()] = link
                data = regular_file(root, source, mode).read_bytes()
                header = tarfile.TarInfo(path.relative_to(directory).as_posix())
                header.size = len(data)
                header.mode = int(mode[-3:], 8)
                archive.addfile(header, io.BytesIO(data))
    return out.getvalue(), links


def validate_packaging_inputs(directory, members, sections, fetched_only):
    fields_by_output = [sections["base"], *sections["outputs"].values()]
    for fields in fields_by_output:
        for key, values in fields.items():
            source_field = key == "source" or key.startswith("source_")
            if not source_field and key not in {"install", "changelog"}:
                continue
            for value in values:
                target = value.split("::", 1)[-1] if source_field else value
                if source_field and "://" in target:
                    continue
                path = PurePosixPath(target)
                if not path.parts or path.is_absolute() or ".." in path.parts:
                    raise ValueError(f"{directory}: invalid local {key} path {target!r}")
                if directory / path in members:
                    continue
                if source_field and any(fnmatchcase(path.name, pattern) for pattern in fetched_only):
                    continue
                raise ValueError(f"{directory}: {key} file {target!r} is missing from the tracked bundle")


def recipe(root, directory, members, base_url):
    def read(member):
        path = directory / member
        return regular_file(root, path, members[path]).read_text()

    metadata = tomllib.loads(read("gsa.toml"))
    recipe_id = metadata.get("id")
    if not name_valid(recipe_id) or recipe_id != directory.name:
        raise ValueError(f"{directory}: id must match the recipe directory")
    groups = metadata.get("groups")
    if (not isinstance(groups, list) or not groups
            or not all(isinstance(group, str) and group in GROUPS for group in groups)
            or len(set(groups)) != len(groups)):
        raise ValueError(f"{directory}: expected a nonempty group list")
    update_mode = metadata.get("update_mode")
    if not isinstance(update_mode, str) or update_mode not in MODES:
        raise ValueError(f"{directory}: expected update_mode in {sorted(MODES)}")
    tags = metadata.get("tags", [])
    if not isinstance(tags, list) or any(
        not isinstance(tag, str) or not tag or any(c in tag for c in ",|\r\n")
        for tag in tags
    ):
        raise ValueError(f"{directory}: invalid tags")
    sections = srcinfo(read(".SRCINFO"), directory)
    fetched_only = (
        [line for line in read("FETCHED-ONLY").splitlines() if line and not line.startswith("#")]
        if directory / "FETCHED-ONLY" in members else []
    )
    validate_packaging_inputs(directory, members, sections, fetched_only)
    stock = metadata.get("stock", {})
    if (not isinstance(stock, dict) or (stock and update_mode != "stable")
            or any(key not in sections["outputs"] or not name_valid(value)
                   for key, value in stock.items())):
        raise ValueError(f"{directory}: invalid stock output mapping")
    payload, links = bundle(root, directory, members)
    digest = hashlib.sha256(payload).hexdigest()
    return {
        "id": recipe_id,
        "path": str(directory),
        "groups": groups,
        "tags": tags,
        "update_mode": update_mode,
        "stock": stock,
        "srcinfo": sections,
        "topology": {key: metadata[key] for key in (
            "checks", "provides", "depends", "external", "provider_overrides"
        ) if key in metadata},
        **({"source_links": links} if links else {}),
        "bundle": {"url": f"{base_url}/{digest}.tar.gz", "sha256": digest},
    }, payload


def publish(root, output, base_url, gsa):
    parsed = urlsplit(base_url)
    if parsed.scheme != "https" or not parsed.hostname or parsed.query or parsed.fragment:
        raise ValueError("bundle base URL must be HTTPS without a query or fragment")
    if output.exists():
        raise ValueError(f"{output}: use a new staging directory")
    files, trees, blobs = tracked_inputs(root)
    with tempfile.TemporaryDirectory() as directory:
        snapshot = Path(directory).resolve()
        snapshot_inputs(root, snapshot, files, blobs)
        export(snapshot, files, trees, output, base_url, gsa)


def export(root, files, trees, output, base_url, gsa):
    recipes = {}
    for path, mode in files.items():
        if path.parts[0] != "packages":
            continue
        if len(path.parts) < 3:
            raise ValueError(f"{path}: expected packages/<recipe-id>/<file>")
        directory = PurePosixPath(*path.parts[:2])
        recipes.setdefault(directory, {})[path] = mode
    if not recipes:
        raise ValueError("no tracked recipes")
    # Detect unconverted paths and metadata before writing any output.
    for directory, members in recipes.items():
        for name in ("gsa.toml", ".SRCINFO", "PKGBUILD"):
            if directory / name not in members:
                raise ValueError(f"{directory}: missing {name} in flat recipe directory")

    shared = {path: regular_file(root, PurePosixPath(path), files[PurePosixPath(path)]).read_bytes().decode("utf-8")
              for path in POLICY if PurePosixPath(path) in files}
    output.mkdir(parents=True)
    try:
        rows = []
        for directory, members in sorted(recipes.items()):
            row, payload = recipe(root, directory, members, base_url.rstrip("/"))
            row["source_tree"] = trees[directory]
            rows.append(row)
            (output / f"{row['bundle']['sha256']}.tar.gz").write_bytes(payload)
        manifest = {"format": 1, "recipes": rows, "shared": shared}
        draft = output / "manifest.pending.json"
        draft.write_text(json.dumps(manifest, indent=2) + "\n")
        subprocess.run([gsa, "--check-recipe-catalog", draft], check=True)
        draft.rename(output / "manifest.json")
    except Exception:
        shutil.rmtree(output)
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--gsa", default="gsa", help="GSA binary with catalog validation")
    parser.add_argument("--bundle-base-url", required=True)
    args = parser.parse_args()
    try:
        publish(args.repo.resolve(), args.output, args.bundle_base_url, args.gsa)
    except (KeyError, OSError, RuntimeError, ValueError, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"recipe-catalog: {exc}\n")


if __name__ == "__main__":
    main()
