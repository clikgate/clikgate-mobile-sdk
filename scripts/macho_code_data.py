#!/usr/bin/env python3
"""Code and data of a Mach-O 64 object (__TEXT and __DATA sections, no zerofill): raw bytes and gzip -9."""
import gzip, struct, sys
data = open(sys.argv[1], 'rb').read()
magic, cpu, sub, ftype, ncmds, size, flags, _ = struct.unpack_from('<IiiIIIII', data, 0)
assert magic == 0xFEEDFACF, 'not a 64-bit Mach-O'
off, blob = 32, b''
for _ in range(ncmds):
    cmd, cmdsize = struct.unpack_from('<II', data, off)
    if cmd == 0x19:  # LC_SEGMENT_64
        nsects = struct.unpack_from('<I', data, off + 64)[0]
        s = off + 72
        for _ in range(nsects):
            sect, seg = data[s:s+16].rstrip(b'\0'), data[s+16:s+32].rstrip(b'\0')
            addr, sz, foff = struct.unpack_from('<QQI', data, s + 32)
            sflags = struct.unpack_from('<I', data, s + 64)[0]
            if seg in (b'__TEXT', b'__DATA') and (sflags & 0xff) not in (1, 0x0c, 0x12):
                blob += data[foff:foff+sz]
            s += 80
    off += cmdsize
print(f'{len(blob)} {len(gzip.compress(blob, 9))}')
