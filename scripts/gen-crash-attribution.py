#!/usr/bin/env python3
"""Crash attribution map for Rig (design 2026-12-reliability, section 2.3).

Build step (a Rig target build phase, after linking):

    gen-crash-attribution.py --map <link map> --binary <Rig executable> \
        --output <Rig.app>/Contents/Resources/CrashAttribution.json [--configuration Debug]

Xcode pre-links every SwiftPM target into Build/Products/<Config>/<Target>.o, so the
object file a symbol comes from names its target. Symbols in __TEXT are grouped into
address ranges per module (only __TEXT,__text), relative to the image base, which is how .ips frames give
`imageOffset`. Only ranges and the image UUID are written; no symbol names.

Check (CI and release):

    gen-crash-attribution.py --verify-app <Rig.app> [--configuration Debug]

compares the map's UUID with `dwarfdump --uuid Contents/MacOS/Rig` and checks that
every module target has at least one range.
"""

import argparse
import json
import os
import re
import struct
import subprocess
import sys

# SwiftPM target name -> module ID (RigModuleID in CoreKit). Everything else is core:
# CoreKit, CoreUI, RigIPC, RecoveryKit, PlatformCBridge, the Modules umbrella and the
# app target's own sources.
TARGET_MODULES = {
    "WindowManager": "windowManager",
    "WindowSwitcher": "windowSwitcher",
    "ScreenCapture": "screenCapture",
    "Clipboard": "clipboard",
    "AudioControl": "audioControl",
    "DisplayControl": "display",
    "KeepAwake": "keepAwake",
    "MenuBarManager": "menuBar",
    "SystemMonitor": "systemMonitor",
    "InputControl": "input",
    "MacOSTweaks": "macosTweaks",
    "AppUninstaller": "appUninstaller",
    "CrashLab": "crashLab",
}
# Compiled out of Release builds.
DEBUG_ONLY_TARGETS = {"CrashLab"}
CORE_TARGETS = {"CoreKit", "CoreUI", "RigIPC", "RecoveryKit", "PlatformCBridge", "Modules"}
CORE = "core"

LC_SEGMENT_64 = 0x19
LC_UUID = 0x1B
CPU_TYPE_ARM64 = 0x0100000C


def fail(message):
    print(f"error: gen-crash-attribution: {message}", file=sys.stderr)
    sys.exit(1)


def warn(message):
    print(f"warning: gen-crash-attribution: {message}", file=sys.stderr)


def parse_link_map(path):
    objects = {}
    sections = []
    symbols = []
    mode = None
    object_line = re.compile(r"^\[\s*(\d+)\]\s+(.*)$")
    symbol_line = re.compile(r"^(0x[0-9A-Fa-f]+)\s+(0x[0-9A-Fa-f]+)\s+\[\s*(\d+)\]\s")
    with open(path, "r", encoding="utf-8", errors="replace") as handle:
        for raw in handle:
            line = raw.rstrip("\n")
            if line.startswith("# Object files:"):
                mode = "objects"
                continue
            if line.startswith("# Sections:"):
                mode = "sections"
                continue
            if line.startswith("# Symbols:"):
                mode = "symbols"
                continue
            if line.startswith("# Dead Stripped Symbols:"):
                mode = "dead"
                continue
            if line.startswith("#") or not line.strip():
                continue
            if mode == "objects":
                match = object_line.match(line)
                if match:
                    objects[int(match.group(1))] = match.group(2).strip()
            elif mode == "sections":
                parts = line.split()
                if len(parts) >= 4 and parts[0].startswith("0x"):
                    start = int(parts[0], 16)
                    sections.append((start, start + int(parts[1], 16), parts[2], parts[3]))
            elif mode == "symbols":
                match = symbol_line.match(line)
                if match:
                    symbols.append((int(match.group(1), 16), int(match.group(2), 16), int(match.group(3))))
    return objects, sections, symbols


def target_of(object_path):
    """The SwiftPM target an object file belongs to, or None."""
    if object_path.endswith(")"):
        # A static library member, e.g. libfoo.a(bar.o): not a Rig target.
        return None
    base = os.path.basename(object_path)
    if not base.endswith(".o"):
        return None
    return base[:-2]


def read_macho(path):
    """(uuid, __TEXT vmaddr) of the arm64 slice."""
    with open(path, "rb") as handle:
        data = handle.read()
    offset = 0
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic in (0xCAFEBABE, 0xCAFEBABF):
        wide = magic == 0xCAFEBABF
        count = struct.unpack_from(">I", data, 4)[0]
        entry_size = 32 if wide else 20
        chosen = None
        for index in range(count):
            base = 8 + index * entry_size
            cputype = struct.unpack_from(">i", data, base)[0]
            if wide:
                slice_offset = struct.unpack_from(">Q", data, base + 8)[0]
            else:
                slice_offset = struct.unpack_from(">I", data, base + 8)[0]
            if cputype == CPU_TYPE_ARM64 or chosen is None:
                chosen = slice_offset
        if chosen is None:
            fail(f"{path}: empty universal binary")
        offset = chosen
    magic = struct.unpack_from("<I", data, offset)[0]
    if magic != 0xFEEDFACF:
        fail(f"{path}: not a 64-bit Mach-O file")
    ncmds = struct.unpack_from("<I", data, offset + 16)[0]
    cursor = offset + 32
    uuid = None
    text_vmaddr = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, cursor)
        if cmd == LC_UUID:
            raw = data[cursor + 8:cursor + 24].hex().upper()
            uuid = f"{raw[0:8]}-{raw[8:12]}-{raw[12:16]}-{raw[16:20]}-{raw[20:32]}"
        elif cmd == LC_SEGMENT_64:
            name = data[cursor + 8:cursor + 24].split(b"\0", 1)[0].decode()
            if name == "__TEXT":
                text_vmaddr = struct.unpack_from("<Q", data, cursor + 24)[0]
        cursor += cmdsize
    if uuid is None or text_vmaddr is None:
        fail(f"{path}: no LC_UUID or __TEXT segment")
    return uuid, text_vmaddr


def required_targets(configuration):
    is_debug = (configuration or "").lower().startswith("debug")
    return {name for name in TARGET_MODULES if is_debug or name not in DEBUG_ONLY_TARGETS}


def build_map(map_path, binary_path, configuration):
    objects, sections, symbols = parse_link_map(map_path)
    if not objects or not symbols:
        fail(f"{map_path}: no objects or symbols; is LD_GENERATE_MAP_FILE on?")
    uuid, image_base = read_macho(binary_path)

    module_of_file = {}
    seen_targets = set()
    for index, path in objects.items():
        target = target_of(path)
        if target is None:
            module_of_file[index] = CORE
            continue
        if target in TARGET_MODULES:
            module_of_file[index] = TARGET_MODULES[target]
            seen_targets.add(target)
        else:
            module_of_file[index] = CORE
            if "/Products/" in path and target not in CORE_TARGETS:
                warn(f"{target}.o looks like a SwiftPM target but is not in TARGET_MODULES; counted as core")

    # Frames point into executable code only. Other __TEXT sections (__const, __cstring,
    # __swift5_*) are laid out per section, which would only fragment the ranges.
    text = [(start, end) for start, end, segment, section in sections
            if segment == "__TEXT" and section == "__text"]

    def in_text(address):
        return any(start <= address < end for start, end in text)

    entries = sorted(
        (address, size, module_of_file.get(index, CORE))
        for address, size, index in symbols
        if size > 0 and in_text(address)
    )

    ranges = []
    current = None
    for address, size, module in entries:
        start = address - image_base
        end = start + size
        if current and current["module"] == module and start >= current["start"]:
            current["end"] = max(current["end"], end)
            continue
        if current and current["module"] != CORE:
            ranges.append(current)
        current = {"module": module, "start": start, "end": end}
    if current and current["module"] != CORE:
        ranges.append(current)

    covered = {item["module"] for item in ranges}
    missing = []
    for target in sorted(required_targets(configuration)):
        module = TARGET_MODULES[target]
        if target not in seen_targets or module not in covered:
            missing.append(target)
    if missing:
        fail("no code ranges for module target(s) " + ", ".join(missing)
             + " in the link map; check TARGET_MODULES and the SwiftPM targets")

    # Known module ids, for attributing by queue label. A Debug-only target links as an
    # empty object in Release; leave it out there.
    required = required_targets(configuration)
    modules = sorted({TARGET_MODULES[target] for target in seen_targets
                      if target in required or TARGET_MODULES[target] in covered})
    return {"uuid": uuid, "imageBase": image_base, "modules": modules, "ranges": ranges}


def dwarfdump_uuid(binary):
    output = subprocess.run(
        ["xcrun", "dwarfdump", "--uuid", binary], check=True, capture_output=True, text=True
    ).stdout
    for line in output.splitlines():
        match = re.match(r"UUID:\s+([0-9A-Fa-f-]+)\s+\((\w+)\)", line)
        if match and match.group(2) == "arm64":
            return match.group(1).upper()
    fail(f"dwarfdump found no arm64 UUID in {binary}")


def verify_app(app, configuration):
    path = os.path.join(app, "Contents", "Resources", "CrashAttribution.json")
    binary = os.path.join(app, "Contents", "MacOS", "Rig")
    if not os.path.isfile(path):
        fail(f"{path} is missing")
    with open(path, "r", encoding="utf-8") as handle:
        attribution = json.load(handle)
    expected = dwarfdump_uuid(binary)
    if attribution.get("uuid", "").upper() != expected:
        fail(f"CrashAttribution.json uuid {attribution.get('uuid')} != executable UUID {expected}")
    covered = {item["module"] for item in attribution.get("ranges", [])}
    missing = [TARGET_MODULES[target] for target in sorted(required_targets(configuration))
               if TARGET_MODULES[target] not in covered]
    if missing:
        fail("CrashAttribution.json has no ranges for " + ", ".join(missing))
    print(f"CrashAttribution.json: uuid {expected} matches; {len(attribution['ranges'])} ranges "
          f"covering {len(covered)} modules")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--map")
    parser.add_argument("--binary")
    parser.add_argument("--output")
    parser.add_argument("--configuration", default=os.environ.get("CONFIGURATION", "Release"))
    parser.add_argument("--verify-app")
    args = parser.parse_args()

    if args.verify_app:
        verify_app(args.verify_app, args.configuration)
        return
    if not (args.map and args.binary and args.output):
        parser.error("--map, --binary and --output are required")
    if not os.path.isfile(args.map):
        fail(f"{args.map} does not exist; set LD_GENERATE_MAP_FILE=YES and LD_MAP_FILE_PATH")

    result = build_map(args.map, args.binary, args.configuration)
    os.makedirs(os.path.dirname(args.output), exist_ok=True)
    temporary = args.output + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(result, handle, separators=(",", ":"), sort_keys=True)
        handle.write("\n")
    os.replace(temporary, args.output)
    print(f"CrashAttribution.json: uuid {result['uuid']}, {len(result['ranges'])} ranges, "
          f"modules {', '.join(result['modules'])}")


if __name__ == "__main__":
    main()
