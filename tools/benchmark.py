#!/usr/bin/env python3
"""Tensor throughput benchmark for the RTX 3090 Windows unlock.

Measures dense 4096x4096 GEMM in FP16 / BF16 / TF32 / FP32 and compares the
result with the reference numbers measured on the same toolchain, once with the
stock vGPU scheduling selectors and once after the unlock.

    python benchmark.py

Reference (RTX 3090, 24 GB, driver 621.x, PyTorch 2.11.0+cu128):
                    stock      unlocked
    FP16 (tensor)    60.38      111.74 TFLOPS
    BF16 (tensor)    60.36      110.81 TFLOPS
    TF32 (tensor)    31.83       52.50 TFLOPS
    FP32 (cores)     21.74       22.35 TFLOPS

An unlocked card roughly doubles the tensor-core paths while FP32 stays put.
"""
import statistics
import sys
import time

import torch

N = 4096
WARM, RUNS, ITERS = 3, 5, 50
STOCK_FP16 = 60.38


def bench(dtype, tf32=False, label=''):
    torch.backends.cuda.matmul.allow_tf32 = tf32
    a = torch.randn(N, N, dtype=dtype, device='cuda')
    b = torch.randn(N, N, dtype=dtype, device='cuda')
    for _ in range(WARM):
        a @ b
    torch.cuda.synchronize()
    flops = 2 * N ** 3
    out = []
    for _ in range(RUNS):
        t0 = time.perf_counter()
        for _ in range(ITERS):
            a @ b
        torch.cuda.synchronize()
        dt = time.perf_counter() - t0
        out.append(flops * ITERS / dt / 1e12)
    med = statistics.median(out)
    print(f'{label:22} median={med:8.2f} TFLOPS  min={min(out):8.2f}  max={max(out):8.2f}')
    return med


def main():
    if not torch.cuda.is_available():
        sys.exit('CUDA device not available')
    print('torch', torch.__version__, '| cuda', torch.version.cuda, '| gpu', torch.cuda.get_device_name(0))
    print('cudnn', torch.backends.cudnn.version())
    print('-' * 86)
    res = {}
    res['FP16'] = bench(torch.float16, False, 'FP16 (tensor)')
    res['BF16'] = bench(torch.bfloat16, False, 'BF16 (tensor)')
    res['TF32'] = bench(torch.float32, True, 'TF32 (tensor)')
    res['FP32'] = bench(torch.float32, False, 'FP32 (CUDA cores)')
    print('-' * 86)
    print('REFERENCE unlocked: FP16 111.74 / BF16 110.81 / TF32 52.50 / FP32 22.35')
    print('REFERENCE stock   : FP16  60.38 / BF16  60.36 / TF32 31.83 / FP32 21.74')
    print('-' * 86)
    ratio = res['FP16'] / STOCK_FP16
    print(f'VERDICT FP16 ratio vs stock {STOCK_FP16} = {ratio:.2f}x'
          f' -> {"UNLOCKED" if ratio > 1.4 else "STOCK"}')


if __name__ == '__main__':
    main()
