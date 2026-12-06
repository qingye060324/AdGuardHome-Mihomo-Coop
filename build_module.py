#!/usr/bin/env python3
"""Build a ready-to-flash Magisk/KernelSU/APatch zip for AdGuardHome (Mihomo 协同版)."""

from __future__ import annotations

import stat
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC_DIR = ROOT / "Adguardhome"
VENDOR_BIN = ROOT / "vendor" / "bin"
DIST_DIR = ROOT / "dist"


def read_version(module_prop: Path) -> str:
    for line in module_prop.read_text(encoding="utf-8").splitlines():
        if line.startswith("version="):
            return line.split("=", 1)[1].strip()
    return "dev"


def add_file_to_zip(zf: zipfile.ZipFile, src: Path, arcname: str, mode: int) -> None:
    data = src.read_bytes()
    if src.suffix == ".sh" or src.name in {"AdGuardHome.yaml", "config.prop", "module.prop"}:
        data = data.replace(b"\r\n", b"\n")
    zi = zipfile.ZipInfo(arcname)
    zi.compress_type = zipfile.ZIP_DEFLATED
    zi.create_system = 3  # Unix
    zi.external_attr = ((stat.S_IFREG | mode) & 0xFFFF) << 16
    zf.writestr(zi, data)


def main() -> int:
    agh_bin = VENDOR_BIN / "AdGuardHome"
    if not agh_bin.is_file():
        print(
            f"[ERROR] Missing AdGuardHome arm64 binary at: {agh_bin}\n"
            "Extract bin/AdGuardHome and bin/data/filters/*.txt from an upstream "
            "AdGuard Home For Android release zip into vendor/bin/ first.",
            file=sys.stderr,
        )
        return 1

    version = read_version(SRC_DIR / "module.prop")
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    out_zip = DIST_DIR / f"AdGuardHome-Mihomo-Coop-{version}.zip"

    written: set[str] = set()
    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for path in sorted(SRC_DIR.rglob("*")):
            if path.is_dir() or path.name == ".gitkeep":
                continue
            rel = path.relative_to(SRC_DIR).as_posix()
            mode = 0o755 if path.suffix == ".sh" else 0o644
            add_file_to_zip(zf, path, rel, mode)
            written.add(rel)

        add_file_to_zip(zf, agh_bin, "bin/AdGuardHome", 0o755)
        written.add("bin/AdGuardHome")

        filters_dir = VENDOR_BIN / "data" / "filters"
        if filters_dir.is_dir():
            for f in sorted(filters_dir.glob("*.txt")):
                arc = f"bin/data/filters/{f.name}"
                if arc not in written:
                    add_file_to_zip(zf, f, arc, 0o644)
                    written.add(arc)

    with zipfile.ZipFile(out_zip, "r") as zf:
        bad = zf.testzip()
        if bad is not None:
            print(f"[ERROR] Corrupt entry in zip: {bad}", file=sys.stderr)
            return 1
        names = zf.namelist()

    print(f"[OK] Built {out_zip} ({out_zip.stat().st_size:,} bytes, {len(names)} files)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
