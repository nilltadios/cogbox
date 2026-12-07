#!/usr/bin/env bash
# Compare every direct dependency in Cargo.toml (normal + dev) with the newest
# stable release on crates.io, libcosmic's pinned commit with upstream, Rust
# toolchain/Containerfile pins with latest stable, Anylinux AppImage tooling
# (quick-sharun and uruntime) with upstream, and the dwarfs-rs PR #1 patch.
# Read-only. Exit 1 if anything is outdated or mismatched.
# Usage: verification/check-dependencies.sh
set -euo pipefail
cd -- "$(dirname -- "$0")/.."

python3 - <<'PY'
import json
import pathlib
import re
import subprocess
import sys
import tomllib
import urllib.request

ROOT = pathlib.Path.cwd()
UA = {"User-Agent": "cogbox-dependency-check/1"}
status = 0


def cmd(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def fetch_json(url):
    if url.startswith("https://api.github.com/"):
        path = url.removeprefix("https://api.github.com/")
        gh = subprocess.run(["gh", "api", path], capture_output=True, text=True)
        if gh.returncode == 0:
            return json.loads(gh.stdout)
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read())


def fetch_text(url):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.read().decode()


manifest = tomllib.loads((ROOT / "Cargo.toml").read_text())
declared = {}
for section in ("dependencies", "dev-dependencies"):
    for name, spec in manifest.get(section, {}).items():
        if isinstance(spec, str):
            declared[name] = spec
        elif isinstance(spec, dict) and "version" in spec:
            declared[name] = spec["version"]

meta = json.loads(cmd("cargo", "metadata", "--locked", "--all-features", "--format-version=1"))
pkgs = {p["id"]: p for p in meta["packages"]}
root_node = next(n for n in meta["resolve"]["nodes"] if n["id"] == meta["resolve"]["root"])
locked_by_name = {}
libcosmic_pinned = ""
for dep in root_node["deps"]:
    p = pkgs[dep["pkg"]]
    locked_by_name[p["name"]] = p["version"]
    if p["name"] == "libcosmic" and p.get("source"):
        libcosmic_pinned = p["source"].rsplit("#", 1)[-1]

for name, req in declared.items():
    locked = locked_by_name.get(name, "")
    data = fetch_json(f"https://crates.io/api/v1/crates/{name}")
    latest = data["crate"].get("max_stable_version") or data["crate"]["max_version"]
    req_parts = req.split(".")
    lat_parts = latest.split(".")
    major_req = req_parts[0]
    minor_req = req_parts[1] if len(req_parts) > 1 else ""
    major_new = lat_parts[0]
    minor_new = lat_parts[1] if len(lat_parts) > 1 else ""
    if (major_req == "0" and minor_req != minor_new) or (major_req != "0" and major_req != major_new):
        mark = "MAJOR"
        status = 1
    elif locked != latest:
        mark = "UPDATE"
        status = 1
    else:
        mark = "ok"
    print(f"{name:<22} req {req:<8} locked {locked:<10} latest {latest:<10} {mark}")

libcosmic_upstream = cmd("git", "ls-remote", "https://github.com/pop-os/libcosmic", "refs/heads/master", "refs/heads/main").splitlines()[0].split()[0]
lc_mark = "ok" if libcosmic_pinned == libcosmic_upstream else "NEWER"
if lc_mark != "ok":
    status = 1
print(f"libcosmic pinned {libcosmic_pinned[:12]} upstream {libcosmic_upstream[:12]} {lc_mark}")

stable_toml = tomllib.loads(fetch_text("https://static.rust-lang.org/dist/channel-rust-stable.toml"))
rust_latest_full = stable_toml["pkg"]["rust"]["version"]
rust_latest_num = rust_latest_full.split()[0]
rustc_ver = cmd("rustc", "--version")
toolchain_ver = tomllib.loads((ROOT / "rust-toolchain.toml").read_text())["toolchain"]["channel"]
containerfile = (ROOT / "packaging" / "Containerfile").read_text()
m_cf = re.search(r"^ARG RUST=(\S+)", containerfile, re.M)
cf_ver = m_cf.group(1) if m_cf else ""
rust_ok = (toolchain_ver == rust_latest_num) and (cf_ver == toolchain_ver) and (f"rustc {toolchain_ver} " in rustc_ver)
rust_mark = "ok" if rust_ok else "NEWER"
if not rust_ok:
    status = 1
print(f"rust: {rustc_ver} (toolchain={toolchain_ver}, Containerfile={cf_ver}, latest stable={rust_latest_full}) {rust_mark}")

build_sh = (ROOT / "packaging" / "build-appimage.sh").read_text()
m_qs = re.search(r"^QS_COMMIT=([0-9a-f]+)", build_sh, re.M)
qs_pinned = m_qs.group(1) if m_qs else ""
qs_latest = fetch_json("https://api.github.com/repos/pkgforge-dev/Anylinux-AppImages/commits?path=useful-tools/quick-sharun.sh&per_page=1")[0]["sha"]
qs_mark = "ok" if qs_pinned == qs_latest else "NEWER"
if qs_mark != "ok":
    status = 1
print(f"quick-sharun pinned {qs_pinned[:12]} upstream {qs_latest[:12]} {qs_mark}")

m_rt = re.search(r"VHSgunzo/uruntime/releases/download/([^/]+)/", build_sh)
rt_pinned = m_rt.group(1) if m_rt else ""
rt_latest = fetch_json("https://api.github.com/repos/VHSgunzo/uruntime/releases/latest")["tag_name"]
rt_mark = "ok" if rt_pinned == rt_latest else "NEWER"
if rt_mark != "ok":
    status = 1
print(f"uruntime pinned {rt_pinned} upstream {rt_latest} {rt_mark}")

dwarfs_pr = fetch_json("https://api.github.com/repos/oxalica/dwarfs-rs/pulls/1")
pr_state = "merged" if dwarfs_pr.get("merged") else dwarfs_pr.get("state", "unknown")
pr_head = dwarfs_pr.get("head", {}).get("sha", "")
m_patch = re.search(r'dwarfs\s*=\s*\{[^}]*rev\s*=\s*"([0-9a-f]+)"', (ROOT / "Cargo.toml").read_text())
patch_rev = m_patch.group(1) if m_patch else ""
if patch_rev:
    pr_ok = (pr_state == "open") and (pr_head == patch_rev)
    pr_mark = "ok (patch still needed)" if pr_ok else "CHECK_PATCH"
    if not pr_ok:
        status = 1
    print(f"dwarfs-rs#1 state={pr_state} pinned={patch_rev[:12]} pr_head={pr_head[:12]} {pr_mark}")

sys.exit(status)
PY
