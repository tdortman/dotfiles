---
name: prefer-cccl-runtime
description: "Prefer CCCL Runtime C++ APIs over the CUDA C runtime API for host-side streams, events, allocation, copies, and launches"
condition: "\\bcuda(?:Stream(?:Create(?:WithFlags|WithPriority)?|Destroy|Synchronize|Query|WaitEvent)|Event(?:Create(?:WithFlags)?|Destroy|Record|Synchronize|Query|ElapsedTime)|Malloc(?:Async|Host|Managed|FromPoolAsync)?|Free(?:Async|Host)?|Memcpy(?:Async)?|Memset(?:Async)?|GetDeviceCount|GetDeviceProperties|DeviceGetAttribute|LaunchKernel)\\s*\\(|<<<"
scope: ["tool:edit(*.cu)", "tool:edit(*.cuh)", "tool:edit(*.cpp)", "tool:edit(*.hpp)", "tool:edit(*.cc)", "tool:edit(*.h)", "tool:write(*.cu)", "tool:write(*.cuh)", "tool:write(*.cpp)", "tool:write(*.hpp)", "tool:write(*.cc)", "tool:write(*.h)"]
interruptMode: never
---

The code you just wrote uses the CUDA C runtime API where CCCL Runtime has a C++ equivalent. Read the `nvidia-cccl-runtime` skill, then use these instead of `cudaStreamCreate*`, `cudaEventCreate*`, `cudaMalloc*`/`cudaFree*`, `cudaMemcpy*`/`cudaMemset*`, `cudaGetDevice*`, and `<<<...>>>`:

- `cuda::devices` and `cuda::device_ref`, passed explicitly instead of relying on `cudaSetDevice` state.
- `cuda::stream{device}` to own a stream and `cuda::stream_ref` to borrow one; `cuda::event` and `cuda::timed_event` for events.
- `cuda::make_buffer<T>(stream, pool, ...)` for typed, stream-ordered allocations, with a memory pool chosen for the workload (the device default pool or a custom one).
- `cuda::copy_bytes` and `cuda::fill_bytes` from `<cuda/algorithm>`.
- `cuda::launch(stream, config, kernel, args...)` with `cuda::distribute<BlockSize>(count)`.

Keep the C call only when the project's resolved CCCL is older than the API you need (the skill lists the minimum releases), the code sits at an existing C-API or ABI boundary, or a required semantic cannot be preserved (blocking streams, the default stream, an exception-free build). Say which reason applies. Follow the project's existing wrappers and do not rewrite unrelated working code.
