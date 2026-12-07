#!/usr/bin/env python3
"""Streaming (block-causal) encoder of the shipped ggml model -> Core ML, ANE layout (B, C, 1, S).

Weights come from the ggml file itself (dequantised), so both paths run the same numbers.
Mirrors whisper_encode_stream in scripts/whisper.cpp-streaming.patch. One step = 15 new encoder frames
(30 mel frames) against a fixed-size self-attention K/V cache the caller owns; outputs the new K/V and
the decoder's cross-attention K/V for those frames.

usage: convert_encoder.py model.bin outdir [--int8] [--chunk 8] [--ctx 1500]
then:  for i in 0 1 2 3; do xcrun coremlcompiler compile outdir/enc$i.mlpackage outdir --platform macos|ios --deployment-target 15|18; done
The app reads outdir/{enc*.mlmodelc,pos.f16}: bundled as coreml/ on iOS (scripts/build_coreml_encoder.sh), $QURAN_COREML in tests.
"""
import argparse
import os
import struct

import coremltools as ct
import numpy as np
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types

HEAD = 64


def q5_1(raw, n):
    blocks = np.frombuffer(raw, dtype=np.dtype([("d", "<f2"), ("m", "<f2"), ("qh", "<u4"), ("q", "u1", 16)]))
    q = blocks["q"]
    low = np.concatenate([q & 15, q >> 4], axis=1).astype(np.uint8)
    high = (blocks["qh"][:, None] >> np.arange(32, dtype=np.uint32)) & 1
    x = (low | (high.astype(np.uint8) << 4)).astype(np.float32)
    return (x * blocks["d"].astype(np.float32)[:, None] + blocks["m"].astype(np.float32)[:, None]).reshape(n)


def load(path, wanted):
    out = {}
    with open(path, "rb") as f:
        assert struct.unpack("I", f.read(4))[0] == 0x67676D6C
        f.read(44)
        n, m = struct.unpack("ii", f.read(8))
        f.seek(4 * n * m, 1)
        for _ in range(struct.unpack("i", f.read(4))[0]):
            f.seek(struct.unpack("i", f.read(4))[0], 1)
        while len(h := f.read(12)) == 12:
            nd, ln, t = struct.unpack("iii", h)
            ne = struct.unpack(f"{nd}i", f.read(4 * nd))
            name = f.read(ln).decode()
            num = int(np.prod(ne))
            size = {0: num * 4, 1: num * 2, 7: num // 32 * 24}[t]
            if not wanted(name):
                f.seek(size, 1)
                continue
            raw = f.read(size)
            a = q5_1(raw, num) if t == 7 else np.frombuffer(raw, "<f4" if t == 0 else "<f2").astype(np.float32)
            out[name] = a.reshape(ne[::-1])
    return out


def build(w, layers, ctx, new, past, last):
    """`layers`: the range this chunk runs. The first takes mel, the others the previous chunk's `x`; the last also
    does ln_post and the cross-attention K/V. past=False: the stream's first call (`new` frames from 0, no cache)."""
    n_state = w["encoder.ln_post.weight"].shape[0]
    heads = n_state // HEAD
    f16 = types.fp16

    def const(a, name):
        return mb.const(val=np.ascontiguousarray(a, dtype=np.float16), name=name)

    def linear(x, key, bias=True, scale=1.0):
        wt = w[key + ".weight"] * scale
        kw = {"bias": const(w[key + ".bias"].reshape(-1) * scale, key.replace(".", "_") + "_b")} if bias else {}
        return mb.conv(x=x, weight=const(wt[:, :, None, None], key.replace(".", "_") + "_w"), **kw)

    def norm(x, key):  # LayerNorm over channels
        k = key.replace(".", "_")
        return mb.layer_norm(x=x, axes=[1], epsilon=np.float16(1e-5), gamma=const(w[key + ".weight"], k + "_g"),
                             beta=const(w[key + ".bias"], k + "_b2"))

    first = layers.start == 0
    if first:
        spec = [mb.TensorSpec(shape=(1, 128, 1, 2 * new + 2 * past), dtype=f16),  # mel, one frame of left context mid-stream
                mb.TensorSpec(shape=(1, n_state, 1, new), dtype=f16)]            # positional embedding of the new frames
    else:
        spec = [mb.TensorSpec(shape=(1, n_state, 1, new), dtype=f16)]
    if past:
        spec.append(mb.TensorSpec(shape=(1, 1, 1, ctx), dtype=f16))           # 0 for cached frames, -1e4 past them
        spec += [mb.TensorSpec(shape=(1, n_state, 1, ctx), dtype=f16) for _ in range(2 * len(layers))]
    names = (["mel", "pos"] if first else ["x"]) + (["mask"] + [f"{kv}{i}" for i in layers for kv in "kv"] if past else [])

    def body(*values):
        inp = dict(zip(names, values))
        if first:
            x = mb.conv(x=inp["mel"], weight=const(w["encoder.conv1.weight"][:, :, None, :], "c1w"),
                        bias=const(w["encoder.conv1.bias"].reshape(-1), "c1b"), pad_type="custom", pad=[0, 0, 1, 1])
            x = mb.gelu(x=x, mode="TANH_APPROXIMATION")
            x = mb.conv(x=x, weight=const(w["encoder.conv2.weight"][:, :, None, :], "c2w"),
                        bias=const(w["encoder.conv2.bias"].reshape(-1), "c2b"), strides=[1, 2], pad_type="custom", pad=[0, 0, 1, 1])
            x = mb.gelu(x=x, mode="TANH_APPROXIMATION")
            if past:
                x = mb.slice_by_index(x=x, begin=[0, 0, 0, 1], end=[1, n_state, 1, new + 1])
            x = mb.add(x=x, y=inp["pos"])
        else:
            x = inp["x"]
        outs = []
        for i in layers:
            p = f"encoder.blocks.{i}."
            h = norm(x, p + "attn_ln")
            q = linear(h, p + "attn.query", scale=HEAD ** -0.5)  # ggml's KQscale; the bias scales with it
            k = linear(h, p + "attn.key", bias=False)
            v = linear(h, p + "attn.value")
            outs += [mb.identity(x=k, name=f"new_k{i}"), mb.identity(x=v, name=f"new_v{i}")]
            q = mb.transpose(x=mb.reshape(x=q, shape=[1, heads, HEAD, new]), perm=[0, 1, 3, 2])

            def split(t, n):
                return mb.reshape(x=t, shape=[1, heads, HEAD, n])

            # cached and new frames are scored apart: concatenating K and V would copy the whole cache every layer
            s = mb.matmul(x=q, y=split(k, new))                                   # (1, heads, new, kv)
            if past:
                s = mb.concat(values=[mb.add(x=mb.matmul(x=q, y=split(inp[f"k{i}"], ctx)), y=inp["mask"]), s], axis=3)
            s = mb.softmax(x=s, axis=-1)
            if past:
                o = mb.matmul(x=split(inp[f"v{i}"], ctx), y=mb.slice_by_index(x=s, begin=[0, 0, 0, 0], end=[1, heads, new, ctx]),
                              transpose_y=True)                                    # (1, heads, 64, new)
                recent = mb.slice_by_index(x=s, begin=[0, 0, 0, ctx], end=[1, heads, new, ctx + new])
                o = mb.add(x=o, y=mb.matmul(x=split(v, new), y=recent, transpose_y=True))
            else:
                o = mb.matmul(x=split(v, new), y=s, transpose_y=True)
            x = mb.add(x=x, y=linear(mb.reshape(x=o, shape=[1, n_state, 1, new]), p + "attn.out"))
            h = norm(x, p + "mlp_ln")
            h = mb.gelu(x=linear(h, p + "mlp.0"), mode="TANH_APPROXIMATION")
            x = mb.add(x=x, y=linear(h, p + "mlp.2"))
        if last:
            x = norm(x, "encoder.ln_post")
            i = 0
            while f"decoder.blocks.{i}.cross_attn.key.weight" in w:
                p = f"decoder.blocks.{i}.cross_attn."
                outs.append(mb.identity(x=linear(x, p + "key", bias=False, scale=HEAD ** -0.25), name=f"cross_k{i}"))
                outs.append(mb.identity(x=linear(x, p + "value"), name=f"cross_v{i}"))
                i += 1
        else:
            outs.append(mb.identity(x=x, name="x_out"))
        return tuple(outs)

    # mb.program counts the function's real parameters, so one is written out per input
    scope = {"body": body}
    exec(f"def prog({', '.join(names)}):\n    return body({', '.join(names)})", scope)
    return mb.program(input_specs=spec, opset_version=ct.target.iOS18)(scope["prog"])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("model")
    ap.add_argument("out", help="directory: gets enc0.mlpackage, enc1.mlpackage, ...")
    ap.add_argument("--chunk", type=int, default=8, help="layers per model (the ANE refuses a 1.2 GB program)")
    ap.add_argument("--layers", type=int, default=32)
    ap.add_argument("--ctx", type=int, default=1500)
    ap.add_argument("--int8", action="store_true", help="8-bit weights: half the size, faster on the ANE")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    for n, lo in enumerate(range(0, a.layers, a.chunk)):
        r = range(lo, min(lo + a.chunk, a.layers))
        keep = tuple(f"encoder.blocks.{i}." for i in r)
        w = load(a.model, lambda t: t.startswith(keep) or (t.startswith("encoder.") and ".blocks." not in t)
                 or ".cross_attn.key." in t or ".cross_attn.value." in t)
        m = ct.convert(build(w, r, a.ctx, 15, True, r.stop == a.layers), convert_to="mlprogram",
                       minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT16,
                       compute_units=ct.ComputeUnit.CPU_AND_NE, skip_model_load=True)
        if a.int8:
            from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights
            m = linear_quantize_weights(m, OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8")))
        m.save(os.path.join(a.out, f"enc{n}.mlpackage"))
    # positional embedding, [frame][state] fp16: the app slices the new frames' rows
    load(a.model, lambda t: t == "encoder.positional_embedding")["encoder.positional_embedding"].astype("<f2").tofile(os.path.join(a.out, "pos.f16"))


if __name__ == "__main__":
    main()
