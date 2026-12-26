#!/usr/bin/env python3
"""Makes a file like Apple's Xcode .xip from an Xcode that is already there, to test Xphone's importer.

It holds the SDKs of all platforms, because they share thousands of files. As in Apple's file, only the first name of a
shared file has its content. The others have filler of the same size: "NULLcanary" and then zeros.
Numbers repeat here more often than in Apple's file, to test that too.
The file has Apple's SDK in it, so it must never leave the Mac that it was made on.
Usage: make-test-xip.py <Xcode.app> <new .xip>
"""
import glob, lzma, multiprocessing, os, stat, struct, sys, zlib

CHUNK, NUMBERS = 16 << 20, 20_000
APP, OUT = sys.argv[1].rstrip("/"), sys.argv[2]
WANTED = ["Contents/Info.plist", "Contents/version.plist", "Contents/Resources",
          *[path[len(APP) + 1:] for path in sorted(glob.glob(APP + "/Contents/Developer/Platforms/*.platform/Developer/SDKs"))],
          "Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/iphoneos"]


def entries():
    found = []
    for place in WANTED:
        top = os.path.join(APP, place)
        if not os.path.isdir(top):
            found += [top] if os.path.exists(top) else []
            continue
        for folder, folders, files in os.walk(top):
            found.append(folder)
            found += [os.path.join(folder, name) for name in files]
            found += [os.path.join(folder, name) for name in folders if os.path.islink(os.path.join(folder, name))]
    return found


def cpio():
    seen, number, inside, filled = {}, 0, 0, 0
    for path in entries():
        info = os.lstat(path)
        if stat.S_ISLNK(info.st_mode):
            body = os.readlink(path).encode()
        elif stat.S_ISREG(info.st_mode):
            body = open(path, "rb").read()
        else:
            body = b""
        number += 1
        inode = seen.setdefault((info.st_dev, info.st_ino), number)
        if inode != number and body:
            body = b"NULLcanary"[:len(body)].ljust(len(body), b"\0")
            filled += 1
            inside += "/iPhoneOS.sdk/" in path
        name = ("./Xcode.app" + path[len(APP):]).encode() + b"\0"
        head = "070707%06o%06o%06o%06o%06o%06o%06o%011o%06o%011o" % (
            0, inode % NUMBERS, info.st_mode, 0, 0, 0, 0, 0, len(name), len(body))
        yield head.encode() + name + body
    yield ("070707" + "0" * 35 + "1" + "0" * 17 + "%06o" % 11 + "0" * 11).encode() + b"TRAILER!!!\0"
    print(f"{number} files, {filled} of them with filler, {inside} of those in the iOS SDK")


def chunks():
    buffer = bytearray()
    for piece in cpio():
        buffer += piece
        while len(buffer) >= CHUNK:
            yield bytes(buffer[:CHUNK])
            del buffer[:CHUNK]
    yield bytes(buffer)


def pack(data):
    packed = lzma.compress(data, format=lzma.FORMAT_XZ, preset=0)
    return struct.pack(">QQ", len(data), len(packed)) + packed


if __name__ == "__main__":
    if not os.path.isdir(os.path.join(APP, "Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs")):
        sys.exit(f"{APP} isn't an Xcode with the iOS SDK.")
    body = OUT + ".body"
    with open(body, "wb") as file, multiprocessing.get_context("fork").Pool() as pool:
        file.write(b"pbzx" + struct.pack(">Q", CHUNK))
        waiting = []  # Only a few at a time, to save memory.
        for data in chunks():
            waiting.append(pool.apply_async(pack, (data,)))
            if len(waiting) > 8:
                file.write(waiting.pop(0).get())
        for piece in waiting:
            file.write(piece.get())
    size = os.path.getsize(body)
    table = (f'<?xml version="1.0"?><xar><toc><file id="1"><data><length>{size}</length><offset>20</offset></data>'
             "<name>Content</name></file></toc></xar>").encode()
    packed = zlib.compress(table)
    with open(OUT, "wb") as file, open(body, "rb") as rest:
        file.write(struct.pack(">4sHHQQI", b"xar!", 28, 1, len(packed), len(table), 0) + packed + bytes(20))
        while piece := rest.read(1 << 24):
            file.write(piece)
    os.remove(body)
