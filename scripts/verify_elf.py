#!/usr/bin/env python3
"""Verify that ELF files and ar archive members are ELF64 little-endian AArch64.

Usage: verify_elf.py [--manifest out.tsv] PATH [PATH ...]

Directories are walked recursively. Only regular files are inspected. For each
file the result is one TSV row: path, kind, checked_members, status.
Exit status is non-zero if any checked ELF object is not ELF64 AArch64.
"""
import argparse
import os
import struct
import sys

EM_AARCH64 = 183
AR_MAGIC = b"!<arch>\n"


def check_elf(data):
    if len(data) < 20 or data[:4] != b"\x7fELF":
        return None
    ei_class = data[4]
    ei_data = data[5]
    e_machine = struct.unpack_from("<H", data, 18)[0] if ei_data == 1 else struct.unpack_from(">H", data, 18)[0]
    return (ei_class == 2 and ei_data == 1 and e_machine == EM_AARCH64), ei_class, e_machine


def iter_ar_members(data):
    """Yield (name, payload) for ELF members of a System V / GNU ar archive."""
    if not data.startswith(AR_MAGIC):
        return
    pos = len(AR_MAGIC)
    longnames = b""
    n = len(data)
    while pos + 60 <= n:
        hdr = data[pos:pos + 60]
        if hdr[58:60] != b"`\n":
            break
        raw_name = hdr[0:16].decode("ascii", "replace").strip()
        try:
            size = int(hdr[48:58].decode("ascii").strip())
        except ValueError:
            break
        payload = data[pos + 60:pos + 60 + size]
        pos += 60 + size + (size & 1)
        if raw_name in ("/", "/SYM64/", "__.SYMDEF", "__.SYMDEF SORTED"):
            continue
        if raw_name == "//":
            longnames = payload
            continue
        if raw_name.startswith("/") and raw_name[1:].isdigit():
            off = int(raw_name[1:])
            end = longnames.find(b"/\n", off)
            if end < 0:
                end = longnames.find(b"\n", off)
            name = longnames[off:end].decode("ascii", "replace") if end >= 0 else raw_name
        else:
            name = raw_name.rstrip("/")
        yield name, payload


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", default="")
    ap.add_argument("--prefix", default="")
    ap.add_argument("paths", nargs="+")
    args = ap.parse_args()

    files = []
    for p in args.paths:
        if os.path.isdir(p):
            for root, _, names in os.walk(p):
                for name in sorted(names):
                    fp = os.path.join(root, name)
                    if os.path.isfile(fp) and not os.path.islink(fp):
                        files.append(fp)
        elif os.path.isfile(p):
            files.append(p)
    files.sort()

    rows = []
    bad = []
    total_members = 0
    for fp in files:
        if args.prefix and fp.startswith(args.prefix):
            rel = os.path.relpath(fp, args.prefix)
        else:
            rel = fp
        with open(fp, "rb") as f:
            data = f.read()
        if data.startswith(AR_MAGIC):
            checked = 0
            ok = True
            bad_members = []
            for mname, payload in iter_ar_members(data):
                res = check_elf(payload)
                if res is None:
                    continue
                checked += 1
                total_members += 1
                if not res[0]:
                    ok = False
                    bad_members.append(f"{mname}(class={res[1]},machine={res[2]})")
            status = "OK" if ok and checked > 0 else ("FAIL:" + ",".join(bad_members[:3]) if not ok else "EMPTY")
            rows.append((rel, "ar", checked, status))
            if status != "OK":
                bad.append((rel, status))
        else:
            res = check_elf(data)
            if res is None:
                continue
            ok = res[0]
            rows.append((rel, "elf", 1, "OK" if ok else f"FAIL(class={res[1]},machine={res[2]})"))
            total_members += 1
            if not ok:
                bad.append((rel, rows[-1][3]))

    if args.manifest:
        with open(args.manifest, "w", encoding="utf-8") as f:
            f.write("# path\tkind\tmembers\tstatus\n")
            for r in rows:
                f.write(f"{r[0]}\t{r[1]}\t{r[2]}\t{r[3]}\n")
    for r in rows:
        print(f"{r[3]}\t{r[1]}\t{r[2]}\t{r[0]}")
    print(f"verify_elf: files={len(rows)} elf_members={total_members} bad={len(bad)}", file=sys.stderr)
    if not rows:
        print("verify_elf: no ELF/ar files found", file=sys.stderr)
        return 2
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
