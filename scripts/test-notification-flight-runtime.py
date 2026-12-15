#!/usr/bin/env python3
"""Source-only integration/regeneration checks for NotificationIconFlight runtime."""
from hashlib import sha256
from pathlib import Path
import argparse
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
PORT = ROOT / "tools/notification-flight-runtime"
sys.path.insert(0, str(PORT / "Tools"))
from native_build import native_source

SOURCES = (
    "src/ICNIFHost.S",
    "src/ICNIFPortSupport.m",
    "src/ICNIFDanmuPath.m",
    "src/ICNIFIslandAnimation.m",
    "src/ICNIFTrailEffect.m",
)
ASSET = ROOT / "layout/Library/MobileSubstrate/DynamicLibraries/IslandCanvasNotificationFlight.bundle/Danmu.png"
NOTICE = ROOT / "ThirdParty/NotificationIconFlight/NOTICE.md"
NOTICE_SHA256 = "63c7dc5434574031c0251e013959263f8ce119385689bc8eaa4f97ffc1fa30e2"
ASSET_SHA256 = "8e29c3c8caa8e0314aa4a458dd361638263b3b2ab92c1ccd8524bea7a103b112"


def require(ok: bool, message: str) -> None:
    if not ok:
        raise SystemExit("FAIL: " + message)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clang", default="clang-16")
    parser.add_argument("--llvm-mc", default="llvm-mc")
    parser.add_argument("--sdk", type=Path, default=None,
                        help="explicit iOS SDK path enables native checks; default is portable source checks only")
    args = parser.parse_args()

    for pac in (False, True):
        require("\n.section __DATA,__data\n.p2align 3\n" in native_source(pac),
                "64-bit state and selector input section declares 8-byte alignment")
    print("PASS: both native data sections declare natural 64-bit alignment")

    makefile = (ROOT / "Makefile").read_text()
    tweak = "include $(THEOS_MAKE_PATH)/tweak.mk"
    require(tweak in makefile, "root tweak.mk include exists")
    before_tweak = makefile.split(tweak, 1)[0]
    for source in SOURCES:
        require(source in before_tweak, "root Makefile includes " + source)
        require((ROOT / source).is_file(), "source exists: " + source)
    require("CoreFoundation" in before_tweak and "IslandCanvas_FRAMEWORKS" in before_tweak,
            "CoreFoundation is linked before tweak.mk")
    require("IslandCanvas_LIBRARIES = substrate" in before_tweak,
            "existing Substrate linkage remains enabled")
    require("IslandCanvas_CFLAGS = -fobjc-arc" in before_tweak,
            "runtime retains ARC build setting")
    print("PASS: five-source / CoreFoundation / Substrate / ARC inclusion")

    require(ASSET.is_file(), "dylib-adjacent bundle stages Danmu.png in layout")
    require(sha256(ASSET.read_bytes()).hexdigest() == ASSET_SHA256,
            "staged Danmu.png matches prepared resource")
    require(ASSET.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"), "staged asset is PNG")
    require("IslandCanvasNotificationFlight.bundle" in (ROOT / "src/ICNIFDanmuPath.m").read_text(),
            "runtime resolves bundle relative to its own dylib")
    path_source = (ROOT / "src/ICNIFDanmuPath.m").read_text()
    require("dladdr" in path_source and "/var/jb" not in path_source and "/var/roothide" not in path_source,
            "resource resolution is scheme-neutral and contains no fixed root path")
    require(NOTICE.is_file() and sha256(NOTICE.read_bytes()).hexdigest() == NOTICE_SHA256,
            "ThirdParty NOTICE provenance remains unchanged")
    print("PASS: rootless/roothide resource staging and NOTICE identity")

    generator = PORT / "Tools/native_build.py"
    with tempfile.TemporaryDirectory(prefix="icnif-regenerate-") as temp:
        emitted = Path(temp) / "ICNIFHost.S"
        subprocess.run([sys.executable, str(generator), "--emit-universal", str(emitted)], check=True)
        require(emitted.read_bytes() == (ROOT / "src/ICNIFHost.S").read_bytes(),
                "checked-in universal assembly is reproducible from local DSL")
    print("PASS: generated universal assembly regeneration equivalence")

    host = (PORT / "Native/Host.S").read_text()
    bridge = (ROOT / "src/ICNIFPortSupport.m").read_text()
    require("CALL ICNIFTargetAllowed" in host and "ICNIFTargetAllowed(void)" in bridge,
            "both runtime bootstrap and hook policy are present")
    for predicate in ('getuid() != 501', 'geteuid() != 501',
                      'com.apple.springboard', 'SpringBoard',
                      '/System/Library/CoreServices/SpringBoard.app/SpringBoard',
                      'MediaRemoteUI'):
        require(predicate in bridge, "exact SpringBoard/mobile policy: " + predicate)
    require('STR IslandEnabled' in host and 'STR Enabled' in host and
            'SAVE islandEnabled,xzr' in host and 'SAVE danmuEnabled,xzr' in host,
            "independent opt-in defaults and sync-failure fail-closed behavior")
    require("method_setImplementation(" not in bridge and "MSHookMessageEx" in bridge and
            "class_addMethod" in bridge,
            "hook bridge chains on exact class without mutating superclass IMP")
    require("_ICNIFCleanupEmptyOverlayNative" in (ROOT / "src/ICNIFHost.S").read_text() and
            "ICNIFCleanupEmptyOverlayNative" in (ROOT / "src/ICNIFIslandAnimation.m").read_text(),
            "assembly cleanup export matches Objective-C callback")
    print("PASS: exact host guard, fail-closed preferences, safe hook/cleanup bridge")

    if args.sdk is None:
        for tool in (PORT / "Tools/assemble.py", generator):
            compile(tool.read_text(), str(tool), "exec")
        print("PASS: local reproducible generation tools compile")
        print("NOT RUN: native assembly/Objective-C checks (pass --sdk explicitly)")
        return
    require(args.sdk.is_dir(), "SDK exists: " + str(args.sdk))
    objc_files = ("ICNIFPortSupport.m", "ICNIFDanmuPath.m",
                  "ICNIFIslandAnimation.m", "ICNIFTrailEffect.m")
    for arch in ("arm64", "arm64e"):
        triple = arch + "-apple-ios16.0"
        assembly = native_source(arch == "arm64e")
        subprocess.run([args.llvm_mc, "--triple=" + triple, "--filetype=null", "-"],
                       input=assembly, text=True, check=True)
        print("PASS: " + arch + " generated assembly syntax")
        for filename in objc_files:
            subprocess.run([args.clang, "-target", triple, "-isysroot", str(args.sdk),
                            "-fobjc-arc", "-fblocks", "-fsyntax-only",
                            "-Wall", "-Werror", "-Wno-unused-parameter", "-Wno-deprecated-declarations",
                            str(ROOT / "src" / filename)], check=True)
        print("PASS: " + arch + " Objective-C syntax (4 files, SDK)")

    for tool in (PORT / "Tools/assemble.py", generator):
        compile(tool.read_text(), str(tool), "exec")
    print("PASS: local reproducible generation tools compile")


if __name__ == "__main__":
    main()
