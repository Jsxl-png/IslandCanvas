# Authorized source port of saoqiang NotificationIconFlight; see ATTRIBUTION.md.
"""Assemble the two position-independent ARM64 targets using libLLVM."""

import json
from pathlib import Path
import re
import struct

ROOT = Path(__file__).resolve().parents[1]
IMPORTS = {
    "libSystem.B.dylib": [
        "dispatch_async_f", "dispatch_after_f", "dispatch_time", "_dispatch_main_q",
    ],
    "libobjc.A.dylib": [
        "objc_msgSend", "objc_getClass", "class_getInstanceMethod",
        "method_getImplementation", "method_getTypeEncoding", "method_getNumberOfArguments",
        "method_getArgumentType",
        "objc_allocateClassPair", "objc_registerClassPair",
        "class_addMethod", "sel_registerName", "objc_retain", "objc_release",
    ],
    "CoreFoundation": [
        "CFPreferencesAppSynchronize", "CFPreferencesGetAppBooleanValue", "CFPreferencesGetAppIntegerValue",
        "CFNotificationCenterGetDarwinNotifyCenter",
        "CFNotificationCenterAddObserver",
    ],
    "CoreGraphics": [
        "CGPathCreateMutable", "CGPathMoveToPoint", "CGPathAddCurveToPoint", "CGPathRelease",
    ],
    "IslandCanvasPort": ["ICNIFTargetAllowed", "ICNIFInstallHook"],
    "Foundation": [],
    "UIKit": [],
    "QuartzCore": ["CACurrentMediaTime"],
}
STATES = (
    "enabled", "booted", "original", "retryCount", "recentIDs",
    "window", "stage", "hosting", "hostedContext", "windowClass",
    "flightCount", "fadeTimes", "fadeValues", "particleEnabled", "danmuEnabled", "islandEnabled",
)


def expand(pac):
    filename = "Host.S"
    strings = {}
    selectors = {}

    def literal(value):
        return strings.setdefault(value, f".Lstring{len(strings)}")

    def selector(name):
        return selectors.setdefault(name, f".Lselector{len(selectors)}")

    def callback(register, label):
        result = [f"adr {register}, .L{label}"]
        if pac:
            result.append(f"paciza {register}")
        return result

    enter = [
        "stp x29,x30,[sp,#-80]!", "mov x29,sp",
        "stp x19,x20,[sp,#16]", "stp x21,x22,[sp,#32]",
        "stp x23,x24,[sp,#48]", "stp x25,x26,[sp,#64]",
    ]
    leave = [
        "ldp x25,x26,[sp,#64]", "ldp x23,x24,[sp,#48]",
        "ldp x21,x22,[sp,#32]", "ldp x19,x20,[sp,#16]",
        "ldp x29,x30,[sp],#80", "ret",
    ]

    def send(name):
        return [f"ldr x1, {selector(name)}", "bl .Limp_objc_msgSend"]

    def lookup_class(name):
        return [f"adr x0, {literal(name)}", "bl .Limp_objc_getClass"]

    code = [".text", ".arch armv8.3-a", ".Lbase:", ".org 4096", "native_start:"]
    src = (ROOT / "Native" / filename).read_text()
    for original in src.splitlines():
        source = re.sub(r"(?:^|\s)//.*$", "", original).strip()
        if not source:
            continue
        instruction, _, value = source.partition(" ")
        value = value.strip()
        parts = [p.strip() for p in value.split(",")]
        if instruction == "FUNC":
            result = [f".L{value}:"]
        elif instruction == "ENTER":
            result = enter
        elif instruction == "LEAVE":
            result = leave
        elif instruction == "CLASS":
            result = lookup_class(value)
        elif instruction == "STR":
            result = lookup_class("NSString") + [f"adr x2, {literal(value)}"] + send("stringWithUTF8String:")
        elif instruction == "CSTR":
            result = [f"adr {parts[0]}, {literal(parts[1])}"]
        elif instruction == "SEND":
            result = send(value)
        elif instruction == "SEL":
            result = [f"ldr {parts[0]}, {selector(parts[1])}"]
        elif instruction == "CALL":
            result = [f"bl .Limp_{value}"]
        elif instruction == "brcall":
            result = [f"b .Limp_{value}"]
        elif instruction == "CALLBACK":
            result = callback(*parts)
        elif instruction in ("CHECK", "CHECK_AND_KEEP", "MAYBE"):
            result = [
                "str x0,[sp,#-16]!", f"ldr x2,{selector(value)}",
                "ldr x0,[sp]",
            ] + send("respondsToSelector:") + ["ldr x15,[sp],#16"]
            if instruction != "CHECK":
                result += ["tst w0,#1", "csel x0,x15,xzr,ne"]
            if instruction == "MAYBE":
                if ":" in value:
                    raise ValueError(f"Set arguments explicitly before calling {value}")
                result += send(value)
        elif instruction == "CALLIMP":
            result = [f"{'blraaz' if pac else 'blr'} {value}"]
        elif instruction == "JUMPIMP":
            result = [f"{'braaz' if pac else 'br'} {value}"]
        elif instruction == "LOAD":
            result = [f"ldr {parts[0]}, .Lvar_{parts[1]}"]
        elif instruction == "SAVE":
            result = [f"adr x15, .Lvar_{parts[0]}", f"str {parts[1]},[x15]"]
        elif instruction == "ADDMETHOD":
            name, label, types = parts
            result = [f"ldr x1, {selector(name)}", "mov x0,x19"] + callback("x2", label)
            result += [f"adr x3,{literal(types)}", "bl .Limp_class_addMethod"]
        elif instruction == "DANMUPATH":
            result = ["bl .LICNIFDanmuPath"]
        elif instruction == "ISLANDANIM":
            result = ["bl .LICNIFStartIslandAnimation"]
        elif instruction == "REAL":
            reg, number = parts
            bits, = struct.unpack("<Q", struct.pack("<d", float(number)))
            result = [f"movz x14,#{bits & 65535}"]
            result += [f"movk x14,#{(bits >> n) & 65535},lsl #{n}" for n in (16,32,48) if (bits >> n) & 65535]
            result.append(f"fmov {reg},x14")
        else:
            result = [source]
        code.extend(result)


    code += [".Lbootstrap:"] + enter + [
        "adr x19,.LselectorNames", "mov x20,x19", "adr x21,.LselectorSlots",
        f"mov w22,#{len(selectors)}", ".LbindSelector:", "ldrsw x0,[x20],#4",
        "add x0,x19,x0", "bl .Limp_sel_registerName", "str x0,[x21],#8",
        "subs w22,w22,#1", "b.ne .LbindSelector",
    ] + leave[:-1] + ["b .Linitializer", ".balign 4", ".LselectorNames:"]
    code += [f".long {literal(name)}-.LselectorNames" for name in selectors]
    uses = set(re.findall(r"\.L(?:imp|slot)_([A-Za-z0-9_]+)", "\n".join(code)))
    order = [name for names in IMPORTS.values() for name in names if name in uses]
    if set(order) != uses:
        raise ValueError(f"Missing imports: {uses - set(order)}")
    for name in order:
        code += [f".Limp_{name}:", f"ldr x16,.Lslot_{name}", "br x16"]
    code += ["native_end:", "strings_start:"]
    for value, label in strings.items():
        code += [label + ":", ".asciz " + json.dumps(value, ensure_ascii=False)]
    code += ["strings_end:", ".balign 4", "init_offsets:", ".long .Lbootstrap-.Lbase",
             ".balign 16384", "data_start:"]
    for name in order:
        code += [f".Lslot_{name}:", ".quad 0"]
    code += ["state_start:"]
    for name in STATES:
        code += [f".Lvar_{name}:", ".quad 0"]
    code += [".LselectorSlots:"]
    for label in selectors.values():
        code += [label + ":", ".quad 0"]
    code += ["state_end:", ".balign 16384", "image_end:"]
    return "\n".join(code) + "\n", set(order)
