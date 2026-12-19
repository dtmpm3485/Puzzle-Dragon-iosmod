#!/usr/bin/env python3
"""Inject PadMod.framework into a decrypted Pad IPA.

Usage: python3 tools/inject.py <decrypted.ipa> [out.ipa]

Adds an LC_LOAD_DYLIB for @rpath/PadMod.framework/PadMod to the main
binary (the game code itself is not modified) and copies the framework
into Payload/pad.app/Frameworks/. The output is unsigned; sign with
ESign before installing.
"""
import os
import struct
import sys
import zipfile

TARGET = "Payload/pad.app/pad"
FRAMEWORK_DIR = "Payload/pad.app/Frameworks/PadMod.framework"
LOAD_PATH = b"@rpath/PadMod.framework/PadMod"


def add_load_command(data: bytes) -> bytes:
    magic, _, _, _, ncmds, sizeofcmds, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != 0xFEEDFACF:
        sys.exit("main binary is not a 64-bit Mach-O")
    if LOAD_PATH in data[:32 + sizeofcmds]:
        print("load command already present")
        return data
    cmd_size = (24 + len(LOAD_PATH) + 1 + 7) & ~7
    header_end = 32 + sizeofcmds
    # First section starts at 0x4000 in current builds; require the new
    # command to fit in the padding before the first section data.
    first_offset = None
    off = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            soff = off + 72
            for _ in range(nsects):
                offset = struct.unpack_from("<I", data, soff + 48)[0]
                if offset and (first_offset is None or offset < first_offset):
                    first_offset = offset
                soff += 80
        off += size
    if first_offset is None or header_end + cmd_size > first_offset:
        sys.exit("no room for a new load command; stop")
    if any(data[header_end:header_end + cmd_size]):
        sys.exit("header padding is not empty; stop")
    out = bytearray(data)
    struct.pack_into("<II", out, header_end, 0xC, cmd_size)  # LC_LOAD_DYLIB
    struct.pack_into("<IIII", out, header_end + 8, 24, 2, 0, 0)
    out[header_end + 24:header_end + 24 + len(LOAD_PATH)] = LOAD_PATH
    struct.pack_into("<I", out, 16, ncmds + 1)
    struct.pack_into("<I", out, 20, sizeofcmds + cmd_size)
    print(f"load command added at {header_end:#x} ({cmd_size} bytes)")
    return bytes(out)


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    src = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else src.rsplit(".", 1)[0] + "_PadMod_Unsigned.ipa"
    framework = os.path.join(os.path.dirname(__file__), "..", "build", "PadMod.framework")
    for name in ("PadMod", "Info.plist"):
        if not os.path.isfile(os.path.join(framework, name)):
            sys.exit(f"{framework}/{name} not found; run ./build.sh first")

    zin = zipfile.ZipFile(src)
    if TARGET not in zin.namelist():
        sys.exit(f"{TARGET} not in IPA; stop")
    pad = add_load_command(zin.read(TARGET))

    with zipfile.ZipFile(out, "w") as zout:
        for info in zin.infolist():
            if info.filename.startswith(FRAMEWORK_DIR + "/"):
                continue
            data = pad if info.filename == TARGET else zin.read(info.filename)
            zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
            zi.compress_type = info.compress_type
            zi.external_attr = info.external_attr
            zi.internal_attr = info.internal_attr
            zi.create_system = info.create_system
            zout.writestr(zi, data)
        for name in ("PadMod", "Info.plist"):
            with open(os.path.join(framework, name), "rb") as f:
                zout.writestr(f"{FRAMEWORK_DIR}/{name}", f.read(),
                              compress_type=zipfile.ZIP_DEFLATED)
        frames_dir = os.path.join(framework, "MenuIconFrames")
        if os.path.isdir(frames_dir):
            for name in sorted(os.listdir(frames_dir)):
                with open(os.path.join(frames_dir, name), "rb") as f:
                    zout.writestr(f"{FRAMEWORK_DIR}/MenuIconFrames/{name}",
                                  f.read(), compress_type=zipfile.ZIP_DEFLATED)
    print(out, os.path.getsize(out))


if __name__ == "__main__":
    main()
