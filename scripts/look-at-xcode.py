#!/usr/bin/env python3
"""Shows how a CPIO archive ("odc") from standard input stores files with several names.

Usage: ditto -c --keepParent <Xcode.app> - | look-at-xcode.py
       look-at-xcode.py --unpack <Content of an .xip>
"""
import collections, lzma, stat, struct, sys

if sys.argv[1:2] == ["--unpack"]:
    # Takes the archive out of "pbzx".
    with open(sys.argv[2], "rb") as file:
        size = chunk = struct.unpack(">Q", file.read(12)[4:])[0]
        while size == chunk:
            size, packed = struct.unpack(">QQ", file.read(16))
            data = file.read(packed)
            sys.stdout.buffer.write(lzma.decompress(data) if data[:4] == b"\xfd7zX" else data)
    sys.exit()
if sys.argv[1:2] == ["--odd"]:
    # Which files, read as a module map, would give one single error on their first letter?
    import os, re, subprocess
    tried = 0
    for folder, _, files in os.walk(sys.argv[2]):
        for name in files:
            path = os.path.join(folder, name)
            if os.path.islink(path) or not os.path.getsize(path):
                continue
            data = open(path, "rb").read(200_000)
            bare = re.sub(rb"/\*.*?\*/|//[^\n]*", b" ", data, flags=re.S).strip()
            if data[:1].isspace() or data[:2] in (b"//", b"/*") or len(bare.split()) > 3 and not name.endswith("modulemap"):
                continue
            tried += 1
            run = subprocess.run(["xcrun", "clang", "-fmodules", "-fmodule-map-file=" + path, "-fsyntax-only", "-x", "c", "/dev/null"], capture_output=True, text=True)
            errors = [line for line in run.stderr.splitlines() if " error: " in line]
            if errors and ":1:1: error: expected module declaration" in errors[0]:
                print(len(errors), os.lstat(path).st_nlink, os.path.getsize(path), path[len(sys.argv[2]):], data[:50])
    print("tried", tried)
    sys.exit()

MARK = b"/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/"
source, count, shown = sys.stdin.buffer, 0, 0
groups, everything = collections.defaultdict(list), collections.Counter()
while True:
    head = source.read(76)
    if head[:6] != b"070707":
        sys.exit(f"Not a header after {count} entries: {head!r}")
    dev, ino, mode, links = (int(head[at:at + 6], 8) for at in (6, 12, 18, 36))
    name = source.read(int(head[59:65], 8))[:-1]
    size = int(head[65:76], 8)
    start, left = source.read(min(size, 100)), size - min(size, 100)
    while left:
        left -= len(source.read(min(left, 1 << 20)))
    if name == b"TRAILER!!!":
        break
    count += 1
    if count < 6:
        print(head, name)
    everything[dev, ino] += 1
    if stat.S_ISREG(mode):
        groups[dev, ino].append((name, links, size, start))
    if name.endswith(b"iPhoneOS.sdk/usr/include/module.modulemap") or name.endswith(b"iPhoneOS.sdk/usr/include/sys/types.h"):
        print("LOOK", head, name, start)
print("entries:", count, "different numbers:", len(everything), "numbers used by several entries:", sum(n > 1 for n in everything.values()))
several = [group for group in groups.values() if len(group) > 1]
print("regular files with a shared number:", len(several), "groups,", sum(map(len, several)), "names")
print("body with the first only:", sum(g[0][2] > 0 and not any(x[2] for x in g[1:]) for g in several),
      "with the last only:", sum(g[-1][2] > 0 and not any(x[2] for x in g[:-1]) for g in several),
      "with all, the same size:", sum(len({x[2] for x in g}) == 1 and g[0][2] > 0 for g in several),
      "with all, the same start:", sum(len({x[3] for x in g}) == 1 and g[0][2] > 0 for g in several))
print("link count other than the names seen:", sum(any(x[1] != len(g) for x in g) for g in groups.values()))
inside = [g for g in several if any(MARK in x[0] for x in g)]
print("groups with the iOS SDK:", len(inside), "where the first name is outside it:", sum(MARK not in g[0][0] for g in inside))
for group in inside[:3] + [g for g in several if len({x[2] for x in g}) > 1][:3]:
    print("GROUP")
    for name, links, size, start in group:
        print("  ", links, size, name[-110:], start[:60])
