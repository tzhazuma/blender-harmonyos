#!/usr/bin/env python3
"""Audit DT_NEEDED + undefined symbols of an OpenHarmony native .so inside a .hap.

For every DT_NEEDED entry: the library must be either packaged inside the HAP
(libs/<abi>/) or present in the OHOS sysroot stub library directory. Every
strong (non-weak) undefined symbol must be exported by one of the NEEDED
libraries; weak undefined symbols are reported but allowed to be unresolved.
"""
import argparse
import subprocess
import sys
from pathlib import Path


def run(cmd):
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"command failed ({p.returncode}): {' '.join(cmd)}\n{p.stderr[-800:]}")
    return p.stdout


def needed_of(readelf, so):
    out = run([readelf, "-d", str(so)])
    libs = []
    for line in out.splitlines():
        if "(NEEDED)" in line and "[" in line and "]" in line:
            libs.append(line.split("[", 1)[1].split("]", 1)[0].strip())
    return libs


def defined_dynamic(nm, lib):
    out = run([nm, "-D", "--defined-only", str(lib)])
    syms = set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3:
            syms.add(parts[2])
        elif len(parts) == 2:
            syms.add(parts[1])
    return syms


def undefined_dynamic(nm, so):
    out = run([nm, "-D", "--undefined-only", str(so)])
    strong, weak = set(), set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        typ, name = parts[-2], parts[-1]
        if typ == "U":
            strong.add(name)
        elif typ in ("w", "v"):
            weak.add(name)
    return strong, weak


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--so", required=True)
    ap.add_argument("--nm", required=True)
    ap.add_argument("--readelf", required=True)
    ap.add_argument("--packaged-dir", required=True, help="dir with libs extracted from the .hap (libs/<abi>)")
    ap.add_argument("--sysroot-dir", required=True, help="OHOS NDK sysroot stub lib dir")
    ap.add_argument("--extra-dir", action="append", default=[])
    ap.add_argument("--require-packaged", action="append", default=[])
    ap.add_argument("--out-json", default="")
    a = ap.parse_args()

    so = Path(a.so)
    packaged = Path(a.packaged_dir)
    search = {"packaged": packaged, "sysroot": Path(a.sysroot_dir)}
    for i, d in enumerate(a.extra_dir):
        search[f"extra{i}"] = Path(d)

    needed = needed_of(a.readelf, so)
    resolved = {}
    missing = []
    for lib in needed:
        for kind, d in search.items():
            cand = d / lib
            if cand.is_file():
                resolved[lib] = (kind, str(cand))
                break
        else:
            missing.append(lib)

    for req in a.require_packaged:
        if not (packaged / req).is_file():
            print(f"FAIL: required packaged library {req} not found in {packaged}")
            return 1

    defined = set()
    per_lib = {}
    for lib, (kind, path) in resolved.items():
        syms = defined_dynamic(a.nm, path)
        per_lib[lib] = {"source": kind, "defined": len(syms)}
        defined |= syms

    strong, weak = undefined_dynamic(a.nm, so)
    unresolved = sorted(s for s in strong if s not in defined)
    unresolved_weak = sorted(s for s in weak if s not in defined)
    all_syms = run([a.nm, str(so)]).splitlines()

    print(f"so: {so} ({so.stat().st_size} bytes)")
    print(f"exported+local symbols in .so: {len(all_syms)}")
    print("NEEDED libraries:")
    for lib in needed:
        if lib in resolved:
            kind, path = resolved[lib]
            print(f"  OK   {lib:28s} [{kind:8s}] exports={per_lib[lib]['defined']} path={path}")
        else:
            print(f"  MISS {lib}")
    print(f"strong undefined: {len(strong)} (resolved {len(strong) - len(unresolved)}, unresolved {len(unresolved)})")
    print(f"weak undefined:   {len(weak)} (unresolved {len(unresolved_weak)})")
    if unresolved_weak:
        print("  weak unresolved:", ", ".join(unresolved_weak[:20]))
    if unresolved:
        print("UNRESOLVED STRONG SYMBOLS:")
        for s in unresolved[:80]:
            print("  ", s)
    if a.out_json:
        import json
        Path(a.out_json).write_text(json.dumps({
            "so": str(so), "size": so.stat().st_size, "symbols_total": len(all_syms),
            "needed": {l: per_lib.get(l, {"source": "MISSING"}) for l in needed},
            "strong_undefined": len(strong), "strong_unresolved": unresolved,
            "weak_undefined": len(weak), "weak_unresolved": unresolved_weak,
        }, indent=2))

    if missing or unresolved:
        print("FAIL: NEEDED/undefined symbol audit failed")
        return 1
    print("OK: all NEEDED libraries found and every strong undefined symbol is resolved")
    return 0


if __name__ == "__main__":
    sys.exit(main())
