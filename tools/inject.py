#!/usr/bin/env python3
"""Inject PadMod.framework into a decrypted Pad IPA.

Usage: python3 tools/inject.py <decrypted.ipa> [out.ipa]

Patches the HP subtraction to branch to a cave stub that reads a config
byte in a new __DATA,__padcfg section (written by the framework UI),
adds an LC_LOAD_DYLIB for @rpath/PadMod.framework/PadMod, and copies
the framework into Payload/pad.app/Frameworks/. Runtime code patching
is blocked by code signing on stock iOS, so the patch is in the file
and only the config byte changes at runtime. The output is unsigned;
sign with ESign before installing.
"""
import os
import struct
import sys
import zipfile

TARGET = "Payload/pad.app/pad"
FRAMEWORK_DIR = "Payload/pad.app/Frameworks/PadMod.framework"
LOAD_PATH = b"@rpath/PadMod.framework/PadMod"


# 23.6.1 layout. The stub lives in the zero padding after __oslogstring
# at the end of the __TEXT page; the config byte sits in a zerofill
# section appended to __DATA (framework writes it, stub reads it).
SITE = 0x563F58            # sub x8, x8, x21 (file offset == vmaddr-0x100000000)
SITE_ORIGINAL = 0xCB150108
STUB = 0x110C020
STUB_VMADDR = 0x100000000 + STUB
CFG_VMADDR = 0x102CDBC00
STUB_WORDS = [
    0xF000DE69,  # adrp x9, cfg@PAGE
    0x39700129,  # ldrb w9, [x9, #0xc00]
    0x340000E9,  # cbz w9, off
    0xD3607F9C,  # lsl x28, x28, #32
    0xAA08039C,  # orr x28, x28, x8
    0xF10006BF,  # cmp x21, #1
    0x9A9CA3FC,  # csel x28, xzr, x28, ge
    0x17D15FCA,  # b 0x100563f64 (max-HP clamp)
    0xCB150108,  # off: sub x8, x8, x21
    0xAB1C811C,  # adds x28, x8, x28, lsl #32
    # b.cond/cbz/tbnz only reach +-1MB and the cave is ~11MB from the
    # sites, so OFF paths use an inverted short branch over an
    # unconditional B (range +-128MB). Flags/registers are untouched.
    0x17D15FC6,  # b 0x100563f60 (original b.mi, flags still live)
    0x17D15FC5,  # b 0x100563f60
    # Combo-absorb bypass stub (entered from 0x56383c, flags from the
    # threshold compare still live; ldrb/cbnz do not touch them).
    0xF000DE69,  # adrp x9, cfg@PAGE
    0x39700129,  # ldrb w9, [x9, #0xc00]
    0x35000049,  # cbnz w9, skip
    0x5400004A,  # b.ge fall (combo at/below threshold: absorb)
    0x17D15E1A,  # skip: b 0x1005638c8
    0x17D15DF7,  # fall: b 0x100563840 (absorb path)
    # void / attribute-absorb / damage-absorb / second-attribute stubs,
    # same inverted-branch shape: cbnz skip, inv-cond fall, b skip, b fall.
    0xF000DE69, 0x39700129, 0x35000049, 0x5400004A, 0x17D15DB6, 0x17D15CD3,
    0xF000DE69, 0x39700129, 0x35000049, 0x5400004A, 0x17D15DBD, 0x17D15DB6,
    0xF000DE69, 0x39700129, 0x35000049, 0x5400004A, 0x17D15E55, 0x17D15E0B,
    0xF000DE69, 0x39700129, 0x35000049, 0x35000048, 0x17D16013, 0x17D15FEF,
    # gimmick-filter call stub (OFF: call it; ON: mov x0, x21), then
    # shield (cbz x25) and guts (tbnz w8, #0) stubs, inverted shape.
    0xf000de69, 0x39700129, 0x35000069, 0x97d15c39, 0x17d15f4f, 0xaa1503e0, 0x17d15f4d,
    0xf000de69, 0x39700129, 0x35000049, 0x35000059, 0x17d15f93, 0x17d15f82,
    0xf000de69, 0x39700129, 0x35000049, 0x36000048, 0x17d1603f, 0x17d16001,
    0xf000de69, 0x39700429, 0x34000049, 0x52800001, 0x6dba2beb, 0x17d422c1,
    0xf000de69, 0x3970092a, 0x3400010a, 0x39700d2a, 0x3500006a, 0x39c1700a, 0x39300d2a, 0x5280002a, 0x3901700a, 0x14000005, 0x39700d2a, 0x3400006a, 0x3901700a, 0x39300d3f, 0x6db63bef, 0x17d3c1fc, 0xf000de69, 0x3970092a, 0x3400010a, 0x39700d2a, 0x3500006a, 0x39c1700a, 0x39300d2a, 0x5280002a, 0x3901700a, 0x14000005, 0x39700d2a, 0x3400006a, 0x3901700a, 0x39300d3f, 0xd10343ff, 0x17d3bc0c,
]
SITE2 = 0x56383C           # b.lt past the combo-absorb block
SITE2_ORIGINAL = 0x5400046B
STUB2_VMADDR = STUB_VMADDR + 48

# (site, original word, branch to config-gated bypass stub)
EXTRA_SITES = [
    (0x5633c4, 0x54001c6b, 0x142ea329),
    (0x563768, 0x540000eb, 0x142ea246),
    (0x5638d4, 0x5400094b, 0x142ea1f1),
    (0x56407c, 0x34000488, 0x142ea00d),
    (0x563e10, 0x97fffcea, 0x142ea0ae),
    (0x563efc, 0x34000239, 0x142ea07a),
    (0x564110, 0x37000768, 0x142e9ffb),
    (0x614c28, 0x6dba2beb, 0x142bdd3b),
    (0x5fc954, 0x6db63bef, 0x142c3df6),
    (0x5fb1d4, 0xd10343ff, 0x142c43e6),
]


def patch_binary(data: bytes) -> bytes:
    out = bytearray(data)
    site_word = struct.unpack_from("<I", out, SITE)[0]
    branch = 0x14000000 | (((STUB_VMADDR - (0x100000000 + SITE)) // 4) & 0x3FFFFFF)
    if site_word == branch:
        print("stub branch already present")
    elif site_word == SITE_ORIGINAL:
        struct.pack_into("<I", out, SITE, branch)
    else:
        sys.exit(f"unexpected word at patch site: {site_word:#x}; stop")
    site2_word = struct.unpack_from("<I", out, SITE2)[0]
    branch2 = 0x14000000 | (((STUB2_VMADDR - (0x100000000 + SITE2)) // 4) & 0x3FFFFFF)
    if site2_word == branch2:
        print("combo-absorb branch already present")
    elif site2_word == SITE2_ORIGINAL:
        struct.pack_into("<I", out, SITE2, branch2)
    else:
        sys.exit(f"unexpected word at combo-absorb site: {site2_word:#x}; stop")
    for site, original, branch in EXTRA_SITES:
        word = struct.unpack_from("<I", out, site)[0]
        if word == branch:
            continue
        if word != original:
            sys.exit(f"unexpected word at {site:#x}: {word:#x}; stop")
        struct.pack_into("<I", out, site, branch)
    cave = bytes(out[STUB:STUB + 4 * len(STUB_WORDS)])
    stub_bytes = struct.pack("<%dI" % len(STUB_WORDS), *STUB_WORDS)
    if cave == stub_bytes:
        print("stub already present")
    elif any(cave):
        sys.exit("stub cave is not empty; stop")
    else:
        out[STUB:STUB + len(stub_bytes)] = stub_bytes

    # Append a __padcfg zerofill section to the __DATA segment command,
    # shifting later load commands into the header padding.
    ncmds, sizeofcmds = struct.unpack_from("<II", out, 16)
    off = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", out, off)
        if cmd == 0x19 and out[off + 8:off + 16] == b"__DATA\x00\x00":
            nsects = struct.unpack_from("<I", out, off + 64)[0]
            for j in range(nsects):
                soff = off + 72 + j * 80
                if out[soff:soff + 8] == b"__padcfg":
                    print("__padcfg section already present")
                    return bytes(out)
            header_end = 32 + sizeofcmds
            if any(out[header_end:header_end + 80]):
                sys.exit("no room for __padcfg section header; stop")
            insert_at = off + size
            tail = bytes(out[insert_at:header_end])
            out[insert_at + 80:header_end + 80] = tail
            sect = bytearray(80)
            sect[0:8] = b"__padcfg"
            sect[16:22] = b"__DATA"
            struct.pack_into("<QQ", sect, 32, CFG_VMADDR, 16)
            struct.pack_into("<I", sect, 52, 4)   # align 2^4
            struct.pack_into("<I", sect, 64, 1)   # S_ZEROFILL
            out[insert_at:insert_at + 80] = sect
            struct.pack_into("<I", out, off + 4, size + 80)
            struct.pack_into("<I", out, off + 64, nsects + 1)
            struct.pack_into("<I", out, 20, sizeofcmds + 80)
            print("__padcfg section added")
            return bytes(out)
        off += size
    sys.exit("__DATA segment not found; stop")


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
    pad = add_load_command(patch_binary(zin.read(TARGET)))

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
