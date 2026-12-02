---
name: cuda-read-nvidia-skills
description: "Read the NVIDIA CUDA skills (cccl first) before the first CUDA source edit in a session"
condition: "\\S"
scope: ["tool:edit(*.cu)", "tool:edit(*.cuh)", "tool:write(*.cu)", "tool:write(*.cuh)"]
interruptMode: always
repeatMode: once
---

Before writing or changing CUDA code, read the NVIDIA CUDA skills that apply, then make the edit:

- `cccl`: always. Check whether CUB, Thrust, or libcu++ already provides the reduction, scan, sort, histogram, select, compaction, segmented operation, or warp/block primitive before hand-writing it. Hand-roll only to fuse passes or for a measured win, and say which.
- `nvidia-cccl-runtime`: when the change touches host code (devices, streams, events, allocation, copies, launches).
- `gpu-memory-model`, `cuda-sass-analysis`, `cuda-profiling`: when tuning performance (coalescing, bank conflicts, occupancy, spills, roofline).
- `cuda-debugging`, `compute-sanitizer-diagnose-cuda-bugs`: when chasing wrong results, illegal accesses, races, or hangs.

If you already read a skill earlier in this session, you do not need to read it again.
