# Benchmarks

## Method

* PyTorch `2.11.0+cu128`, CUDA 12.8, driver 621.47, Windows 11 26300.
* Dense square GEMM, `N = 4096`, `torch.matmul` on 4096×4096 `float16` / `bfloat16` / `float32`
  tensors (48 MiB each), so the kernels are cuBLAS tensor-core paths, not bandwidth-bound.
* 3 warm-up calls, then 5 runs × 50 iterations, `torch.cuda.synchronize()` around each run,
  **median** reported.
* TF32 measured with `torch.backends.cuda.matmul.allow_tf32 = True` on `float32` inputs; FP32 with
  it off.
* Nothing else running on the GPU. Clock behaviour left at stock (no locked clocks).

Script: [`../tools/benchmark.py`](../tools/benchmark.py). Raw output:
[`../evidence/benchmark-output.txt`](../evidence/benchmark-output.txt).

## Result — two independent runs

Run A (quoted in the README):

```
torch 2.11.0+cu128 | cuda 12.8 | gpu NVIDIA GeForce RTX 3090
cudnn 91900
--------------------------------------------------------------------------------------
FP16 (tensor)          median=  111.49 TFLOPS  min=  110.31  max=  120.07
BF16 (tensor)          median=  114.55 TFLOPS  min=  111.78  max=  118.77
TF32 (tensor)          median=   55.67 TFLOPS  min=   53.23  max=   56.21
FP32 (CUDA cores)      median=   22.38 TFLOPS  min=   22.11  max=   22.85
--------------------------------------------------------------------------------------
VERDICT FP16 ratio vs stock 60.38 = 1.85 x -> UNLOCKED
```

Run B, captured verbatim in [`../evidence/benchmark-output.txt`](../evidence/benchmark-output.txt):

```
FP16 (tensor)          median=  110.24 TFLOPS  min=  101.80  max=  112.61
BF16 (tensor)          median=  115.56 TFLOPS  min=  109.26  max=  117.71
TF32 (tensor)          median=   54.21 TFLOPS  min=   53.21  max=   56.24
FP32 (CUDA cores)      median=   23.06 TFLOPS  min=   22.99  max=   23.26
VERDICT FP16 ratio vs stock 60.38 = 1.83 x -> UNLOCKED
```

Run-to-run spread at stock clocks is ~1 %, which is the same order as the difference between the two
runs. Treat 1.83–1.85× as the result, not the last digit of any single line.

## Stock vs unlocked

| Precision | Stock measured | Unlocked measured | Ratio | What this means |
|---|---|---|---|---|
| FP16 tensor | 60.38 | **111.49** | 1.85× | tensor cores opened to the full rate |
| BF16 tensor | 60.36 | **114.55** | 1.90× | same |
| TF32 tensor | 31.83 | **55.67** | 1.75× | same, lower theoretical ceiling |
| FP32 CUDA cores | 21.74 | 22.38 | 1.03× | unchanged — CUDA cores are not gated by the selectors |

The FP32 line is the control: if it moved, something other than the vGPU selectors changed and the
measurement should not be trusted.

## Why the selectors matter

`SS0 = 0x88888888` opens the vGPU scheduling classes the consumer VBIOS keeps disabled;
`SS1 = 0x8` is the entry-latched secondary selector this card needs. With them closed, the same
silicon runs the same cuBLAS kernels at roughly half rate — that is the entire difference between a
"gaming" 3090 and a card that behaves like its datacenter sibling for tensor work.

## Sanity checks for your own machine

* Run the benchmark twice; medians should be within ~3 %.
* Watch `nvidia-smi dmon` for throttling: if the card hits its power limit the ratio will look worse
  than it is, not better.
* Compare against **your own** stock number, captured by booting the stock GRUB entry. Absolute
  TFLOPS vary with driver, board cooling, and clocks; the ratio is the meaningful figure.
