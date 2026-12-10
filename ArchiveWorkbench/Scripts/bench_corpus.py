#!/usr/bin/env python3
"""Makes the archives Scripts/bench.sh measures the engine on. Same bytes every
time. Usage: bench_corpus.py <output_dir>   (needs ./Scripts/prepare_7zz.sh first)

Listing many entries, extracting many small files, one large stream, the TAR
and 7z engines, encrypted archives, and ZIP file names stored as GBK.
"""
import io
import os
import random
import struct
import subprocess
import sys
import time
import warnings
import zipfile

OUT = sys.argv[1] if len(sys.argv) > 1 else "corpus"
SEVENZZ = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "App", "Binaries", "7zz")
RNG = random.Random(20261209)
os.makedirs(OUT, exist_ok=True)


def out(name):
    return os.path.join(OUT, name)


def text_bytes(n):
    words = ["archive", "解压", "compression", "归档", "swift", "文件", "zip", "压缩", "index", "目录"]
    chunks, size = [], 0
    while size < n:
        b = (" ".join(RNG.choice(words) for _ in range(12)) + "\n").encode("utf-8")
        chunks.append(b)
        size += len(b)
    return b"".join(chunks)[:n]


def semi_bytes(n):
    """~50% deflate ratio: random bytes interleaved with repeated text."""
    data, block_text = bytearray(), text_bytes(64 * 1024)
    block_rand = bytes(RNG.getrandbits(8) for _ in range(64 * 1024))
    while len(data) < n:
        data += block_rand if RNG.random() < 0.5 else block_text
    return bytes(data[:n])


def path_for(i):
    return f"项目-{i % 50:02d}/模块-{(i // 50) % 20:02d}/文档_{i:06d}.txt"


def make_zip(name, count, payload):
    path = out(name)
    if os.path.exists(path):
        return path
    t = time.time()
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED, allowZip64=True) as zf:
        for i in range(count):
            info = zipfile.ZipInfo(path_for(i), date_time=(2026, 11, 1, 12, 0, 0))
            info.external_attr = 0o644 << 16
            zf.writestr(info, payload(i))
    print(f"{name:26s} {os.path.getsize(path) / 1e6:9.1f} MB  {time.time() - t:5.1f}s")
    return path


def run(args):
    subprocess.run(args, check=True)


def headers(data):
    """Yield (signature, name_offset, name_length, flag_offset) for every record."""
    pos = 0
    while True:
        sig = bytes(data[pos:pos + 4])
        if sig == b"PK\x03\x04":
            nlen, elen = struct.unpack_from("<HH", data, pos + 26)
            csize = struct.unpack_from("<I", data, pos + 18)[0]
            yield sig, pos + 30, nlen, pos + 6
            pos += 30 + nlen + elen + csize
        elif sig == b"PK\x01\x02":
            nlen, elen, clen = struct.unpack_from("<HHH", data, pos + 28)
            yield sig, pos + 46, nlen, pos + 8
            pos += 46 + nlen + elen + clen
        elif sig == b"PK\x07\x08":
            pos += 16  # streaming data descriptor written by zipfile
        else:
            return


# 1. Typical small archive.
if not os.path.exists(out("small.zip")):
    with zipfile.ZipFile(out("small.zip"), "w", zipfile.ZIP_DEFLATED) as zf:
        for i in range(30):
            zf.writestr(f"readme_{i}.txt", text_bytes(4000))
        for d in range(5):
            for j in range(2):
                zf.writestr(f"assets/{d}/image_{j}.bin", semi_bytes(120_000))
    print("small.zip")

# 2. Listing stress / 3. extraction throughput / 4. single stream.
make_zip("zip-100k.zip", 100_000, lambda i: text_bytes(300 + (i % 7) * 200))
make_zip("zip-10k.zip", 10_000, lambda i: text_bytes(300 + (i % 7) * 200))
make_zip("zip-1000x1m.zip", 1000, lambda i: semi_bytes(1 << 20))
make_zip("zip-single-512m.zip", 1, lambda i: text_bytes(512 << 20))

# 5. tar family + 6. 7z share a 50k-entry tree.
src = out("_tree50k")
if not os.path.isdir(src):
    for i in range(50_000):
        d = os.path.join(src, f"d{i // 1000:02d}")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, f"f{i:05d}.txt"), "wb") as fh:
            fh.write(text_bytes(400))
for label, extra in (("tar-50k.tar", []), ("tar-50k.tar.gz", ["-z"])):
    if not os.path.exists(out(label)):
        run(["tar", "-cf", out(label), *extra, "-C", OUT, "_tree50k"])
if not os.path.exists(out("7z-50k.7z")):
    run([SEVENZZ, "a", "-bso0", "-bsp0", "-mmt=on", out("7z-50k.7z"), src])

med = out("_med1000")
if not os.path.isdir(med):
    os.makedirs(med)
    for i in range(500):
        with open(os.path.join(med, f"blob_{i:04d}.bin"), "wb") as fh:
            fh.write(semi_bytes(1 << 20))

# 7. Encrypted archives.
jobs = (
    ("enc-aes.zip", ["-tzip", "-mem=AES256", "-ptest123"]),
    ("enc-zipcrypto.zip", ["-tzip", "-mem=ZipCrypto", "-ptest123"]),
    ("enc-7z.7z", ["-psecret", "-mhe=on"]),
    ("7z-500x1m-solid.7z", ["-ms=on"]),
)
for name, extra in jobs:
    if not os.path.exists(out(name)):
        run([SEVENZZ, "a", "-bso0", "-bsp0", "-mmt=on", *extra, out(name), med])

# 8. Legacy GBK names without the UTF-8 flag (classic Windows zip).
if not os.path.exists(out("gbk-names.zip")) or os.path.getsize(out("gbk-names.zip")) < 1000:
    encoded = [f"设计稿/第{i}页-最终版.png".encode("gbk") for i in range(200)]
    buf = io.BytesIO()
    warnings.simplefilter("ignore", UserWarning)
    # Equal-length ASCII placeholders keep every offset stable for the byte patch.
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as zf:
        for gb in encoded:
            info = zipfile.ZipInfo("x" * len(gb), date_time=(2026, 10, 1, 8, 0, 0))
            info.external_attr = 0o644 << 16
            zf.writestr(info, b"\x89PNG" + semi_bytes(20_000))
    data = bytearray(buf.getvalue())
    local_index = central_index = 0
    for sig, name_off, nlen, flag_off in list(headers(data)):
        if sig == b"PK\x03\x04":
            data[name_off:name_off + nlen] = encoded[local_index % len(encoded)]
            local_index += 1
        else:
            data[name_off:name_off + nlen] = encoded[central_index % len(encoded)]
            central_index += 1
        struct.pack_into("<H", data, flag_off, struct.unpack_from("<H", data, flag_off)[0] & ~0x800)
    with open(out("gbk-names.zip"), "wb") as fh:
        fh.write(data)
    print("gbk-names.zip")
print("corpus ready:", OUT)
