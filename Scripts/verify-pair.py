"""Verify that signing and export preserved Turnline's original app payload."""

import argparse
import plistlib
import struct
import sys
import zipfile


APP = "Payload/Turnline.app/"
EXECUTABLE = APP + "Turnline"
SIGNING_FILES = {APP + "embedded.mobileprovision", APP + "CodeResources"}
HEADER = struct.Struct("<8I")
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
LC_ENCRYPTION_INFO_64 = 0x2C


def signature_file(name):
    return name in SIGNING_FILES or name.startswith(APP + "_CodeSignature/")


def payload_members(archive):
    files = [item.filename for item in archive.infolist() if item.filename.startswith(APP) and not item.is_dir()]
    if len(files) != len(set(files)) or EXECUTABLE not in files:
        raise ValueError("Invalid Turnline bundle or duplicate files in the IPA.")
    return set(files)


def read_macho(data):
    magic, cpu, subtype, filetype, count, size, flags, reserved = HEADER.unpack_from(data)
    if magic != 0xFEEDFACF or cpu != 0x0100000C or filetype != 2 or HEADER.size + size > len(data):
        raise ValueError("Expected a thin ARM64 Mach-O executable.")
    cursor = HEADER.size
    end = cursor + size
    signature = None
    commands = []
    for _ in range(count):
        if cursor + 8 > end:
            raise ValueError("Incomplete Mach-O load command.")
        command, length = struct.unpack_from("<II", data, cursor)
        if length < 8 or length % 8 or cursor + length > end:
            raise ValueError("Invalid Mach-O load command size.")
        entry = data[cursor:cursor + length]
        cursor += length
        if command == LC_CODE_SIGNATURE:
            start, signature_size = struct.unpack_from("<II", entry, 8)
            if signature_size:
                if signature is not None or start < end or start + signature_size > len(data) or any(data[start + signature_size:]):
                    raise ValueError("Invalid Mach-O signature placement.")
                signature = start
            elif start:
                raise ValueError("Invalid empty Mach-O signature command.")
            continue
        if command == LC_ENCRYPTION_INFO_64 and struct.unpack_from("<I", entry, 16)[0]:
            raise ValueError("Use the Xcode export before App Store encryption.")
        if command == LC_SEGMENT_64 and entry[8:24].rstrip(b"\0") == b"__LINKEDIT":
            # The signer can adjust __LINKEDIT's virtual and file sizes for the signature.
            entry = entry[:32] + bytes(8) + entry[40:48] + bytes(8) + entry[56:]
        commands.append(entry)
    if cursor != end:
        raise ValueError("Mach-O header and load commands disagree.")
    return (magic, cpu, subtype, filetype, flags, reserved), commands, end, signature


def verify_executable(signed, unsigned):
    signed_header, signed_commands, signed_end, signature = read_macho(signed)
    unsigned_header, unsigned_commands, unsigned_end, unsigned_signature = read_macho(unsigned)
    if signed_header != unsigned_header or signed_commands != unsigned_commands:
        raise ValueError("Executable load commands differ beyond signing.")
    if signature is None or unsigned_signature is not None:
        raise ValueError("Expected an App Store signature and an unsigned Release executable.")
    begin = max(signed_end, unsigned_end)
    # Signature removal can trim trailing alignment padding along with the signature blob.
    if signed[begin:signature].rstrip(b"\0") != unsigned[begin:].rstrip(b"\0"):
        raise ValueError("The executable's signature-free payload changed.")


def verify_pair(signed_path, unsigned_path):
    with zipfile.ZipFile(signed_path) as signed, zipfile.ZipFile(unsigned_path) as unsigned:
        source = payload_members(signed)
        destination = payload_members(unsigned)
        if not any(signature_file(name) for name in source):
            raise ValueError("The App Store IPA contains no app signing envelope.")
        if {name for name in source if not signature_file(name)} != destination:
            raise ValueError("The app file list differs beyond signing files.")
        for name in sorted(destination - {EXECUTABLE}):
            data = signed.read(name)
            if data[:4] in {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}:
                raise ValueError("Expected a single executable in Turnline's static app bundle.")
            if data != unsigned.read(name):
                raise ValueError(f"App resource changed: {name.removeprefix(APP)}")
        verify_executable(signed.read(EXECUTABLE), unsigned.read(EXECUTABLE))
        info = plistlib.loads(signed.read(APP + "Info.plist"))
        print(f"Bundle: {info['CFBundleIdentifier']}")
        print(f"Version: {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})")
        print(f"Verified identical contents for {len(destination) - 1} non-signing files.")
        print("Verified identical ARM64 executable payload after excluding signing data.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("signed")
    parser.add_argument("unsigned")
    args = parser.parse_args()
    try:
        verify_pair(args.signed, args.unsigned)
    except (ValueError, KeyError, OSError, struct.error, zipfile.BadZipFile) as error:
        sys.exit(f"IPA comparison failed: {error}")
