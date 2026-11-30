#!/usr/bin/env python3
"""Scaffold recipe-local GSA metadata and report optional archive evidence."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile


def declaration(recipe_id, groups, tags):
    fields = {"id": recipe_id, "groups": groups}
    if tags:
        fields["tags"] = tags
    return "".join(f"{key} = {json.dumps(value)}\n" for key, value in fields.items())


def validate_recipe(recipe):
    for name in ("PKGBUILD", ".SRCINFO"):
        if not (recipe / name).is_file():
            raise ValueError(f"{recipe / name} is required")
    if (recipe / "gsa.toml").exists() or (recipe / "gsa.toml").is_symlink():
        raise ValueError(f"{recipe / 'gsa.toml'} already exists")


def scaffold(recipe, recipe_id, groups, tags):
    with (recipe / "gsa.toml").open("x", encoding="utf-8") as manifest:
        manifest.write(declaration(recipe_id, groups, tags))


def archive_evidence(recipe, archive):
    def tar(*args):
        return subprocess.check_output(["bsdtar", args[0], str(archive.resolve()), *args[1:]])

    def capabilities(text, fields):
        rows = (line.strip().partition(" = ") for line in text.splitlines())
        return {value for key, sep, value in rows if sep and value and key in fields}

    pkginfo = tar("-xOf", ".PKGINFO").decode()
    names = capabilities(pkginfo, {"pkgname"})
    if len(names) != 1:
        raise ValueError("archive must declare exactly one pkgname")
    output = names.pop()
    sections = {None: {}}
    section = sections[None]
    for line in (recipe / ".SRCINFO").read_text().splitlines():
        if line.lstrip().startswith("#"):
            continue
        key, sep, value = line.strip().partition("=")
        if not sep:
            continue
        key, value = key.strip(), value.strip()
        if key == "pkgname":
            section = sections.setdefault(value, {})
        else:
            section.setdefault(key, set()).add(value)
    if output not in sections:
        raise ValueError(f"archive output {output} does not belong to {recipe}")
    for key, archive_key in (("depends", "depend"), ("provides", "provides")):
        declared = set()
        for field in (key, f"{key}_x86_64"):
            declared.update(sections[output].get(field, sections[None].get(field, set())))
        declared.discard("")
        packaged = capabilities(pkginfo, {archive_key})
        for value in sorted(packaged - declared):
            print(f".PKGINFO candidate {key} {value}")
        for value in sorted(declared - packaged):
            print(f".SRCINFO {key} {value} absent from this archive")

    for member in tar("-tf").decode().splitlines():
        if not member.startswith(("usr/bin/", "usr/lib/", "usr/libexec/", "opt/")) or member.endswith("/"):
            continue
        # Read the archive stream and inspect ELF bytes without materializing
        # archive paths or following links onto the host filesystem.
        with tempfile.TemporaryFile() as payload:
            with subprocess.Popen(
                ["bsdtar", "-xOf", str(archive.resolve()), "--", member],
                stdout=subprocess.PIPE,
            ) as process:
                magic = process.stdout.read(4)
                if magic != b"\x7fELF":
                    process.terminate()
                    process.wait()
                    continue
                payload.write(magic)
                while chunk := process.stdout.read(1024 * 1024):
                    payload.write(chunk)
                if process.wait():
                    raise ValueError(f"could not read archive member {member}")
            payload.seek(0)
            dynamic = subprocess.check_output(
                ["readelf", "-dW", f"/proc/self/fd/{payload.fileno()}"],
                pass_fds=(payload.fileno(),),
                text=True,
            )
            for line in dynamic.splitlines():
                if "(NEEDED)" in line or "(SONAME)" in line:
                    print(f"{member}: {line.strip()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    init = sub.add_parser("scaffold")
    init.add_argument("recipe", type=Path)
    init.add_argument("--id")
    init.add_argument("--group", action="append", required=True)
    init.add_argument("--tag", action="append", default=[])
    migrate = sub.add_parser("migrate")
    migrate.add_argument("store", type=Path)
    evidence = sub.add_parser("evidence")
    evidence.add_argument("recipe", type=Path)
    evidence.add_argument("archive", type=Path)
    args = parser.parse_args()
    try:
        if args.action == "scaffold":
            validate_recipe(args.recipe)
            scaffold(args.recipe, args.id or args.recipe.resolve().name, args.group, args.tag)
        elif args.action == "evidence":
            archive_evidence(args.recipe, args.archive)
        else:
            topology = args.store / "config/topology.conf"
            records = []
            for number, line in enumerate(topology.read_text().splitlines(), 1):
                if not line.strip() or line.lstrip().startswith("#"):
                    continue
                parts = line.strip().split("|")
                if len(parts) not in (4, 5):
                    raise ValueError(f"{topology}:{number}: expected id|path|groups|edges[|tags]")
                recipe_id, path, groups, _, *tag_field = parts
                tags = [tag for tag in tag_field[0].split(",") if tag] if tag_field else []
                recipe = args.store / path
                if not recipe.resolve().is_relative_to(args.store.resolve()):
                    raise ValueError(f"recipe path escapes store: {path}")
                records.append((recipe, recipe_id, groups.split(","), tags))
            for recipe, _, _, _ in records:
                validate_recipe(recipe)
            for recipe, recipe_id, groups, tags in records:
                scaffold(recipe, recipe_id, groups, tags)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
