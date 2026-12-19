#!/usr/bin/env python3
"""Exercise the catalog publisher and, when passed a GSA binary, completion."""

import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import time

PUBLISHER = Path(__file__).resolve().parents[1] / "tools/recipe-catalog.py"
SCAFFOLD = PUBLISHER.with_name("recipe-metadata.py")


def fixture(root, binary):
    repo = root / "repo"
    package = repo / "packages/demo"
    package.mkdir(parents=True)
    (package / ".SRCINFO").write_text(
        "pkgbase = demo\npkgver = 1\npkgrel = 1\narch = any\npkgname = demo-lib\n"
        "depends_x86_64 = glibc\n"
    )
    (package / "PKGBUILD").write_text("pkgname=demo-lib\n")
    subprocess.run([
        sys.executable, SCAFFOLD, "scaffold", package, "--group", "stable",
    ], check=True)
    with (package / "gsa.toml").open("a") as meta:
        meta.write('[stock]\ndemo-lib = "libdemo"\n')

    (package / "LICENSE").write_text("test license")
    (package / "PKGBUILD").chmod(0o755)
    (package / "license-copy").symlink_to("LICENSE")
    (repo / "config").mkdir()
    (repo / "config/build-defaults.conf").write_bytes(b"# defaults\r\n")
    subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
    subprocess.run(["git", "add", "packages", "config"], cwd=repo, check=True)

    def generate(name):
        return subprocess.run([
            sys.executable, PUBLISHER, "--repo", repo, "--output", root / name,
            "--bundle-base-url", "https://example.invalid/bundles", "--gsa", binary,
        ], capture_output=True, text=True)

    for name in ("stage", "repeat"):
        result = generate(name)
        assert result.returncode == 0, result.stderr
    stage = root / "stage"
    assert {p.name: p.read_bytes() for p in stage.iterdir()} == {
        p.name: p.read_bytes() for p in (root / "repeat").iterdir()
    }
    manifest = stage / "manifest.json"
    entry, = json.loads(manifest.read_text())["recipes"]
    assert json.loads(manifest.read_text())["shared"]["config/build-defaults.conf"] == "# defaults\r\n"
    tree = subprocess.check_output(
        ["git", "write-tree", "--prefix=packages/demo/"], cwd=repo, text=True
    ).strip()
    assert entry["source_tree"] == tree
    assert entry["source_links"] == {"license-copy": "LICENSE"}
    assert entry["stock"] == {"demo-lib": "libdemo"}
    assert entry["srcinfo"]["outputs"]["demo-lib"]["depends_x86_64"] == ["glibc"]
    bundle, = stage.glob("*.tar.gz")
    assert hashlib.sha256(bundle.read_bytes()).hexdigest() == entry["bundle"]["sha256"]
    with tarfile.open(bundle) as archive:
        assert set(archive.getnames()) == {".SRCINFO", "PKGBUILD", "gsa.toml", "LICENSE", "license-copy"}
        assert all(member.isfile() for member in archive)
        assert archive.extractfile("license-copy").read() == b"test license"

    def check_manifest():
        return subprocess.run([
            "bash", Path(__file__).with_name("recipe-manifest.sh"), repo,
        ], env=dict(os.environ, GSA_TEST_GSA_BIN=str(binary)), capture_output=True, text=True)

    catalog = repo / "manifest.json"
    catalog.write_bytes(manifest.read_bytes())
    result = check_manifest()
    assert result.returncode == 0, result.stderr
    build = package / "PKGBUILD"
    original_build = build.read_bytes()
    build.write_bytes(original_build + b"# recipe-only change\n")
    subprocess.run(["git", "update-index", "--assume-unchanged", "packages/demo/PKGBUILD"],
                   cwd=repo, check=True)
    result = generate("unstaged")
    assert result.returncode == 1 and "packages/demo/PKGBUILD" in result.stderr, result.stderr
    result = check_manifest()
    assert result.returncode == 1 and "demo" in result.stderr, result.stderr
    build.write_bytes(original_build)
    subprocess.run(["git", "update-index", "--no-assume-unchanged", "packages/demo/PKGBUILD"],
                   cwd=repo, check=True)
    for field, value in (("url", "https://example.invalid/old.tar.gz"), ("sha256", "0" * 64)):
        stale = json.loads(manifest.read_text())
        stale["recipes"][0]["bundle"][field] = value
        catalog.write_text(json.dumps(stale))
        result = check_manifest()
        assert result.returncode == 1 and "demo" in result.stderr, result.stderr
    catalog.write_bytes(manifest.read_bytes())

    (package / "bad-link").symlink_to("/etc/passwd")
    subprocess.run(["git", "add", "packages", "config"], cwd=repo, check=True)
    result = generate("reject")
    assert result.returncode == 1 and "link target must be a tracked file in this recipe" in result.stderr
    assert not (root / "reject").exists()
    (package / "bad-link").unlink()
    for target in ("license-copy", "./LICENSE"):
        (package / "bad-link").symlink_to(target)
        subprocess.run(["git", "add", "packages"], cwd=repo, check=True)
        result = generate("reject")
        assert result.returncode == 1 and "canonical" in result.stderr, result.stderr
        (package / "bad-link").unlink()
    (package / "cycle").symlink_to("cycle")
    subprocess.run(["git", "add", "packages"], cwd=repo, check=True)
    result = generate("reject")
    assert result.returncode == 1 and result.stderr.startswith("recipe-catalog:")
    assert "Traceback" not in result.stderr
    assert not (root / "reject").exists()
    (package / "cycle").unlink()
    subprocess.run(["git", "add", "packages"], cwd=repo, check=True)
    result = generate("reject")
    assert result.returncode == 0, result.stderr
    srcinfo = package / ".SRCINFO"
    original = srcinfo.read_text()
    srcinfo.write_text(original + "source_x86_64 = untracked.patch\n")
    (package / "untracked.patch").touch()
    subprocess.run(["git", "add", "packages/demo/.SRCINFO"], cwd=repo, check=True)
    result = generate("missing")
    assert result.returncode == 1 and "missing from the tracked bundle" in result.stderr
    assert not (root / "missing").exists()
    srcinfo.write_text(original + "install = missing.install\n")
    subprocess.run(["git", "add", "packages/demo/.SRCINFO"], cwd=repo, check=True)
    result = generate("missing-install")
    assert result.returncode == 1 and "install file 'missing.install'" in result.stderr
    assert not (root / "missing-install").exists()
    srcinfo.write_text(original + "changelog = changes.txt\n")
    (package / "changes.txt").touch()
    subprocess.run(["git", "add", "packages/demo/.SRCINFO"], cwd=repo, check=True)
    result = generate("missing-changelog")
    assert result.returncode == 1 and "changelog file 'changes.txt'" in result.stderr
    assert not (root / "missing-changelog").exists()
    srcinfo.write_text(original)
    subprocess.run(["git", "add", "packages/demo/.SRCINFO"], cwd=repo, check=True)
    return manifest


def completion(root, binary, manifest):
    (root / "bin").mkdir()
    curl = root / "bin/curl"
    curl.write_text(
        '#!/bin/sh\necho called >> "$FETCH_LOG"\n'
        'for url do :; done\n'
        'if [ -n "$EXPECTED_URL" ]; then [ "$url" = "$EXPECTED_URL" ] || exit 1; fi\n'
        'case "$url" in *.tar.gz) cat "$BUNDLE";; *) cat "$RESPONSE";; esac\n'
    )
    curl.chmod(0o755)
    config = root / "gsa.conf"
    log = root / "fetch.log"
    env = dict(os.environ, PATH=f"{root}/bin:" + os.environ["PATH"],
               GSA_CONF=str(config), XDG_CACHE_HOME=str(root / "cache"),
               RESPONSE=str(manifest), FETCH_LOG=str(log),
               BUNDLE=str(next(manifest.parent.glob("*.tar.gz"))))

    # A fresh host discovers the published catalog without a checkout.
    config.write_text("")
    fresh = dict(env, XDG_CACHE_HOME=str(root / "fresh-cache"),
                 EXPECTED_URL="https://raw.githubusercontent.com/ZhangDM-520/gsa-recipe/main/manifest.json")
    fresh.pop("GSA_RECIPES_DIR", None)
    assert subprocess.check_output(
        [binary, "--complete", "-S", "demo"], cwd=root, env=fresh, text=True
    ) == "demo\ndemo-lib\n"
    assert log.read_text().splitlines() == ["called"]
    log.unlink()
    config.write_text("recipe_manifest_url = https://example.invalid/manifest.json\n")

    def complete(partial):
        return subprocess.check_output(
            [binary, "--complete", "-S", partial], env=env, text=True
        )

    complete("-f")
    assert not log.exists()
    assert complete("demo") == "demo\ndemo-lib\n"
    assert complete("@st") == "@stable\tgroup stable\n"
    assert log.read_text().splitlines() == ["called"]
    topology = subprocess.check_output([binary, "-Qt"], env=env, text=True)
    assert topology == "demo|packages/demo|stable||\n", topology
    assert log.read_text().splitlines() == ["called"]

    catalog = json.loads(manifest.read_text())
    entry, = catalog["recipes"]
    # Keep the flattened URL and digest for engines predating metadata checks.
    request = {"bundles": {"demo": {**entry, **entry["bundle"]}}, "shared": catalog["shared"], "workers": {"demo": topology.strip()}}

    def stage():
        return subprocess.run(
            [binary, "--stage-recipe-catalog"], env=env, input=json.dumps(request),
            text=True, capture_output=True,
        )

    result = stage()
    assert result.returncode == 0, result.stderr
    staged = Path(result.stdout.strip())
    assert (staged / "packages/demo/PKGBUILD").read_text() == "pkgname=demo-lib\n"
    assert (staged / "config/workers/demo").read_text() == topology.strip()
    assert not (staged / "config/topology.conf").exists()
    assert list(p.name for p in (staged / "packages").iterdir()) == ["demo"]
    assert stage().returncode == 0
    assert log.read_text().splitlines() == ["called", "called"]
    original_bundle = Path(env["BUNDLE"])
    with original_bundle.open("rb") as data, tarfile.open(fileobj=data, mode="r:gz") as archive:
        payload = io.BytesIO()
        with tarfile.open(fileobj=payload, mode="w") as rewritten:
            directory = tarfile.TarInfo("patches/")
            directory.type = tarfile.DIRTYPE
            rewritten.addfile(directory)
            for member in archive:
                rewritten.addfile(member, archive.extractfile(member))
    directory_bundle = gzip.compress(payload.getvalue())
    original_bundle.write_bytes(directory_bundle)
    for fields in (request["bundles"]["demo"], entry["bundle"]):
        fields["sha256"] = hashlib.sha256(directory_bundle).hexdigest()
    result = stage()
    assert result.returncode == 0, result.stderr
    assert (Path(result.stdout.strip()) / "packages/demo/patches").is_dir()
    for fields in (request["bundles"]["demo"], entry["bundle"]):
        fields["sha256"] = "1" * 64
    result = stage()
    assert result.returncode == 2 and "SHA-256 mismatch" in result.stderr
    assert log.read_text().splitlines() == ["called"] * 4

    catalog = json.loads(manifest.read_text())
    cache, = (root / "cache/gsa/catalogs").glob("*.json")
    os.utime(cache, (time.time() - 7200,) * 2)
    manifest.write_text("broken\n")
    assert complete("demo") == "demo\ndemo-lib\n"
    assert log.read_text().splitlines() == ["called"] * 5

    cached_bytes = cache.read_bytes()
    invalid_catalog = {**catalog, "shared": {}}
    manifest.write_text(json.dumps(invalid_catalog) + "\n")
    assert complete("demo") == "demo\ndemo-lib\n"
    assert cache.read_bytes() == cached_bytes
    assert log.read_text().splitlines() == ["called"] * 6

    manifest.write_text(json.dumps(catalog) + "\n")
    url = "https://example.invalid/manifest.json"
    first = subprocess.check_output([binary, "--read-recipe-catalog", url], env=env)
    digest = hashlib.sha256(first).hexdigest()
    manifest.write_text("unavailable\n")
    pinned = subprocess.check_output(
        [binary, "--read-recipe-catalog", url],
        env=dict(env, GSA_RECIPE_CATALOG_SHA256=digest),
    )
    assert pinned == first
    assert log.read_text().splitlines() == ["called"] * 7


def mapped_stock_update(root, binary, manifest):
    package = root / "db/local/demo-lib-1-1"
    package.mkdir(parents=True)
    (package / "desc").write_text("%NAME%\ndemo-lib\n\n%VERSION%\n1-1\n")
    (package / "files").write_text("%FILES%\n")
    identity = package.stat()
    external = root / "db/local/glibc-1-1"
    external.mkdir()
    (external / "desc").write_text("%NAME%\nglibc\n\n%VERSION%\n1-1\n")
    state = root / "state"
    state.mkdir()
    ownership = {"format": 1, "targets": {str((root / "db").resolve()): {
        "owners": {"demo-lib": {
            "recipe": "demo", "version": "0:1-1", "run_id": "fixture",
            "archive_sha256": "0" * 64,
            "identity": {
                "device": identity.st_dev, "inode": identity.st_ino,
                "modified_seconds": identity.st_mtime_ns // 10**9,
                "modified_nanoseconds": identity.st_mtime_ns % 10**9,
            },
        }},
        "graph": {},
    }}}
    ownership_file = state / "ownership.json"
    ownership_file.write_text(json.dumps(ownership))
    subprocess.run(["sudo", "-n", "chown", "0:0", ownership_file], check=True)
    stub = {
        "pacman": (
            '#!/bin/sh\nprintf "%s\n" "$@" > "$PACMAN_ARGS"\n'
            'if [ "$1" = -Sy ]; then exit 0; fi\n'
            'for name do :; done\n'
            '[ "$1" = -Si ] && [ "$name" = libdemo ] || exit 31\n'
            'printf "Version : %s\n" "${STOCK_VERSION:-2-1}"\n'
        ),
        "pacman-conf": '#!/bin/sh\nprintf "%s\n" "$DB_ROOT"\n',
    }
    for name, code in stub.items():
        path = root / "bin" / name
        path.write_text(code)
        path.chmod(0o755)
    manifest.write_text((root / "repeat/manifest.json").read_text())
    env = dict(os.environ, PATH=f"{root}/bin:" + os.environ["PATH"],
               GSA_CONF=str(root / "gsa.conf"), XDG_CACHE_HOME=str(root / "cache"),
               RESPONSE=str(manifest), FETCH_LOG=str(root / "fetch.log"),
               DB_ROOT=str(root / "db"), PACMAN_ARGS=str(root / "pacman.argv"))
    catalog = subprocess.check_output(
        [binary, "--read-recipe-catalog", "https://example.invalid/manifest.json"], env=env
    )
    env["GSA_RECIPE_CATALOG_SHA256"] = hashlib.sha256(catalog).hexdigest()
    manifest.write_text("unavailable\n")
    privileged = ["sudo", "-n", "env", *(f"{key}={env[key]}" for key in (
        "PATH", "GSA_CONF", "XDG_CACHE_HOME", "RESPONSE", "FETCH_LOG", "DB_ROOT",
        "PACMAN_ARGS", "GSA_RECIPE_CATALOG_SHA256",
    ))]
    topology = subprocess.check_output([*privileged, binary, "-Qt"], text=True)
    assert topology == "demo|packages/demo|stable||\n", topology
    result = subprocess.run(
        [*privileged, binary, "-Syu", "--dry-run", "--leaf", "demo", "--config", "custom.conf",
         "--no-build-dir-prompt", "--build-dir", root / "build", "--state-dir", state],
        capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stderr + result.stdout
    assert "libdemo 2-1 is newer than 0:1-1" in result.stderr, result.stderr + result.stdout
    assert "order: demo" in result.stdout
    assert (root / "pacman.argv").read_text().splitlines() == [
        "-Si", "--config", "custom.conf", "libdemo",
    ]
    unreadable = root / "db/local/unreadable-1-1"
    unreadable.mkdir()
    for verb in ("-S", "-Sw"):
        build_options = ["--no-build-dir-prompt", "--build-dir", root / "build"] if verb == "-S" else []
        refusal = subprocess.run(
            [*privileged, "GSA_BUILD_HISTORY=off", binary, verb, "--machine",
             "--config", "custom.conf", *build_options, "--state-dir", state, "demo"],
            capture_output=True, text=True,
        )
        diagnostics = refusal.stderr + refusal.stdout
        assert refusal.returncode == 3, diagnostics
        assert "the installed DB has 1 unreadable entry" in diagnostics, diagnostics
        if verb == "-S":
            assert "rc: 3" in refusal.stdout, diagnostics
    refusal = subprocess.run(
        [*privileged, binary, "-Su", "--dry-run", "--config", "custom.conf", "--state-dir", state],
        capture_output=True, text=True,
    )
    assert refusal.returncode == 3, refusal.stderr + refusal.stdout
    assert "incomplete pacman database" in refusal.stderr, refusal.stderr
    unreadable.rmdir()
    older_stock = subprocess.check_output(
        [*privileged, "STOCK_VERSION=2:0-1", binary, "-Qu", "--machine",
         "--config", "custom.conf", "--state-dir", state],
        text=True,
    )
    assert older_stock == "", older_stock
    workspace = root / "repo"
    (workspace / "config/recipe-store.toml").write_text("version = 1\n")
    local_config = root / "local.conf"
    local_config.write_text(f"project = {workspace}\n")
    local = [*privileged, f"GSA_CONF={local_config}", "env", "-u", "GSA_RECIPE_CATALOG_SHA256", binary]
    options = ["--config", "custom.conf", "--state-dir", state]
    result = subprocess.run(
        [*local, "-Qu", "--machine", *options],
        capture_output=True, text=True,
    )
    assert result.returncode == 0 and result.stdout == "demo\n", result.stderr + result.stdout
    result = subprocess.run(
        [*local, "-Su", "--dry-run", "--leaf", "demo", *options,
         "--no-build-dir-prompt", "--build-dir", root / "build"],
        capture_output=True, text=True,
    )
    assert result.returncode == 0 and "order: demo" in result.stdout, result.stderr + result.stdout
    subprocess.run([*privileged, binary, "-Sy", "--config", "custom.conf"], check=True)
    assert (root / "pacman.argv").read_text().splitlines() == [
        "-Sy", "--noconfirm", "--config", "custom.conf",
    ]


binary = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else "gsa"
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    manifest = fixture(root, binary)
    print("catalog metadata, reproducibility, archive digest, link and missing-input checks passed")
    if len(sys.argv) > 1:
        completion(root, binary, manifest)
        print("completion, topology, sparse staging, cache reuse, digest rejection and pinned replay passed")
        if "--privileged-fixture" in sys.argv[2:]:
            try:
                mapped_stock_update(root, binary, manifest)
            finally:
                state = root / "state"
                if state.exists():
                    subprocess.run(
                        ["sudo", "-n", "chown", "-R", f"{os.getuid()}:{os.getgid()}", state],
                        check=True,
                    )
            print("privileged query, pinned update dry run, stock package mapping and non-interactive sync passed")
