#!/usr/bin/env python3
"""Shows that our copy of the compiler library runs exactly the same code as the original download.

Usage: check-engine.py <original.dylib> <ours.dylib>
Compares everything iOS loads and links by. Only the tables of names, which nothing uses at run time, may differ.
"""
import struct
import sys


def parts(path):
    data = open(path, 'rb').read()
    magic, _, _, kind, count, _, flags, _ = struct.unpack_from('<8I', data)
    assert magic == 0xfeedfacf, path + ' is not a 64-bit Mach-O file'
    found, place = {'kind and flags': (kind, flags)}, 32
    for _ in range(count):
        command, size = struct.unpack_from('<2I', data, place)
        body = data[place + 8:place + size]
        if command == 0x19:  # LC_SEGMENT_64
            name = body[:16].rstrip(b'\0').decode()
            address, room, start, length, most, now, sections, _ = struct.unpack_from('<4Q4I', body, 16)
            if name != '__LINKEDIT':
                content = data[start:start + length]
                # The first segment starts with the header, whose offsets to the tables differ.
                skip = 32 + struct.unpack_from('<I', data, 20)[0] if start == 0 else 0
                found['segment ' + name] = (address, room, length, most, now, body[64:], content[skip:])
        elif command in (0x80000034, 0x80000033, 0x26):  # chained fixups, exports, function starts
            start, length = struct.unpack_from('<2I', body)
            found[{0x80000034: 'links to other libraries', 0x80000033: 'exported functions', 0x26: 'function starts'}[command]] = data[start:start + length]
        elif command not in (0x2, 0xb, 0x29, 0x1d):  # name tables, data in code, signature
            found.setdefault('command %#x' % command, []).append(body)
        place += size
    return found


old, new = parts(sys.argv[1]), parts(sys.argv[2])
wrong = [name for name in old.keys() | new.keys() if old.get(name) != new.get(name)]
for name in old:
    print('different' if name in wrong else 'same     ', name)
sys.exit('error: the libraries differ in ' + ', '.join(sorted(wrong)) if wrong else 0)
