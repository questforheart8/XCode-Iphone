#!/usr/bin/env python3
"""Counts Xcode's files, and shows which of the iOS SDK's files have several names or twins elsewhere in Xcode."""
import collections, hashlib, os, stat, sys

APP = os.path.realpath(sys.argv[1])
SDK = APP + "/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk/"
names, total, kinds = collections.defaultdict(list), 0, collections.Counter()
sizes = collections.defaultdict(list)
for folder, folders, files in os.walk(APP):
    for name in folders + files:
        path = os.path.join(folder, name)
        info = os.lstat(path)
        total += 1
        kinds[stat.S_IFMT(info.st_mode)] += 1
        if stat.S_ISREG(info.st_mode):
            sizes[info.st_size].append(path)
            if info.st_nlink > 1:
                names[info.st_ino].append((path[len(APP):], info.st_nlink, info.st_size))
print("entries:", total, {oct(kind): count for kind, count in kinds.items()})
inside = SDK[len(APP):]
groups = list(names.values())
mixed = [group for group in groups if 0 < sum(path.startswith(inside) for path, _, _ in group) < len(group)]
print("groups of names:", len(groups), "files in them:", sum(map(len, groups)))
print("groups with names in the iOS SDK:", sum(any(p.startswith(inside) for p, _, _ in g) for g in groups), "and also outside:", len(mixed))
for group in mixed[:6]:
    print([path for path, _, _ in group][:6])
print("empty files in the SDK:", sum(path.startswith(SDK) for path in sizes[0]), [path[len(SDK):] for path in sizes[0] if path.startswith(SDK)][:20])
for name in ["module.modulemap", "sys/types.h", "stdio.h"]:
    path = SDK + "usr/include/" + name
    data, info = open(path, "rb").read(), os.lstat(path)
    twins = [other[len(APP):] for other in sizes[len(data)] if other != path and open(other, "rb").read() == data]
    print(name, "link" if os.path.islink(path) else "file", "names:", info.st_nlink, "size:", len(data), "first line:", data.split(b"\n")[0][:80], "the same content:", twins[:12])
