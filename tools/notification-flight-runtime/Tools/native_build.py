#!/usr/bin/env python3
"""Emit the notification-flight native assembly integration; no link/package step."""
from pathlib import Path
import argparse
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tools"))
from assemble import expand


def native_source(pac: bool) -> str:
    source, _ = expand(pac)
    source = source.replace(".arch armv8.3-a\n", "")
    source = source.replace(".Lbase:\n.org 4096\nnative_start:\n", "")
    # Resolve framework imports as normal dyld external calls, rather than
    # retaining the source plugin's hand-linked import-slot image format.
    source = re.sub(
        r"(?m)^\.Limp_[A-Za-z0-9_]+:\nldr x16,\.Lslot_[A-Za-z0-9_]+\nbr x16$", "", source
    )
    source = re.sub(
        r"(?m)\b(bl|b) \.Limp_([A-Za-z0-9_]+)",
        lambda m: f"{m[1]} _{m[2]}", source,
    )
    # _dispatch_main_q is a C global; access it using a Darwin GOT relocation.
    source = re.sub(
        r"(?m)^([ \t]*)ldr (x[0-9]+),\s*\.Lslot__dispatch_main_q$",
        lambda m: f"{m[1]}adrp {m[2]}, __dispatch_main_q@GOTPAGE\n"
                  f"{m[1]}ldr {m[2]}, [{m[2]}, __dispatch_main_q@GOTPAGEOFF]",
        source,
    )
    # Translate ELF-style literal/ADR pseudos into Darwin page relocations.
    source = re.sub(
        r"(?m)^([ \t]*)adr (x[0-9]+),\s*(\.L[A-Za-z0-9_]+)$",
        lambda m: f"{m[1]}adrp {m[2]}, {m[3]}@PAGE\n"
                  f"{m[1]}add {m[2]}, {m[2]}, {m[3]}@PAGEOFF",
        source,
    )
    source = re.sub(
        r"(?m)^([ \t]*)ldr ([xw][0-9]+),\s*(\.L[A-Za-z0-9_]+)$",
        lambda m: f"{m[1]}adrp {m[2] if m[2].startswith('x') else 'x17'}, {m[3]}@PAGE\n"
                  f"{m[1]}ldr {m[2]}, [{m[2] if m[2].startswith('x') else 'x17'}, {m[3]}@PAGEOFF]",
        source,
    )
    # The application dylib uses Mach-O's constructor section, not custom
    # init-offset data or fixed-address executable-image layout.
    source = re.sub(
        r"(?m)^\.balign 4\ninit_offsets:\n\.long \.Lbootstrap-\.Lbase\n", "", source
    )
    before, marker, data = source.partition("\n.balign 16384\ndata_start:\n")
    if not marker:
        raise ValueError("generated data marker missing")
    data = data.split("\n.balign 16384\nimage_end:", 1)[0]
    data = data.replace("state_start:\n", "")
    data = re.sub(r"(?m)^\.Lslot_[A-Za-z0-9_]+:\n\.quad 0\n", "", data)
    # 64-bit selectors/state use scaled PAGEOFF loads and acquire/release
    # accesses. Declare their natural alignment in this input Mach-O section;
    # another object's layout or the constructor section cannot supply it.
    source = before + "\n.section __DATA,__data\n.p2align 3\n" + data
    source += "\n.text\n.p2align 2\n.LICNIFDanmuPath:\nb _ICNIFDanmuPath\n"
    source += "\n.text\n.p2align 2\n.LICNIFStartIslandAnimation:\nb _ICNIFStartIslandAnimation\n"
    source += "\n.text\n.globl _ICNIFCleanupEmptyOverlayNative\n_ICNIFCleanupEmptyOverlayNative:\nb .LcleanupEmptyOverlay\n"
    source += "\n.section __DATA,__mod_init_func,mod_init_funcs\n.p2align 3\n.quad _ICNIFNotificationFlightModuleInit\n"
    source += "\n.text\n.globl _ICNIFNotificationFlightModuleInit\n"
    source += "_ICNIFNotificationFlightModuleInit:\nb .Lbootstrap\n"
    return source


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=("arm64", "arm64e"), default="arm64")
    parser.add_argument("--check-only", action="store_true", help="expand and validate, write nothing")
    parser.add_argument("--emit-assembly", type=Path, help="write generated Darwin assembly only")
    parser.add_argument("--emit-universal", type=Path, help="emit one preprocessed .S file for arm64 + arm64e")
    parser.add_argument("--output", type=Path, help="compile one Mach-O object (not linked or packaged)")
    parser.add_argument("--clang", default="clang", help="clang executable used with --output")
    args = parser.parse_args()
    if args.emit_universal:
        newline = chr(10)
        universal = ("#if defined(__arm64e__)" + newline + native_source(True) +
                     "#else" + newline + native_source(False) + "#endif" + newline)
        args.emit_universal.parent.mkdir(parents=True, exist_ok=True)
        args.emit_universal.write_text(universal)
        print(args.emit_universal)
        return
    text = native_source(args.arch == "arm64e")
    if args.check_only:
        print(f"PASS: {args.arch} native assembly expansion ({len(text.splitlines())} lines)")
        return
    if args.emit_assembly:
        args.emit_assembly.parent.mkdir(parents=True, exist_ok=True)
        args.emit_assembly.write_text(text)
        print(args.emit_assembly)
        return
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        assembly = args.output.with_suffix(".s")
        assembly.write_text(text)
        target = "arm64e-apple-ios16.0" if args.arch == "arm64e" else "arm64-apple-ios16.0"
        subprocess.run([args.clang, "-target", target, "-c", str(assembly), "-o", str(args.output)], check=True)
        print(args.output)
        return
    parser.error("choose --check-only, --emit-assembly, or --output")


if __name__ == "__main__":
    main()
