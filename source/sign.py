#!/usr/bin/env python3
"""Ad-hoc Mach-O signer matching the format used by previous batches.

Superblob: CodeDirectory (SHA-256, adhoc flag) + empty requirements
+ empty CMS wrapper. Inserts LC_CODE_SIGNATURE into header slack when
absent and extends __LINKEDIT filesize to cover the signature.
Already-signed input is handled: the old signature is stripped
(truncated, __LINKEDIT shrunk, load command removed) before
re-signing, so signing the same file repeatedly does not grow it.
Usage: sign.py <unsigned> <signed> <ident>
"""
import hashlib
import struct
import sys

PAGE = 4096
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D


def parse(data):
    if len(data) < 32 or data[:4] != b"\xcf\xfa\xed\xfe":
        raise SystemExit("not a 64-bit Mach-O (bad magic)")
    ncmds, sizeofcmds = struct.unpack_from("<II", data, 16)
    if 32 + sizeofcmds > len(data):
        raise SystemExit("load commands run past end of file")
    cmds = []
    off = 32
    for _ in range(ncmds):
        if off + 8 > 32 + sizeofcmds:
            raise SystemExit("load command header out of bounds")
        cmd, size = struct.unpack_from("<II", data, off)
        if size < 8 or off + size > 32 + sizeofcmds:
            raise SystemExit(f"bad load command size {size} at {off}")
        cmds.append((cmd, size, off))
        off += size
    return ncmds, sizeofcmds, cmds


def strip_signature(data):
    """Remove an existing LC_CODE_SIGNATURE in place.

    Truncates the signature blob, shrinks __LINKEDIT to match and
    removes the load command, returning the unsigned image.
    Malformed signatures are rejected instead of corrupting output.
    """
    ncmds, sizeofcmds, cmds = parse(data)
    existing = [c for c in cmds if c[0] == LC_CODE_SIGNATURE]
    if not existing:
        return data
    if len(existing) > 1:
        raise SystemExit("multiple LC_CODE_SIGNATURE commands; refusing to sign")
    _, size, cs_off = existing[0]
    if size != 16:
        raise SystemExit(f"unexpected LC_CODE_SIGNATURE size {size}")
    _, _, dataoff, datasize = struct.unpack_from("<IIII", data, cs_off)
    le_off, _, _, le_fileoff, le_filesize = segment(data, cmds, b"__LINKEDIT")
    if not dataoff or not datasize:
        raise SystemExit("LC_CODE_SIGNATURE has empty data range; refusing to sign")
    if dataoff + datasize != len(data):
        raise SystemExit(
            f"signature at {dataoff}+{datasize} is not at end of file "
            f"({len(data)} bytes); refusing to sign")
    if dataoff < le_fileoff or le_fileoff + le_filesize != len(data):
        raise SystemExit("__LINKEDIT does not end at the signature; refusing to sign")
    if data[dataoff:dataoff + 4] != b"\xfa\xde\x0c\xc0":
        raise SystemExit("no superblob magic at signature offset; refusing to sign")
    # Truncate blob, shrink __LINKEDIT, drop the load command
    # (shift later commands up, zero the freed tail).
    del data[dataoff:]
    struct.pack_into("<Q", data, le_off + 48, le_filesize - datasize)
    tail_start = cs_off + 16
    tail_end = 32 + sizeofcmds
    data[cs_off:tail_end - 16] = data[tail_start:tail_end]
    data[tail_end - 16:tail_end] = b"\0" * 16
    struct.pack_into("<II", data, 16, ncmds - 1, sizeofcmds - 16)
    print(f"stripped existing signature: {datasize} bytes at {dataoff}")
    return data


def segment(data, cmds, name):
    for cmd, size, off in cmds:
        if cmd == LC_SEGMENT_64 and data[off + 8:off + 24].split(b"\0")[0] == name:
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", data, off + 24)
            return off, vmaddr, vmsize, fileoff, filesize
    raise SystemExit(f"segment {name} not found")


def sign(unsigned_path, signed_path, ident):
    if not ident:
        raise SystemExit("ident must not be empty")
    with open(unsigned_path, "rb") as f:
        data = strip_signature(bytearray(f.read()))
    ncmds, sizeofcmds, cmds = parse(data)
    text_off, _, text_vmsize, _, _ = segment(data, cmds, b"__TEXT")
    le_off, _, le_vmsize, le_fileoff, le_filesize = segment(data, cmds, b"__LINKEDIT")

    code_limit = len(data)
    n_code = (code_limit + PAGE - 1) // PAGE
    ident_b = ident.encode() + b"\0"
    ident_offset = 88
    hash_offset = ident_offset + len(ident_b) + 2 * 32
    cd_len = hash_offset + n_code * 32
    super_len = 36 + cd_len + 12 + 8
    data_size = (super_len + 7) & ~7

    # Insert LC_CODE_SIGNATURE (any old one was stripped above).
    cs_off = 32 + sizeofcmds
    if cs_off + 16 > len(data) or any(data[cs_off:cs_off + 16]):
        raise SystemExit("no header slack for LC_CODE_SIGNATURE")
    struct.pack_into("<II", data, 16, ncmds + 1, sizeofcmds + 16)
    struct.pack_into("<IIII", data, cs_off, LC_CODE_SIGNATURE, 16, code_limit, data_size)
    # Extend __LINKEDIT to cover signature; vmsize must stay >= filesize.
    new_le_filesize = le_filesize + data_size
    if le_fileoff + new_le_filesize != code_limit + data_size:
        raise SystemExit("__LINKEDIT does not end at end of file; refusing to sign")
    if le_vmsize < new_le_filesize:
        raise SystemExit(
            f"__LINKEDIT vmsize {le_vmsize} too small for signature "
            f"(needs {new_le_filesize}); link with -adhoc_codesign")
    struct.pack_into("<Q", data, le_off + 48, new_le_filesize)

    requirements = struct.pack(">III", 0xFADE0C01, 12, 0)
    cms = struct.pack(">II", 0xFADE0B01, 8)

    cd = bytearray(cd_len)
    struct.pack_into(">IIIIIIIII", cd, 0,
                     0xFADE0C02, cd_len, 0x20400, 0x2,  # magic len version adhoc
                     hash_offset, ident_offset, 2, n_code, code_limit)
    cd[36] = 32          # hashSize
    cd[37] = 2           # hashType SHA-256
    cd[38] = 0           # platform
    cd[39] = 12          # pageSize 2^12
    struct.pack_into(">Q", cd, 72, text_vmsize)  # execSegLimit
    cd[ident_offset:ident_offset + len(ident_b)] = ident_b
    # special slots: -1 zero (no Info.plist), -2 requirements hash
    cd[hash_offset - 64:hash_offset - 32] = hashlib.sha256(requirements).digest()
    for i in range(n_code):
        page = bytes(data[i * PAGE:(i + 1) * PAGE])
        cd[hash_offset + i * 32:hash_offset + (i + 1) * 32] = hashlib.sha256(page).digest()

    superblob = bytearray(data_size)
    struct.pack_into(">III", superblob, 0, 0xFADE0CC0, super_len, 3)
    struct.pack_into(">II", superblob, 12, 0, 36)
    struct.pack_into(">II", superblob, 20, 2, 36 + cd_len)
    struct.pack_into(">II", superblob, 28, 65536, 36 + cd_len + 12)
    superblob[36:36 + cd_len] = cd
    superblob[36 + cd_len:36 + cd_len + 12] = requirements
    superblob[36 + cd_len + 12:36 + cd_len + 20] = cms

    out = bytes(data) + bytes(superblob)
    with open(signed_path, "wb") as f:
        f.write(out)
    print(f"signed {signed_path}: {len(out)} bytes, codeLimit={code_limit}, "
          f"datasize={data_size}, pages={n_code}, ident={ident}")
    print("sha256", hashlib.sha256(out).hexdigest())


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit("usage: sign.py <unsigned> <signed> <ident>")
    sign(sys.argv[1], sys.argv[2], sys.argv[3])
