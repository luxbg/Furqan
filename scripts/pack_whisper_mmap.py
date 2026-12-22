#!/usr/bin/env python3
"""ggml whisper model -> the mapped layout the patched whisper.cpp memory-maps (iPhone builds): the same tensor bytes
under another magic, each tensor's data on a 32-byte boundary, and each encoder layer's q, k, v weights as one tensor
(the streaming encoder reads them fused). Mapped weights are clean file pages, so they are not charged to the app.

usage: pack_whisper_mmap.py model.bin out.bin
"""
import os
import struct
import sys

MAGIC, MAPPED_MAGIC, ALIGN = 0x67676D6C, 0x676D6D70, 32
QKV = ("query", "key", "value")


def pack(src, dst):
    with open(src, "rb") as f:
        data = memoryview(f.read())
    at = 0

    def ints(n):
        nonlocal at
        out = struct.unpack_from(f"<{n}i", data, at)
        at += 4 * n
        return out

    assert struct.unpack_from("<I", data, 0)[0] == MAGIC, f"{src} is not a ggml model"
    at = 4 + 11 * 4                       # magic, hparams
    n_mel, n_fft = ints(2)
    at += 4 * n_mel * n_fft               # mel filters
    for _ in range(ints(1)[0]):           # vocabulary
        n = ints(1)[0]
        at += n
    header = data[4:at]

    tensors = []                          # (name, type, ne, data)
    while at < len(data):
        n_dims, length, kind = ints(3)
        ne = ints(n_dims)
        name = bytes(data[at:at + length]).decode()
        at += length
        count = 1
        for n in ne:
            count *= n
        size = {0: count * 4, 1: count * 2, 7: count // 32 * 24}[kind]  # f32, f16, q5_1
        tensors.append((name, kind, ne, data[at:at + size]))
        at += size
    assert at == len(data), "truncated model"

    by_name = {t[0]: t for t in tensors}
    out = []
    for name, kind, ne, raw in tensors:
        part = next((p for p in QKV if name.startswith("encoder.") and name.endswith(f".attn.{p}.weight")), None)
        if part is None:
            out.append((name, kind, ne, [raw]))
        elif part == "query":
            base = name[: -len("query.weight")]
            parts = [by_name[f"{base}{p}.weight"] for p in QKV]
            assert all(p[1] == kind and p[2] == ne for p in parts)
            out.append((base + "qkv.weight", kind, (ne[0], 3 * ne[1]), [p[3] for p in parts]))

    with open(dst + ".part", "wb") as f:
        f.write(struct.pack("<I", MAPPED_MAGIC))
        f.write(header)
        for name, kind, ne, chunks in out:
            encoded = name.encode()
            f.write(struct.pack(f"<{3 + len(ne)}i", len(ne), len(encoded), kind, *ne))
            f.write(encoded)
            f.write(bytes(-f.tell() % ALIGN))
            for c in chunks:
                f.write(c)
    os.replace(dst + ".part", dst)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    pack(*sys.argv[1:])
