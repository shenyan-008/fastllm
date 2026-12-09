#include "devices/cuda/fastllm-cuda-conv.cuh"
#include "fastllm-cuda.cuh"
#include "devices/cuda/fastllm-splitk-workspace.h"
#include "devices/cuda/qwen4-fusion-backend.h"
#include "devices/cuda/attention/fastllm-attention-dtype.cuh"
#include "devices/cuda/qwen4-qsa-workspace.h"
#include "devices/cuda/fastllm-cuda-hybrid-dsa.h"
#include "fastllm-cuda-rope.cuh"
#include "utils.h"
#include "fastllm-kernel-benchmark.cuh"
#include "models/qwen4_kvmem.h"
#include <stdexcept>

#include <cuda_bf16.h>
#include <cuda_fp16.h>
#include <cuda_runtime.h>
#if !defined(USE_ROCM) && !defined(CUDA_NO_TENSOR_CORE)
#include <mma.h>
#endif
#include <cub/block/block_scan.cuh>

#include <algorithm>
#include <atomic>
#include <cfloat>
#include <cstdint>
#include <cmath>
#include <cstring>
#include <limits>
#include <map>
#include <mutex>
#include <type_traits>
#ifdef __linux__
#include <sys/mman.h>
#endif
#include <vector>

#include "qwen4-kvmem.cuh"
#ifndef USE_ROCM
#include "qwen4-prefill-l2.cuh"
#endif
#include "causal-conv-decode.cuh"

namespace {
    struct Fp8Lookup { float values[256]; };
    struct Fp8LookupHalf { uint16_t values[256]; };
    __global__ void DecodeFp8Lookup(const uint8_t *input, float *output, int count, Fp8Lookup lookup) {
        __shared__ float table[256];
        table[threadIdx.x] = lookup.values[threadIdx.x];
        __syncthreads();
        const int i = blockIdx.x * blockDim.x + threadIdx.x;
        if (i < count) output[i] = table[input[i]];
    }
    __global__ void DecodeFp8LookupHalfVec4(const uint32_t * __restrict__ input4, uint2 * __restrict__ output4, int count4, Fp8LookupHalf lookup) {
        __shared__ uint16_t table[256];
        table[threadIdx.x] = lookup.values[threadIdx.x];
        __syncthreads();
        const int i = blockIdx.x * blockDim.x + threadIdx.x;
        if (i < count4) {
            const uint32_t v = __ldg(input4 + i);
            const uint32_t lo = uint32_t(table[v & 0xFFu]) | (uint32_t(table[(v >> 8) & 0xFFu]) << 16);
            const uint32_t hi = uint32_t(table[(v >> 16) & 0xFFu]) | (uint32_t(table[(v >> 24) & 0xFFu]) << 16);
            output4[i] = make_uint2(lo, hi);
        }
    }

    struct PageTableTile {
        static constexpr int capacity = 192;
        FastllmPageTableEntry entries[capacity];
    };
    __global__ void WritePageTableEntries(PageTableTile tile, int count) {
        const int i = threadIdx.x;
        if (i < count) *tile.entries[i].destination = tile.entries[i].value;
    }
    __global__ __launch_bounds__(256)
    void Qwen4EmbedRepeatBf16ToFp32Kernel(
            const int32_t * __restrict__ tokenIds,
            const uint16_t * __restrict__ embedTable,
            float * __restrict__ outHidden,
            int hiddenDim, int hcCount, int vocabSize) {
        const int row = blockIdx.x;
        const int tok = tokenIds[row];
        const bool valid = tok >= 0 && tok < vocabSize;
        const uint16_t *src = valid ? (embedTable + (size_t)tok * hiddenDim) : nullptr;
        float *rowOut = outHidden + (size_t)row * hcCount * hiddenDim;
        if ((hiddenDim & 3) == 0 && (reinterpret_cast<uintptr_t>(embedTable) & 7) == 0 &&
            (reinterpret_cast<uintptr_t>(outHidden) & 15) == 0) {
            for (int d = threadIdx.x * 4; d < hiddenDim; d += blockDim.x * 4) {
                float4 v = make_float4(0.0f, 0.0f, 0.0f, 0.0f);
                if (src) {
                    const uint2 raw = *reinterpret_cast<const uint2 *>(src + d);
                    const __nv_bfloat162 *b2 = reinterpret_cast<const __nv_bfloat162 *>(&raw);
                    const float2 f0 = __bfloat1622float2(b2[0]);
                    const float2 f1 = __bfloat1622float2(b2[1]);
                    v = make_float4(f0.x, f0.y, f1.x, f1.y);
                }
                for (int g = 0; g < hcCount; ++g) {
                    *reinterpret_cast<float4 *>(rowOut + (size_t)g * hiddenDim + d) = v;
                }
            }
        } else {
            for (int d = threadIdx.x; d < hiddenDim; d += blockDim.x) {
                float v = 0.0f;
                if (src) {
                    const __nv_bfloat16 b = *reinterpret_cast<const __nv_bfloat16 *>(src + d);
                    v = __bfloat162float(b);
                }
                for (int g = 0; g < hcCount; ++g) {
                    rowOut[(size_t)g * hiddenDim + d] = v;
                }
            }
        }
    }
}

namespace {
    __global__ __launch_bounds__(256)
    void Qwen4EmbedRepeatFp32ToFp32Kernel(
            const int32_t * __restrict__ tokenIds,
            const float * __restrict__ embedTable,
            float * __restrict__ outHidden,
            int hiddenDim, int hcCount, int vocabSize) {
        const int row = blockIdx.x;
        const int tok = tokenIds[row];
        const bool valid = tok >= 0 && tok < vocabSize;
        const float *src = valid ? (embedTable + (size_t)tok * hiddenDim) : nullptr;
        float *rowOut = outHidden + (size_t)row * hcCount * hiddenDim;
        if ((hiddenDim & 3) == 0 && (reinterpret_cast<uintptr_t>(embedTable) & 15) == 0 &&
            (reinterpret_cast<uintptr_t>(outHidden) & 15) == 0) {
            for (int d = threadIdx.x * 4; d < hiddenDim; d += blockDim.x * 4) {
                float4 v = src ? *reinterpret_cast<const float4 *>(src + d)
                               : make_float4(0.0f, 0.0f, 0.0f, 0.0f);
                for (int g = 0; g < hcCount; ++g) {
                    *reinterpret_cast<float4 *>(rowOut + (size_t)g * hiddenDim + d) = v;
                }
            }
        } else {
            for (int d = threadIdx.x; d < hiddenDim; d += blockDim.x) {
                float v = src ? src[d] : 0.0f;
                for (int g = 0; g < hcCount; ++g) {
                    rowOut[(size_t)g * hiddenDim + d] = v;
                }
            }
        }
    }

    __global__ __launch_bounds__(256)
    void Qwen4EmbedRepeatFp16ToFp32Kernel(
            const int32_t * __restrict__ tokenIds,
            const uint16_t * __restrict__ embedTable,
            float * __restrict__ outHidden,
            int hiddenDim, int hcCount, int vocabSize) {
        const int row = blockIdx.x;
        const int tok = tokenIds[row];
        const bool valid = tok >= 0 && tok < vocabSize;
        const uint16_t *src = valid ? (embedTable + (size_t)tok * hiddenDim) : nullptr;
        float *rowOut = outHidden + (size_t)row * hcCount * hiddenDim;
        if ((hiddenDim & 3) == 0 && (reinterpret_cast<uintptr_t>(embedTable) & 7) == 0 &&
            (reinterpret_cast<uintptr_t>(outHidden) & 15) == 0) {
            for (int d = threadIdx.x * 4; d < hiddenDim; d += blockDim.x * 4) {
                float4 v = make_float4(0.0f, 0.0f, 0.0f, 0.0f);
                if (src) {
                    const uint2 raw = *reinterpret_cast<const uint2 *>(src + d);
                    const __half2 *h2 = reinterpret_cast<const __half2 *>(&raw);
                    const float2 f0 = __half22float2(h2[0]);
                    const float2 f1 = __half22float2(h2[1]);
                    v = make_float4(f0.x, f0.y, f1.x, f1.y);
                }
                for (int g = 0; g < hcCount; ++g) {
                    *reinterpret_cast<float4 *>(rowOut + (size_t)g * hiddenDim + d) = v;
                }
            }
        } else {
            for (int d = threadIdx.x; d < hiddenDim; d += blockDim.x) {
                float v = 0.0f;
                if (src) {
                    const __half h = *reinterpret_cast<const __half *>(src + d);
                    v = __half2float(h);
                }
                for (int g = 0; g < hcCount; ++g) {
                    rowOut[(size_t)g * hiddenDim + d] = v;
                }
            }
        }
    }
}

bool fastllm::qwen4::RepeatDecodeEmbedding(const Data &ids, const Data &table, Data &hidden, int groups) {
    const int rows = ids.Count(0), hiddenDim = table.dims[1];
    if (table.dataType == DataType::BFLOAT16) {
        Qwen4EmbedRepeatBf16ToFp32Kernel<<<rows, 256, 0, cudaStreamPerThread>>>(
            static_cast<const int32_t *>(ids.cudaData), static_cast<const uint16_t *>(table.cudaData),
            static_cast<float *>(hidden.cudaData), hiddenDim, groups, table.dims[0]);
    } else if (table.dataType == DataType::FLOAT32) {
        Qwen4EmbedRepeatFp32ToFp32Kernel<<<rows, 256, 0, cudaStreamPerThread>>>(
            static_cast<const int32_t *>(ids.cudaData), static_cast<const float *>(table.cudaData),
            static_cast<float *>(hidden.cudaData), hiddenDim, groups, table.dims[0]);
    } else if (table.dataType == DataType::FLOAT16) {
        Qwen4EmbedRepeatFp16ToFp32Kernel<<<rows, 256, 0, cudaStreamPerThread>>>(
            static_cast<const int32_t *>(ids.cudaData), static_cast<const uint16_t *>(table.cudaData),
            static_cast<float *>(hidden.cudaData), hiddenDim, groups, table.dims[0]);
    } else {
        return false;
    }
    return cudaGetLastError() == cudaSuccess;
}


namespace {
    struct Qwen4EosMaskRows {
        int ids[16];
        int count;
        uint32_t rowMask;
    };
    __global__ void Qwen4MaskEosLogitsKernel(
            float * __restrict__ logits, int rows, int vocab, Qwen4EosMaskRows spec) {
        const int idx = blockIdx.x * blockDim.x + threadIdx.x;
        const int total = rows * spec.count;
        if (idx >= total) return;
        const int row = idx / spec.count;
        if (((spec.rowMask >> row) & 1u) == 0u) return;
        const int id = spec.ids[idx - row * spec.count];
        if (id >= 0 && id < vocab) {
            logits[(size_t)row * vocab + id] = -1.0e9f;
        }
    }
}

bool FastllmCudaQwen4MaskEosLogits(
        float *logits, int rows, int vocab, const int *eosIds, int count, uint32_t rowMask) {
    if (!logits || rows <= 0 || vocab <= 0 || count <= 0 || rowMask == 0u) return true;
    if (!eosIds || count > 16 || rows > 32) return false;
    Qwen4EosMaskRows spec{};
    spec.count = count;
    spec.rowMask = rowMask;
    for (int i = 0; i < count; ++i) spec.ids[i] = eosIds[i];
    const int total = rows * count;
    Qwen4MaskEosLogitsKernel<<<(total + 31) / 32, 32, 0, cudaStreamPerThread>>>(logits, rows, vocab, spec);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaDecodeFp8Lookup(const uint8_t *input, float *output, int count, const float *lookup) {
    if (!input || !output || count <= 0 || !lookup) return false;
    Fp8Lookup table;
    std::copy_n(lookup, 256, table.values);
    DecodeFp8Lookup<<<(count-1)/256+1,256,0,cudaStreamPerThread>>>(input, output, count, table);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaDecodeFp8LookupHalf(const uint8_t *input, void *outputHalf, int count, const float *lookup) {
    if (!input || !outputHalf || count <= 0 || !lookup || (count & 3) != 0 ||
        (uintptr_t(input) & 3u) != 0u || (uintptr_t(outputHalf) & 7u) != 0u) return false;
    Fp8LookupHalf table;
    for (int i = 0; i < 256; ++i) {
        const half h = __float2half_rn(lookup[i]);
        table.values[i] = *reinterpret_cast<const uint16_t *>(&h);
    }
    const int count4 = count >> 2;
    DecodeFp8LookupHalfVec4<<<(count4 + 255) / 256, 256, 0, cudaStreamPerThread>>>(
        reinterpret_cast<const uint32_t *>(input), reinterpret_cast<uint2 *>(outputHalf), count4, table);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaWritePageTableEntries(const FastllmPageTableEntry *entries, int count) {
    for (int first = 0; first < count; first += PageTableTile::capacity) {
        const int n = std::min(count-first, PageTableTile::capacity);
        PageTableTile tile{};
        std::copy_n(entries+first, n, tile.entries);
        WritePageTableEntries<<<1, PageTableTile::capacity, 0, cudaStreamPerThread>>>(tile, n);
        if (cudaGetLastError() != cudaSuccess) return false;
    }
    return true;
}


namespace {
    // FP32 sequence recurrence with independent column tiles and register state.
    __global__ void Qwen4PrefillNormalizeKernel(const float *qkv, float *qk,
            int keyHeads, int valueHeads, float eps, float inv) {
        const int head = blockIdx.x % keyHeads, row = blockIdx.x / keyHeads;
        const int lane = threadIdx.x;
        const size_t channels = size_t(2 * keyHeads + valueHeads) * 128;
        const float *qp = qkv + size_t(row) * channels + head * 128;
        const float *kp = qp + keyHeads * 128;
        float4 q = reinterpret_cast<const float4 *>(qp)[lane];
        float4 k = reinterpret_cast<const float4 *>(kp)[lane];
        float qs = q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w;
        float ks = k.x*k.x + k.y*k.y + k.z*k.z + k.w*k.w;
        for (int shift = 16; shift; shift >>= 1) {
            qs += __shfl_down_sync(0xffffffffu, qs, shift);
            ks += __shfl_down_sync(0xffffffffu, ks, shift);
        }
        const float qn = rsqrtf(__shfl_sync(0xffffffffu, qs, 0) / 128 + eps);
        const float kn = rsqrtf(__shfl_sync(0xffffffffu, ks, 0) / 128 + eps);
        q.x = (q.x * qn * inv) * inv; q.y = (q.y * qn * inv) * inv;
        q.z = (q.z * qn * inv) * inv; q.w = (q.w * qn * inv) * inv;
        k.x = k.x * kn * inv; k.y = k.y * kn * inv;
        k.z = k.z * kn * inv; k.w = k.w * kn * inv;
        float *target = qk + size_t(blockIdx.x) * 256;
        reinterpret_cast<float4 *>(target)[lane] = q;
        reinterpret_cast<float4 *>(target + 128)[lane] = k;
    }

    template<typename T>
    __global__ void Qwen4PrefillGatesKernel(const T *alpha, const T *beta,
            const float *aLog, const float *dtBias, float2 *gates,
            int heads, size_t count, bool betaIsProbability) {
        for (size_t i = size_t(blockIdx.x) * blockDim.x + threadIdx.x;
             i < count; i += size_t(gridDim.x) * blockDim.x) {
            const int h = i % heads;
            const float x = float(alpha[i]) + dtBias[h];
            const float sp = x > 20.f ? x : log1p(expf(x));
            gates[i] = make_float2(expf(-expf((double)aLog[h]) * sp),
                                   betaIsProbability ? float(beta[i]) : 1.0 / (1.0 + expf(-float(beta[i]))));
        }
    }

    template <typename GateT>
    __device__ __forceinline__ float Qwen4GdnGateToFloat(GateT v) {
        if constexpr (std::is_same_v<GateT, half>) return __half2float(v);
        else if constexpr (std::is_same_v<GateT, __nv_bfloat16>) return __bfloat162float(v);
        else return float(v);
    }

    __device__ __forceinline__ float4 Qwen4GdnLoad4(const half *ptr, int lane) {
        const uint2 raw = __ldg(reinterpret_cast<const uint2 *>(ptr) + lane);
        const half2 h0 = *reinterpret_cast<const half2 *>(&raw.x);
        const half2 h1 = *reinterpret_cast<const half2 *>(&raw.y);
        const float2 f0 = __half22float2(h0);
        const float2 f1 = __half22float2(h1);
        return make_float4(f0.x, f0.y, f1.x, f1.y);
    }

#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 700
    // WMMA leaves the mapping between accumulator registers and matrix coordinates
    // unspecified. Load a numbered tile through the same API to get the coordinates
    // used by this device. All warps can then reuse the original shared storage.
    struct GdnAccumulatorLayout {
        using Fragment = nvcuda::wmma::fragment<nvcuda::wmma::accumulator, 16, 16, 16, float>;
        int offsets[Fragment::num_elements];

        __device__ explicit GdnAccumulatorLayout(float *scratch) {
            for (int i = threadIdx.x; i < 256; i += blockDim.x) scratch[i] = float(i);
            __syncthreads();
            Fragment positions;
            nvcuda::wmma::load_matrix_sync(positions, scratch, 16, nvcuda::wmma::mem_row_major);
            #pragma unroll
            for (int i = 0; i < Fragment::num_elements; ++i) offsets[i] = int(positions.x[i]);
            __syncthreads();
        }

        template <typename F>
        __device__ __forceinline__ void Visit(const Fragment &fragment, F emit) const {
            #pragma unroll
            for (int i = 0; i < Fragment::num_elements; ++i)
                emit(offsets[i] / 16, offsets[i] % 16, fragment.x[i]);
        }

        __device__ __forceinline__ void StoreHalf(const Fragment &fragment, half *tile, int stride) const {
            Visit(fragment, [&](int row, int col, float value) { tile[row * stride + col] = __float2half_rn(value); });
        }
    };
#endif

    template <typename GateT>
    __global__ __launch_bounds__(256, 2)
    void Qwen4GdnChunkPrepareWU_8W(
            const half * __restrict__ qkv,
            const GateT * __restrict__ alpha, const GateT * __restrict__ beta,
            const float * __restrict__ aLog, const float * __restrict__ dtBias,
            half * __restrict__ outW, half * __restrict__ outU,
            half * __restrict__ outM,
            half * __restrict__ outQ, half * __restrict__ outK,
            float * __restrict__ outG,
            int keyHeads, int valueHeads, int sequence, int numChunks,
            float eps, float inv, bool betaIsProb) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 700
        using namespace nvcuda;
        const int chunk = blockIdx.x;
        const int head = blockIdx.y;
        const int headsPerKey = valueHeads / keyHeads;
        const int keyHead = head / headsPerKey;
        const bool writeQK = (head % headsPerKey) == 0;
        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;
        const size_t channels = size_t(2 * keyHeads + valueHeads) * 128;
        const size_t rowBase = size_t(chunk) * 64;
        const size_t chunkIdx = size_t(head) * numChunks + chunk;
        const size_t khChunkIdx = size_t(keyHead) * numChunks + chunk;

        __shared__ __align__(32) half shK[64][136];       // 17,408 B
        __shared__ __align__(32) union {
            struct {
                half q[64][136];                          // 17,408 B
                half m[64][64];                           //  8,192 B
            } qm;
            struct {
                float a[64][64];                          // 16,384 B
                half l[64][72];                           //  9,216 B
            } wy;
        } sh1;
        __shared__ float shG[64], shBeta[64], shExpG[64];

        const GdnAccumulatorLayout layout(&sh1.wy.a[0][0]);

        if (tid < 64) {
            const size_t tIdx = rowBase + tid;
            if (tIdx < (size_t)sequence) {
                const size_t gi = tIdx * valueHeads + head;
                const float x = Qwen4GdnGateToFloat(alpha[gi]) + dtBias[head];
                const float sp = x > 20.0f ? x : log1pf(__expf(x));
                shG[tid] = -expf(aLog[head]) * sp;
                const float bv = Qwen4GdnGateToFloat(beta[gi]);
                shBeta[tid] = betaIsProb ? bv : (1.0f / (1.0f + __expf(-bv)));
            } else {
                shG[tid] = 0.0f;
                shBeta[tid] = 0.0f;
            }
        }
        __syncthreads();
        if (tid < 64) {
            float val = shG[tid];
            #pragma unroll
            for (int off = 1; off < 32; off <<= 1) {
                const float up = __shfl_up_sync(0xffffffffu, val, off);
                if (lane >= off) val += up;
            }
            shG[tid] = val;
        }
        __syncthreads();
        if (tid >= 32 && tid < 64) shG[tid] += shG[31];
        __syncthreads();
        if (tid < 64) {
            outG[chunkIdx * 64 + tid] = shG[tid];
            shExpG[tid] = __expf(shG[tid]);
        }

        const float inv2 = inv * inv;
        for (int r = warp; r < 64; r += 8) {
            const size_t tRow = rowBase + r;
            half2 qh0 = __floats2half2_rn(0.0f, 0.0f), qh1 = __floats2half2_rn(0.0f, 0.0f);
            half2 kh0 = __floats2half2_rn(0.0f, 0.0f), kh1 = __floats2half2_rn(0.0f, 0.0f);
            if (tRow < (size_t)sequence) {
                const half *qp = qkv + tRow * channels + keyHead * 128;
                const half *kp = qp + keyHeads * 128;
                float4 q = Qwen4GdnLoad4(qp, lane);
                float4 k = Qwen4GdnLoad4(kp, lane);
                float qs = q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w;
                float ks = k.x*k.x + k.y*k.y + k.z*k.z + k.w*k.w;
                #pragma unroll
                for (int sh = 16; sh > 0; sh >>= 1) {
                    qs += __shfl_xor_sync(0xffffffffu, qs, sh);
                    ks += __shfl_xor_sync(0xffffffffu, ks, sh);
                }
                const float qn = rsqrtf(qs * (1.0f / 128.0f) + eps) * inv2;
                const float kn = rsqrtf(ks * (1.0f / 128.0f) + eps) * inv;
                qh0 = __floats2half2_rn(q.x * qn, q.y * qn);
                qh1 = __floats2half2_rn(q.z * qn, q.w * qn);
                kh0 = __floats2half2_rn(k.x * kn, k.y * kn);
                kh1 = __floats2half2_rn(k.z * kn, k.w * kn);
            }
            const int c4 = lane << 2;
            *reinterpret_cast<half2 *>(&sh1.qm.q[r][c4 + 0]) = qh0;
            *reinterpret_cast<half2 *>(&sh1.qm.q[r][c4 + 2]) = qh1;
            *reinterpret_cast<half2 *>(&shK[r][c4 + 0]) = kh0;
            *reinterpret_cast<half2 *>(&shK[r][c4 + 2]) = kh1;
            if (writeQK) {
                const size_t dstOff = khChunkIdx * (64 * 128) + r * 128 + c4;
                union { half2 h2[2]; uint2 u2; } qpck, kpck;
                qpck.h2[0] = qh0; qpck.h2[1] = qh1;
                kpck.h2[0] = kh0; kpck.h2[1] = kh1;
                *reinterpret_cast<uint2 *>(outQ + dstOff) = qpck.u2;
                *reinterpret_cast<uint2 *>(outK + dstOff) = kpck.u2;
            }
        }
        __syncthreads();

        auto getTri = [](int t, int &br, int &bc) {
            if (t == 0) { br = 0; bc = 0; }
            else if (t < 3) { br = 1; bc = t - 1; }
            else if (t < 6) { br = 2; bc = t - 3; }
            else { br = 3; bc = t - 6; }
        };

        // Causal M = tril((Q @ K^T) * exp(G_i - G_j)) -> sh1.qm.m -> coalesced outM.
        for (int tIdx = warp; tIdx < 10; tIdx += 8) {
            int br, bc; getTri(tIdx, br, bc);
            wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fq;
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> fk;
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
            wmma::fragment<wmma::accumulator, 16, 16, 16, half> fm;
            wmma::fill_fragment(fm, __float2half(0.0f));
            #pragma unroll
            for (int d = 0; d < 128; d += 16) {
                wmma::load_matrix_sync(fq, &sh1.qm.q[br * 16][d], 136);
                wmma::load_matrix_sync(fk, &shK[bc * 16][d], 136);
                wmma::mma_sync(fm, fq, fk, fm);
            }
            const int r0 = br * 16 + (lane >> 2), r1 = r0 + 8;
            const int c0 = bc * 16 + (lane & 3) * 2, c1 = c0 + 8;
            auto putM = [&](int row, int col, half hv) {
                sh1.qm.m[row][col] = __float2half_rn(row >= col ? __half2float(hv) * __expf(shG[row] - shG[col]) : 0.0f);
            };
            putM(r0, c0 + 0, fm.x[0]); putM(r0, c0 + 1, fm.x[1]);
            putM(r1, c0 + 0, fm.x[2]); putM(r1, c0 + 1, fm.x[3]);
            putM(r0, c1 + 0, fm.x[4]); putM(r0, c1 + 1, fm.x[5]);
            putM(r1, c1 + 0, fm.x[6]); putM(r1, c1 + 1, fm.x[7]);
#else
            wmma::fragment<wmma::accumulator, 16, 16, 16, float> fm;
            wmma::fill_fragment(fm, 0.0f);
            #pragma unroll
            for (int d = 0; d < 128; d += 16) {
                wmma::load_matrix_sync(fq, &sh1.qm.q[br * 16][d], 136);
                wmma::load_matrix_sync(fk, &shK[bc * 16][d], 136);
                wmma::mma_sync(fm, fq, fk, fm);
            }
            layout.Visit(fm, [&](int r, int c, float value) {
                const int row = br * 16 + r, col = bc * 16 + c;
                sh1.qm.m[row][col] = __float2half_rn(row >= col ? value * __expf(shG[row] - shG[col]) : 0.0f);
            });
#endif
        }
        __syncthreads();
        half *dstM = outM + chunkIdx * 4096;
        #pragma unroll
        for (int s = 0; s < 2; ++s) {
            const int i = tid + s * 256;
            const int r = i >> 3, c8 = (i & 7) << 3;
            *reinterpret_cast<uint4 *>(dstM + r * 64 + c8) =
                ((r >> 4) >= (c8 >> 4)) ? *reinterpret_cast<const uint4 *>(&sh1.qm.m[r][c8]) : make_uint4(0, 0, 0, 0);
        }
        __syncthreads();

        // Strictly lower-triangular A_ij -> sh1.wy.a (diag) & sh1.wy.l (off-diag half directly).
        for (int tIdx = warp; tIdx < 10; tIdx += 8) {
            int br, bc; getTri(tIdx, br, bc);
            wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fa;
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> fb;
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
            wmma::fragment<wmma::accumulator, 16, 16, 16, half> fc;
            wmma::fill_fragment(fc, __float2half(0.0f));
            #pragma unroll
            for (int d = 0; d < 128; d += 16) {
                wmma::load_matrix_sync(fa, &shK[br * 16][d], 136);
                wmma::load_matrix_sync(fb, &shK[bc * 16][d], 136);
                wmma::mma_sync(fc, fa, fb, fc);
            }
            const int lr0 = lane >> 2, lr1 = lr0 + 8;
            const int lc0 = (lane & 3) * 2, lc1 = lc0 + 8;
            auto putA = [&](int r, int c, half hv) {
                const int row = br * 16 + r, col = bc * 16 + c;
                const float a = row > col ? shBeta[row] * __expf(shG[row] - shG[col]) * __half2float(hv) : 0.0f;
                if (br == bc) sh1.wy.a[row][col] = a;
                else sh1.wy.l[bc * 16 + r][br * 16 + c] = __float2half_rn(a);
            };
            putA(lr0, lc0 + 0, fc.x[0]); putA(lr0, lc0 + 1, fc.x[1]);
            putA(lr1, lc0 + 0, fc.x[2]); putA(lr1, lc0 + 1, fc.x[3]);
            putA(lr0, lc1 + 0, fc.x[4]); putA(lr0, lc1 + 1, fc.x[5]);
            putA(lr1, lc1 + 0, fc.x[6]); putA(lr1, lc1 + 1, fc.x[7]);
#else
            wmma::fragment<wmma::accumulator, 16, 16, 16, float> fc;
            wmma::fill_fragment(fc, 0.0f);
            #pragma unroll
            for (int d = 0; d < 128; d += 16) {
                wmma::load_matrix_sync(fa, &shK[br * 16][d], 136);
                wmma::load_matrix_sync(fb, &shK[bc * 16][d], 136);
                wmma::mma_sync(fc, fa, fb, fc);
            }
            layout.Visit(fc, [&](int r, int c, float value) {
                const int row = br * 16 + r, col = bc * 16 + c;
                const float a = row > col ? shBeta[row] * __expf(shG[row] - shG[col]) * value : 0.0f;
                if (br == bc) sh1.wy.a[row][col] = a;
                else sh1.wy.l[bc * 16 + r][br * 16 + c] = __float2half_rn(a);
            });
#endif
        }
        __syncthreads();

        // Warps 0..3 invert four 16x16 diagonal blocks || Warps 4..7 scale shK by beta * exp(G).
        if (warp < 4) {
            const int b = warp * 16;
            for (int i = 1; i < 16; ++i) {
                float s = 0.0f;
                if (lane < i) {
                    s = -sh1.wy.a[b + i][b + lane];
                    for (int m = lane + 1; m < i; ++m)
                        s = fmaf(-sh1.wy.a[b + i][b + m], sh1.wy.a[b + m][b + lane], s);
                }
                __syncwarp();
                if (lane < i) sh1.wy.a[b + i][b + lane] = s;
                __syncwarp();
            }
            if (lane < 16) sh1.wy.a[b + lane][b + lane] = 1.0f;
            __syncwarp();
            for (int idx = lane; idx < 256; idx += 32) {
                const int r = idx >> 4, c = idx & 15;
                sh1.wy.l[b + r][b + c] = __float2half_rn(sh1.wy.a[b + r][b + c]);
            }
        } else {
            const int w4 = warp - 4;
            for (int r = w4; r < 64; r += 4) {
                const half2 sc2 = __float2half2_rn(shBeta[r] * shExpG[r]);
                half2 *p = reinterpret_cast<half2 *>(&shK[r][lane << 2]);
                p[0] = __hmul2(p[0], sc2); p[1] = __hmul2(p[1], sc2);
            }
        }
        __syncthreads();

        // Register-direct 3-phase WMMA solve for 6 off-diagonal blocks of L = (I + A)^-1.
        auto solveOff = [&](int br, int bc) {
            wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fa;
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fb;
            wmma::fragment<wmma::accumulator, 16, 16, 16, float> fc;
            wmma::fill_fragment(fc, 0.0f);
            for (int k = bc; k < br; ++k) {
                wmma::load_matrix_sync(fa, &sh1.wy.l[k * 16][br * 16], 72);
                wmma::load_matrix_sync(fb, &sh1.wy.l[k * 16][bc * 16], 72);
                wmma::mma_sync(fc, fa, fb, fc);
            }
            const int r0 = br * 16, c0 = bc * 16;
            layout.Visit(fc, [&](int r, int c, float value) {
                sh1.wy.l[r0 + r][c0 + c] = __float2half_rn(-value);
            });
            __syncwarp();
            wmma::fill_fragment(fc, 0.0f);
            wmma::load_matrix_sync(fa, &sh1.wy.l[r0][r0], 72);
            wmma::load_matrix_sync(fb, &sh1.wy.l[r0][c0], 72);
            wmma::mma_sync(fc, fa, fb, fc);
            layout.StoreHalf(fc, &sh1.wy.l[r0][c0], 72);
        };
        if (warp == 0) solveOff(1, 0);
        else if (warp == 1) solveOff(2, 1);
        else if (warp == 2) solveOff(3, 2);
        __syncthreads();
        if (warp == 0) solveOff(2, 0);
        else if (warp == 1) solveOff(3, 1);
        __syncthreads();
        if (warp == 0) solveOff(3, 0);
        __syncthreads();

        half *shOutHalf = reinterpret_cast<half *>(&sh1.wy.a[0][0]);
        const int wr = warp >> 1, wc = warp & 1;
        const int dMax = (wr + 1) * 16;
        {
            wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fl;
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fk;
            wmma::fragment<wmma::accumulator, 16, 16, 16, half> fw[4];
            #pragma unroll
            for (int n = 0; n < 4; ++n) wmma::fill_fragment(fw[n], __float2half(0.0f));
            for (int d = 0; d < dMax; d += 16) {
                wmma::load_matrix_sync(fl, &sh1.wy.l[wr * 16][d], 72);
                #pragma unroll
                for (int n = 0; n < 4; ++n) {
                    wmma::load_matrix_sync(fk, &shK[d][wc * 64 + n * 16], 136);
                    wmma::mma_sync(fw[n], fl, fk, fw[n]);
                }
            }
            #pragma unroll
            for (int n = 0; n < 4; ++n)
                wmma::store_matrix_sync(shOutHalf + wr * 16 * 128 + wc * 64 + n * 16, fw[n], 128, wmma::mem_row_major);
        }
        __syncthreads();
        half *dstW = outW + chunkIdx * (64 * 128);
        #pragma unroll
        for (int s = 0; s < 4; ++s) {
            const int i = tid + s * 256;
            const int r = i >> 4, c8 = (i & 15) << 3;
            *reinterpret_cast<uint4 *>(dstW + r * 128 + c8) = *reinterpret_cast<const uint4 *>(shOutHalf + r * 128 + c8);
        }

        const size_t vOff = size_t(2 * keyHeads + head) * 128;
        for (int r = warp; r < 64; r += 8) {
            const size_t tRow = rowBase + r;
            const int c4 = lane << 2;
            if (tRow < (size_t)sequence) {
                const float b = shBeta[r];
                const float4 vv = Qwen4GdnLoad4(qkv + tRow * channels + vOff, lane);
                *reinterpret_cast<half2 *>(&shK[r][c4 + 0]) = __floats2half2_rn(vv.x * b, vv.y * b);
                *reinterpret_cast<half2 *>(&shK[r][c4 + 2]) = __floats2half2_rn(vv.z * b, vv.w * b);
            } else {
                *reinterpret_cast<half2 *>(&shK[r][c4 + 0]) = __floats2half2_rn(0.0f, 0.0f);
                *reinterpret_cast<half2 *>(&shK[r][c4 + 2]) = __floats2half2_rn(0.0f, 0.0f);
            }
        }
        __syncthreads();

        {
            wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fl;
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fv;
            wmma::fragment<wmma::accumulator, 16, 16, 16, half> fu[4];
            #pragma unroll
            for (int n = 0; n < 4; ++n) wmma::fill_fragment(fu[n], __float2half(0.0f));
            for (int d = 0; d < dMax; d += 16) {
                wmma::load_matrix_sync(fl, &sh1.wy.l[wr * 16][d], 72);
                #pragma unroll
                for (int n = 0; n < 4; ++n) {
                    wmma::load_matrix_sync(fv, &shK[d][wc * 64 + n * 16], 136);
                    wmma::mma_sync(fu[n], fl, fv, fu[n]);
                }
            }
            #pragma unroll
            for (int n = 0; n < 4; ++n)
                wmma::store_matrix_sync(shOutHalf + wr * 16 * 128 + wc * 64 + n * 16, fu[n], 128, wmma::mem_row_major);
        }
        __syncthreads();
        half *dstU = outU + chunkIdx * (64 * 128);
        #pragma unroll
        for (int s = 0; s < 4; ++s) {
            const int i = tid + s * 256;
            const int r = i >> 4, c8 = (i & 15) << 3;
            *reinterpret_cast<uint4 *>(dstU + r * 128 + c8) = *reinterpret_cast<const uint4 *>(shOutHalf + r * 128 + c8);
        }
#endif
    }

    // Keep the recurrent state in WMMA fragments across chunks.
    __global__ __launch_bounds__(128, 2)
    void Qwen4GdnChunkRecurrentWU_4W(
            const half * __restrict__ inW, const half * __restrict__ inU,
            const half * __restrict__ inM,
            const half * __restrict__ inQ, const half * __restrict__ inK,
            const float * __restrict__ inG,
            const float * __restrict__ stateIn, float * __restrict__ stateOut,
            float * __restrict__ output,
            int keyHeads, int valueHeads, int sequence, int numChunks) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 700
        using namespace nvcuda;
        const int head = blockIdx.x;
        const int vTile = blockIdx.y;
        const int vBase = vTile * 32;
        const int keyHead = head / (valueHeads / keyHeads);
        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;
        const int rBase = warp * 16;
        const int mBase = warp * 32;

        wmma::fragment<wmma::accumulator, 16, 16, 16, float> s00, s01, s10, s11;
        const size_t stateBase = size_t(head) * 128 * 128 + vBase;
        wmma::load_matrix_sync(s00, stateIn + stateBase + (mBase + 0) * 128 + 0, 128, wmma::mem_row_major);
        wmma::load_matrix_sync(s01, stateIn + stateBase + (mBase + 0) * 128 + 16, 128, wmma::mem_row_major);
        wmma::load_matrix_sync(s10, stateIn + stateBase + (mBase + 16) * 128 + 0, 128, wmma::mem_row_major);
        wmma::load_matrix_sync(s11, stateIn + stateBase + (mBase + 16) * 128 + 16, 128, wmma::mem_row_major);

        __shared__ __align__(32) half shS[128][40];
        __shared__ __align__(32) half shX[64][136];
        __shared__ __align__(32) half shV[64][40];
        __shared__ __align__(32) union {
            float tmp[64][36];
            half m[64][72];
        } shTmp;
        __shared__ float shExpG[64], shExpDecay[64];

        const GdnAccumulatorLayout layout(&shTmp.tmp[0][0]);
        const size_t headChunkBase = size_t(head) * numChunks;
        const size_t khChunkBase = size_t(keyHead) * numChunks;

        for (int c = 0; c < numChunks; ++c) {
            const size_t cid = headChunkBase + c;
            const size_t khCid = khChunkBase + c;
            const size_t rowBase = size_t(c) * 64;

            if (tid < 64) {
                const float g = inG[cid * 64 + tid];
                const float gLast = inG[cid * 64 + 63];
                shExpG[tid] = __expf(g);
                shExpDecay[tid] = __expf(gLast - g);
            }
            layout.StoreHalf(s00, &shS[mBase][0], 40);
            layout.StoreHalf(s01, &shS[mBase][16], 40);
            layout.StoreHalf(s10, &shS[mBase + 16][0], 40);
            layout.StoreHalf(s11, &shS[mBase + 16][16], 40);
            const half *wPtr = inW + cid * (64 * 128);
            #pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = (i & 15) << 3;
                *reinterpret_cast<uint4 *>(&shX[r][c8]) = __ldg(reinterpret_cast<const uint4 *>(wPtr + r * 128 + c8));
            }
            __syncthreads();
            const float decay = shExpG[63];

            {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fa;
                wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fb0, fb1;
                wmma::fragment<wmma::accumulator, 16, 16, 16, float> fc0, fc1;
                wmma::fill_fragment(fc0, 0.0f); wmma::fill_fragment(fc1, 0.0f);
                #pragma unroll
                for (int d = 0; d < 128; d += 16) {
                    wmma::load_matrix_sync(fa, &shX[rBase][d], 136);
                    wmma::load_matrix_sync(fb0, &shS[d][0], 40);
                    wmma::load_matrix_sync(fb1, &shS[d][16], 40);
                    wmma::mma_sync(fc0, fa, fb0, fc0);
                    wmma::mma_sync(fc1, fa, fb1, fc1);
                }
                wmma::store_matrix_sync(&shTmp.tmp[rBase][0], fc0, 36, wmma::mem_row_major);
                wmma::store_matrix_sync(&shTmp.tmp[rBase][16], fc1, 36, wmma::mem_row_major);
            }
            __syncthreads();

            const half *uPtr = inU + cid * (64 * 128) + vBase;
            for (int r = warp; r < 64; r += 4) {
                shV[r][lane] = __float2half_rn(__half2float(__ldg(&uPtr[r * 128 + lane])) - shTmp.tmp[r][lane]);
            }
            const half *qPtr = inQ + khCid * (64 * 128);
            #pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = (i & 15) << 3;
                const half2 sc2 = __float2half2_rn(shExpG[r]);
                union { uint4 u4; half2 h2[4]; } v;
                v.u4 = __ldg(reinterpret_cast<const uint4 *>(qPtr + r * 128 + c8));
                v.h2[0] = __hmul2(v.h2[0], sc2); v.h2[1] = __hmul2(v.h2[1], sc2);
                v.h2[2] = __hmul2(v.h2[2], sc2); v.h2[3] = __hmul2(v.h2[3], sc2);
                *reinterpret_cast<uint4 *>(&shX[r][c8]) = v.u4;
            }
            __syncthreads();
            const half *mPtr = inM + cid * 4096;
            #pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 3, c8 = (i & 7) << 3;
                *reinterpret_cast<uint4 *>(&shTmp.m[r][c8]) = __ldg(reinterpret_cast<const uint4 *>(mPtr + r * 64 + c8));
            }
            __syncthreads();

            {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fa;
                wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fb0, fb1;
                wmma::fragment<wmma::accumulator, 16, 16, 16, float> fo0, fo1;
                wmma::fill_fragment(fo0, 0.0f); wmma::fill_fragment(fo1, 0.0f);
                #pragma unroll
                for (int d = 0; d < 128; d += 16) {
                    wmma::load_matrix_sync(fa, &shX[rBase][d], 136);
                    wmma::load_matrix_sync(fb0, &shS[d][0], 40);
                    wmma::load_matrix_sync(fb1, &shS[d][16], 40);
                    wmma::mma_sync(fo0, fa, fb0, fo0);
                    wmma::mma_sync(fo1, fa, fb1, fo1);
                }
                const int dMax = rBase + 16;
                for (int d = 0; d < dMax; d += 16) {
                    wmma::load_matrix_sync(fa, &shTmp.m[rBase][d], 72);
                    wmma::load_matrix_sync(fb0, &shV[d][0], 40);
                    wmma::load_matrix_sync(fb1, &shV[d][16], 40);
                    wmma::mma_sync(fo0, fa, fb0, fo0);
                    wmma::mma_sync(fo1, fa, fb1, fo1);
                }
                __syncthreads();
                wmma::store_matrix_sync(&shTmp.tmp[rBase][0], fo0, 36, wmma::mem_row_major);
                wmma::store_matrix_sync(&shTmp.tmp[rBase][16], fo1, 36, wmma::mem_row_major);
            }
            const half *kPtr = inK + khCid * (64 * 128);
            #pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = (i & 15) << 3;
                const half2 sc2 = __float2half2_rn(shExpDecay[r]);
                union { uint4 u4; half2 h2[4]; } v;
                v.u4 = __ldg(reinterpret_cast<const uint4 *>(kPtr + r * 128 + c8));
                v.h2[0] = __hmul2(v.h2[0], sc2); v.h2[1] = __hmul2(v.h2[1], sc2);
                v.h2[2] = __hmul2(v.h2[2], sc2); v.h2[3] = __hmul2(v.h2[3], sc2);
                *reinterpret_cast<uint4 *>(&shX[r][c8]) = v.u4;
            }
            __syncthreads();

            for (int r = warp; r < 64; r += 4) {
                if (rowBase + r < (size_t)sequence) {
                    output[((rowBase + r) * valueHeads + head) * 128 + vBase + lane] = shTmp.tmp[r][lane];
                }
            }
            #pragma unroll
            for (int e = 0; e < 8; ++e) {
                s00.x[e] *= decay; s01.x[e] *= decay;
                s10.x[e] *= decay; s11.x[e] *= decay;
            }
            {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::col_major> fk0, fk1;
                wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fv0, fv1;
                #pragma unroll
                for (int ks = 0; ks < 64; ks += 16) {
                    wmma::load_matrix_sync(fk0, &shX[ks][mBase], 136);
                    wmma::load_matrix_sync(fk1, &shX[ks][mBase + 16], 136);
                    wmma::load_matrix_sync(fv0, &shV[ks][0], 40);
                    wmma::load_matrix_sync(fv1, &shV[ks][16], 40);
                    wmma::mma_sync(s00, fk0, fv0, s00);
                    wmma::mma_sync(s01, fk0, fv1, s01);
                    wmma::mma_sync(s10, fk1, fv0, s10);
                    wmma::mma_sync(s11, fk1, fv1, s11);
                }
            }
            __syncthreads();
        }

        wmma::store_matrix_sync(stateOut + stateBase + (mBase + 0) * 128 + 0, s00, 128, wmma::mem_row_major);
        wmma::store_matrix_sync(stateOut + stateBase + (mBase + 0) * 128 + 16, s01, 128, wmma::mem_row_major);
        wmma::store_matrix_sync(stateOut + stateBase + (mBase + 16) * 128 + 0, s10, 128, wmma::mem_row_major);
        wmma::store_matrix_sync(stateOut + stateBase + (mBase + 16) * 128 + 16, s11, 128, wmma::mem_row_major);
#endif
    }

    // M10B-3 G3: 64-CTA (vTile=16 -> dim3(valueHeads=8, 8)) recurrent WY kernel for SM75 Turing.
    // Wave 2a-clean: Bank-conflict-free SM75 PTX mma.m16n8k8 GDN RecurrentWY kernel (32,512 B SMEM -> 2 CTAs/SM).
    // Eliminates GdnAccumulatorLayout scalar STS, 4/8-way SMEM bank conflicts on shS/shV/shM, double shTmp.tmpH roundtrip,
    // scalar inU/output loads/stores, and 1 barrier per 64-tok chunk (100% precision-equivalent to wmma V16!).
    template <typename OutT>
    __global__ __launch_bounds__(128, 2)
    void Qwen4GdnChunkRecurrentWU_4W_V16_Sm75Ptx(
            const half * __restrict__ inW, const half * __restrict__ inU,
            const half * __restrict__ inM,
            const half * __restrict__ inQ, const half * __restrict__ inK,
            const float * __restrict__ inG,
            const float * __restrict__ stateIn, float * __restrict__ stateOut,
            OutT * __restrict__ output,
            int keyHeads, int valueHeads, int sequence, int numChunks) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        const int head = blockIdx.y;
        const int vTile = blockIdx.x;
        const int vBase = vTile * 16;
        const int keyHead = head / (valueHeads / keyHeads);
        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;
        const int rBase = warp * 16;
        const int mBase = warp * 32;
        const int rA = lane & 15;
        const int cABit = lane >> 4;
        const int gRow = lane >> 2;
        const int gPair = 2 * (lane & 3);
        const int qTrans = lane >> 3;      // 0..3
        const int r8Trans = lane & 7;      // 0..7
        const int b8Row = lane & 7;        // 0..7
        const int b8Half = (lane >> 3) & 1; // 0..1

        const size_t stateBase = size_t(head) * 128 * 128 + vBase;
        float sReg[2][2][4];
#pragma unroll
        for (int wm = 0; wm < 2; ++wm) {
#pragma unroll
            for (int wn = 0; wn < 2; ++wn) {
                const float2 v0 = *reinterpret_cast<const float2 *>(
                    stateIn + stateBase + size_t(mBase + wm * 16 + gRow) * 128 + wn * 8 + gPair);
                const float2 v1 = *reinterpret_cast<const float2 *>(
                    stateIn + stateBase + size_t(mBase + wm * 16 + gRow + 8) * 128 + wn * 8 + gPair);
                sReg[wm][wn][0] = v0.x;
                sReg[wm][wn][1] = v0.y;
                sReg[wm][wn][2] = v1.x;
                sReg[wm][wn][3] = v1.y;
            }
        }

        __shared__ __align__(32) half shX[64][128];   // 16,384 B (XOR-swizzled 8-half chunks, 0 bank conflicts)
        __shared__ __align__(32) half shM[64][64];    //  8,192 B (XOR-swizzled 8-half chunks, 0 bank conflicts)
        __shared__ __align__(32) half shST[16][136];  //  4,352 B (transposed S, stride 136 = 4 banks mod 32, 0 BC)
        __shared__ __align__(32) half shV[64][24];    //  3,072 B (stride 24 = 12 banks mod 32, 0 BC)
        __shared__ float shExpG[64], shExpDecay[64];  //    512 B (Total = 32,512 B <= 32 KiB -> 2 CTAs/SM!)

        const size_t headChunkBase = size_t(head) * numChunks;
        const size_t khChunkBase = size_t(keyHead) * numChunks;

        for (int c = 0; c < numChunks; ++c) {
            const size_t cid = headChunkBase + c;
            const size_t khCid = khChunkBase + c;
            const size_t rowBase = size_t(c) * 64;

            if (tid < 64) {
                const float g = __ldg(&inG[cid * 64 + tid]);
                const float gLast = __ldg(&inG[cid * 64 + 63]);
                shExpG[tid] = __expf(g);
                shExpDecay[tid] = __expf(gLast - g);
            }
#pragma unroll
            for (int wm = 0; wm < 2; ++wm) {
                const int kr0 = mBase + wm * 16 + gRow;
                const int kr1 = kr0 + 8;
#pragma unroll
                for (int wn = 0; wn < 2; ++wn) {
                    const int vc = wn * 8 + gPair;
                    shST[vc + 0][kr0] = __float2half_rn(sReg[wm][wn][0]);
                    shST[vc + 1][kr0] = __float2half_rn(sReg[wm][wn][1]);
                    shST[vc + 0][kr1] = __float2half_rn(sReg[wm][wn][2]);
                    shST[vc + 1][kr1] = __float2half_rn(sReg[wm][wn][3]);
                }
            }
            const half *wPtr = inW + cid * (64 * 128);
#pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = i & 15;
                const int swiz = c8 ^ (r & 7);
                *reinterpret_cast<uint4 *>(&shX[r][swiz << 3]) = __ldg(reinterpret_cast<const uint4 *>(wPtr + r * 128 + (c8 << 3)));
            }
            const half *mPtr = inM + cid * 4096;
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 3, c8 = i & 7;
                const int swiz = c8 ^ (r & 7);
                *reinterpret_cast<uint4 *>(&shM[r][swiz << 3]) = __ldg(reinterpret_cast<const uint4 *>(mPtr + r * 64 + (c8 << 3)));
            }
            __syncthreads();
            const float decay = shExpG[63];

            // Step 1: fc = W[64, 128] @ S[128, 16] -> direct register subtraction from inU -> shV[64][24] (0 shTmp roundtrip!)
            {
                uint32_t fc[2][2] = {};
#pragma unroll
                for (int d = 0; d < 128; d += 16) {
                    const int rowW = rBase + rA;
                    const int swizW = ((d >> 3) + cABit) ^ (rowW & 7);
                    unsigned a0, a1, a2, a3;
                    const uint32_t addrA = static_cast<uint32_t>(__cvta_generic_to_shared(&shX[rowW][swizW << 3]));
                    asm volatile("ldmatrix.sync.aligned.x4.m8n8.shared.b16 {%0,%1,%2,%3}, [%4];\n"
                                 : "=r"(a0), "=r"(a1), "=r"(a2), "=r"(a3) : "r"(addrA));
#pragma unroll
                    for (int wn = 0; wn < 2; ++wn) {
                        unsigned b0, b1;
                        const uint32_t addrB = static_cast<uint32_t>(__cvta_generic_to_shared(&shST[wn * 8 + b8Row][d + b8Half * 8]));
                        asm volatile("ldmatrix.sync.aligned.x2.m8n8.shared.b16 {%0,%1}, [%2];\n"
                                     : "=r"(b0), "=r"(b1) : "r"(addrB));
                        asm volatile(
                            "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%2,%3}, {%4}, {%0,%1};\n"
                            "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%5,%6}, {%7}, {%0,%1};\n"
                            : "+r"(fc[wn][0]), "+r"(fc[wn][1])
                            : "r"(a0), "r"(a1), "r"(b0), "r"(a2), "r"(a3), "r"(b1));
                    }
                }
                const half *uPtr = inU + cid * (64 * 128) + vBase;
                const int vr0 = rBase + gRow;
                const int vr1 = vr0 + 8;
#pragma unroll
                for (int wn = 0; wn < 2; ++wn) {
                    const int vc = wn * 8 + gPair;
                    const half2 u0 = __ldg(reinterpret_cast<const half2 *>(uPtr + vr0 * 128 + vc));
                    const half2 u1 = __ldg(reinterpret_cast<const half2 *>(uPtr + vr1 * 128 + vc));
                    const float2 uf0 = __half22float2(u0);
                    const float2 uf1 = __half22float2(u1);
                    const float2 ff0 = __half22float2(*reinterpret_cast<const half2 *>(&fc[wn][0]));
                    const float2 ff1 = __half22float2(*reinterpret_cast<const half2 *>(&fc[wn][1]));
                    *reinterpret_cast<half2 *>(&shV[vr0][vc]) = __floats2half2_rn(uf0.x - ff0.x, uf0.y - ff0.y);
                    *reinterpret_cast<half2 *>(&shV[vr1][vc]) = __floats2half2_rn(uf1.x - ff1.x, uf1.y - ff1.y);
                }
            }
            __syncthreads();

            // Load Q * exp(g) into shX[64][128] (shM already loaded!)
            const half *qPtr = inQ + khCid * (64 * 128);
#pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = i & 15;
                const int swiz = c8 ^ (r & 7);
                const half2 sc2 = __float2half2_rn(shExpG[r]);
                union { uint4 u4; half2 h2[4]; } v;
                v.u4 = __ldg(reinterpret_cast<const uint4 *>(qPtr + r * 128 + (c8 << 3)));
                v.h2[0] = __hmul2(v.h2[0], sc2); v.h2[1] = __hmul2(v.h2[1], sc2);
                v.h2[2] = __hmul2(v.h2[2], sc2); v.h2[3] = __hmul2(v.h2[3], sc2);
                *reinterpret_cast<uint4 *>(&shX[r][swiz << 3]) = v.u4;
            }
            __syncthreads();

            // Step 2: fo = Q @ S + M @ V -> direct vectorized write to output (0 shTmp roundtrip!)
            {
                uint32_t fo[2][2] = {};
#pragma unroll
                for (int d = 0; d < 128; d += 16) {
                    const int rowQ = rBase + rA;
                    const int swizQ = ((d >> 3) + cABit) ^ (rowQ & 7);
                    unsigned a0, a1, a2, a3;
                    const uint32_t addrA = static_cast<uint32_t>(__cvta_generic_to_shared(&shX[rowQ][swizQ << 3]));
                    asm volatile("ldmatrix.sync.aligned.x4.m8n8.shared.b16 {%0,%1,%2,%3}, [%4];\n"
                                 : "=r"(a0), "=r"(a1), "=r"(a2), "=r"(a3) : "r"(addrA));
#pragma unroll
                    for (int wn = 0; wn < 2; ++wn) {
                        unsigned b0, b1;
                        const uint32_t addrB = static_cast<uint32_t>(__cvta_generic_to_shared(&shST[wn * 8 + b8Row][d + b8Half * 8]));
                        asm volatile("ldmatrix.sync.aligned.x2.m8n8.shared.b16 {%0,%1}, [%2];\n"
                                     : "=r"(b0), "=r"(b1) : "r"(addrB));
                        asm volatile(
                            "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%2,%3}, {%4}, {%0,%1};\n"
                            "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%5,%6}, {%7}, {%0,%1};\n"
                            : "+r"(fo[wn][0]), "+r"(fo[wn][1])
                            : "r"(a0), "r"(a1), "r"(b0), "r"(a2), "r"(a3), "r"(b1));
                    }
                }
                const int dMax = rBase + 16;
                for (int d = 0; d < dMax; d += 16) {
                    const int rowM = rBase + rA;
                    const int swizM = ((d >> 3) + cABit) ^ (rowM & 7);
                    unsigned a0, a1, a2, a3;
                    const uint32_t addrA = static_cast<uint32_t>(__cvta_generic_to_shared(&shM[rowM][swizM << 3]));
                    asm volatile("ldmatrix.sync.aligned.x4.m8n8.shared.b16 {%0,%1,%2,%3}, [%4];\n"
                                 : "=r"(a0), "=r"(a1), "=r"(a2), "=r"(a3) : "r"(addrA));
#pragma unroll
                    for (int wn = 0; wn < 2; ++wn) {
                        unsigned b0, b1;
                        const uint32_t addrB = static_cast<uint32_t>(__cvta_generic_to_shared(&shV[d + b8Half * 8 + b8Row][wn * 8]));
                        asm volatile("ldmatrix.sync.aligned.x2.trans.m8n8.shared.b16 {%0,%1}, [%2];\n"
                                     : "=r"(b0), "=r"(b1) : "r"(addrB));
                        asm volatile(
                            "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%2,%3}, {%4}, {%0,%1};\n"
                            "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%5,%6}, {%7}, {%0,%1};\n"
                            : "+r"(fo[wn][0]), "+r"(fo[wn][1])
                            : "r"(a0), "r"(a1), "r"(b0), "r"(a2), "r"(a3), "r"(b1));
                    }
                }
                const size_t gr0 = rowBase + rBase + gRow;
                const size_t gr1 = gr0 + 8;
#pragma unroll
                for (int wn = 0; wn < 2; ++wn) {
                    const int vc = vBase + wn * 8 + gPair;
                    if (gr0 < (size_t)sequence) {
                        if constexpr (std::is_same_v<OutT, half>) {
                            *reinterpret_cast<half2 *>(output + (gr0 * valueHeads + head) * 128 + vc) =
                                *reinterpret_cast<const half2 *>(&fo[wn][0]);
                        } else {
                            *reinterpret_cast<float2 *>(output + (gr0 * valueHeads + head) * 128 + vc) =
                                __half22float2(*reinterpret_cast<const half2 *>(&fo[wn][0]));
                        }
                    }
                    if (gr1 < (size_t)sequence) {
                        if constexpr (std::is_same_v<OutT, half>) {
                            *reinterpret_cast<half2 *>(output + (gr1 * valueHeads + head) * 128 + vc) =
                                *reinterpret_cast<const half2 *>(&fo[wn][1]);
                        } else {
                            *reinterpret_cast<float2 *>(output + (gr1 * valueHeads + head) * 128 + vc) =
                                __half22float2(*reinterpret_cast<const half2 *>(&fo[wn][1]));
                        }
                    }
                }
            }
            __syncthreads();

            // Load K * exp(gLast - g) into shX[64][128]
            const half *kPtr = inK + khCid * (64 * 128);
#pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = i & 15;
                const int swiz = c8 ^ (r & 7);
                const half2 sc2 = __float2half2_rn(shExpDecay[r]);
                union { uint4 u4; half2 h2[4]; } v;
                v.u4 = __ldg(reinterpret_cast<const uint4 *>(kPtr + r * 128 + (c8 << 3)));
                v.h2[0] = __hmul2(v.h2[0], sc2); v.h2[1] = __hmul2(v.h2[1], sc2);
                v.h2[2] = __hmul2(v.h2[2], sc2); v.h2[3] = __hmul2(v.h2[3], sc2);
                *reinterpret_cast<uint4 *>(&shX[r][swiz << 3]) = v.u4;
            }
            __syncthreads();

            // Step 3: ds = K^T[128, 64] @ V[64, 16] -> FP32 state update in sReg
            {
                uint32_t ds[2][2][2] = {};
#pragma unroll
                for (int ks = 0; ks < 64; ks += 16) {
                    unsigned b0[2], b1[2];
#pragma unroll
                    for (int wn = 0; wn < 2; ++wn) {
                        const uint32_t addrB = static_cast<uint32_t>(__cvta_generic_to_shared(&shV[ks + b8Half * 8 + b8Row][wn * 8]));
                        asm volatile("ldmatrix.sync.aligned.x2.trans.m8n8.shared.b16 {%0,%1}, [%2];\n"
                                     : "=r"(b0[wn]), "=r"(b1[wn]) : "r"(addrB));
                    }
#pragma unroll
                    for (int wm = 0; wm < 2; ++wm) {
                        const int rowK = ks + ((qTrans >> 1) * 8) + r8Trans;
                        const int col8K = ((mBase + wm * 16) >> 3) + (qTrans & 1);
                        const int swizK = col8K ^ (rowK & 7);
                        unsigned a0, a1, a2, a3;
                        const uint32_t addrA = static_cast<uint32_t>(__cvta_generic_to_shared(&shX[rowK][swizK << 3]));
                        asm volatile("ldmatrix.sync.aligned.x4.trans.m8n8.shared.b16 {%0,%1,%2,%3}, [%4];\n"
                                     : "=r"(a0), "=r"(a1), "=r"(a2), "=r"(a3) : "r"(addrA));
#pragma unroll
                        for (int wn = 0; wn < 2; ++wn) {
                            asm volatile(
                                "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%2,%3}, {%4}, {%0,%1};\n"
                                "mma.sync.aligned.m16n8k8.row.col.f16.f16.f16.f16 {%0,%1}, {%5,%6}, {%7}, {%0,%1};\n"
                                : "+r"(ds[wm][wn][0]), "+r"(ds[wm][wn][1])
                                : "r"(a0), "r"(a1), "r"(b0[wn]), "r"(a2), "r"(a3), "r"(b1[wn]));
                        }
                    }
                }
#pragma unroll
                for (int wm = 0; wm < 2; ++wm) {
#pragma unroll
                    for (int wn = 0; wn < 2; ++wn) {
                        const float2 d0 = __half22float2(*reinterpret_cast<const half2 *>(&ds[wm][wn][0]));
                        const float2 d1 = __half22float2(*reinterpret_cast<const half2 *>(&ds[wm][wn][1]));
                        sReg[wm][wn][0] = fmaf(sReg[wm][wn][0], decay, d0.x);
                        sReg[wm][wn][1] = fmaf(sReg[wm][wn][1], decay, d0.y);
                        sReg[wm][wn][2] = fmaf(sReg[wm][wn][2], decay, d1.x);
                        sReg[wm][wn][3] = fmaf(sReg[wm][wn][3], decay, d1.y);
                    }
                }
            }
            __syncthreads();
        }

#pragma unroll
        for (int wm = 0; wm < 2; ++wm) {
#pragma unroll
            for (int wn = 0; wn < 2; ++wn) {
                *reinterpret_cast<float2 *>(
                    stateOut + stateBase + size_t(mBase + wm * 16 + gRow) * 128 + wn * 8 + gPair) =
                    make_float2(sReg[wm][wn][0], sReg[wm][wn][1]);
                *reinterpret_cast<float2 *>(
                    stateOut + stateBase + size_t(mBase + wm * 16 + gRow + 8) * 128 + wn * 8 + gPair) =
                    make_float2(sReg[wm][wn][2], sReg[wm][wn][3]);
            }
        }
#endif
    }

    // Activates all 56/56 SMs in a single wave (SMEM = 32,256 B <= 32 KiB -> 2 CTAs/SM) and writes
    // direct FP16 (or FP32) output, halving core HBM traffic with 100% FP32 state accumulation.
    template <typename OutT>
    __global__ __launch_bounds__(128, 2)
    void Qwen4GdnChunkRecurrentWU_4W_V16(
            const half * __restrict__ inW, const half * __restrict__ inU,
            const half * __restrict__ inM,
            const half * __restrict__ inQ, const half * __restrict__ inK,
            const float * __restrict__ inG,
            const float * __restrict__ stateIn, float * __restrict__ stateOut,
            OutT * __restrict__ output,
            int keyHeads, int valueHeads, int sequence, int numChunks) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 700
        using namespace nvcuda;
        const int head = blockIdx.y;
        const int vTile = blockIdx.x;
        const int vBase = vTile * 16;
        const int keyHead = head / (valueHeads / keyHeads);
        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int rBase = warp * 16;
        const int mBase = warp * 32;
        const int r8Base = tid >> 4;   // 0..7
        const int c16 = tid & 15;      // 0..15

        wmma::fragment<wmma::accumulator, 16, 16, 16, float> s0, s1;
        const size_t stateBase = size_t(head) * 128 * 128 + vBase;
        wmma::load_matrix_sync(s0, stateIn + stateBase + (mBase + 0) * 128, 128, wmma::mem_row_major);
        wmma::load_matrix_sync(s1, stateIn + stateBase + (mBase + 16) * 128, 128, wmma::mem_row_major);

        __shared__ __align__(32) half shS[128][16];        //  4,096 B
        __shared__ __align__(32) half shX[64][136];        // 17,408 B
        __shared__ __align__(32) half shV[64][16];         //  2,048 B
        __shared__ __align__(32) union {
            float tmp[64][20];                             //  5,120 B
            half tmpH[64][24];                             //  3,072 B (M11C-1c: FP16 WMMA!)
            half m[64][64];                                //  8,192 B
        } shTmp;
        __shared__ float shExpG[64], shExpDecay[64];       //    512 B (total = 32,256 B <= 32 KiB)

        const GdnAccumulatorLayout layout(&shTmp.tmp[0][0]);
        const size_t headChunkBase = size_t(head) * numChunks;
        const size_t khChunkBase = size_t(keyHead) * numChunks;

        for (int c = 0; c < numChunks; ++c) {
            const size_t cid = headChunkBase + c;
            const size_t khCid = khChunkBase + c;
            const size_t rowBase = size_t(c) * 64;

            if (tid < 64) {
                const float g = inG[cid * 64 + tid];
                const float gLast = inG[cid * 64 + 63];
                shExpG[tid] = __expf(g);
                shExpDecay[tid] = __expf(gLast - g);
            }
            layout.StoreHalf(s0, &shS[mBase][0], 16);
            layout.StoreHalf(s1, &shS[mBase + 16][0], 16);
            const half *wPtr = inW + cid * (64 * 128);
            #pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = (i & 15) << 3;
                *reinterpret_cast<uint4 *>(&shX[r][c8]) = __ldg(reinterpret_cast<const uint4 *>(wPtr + r * 128 + c8));
            }
            __syncthreads();
            const float decay = shExpG[63];

            {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fa;
                wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fb;
                wmma::fragment<wmma::accumulator, 16, 16, 16, half> fc;
                wmma::fill_fragment(fc, __float2half(0.0f));
                #pragma unroll
                for (int d = 0; d < 128; d += 16) {
                    wmma::load_matrix_sync(fa, &shX[rBase][d], 136);
                    wmma::load_matrix_sync(fb, &shS[d][0], 16);
                    wmma::mma_sync(fc, fa, fb, fc);
                }
                wmma::store_matrix_sync(&shTmp.tmpH[rBase][0], fc, 24, wmma::mem_row_major);
            }
            __syncthreads();

            const half *uPtr = inU + cid * (64 * 128) + vBase;
            #pragma unroll
            for (int r = r8Base; r < 64; r += 8) {
                shV[r][c16] = __float2half_rn(__half2float(__ldg(&uPtr[r * 128 + c16])) - __half2float(shTmp.tmpH[r][c16]));
            }
            const half *qPtr = inQ + khCid * (64 * 128);
            #pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = (i & 15) << 3;
                const half2 sc2 = __float2half2_rn(shExpG[r]);
                union { uint4 u4; half2 h2[4]; } v;
                v.u4 = __ldg(reinterpret_cast<const uint4 *>(qPtr + r * 128 + c8));
                v.h2[0] = __hmul2(v.h2[0], sc2); v.h2[1] = __hmul2(v.h2[1], sc2);
                v.h2[2] = __hmul2(v.h2[2], sc2); v.h2[3] = __hmul2(v.h2[3], sc2);
                *reinterpret_cast<uint4 *>(&shX[r][c8]) = v.u4;
            }
            __syncthreads();
            const half *mPtr = inM + cid * 4096;
            #pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 3, c8 = (i & 7) << 3;
                *reinterpret_cast<uint4 *>(&shTmp.m[r][c8]) = __ldg(reinterpret_cast<const uint4 *>(mPtr + r * 64 + c8));
            }
            __syncthreads();

            {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fa;
                wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fb;
                wmma::fragment<wmma::accumulator, 16, 16, 16, half> fo;
                wmma::fill_fragment(fo, __float2half(0.0f));
                #pragma unroll
                for (int d = 0; d < 128; d += 16) {
                    wmma::load_matrix_sync(fa, &shX[rBase][d], 136);
                    wmma::load_matrix_sync(fb, &shS[d][0], 16);
                    wmma::mma_sync(fo, fa, fb, fo);
                }
                const int dMax = rBase + 16;
                for (int d = 0; d < dMax; d += 16) {
                    wmma::load_matrix_sync(fa, &shTmp.m[rBase][d], 64);
                    wmma::load_matrix_sync(fb, &shV[d][0], 16);
                    wmma::mma_sync(fo, fa, fb, fo);
                }
                __syncthreads();
                wmma::store_matrix_sync(&shTmp.tmpH[rBase][0], fo, 24, wmma::mem_row_major);
            }
            const half *kPtr = inK + khCid * (64 * 128);
            #pragma unroll
            for (int s = 0; s < 8; ++s) {
                const int i = tid + s * 128;
                const int r = i >> 4, c8 = (i & 15) << 3;
                const half2 sc2 = __float2half2_rn(shExpDecay[r]);
                union { uint4 u4; half2 h2[4]; } v;
                v.u4 = __ldg(reinterpret_cast<const uint4 *>(kPtr + r * 128 + c8));
                v.h2[0] = __hmul2(v.h2[0], sc2); v.h2[1] = __hmul2(v.h2[1], sc2);
                v.h2[2] = __hmul2(v.h2[2], sc2); v.h2[3] = __hmul2(v.h2[3], sc2);
                *reinterpret_cast<uint4 *>(&shX[r][c8]) = v.u4;
            }
            __syncthreads();

            #pragma unroll
            for (int r = r8Base; r < 64; r += 8) {
                if (rowBase + r < (size_t)sequence) {
                    const half valH = shTmp.tmpH[r][c16];
                    if constexpr (std::is_same_v<OutT, half>) {
                        output[((rowBase + r) * valueHeads + head) * 128 + vBase + c16] = valH;
                    } else {
                        output[((rowBase + r) * valueHeads + head) * 128 + vBase + c16] = __half2float(valH);
                    }
                }
            }
            {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::col_major> fk0, fk1;
                wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> fv;
                wmma::fragment<wmma::accumulator, 16, 16, 16, half> ds0, ds1;
                wmma::fill_fragment(ds0, __float2half(0.0f));
                wmma::fill_fragment(ds1, __float2half(0.0f));
                #pragma unroll
                for (int ks = 0; ks < 64; ks += 16) {
                    wmma::load_matrix_sync(fk0, &shX[ks][mBase], 136);
                    wmma::load_matrix_sync(fk1, &shX[ks][mBase + 16], 136);
                    wmma::load_matrix_sync(fv, &shV[ks][0], 16);
                    wmma::mma_sync(ds0, fk0, fv, ds0);
                    wmma::mma_sync(ds1, fk1, fv, ds1);
                }
                #pragma unroll
                for (int e = 0; e < 8; ++e) {
                    s0.x[e] = fmaf(s0.x[e], decay, __half2float(ds0.x[e]));
                    s1.x[e] = fmaf(s1.x[e], decay, __half2float(ds1.x[e]));
                }
            }
            __syncthreads();
        }

        wmma::store_matrix_sync(stateOut + stateBase + (mBase + 0) * 128, s0, 128, wmma::mem_row_major);
        wmma::store_matrix_sync(stateOut + stateBase + (mBase + 16) * 128, s1, 128, wmma::mem_row_major);
#endif
    }

    __global__ __launch_bounds__(128)
    void Qwen4PrefillRecurrentKernel(const float * __restrict__ qkv, const float * __restrict__ qk,
            const float2 * __restrict__ gates, const float * __restrict__ initial,
            float * __restrict__ state, float * __restrict__ output,
            int keyHeads, int valueHeads, int sequence) {
        // SPLIT=8 blocks per valueHead (16 V-cols/block, 8 K-groups x 16 K-elems/thread):
        // doubles SM occupancy vs SPLIT=4 and cuts barriers from 3 to 2 per token via double-buffered q/k.
        constexpr int SPLIT = 8;
        constexpr int V_COLS = 16;
        constexpr int K_PER_T = 16;
        const int head = (blockIdx.x / SPLIT) % valueHeads;
        const int batch = blockIdx.x / (SPLIT * valueHeads);
        const int first = (blockIdx.x % SPLIT) * V_COLS;
        const int tid = threadIdx.x;
        const int col = tid & (V_COLS - 1);
        const int group = tid >> 4;
        const int warp = tid >> 5;
        const int keyHead = head / (valueHeads / keyHeads);
        const size_t channels = size_t(2 * keyHeads + valueHeads) * 128;
        const size_t stateBase = (size_t(batch) * valueHeads + head) * 128 * 128;
        __shared__ float query[2][128], key[2][128], memoryPart[4][V_COLS], outputPart[4][V_COLS];
        float values[K_PER_T];
        #pragma unroll
        for (int i = 0; i < K_PER_T; ++i)
            values[i] = initial[stateBase + (group * K_PER_T + i) * 128 + first + col];
        size_t row = size_t(batch) * sequence;
        const float *norm = qk + (row * keyHeads + keyHead) * 256;
        query[0][tid] = norm[tid];
        key[0][tid] = norm[128 + tid];
        float nextV = qkv[row * channels + (2 * keyHeads + head) * 128 + first + col];
        float2 nextGate = gates[row * valueHeads + head];
        __syncthreads();
        for (int t = 0; t < sequence; ++t, ++row) {
            const int cur = t & 1, nxt = cur ^ 1;
            const float v = nextV, decay = nextGate.x, beta = nextGate.y;
            float nQ = 0.f, nK = 0.f;
            if (t + 1 < sequence) {
                norm = qk + ((row + 1) * keyHeads + keyHead) * 256;
                nQ = norm[tid]; nK = norm[128 + tid];
                nextV = qkv[(row + 1) * channels + (2 * keyHeads + head) * 128 + first + col];
                nextGate = gates[(row + 1) * valueHeads + head];
            }
            float memory = 0.f;
            #pragma unroll
            for (int i = 0; i < K_PER_T; ++i) {
                values[i] *= decay;
                memory = fmaf(values[i], key[cur][group * K_PER_T + i], memory);
            }
            memory += __shfl_xor_sync(0xffffffff, memory, V_COLS);
            if ((tid & 31) < V_COLS) memoryPart[warp][col] = memory;
            __syncthreads();
            const float sum = ((memoryPart[0][col] + memoryPart[1][col]) +
                               memoryPart[2][col]) + memoryPart[3][col];
            const float delta = (v - sum) * beta;
            float result = 0.f;
            #pragma unroll
            for (int i = 0; i < K_PER_T; ++i) {
                values[i] = fmaf(key[cur][group * K_PER_T + i], delta, values[i]);
                result = fmaf(values[i], query[cur][group * K_PER_T + i], result);
            }
            result += __shfl_xor_sync(0xffffffff, result, V_COLS);
            if ((tid & 31) < V_COLS) outputPart[warp][col] = result;
            if (t + 1 < sequence) {
                query[nxt][tid] = nQ;
                key[nxt][tid] = nK;
            }
            __syncthreads();
            if (tid < V_COLS)
                output[(row * valueHeads + head) * 128 + first + col] =
                    ((outputPart[0][col] + outputPart[1][col]) + outputPart[2][col]) + outputPart[3][col];
        }
        #pragma unroll
        for (int i = 0; i < K_PER_T; ++i)
            state[stateBase + (group * K_PER_T + i) * 128 + first + col] = values[i];
    }

    template<bool DeviceTop>
    __global__ void Qwen4TopProbabilityKernel(
            const float *logits, float *output, int vocabulary, float maximum,
            const float *top) {
        if constexpr (DeviceTop) maximum = top[1];
        __shared__ float partial[32];
        float sum = 0.0f;
        float correction = 0.0f;
        // A large vocabulary can put hundreds of tiny terms after the
        // maximum's exp(0). Compensate the per-thread sum so its rounding
        // does not decide whether a draft passes the confidence threshold.
        for (int i = threadIdx.x; i < vocabulary; i += blockDim.x) {
            const float value = expf(logits[i] - maximum) - correction;
            const float next = sum + value;
            correction = (next - sum) - value;
            sum = next;
        }
        for (int offset = 16; offset > 0; offset >>= 1)
            sum += __shfl_down_sync(0xffffffff, sum, offset);
        if ((threadIdx.x & 31) == 0) partial[threadIdx.x >> 5] = sum;
        __syncthreads();
        if (threadIdx.x < 32) {
            sum = partial[threadIdx.x];
            for (int offset = 16; offset > 0; offset >>= 1)
                sum += __shfl_down_sync(0xffffffff, sum, offset);
            if (threadIdx.x == 0) {
                const float probability = 1.0f / sum;
                if constexpr (DeviceTop) output[0] = top[0];
                output[DeviceTop ? 1 : 0] =
                    isfinite(maximum) && isfinite(probability) ? probability : 0.0f;
            }
        }
    }

    __device__ __forceinline__ unsigned Qwen4Fp8Pair(unsigned short packed) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 890
        const __half2_raw pair = __nv_cvt_fp8x2_to_halfraw2(packed, __NV_E4M3);
        return unsigned(pair.x) | (unsigned(pair.y) << 16);
#else
        // 100% bit-exact for all 254 finite FP8 E4M3 values (incl. subnormals & -0.0) in 4 PTX instructions.
        const unsigned x = __byte_perm(static_cast<unsigned>(packed), 0u, 0x1404u);
        const unsigned raw = (x & 0x80008000u) | ((x & 0x7f007f00u) >> 1);
        const __half2 scale = __halves2half2(__ushort_as_half(0x5c00u), __ushort_as_half(0x5c00u));
        const __half2 h = __hmul2(*reinterpret_cast<const __half2 *>(&raw), scale);
        return *reinterpret_cast<const unsigned *>(&h);
#endif
    }

    __device__ __forceinline__ unsigned Qwen4Fp8PairHi(unsigned packedWord) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 890
        return Qwen4Fp8Pair(static_cast<unsigned short>(packedWord >> 16));
#else
        const unsigned x = __byte_perm(packedWord, 0u, 0x3424u);
        const unsigned raw = (x & 0x80008000u) | ((x & 0x7f007f00u) >> 1);
        const __half2 scale = __halves2half2(__ushort_as_half(0x5c00u), __ushort_as_half(0x5c00u));
        const __half2 h = __hmul2(*reinterpret_cast<const __half2 *>(&raw), scale);
        return *reinterpret_cast<const unsigned *>(&h);
#endif
    }

    __device__ __forceinline__ uint4 Qwen4Fp8Load8(const void *base, uint64_t offset) {
        const uint2 bits = *reinterpret_cast<const uint2 *>(static_cast<const uint8_t *>(base) + offset);
        return make_uint4(Qwen4Fp8Pair(bits.x), Qwen4Fp8PairHi(bits.x),
                          Qwen4Fp8Pair(bits.y), Qwen4Fp8PairHi(bits.y));
    }

    struct Qwen4CacheAddress {
        const int32_t *keyPages = nullptr;
        const int32_t *valuePages = nullptr;
        int pageLen = 0, pageShift = 0, pageMask = 0, heads = 0, headDim = 0;
        int kvShardHalf = -1;
        bool fp8 = false;
        const int *residentSlots = nullptr;
        void *hostKey = nullptr, *hostValue = nullptr;

        __device__ __forceinline__ bool OwnsToken(int token) const {
            if (kvShardHalf < 0 || pageLen <= 0) return true;
            const int inPage = pageMask ? (token & pageMask) : (token % pageLen);
            return (inPage >= (pageLen >> 1)) == (kvShardHalf != 0);
        }

        template <typename T>
        __device__ __forceinline__ const T *Read(
                bool value, const T *base, int head, int token, uint64_t stride) const {
            if (!residentSlots) return base + Offset(value, head, token, stride);
            const int slot = residentSlots[token / 4];
            const uint64_t row = slot < 0 ? token : slot * 4 + token % 4;
            const T *data = slot < 0 ? (const T *)(value ? hostValue : hostKey) : base;
            return data + (row * heads + head) * headDim;
        }

        template <typename T>
        __device__ __forceinline__ float LoadFloat(const T *base, uint64_t offset) const {
            return fp8 ? float(reinterpret_cast<const __nv_fp8_e4m3 *>(base)[offset])
                       : FastllmAttentionValueToFloat(base[offset]);
        }

        template <typename T>
        __device__ __forceinline__ T Load(bool value, const T *base, int head, int token,
                                          uint64_t stride, int col) const {
            if (fp8) {
                const auto *row = Read(value, reinterpret_cast<const __nv_fp8_e4m3 *>(base), head, token, stride);
                return FastllmAttentionFloatToValue<T>(float(row[col]));
            }
            return Read(value, base, head, token, stride)[col];
        }

        template <typename T>
        __device__ __forceinline__ void StoreEncoded(
                bool value, T *base, int head, int token, uint64_t stride, int col, T v) const {
            if (!OwnsToken(token)) return;
            if (!residentSlots) {
                base[Offset(value, head, token, stride) + col] = v;
                return;
            }
            ((T *)(value ? hostValue : hostKey))[(uint64_t(token) * heads + head) * headDim + col] = v;
            const int slot = residentSlots[token / 4];
            if (slot >= 0)
                base[((uint64_t(slot) * 4 + token % 4) * heads + head) * headDim + col] = v;
        }

        template <typename T>
        __device__ __forceinline__ void Store(
                bool value, T *base, int head, int token, uint64_t stride, int col, T v) const {
            if (fp8) StoreEncoded(value, reinterpret_cast<__nv_fp8_e4m3 *>(base), head, token, stride, col,
                                  __nv_fp8_e4m3(FastllmAttentionValueToFloat(v)));
            else StoreEncoded(value, base, head, token, stride, col, v);
        }

        // Staged and physically resolved rows are token-major. Logical rows may
        // reside in a paged pool, a hot slot, or directly in mapped host memory.
        template<bool TokenMajor = false>
        __device__ __forceinline__ uint4 LoadHalf8(bool value, const void *base, int head,
                                                   int token, uint64_t stride, int col) const {
            const uint64_t offset = (uint64_t(token) * heads + head) * headDim + col;
            if (fp8) {
                const auto *bytes = static_cast<const uint8_t *>(base);
                if constexpr (TokenMajor) return Qwen4Fp8Load8(bytes, offset);
                return Qwen4Fp8Load8(Read(value, bytes, head, token, stride), col);
            }
            const auto *data = static_cast<const half *>(base);
            const half *ptr = TokenMajor ? data + offset : Read(value, data, head, token, stride) + col;
            return *reinterpret_cast<const uint4 *>(ptr);
        }

        __device__ __forceinline__ uint64_t Offset(
                bool value, int head, int token, uint64_t stride) const {
            if (pageLen == 0) return (uint64_t)head * stride + (uint64_t)token * headDim;
            const int page = (value ? valuePages : keyPages)[pageMask ? (token >> pageShift) : (token / pageLen)];
            const int inPage = pageMask ? (token & pageMask) : (token % pageLen);
            if (kvShardHalf >= 0) {
                const int halfLen = pageLen >> 1;
                return (((uint64_t)page * halfLen + (inPage - kvShardHalf * halfLen)) * heads + head) * headDim;
            }
            return (((uint64_t)page * pageLen + inPage) * heads + head) * headDim;
        }
    };

    void *Qwen4CachePayload(const fastllm::Data &cache) {
        return cache.isPagedKVCache ? cache.pagedKVCacheData->cudaData : cache.cudaData;
    }

    Qwen4CacheAddress Qwen4GetCacheAddress(const fastllm::Data &key,
                                           const fastllm::Data &value) {
        Qwen4CacheAddress address;
        address.fp8 = key.dataType == fastllm::FP8_E4M3;
        address.heads = key.dims.empty() ? key.expansionDims[0] : key.dims[0];
        address.headDim = key.dims.empty() ? key.expansionDims.back() : key.dims.back();
        if (auto *cache = fastllm::Qwen4GetKvMem(key)) {
            fastllm::AssertInFastLLM(key.kvMemCache == value.kvMemCache,
                                   "Qwen4 KVMem key/value owners differ.");
            address.residentSlots = cache->pageSlots;
            address.hostKey = cache->mappedKey;
            address.hostValue = cache->mappedValue;
        } else if (key.isPagedKVCache || value.isPagedKVCache) {
            fastllm::AssertInFastLLM(
                key.isPagedKVCache && value.isPagedKVCache &&
                key.pagedKVCacheData && value.pagedKVCacheData &&
                key.pageLen > 0 && key.pageLen == value.pageLen &&
                key.cudaData && value.cudaData,
                "Qwen4 paged CUDA kernels require prepared device page tables.\n");
            address.keyPages = (const int32_t*)key.cudaData;
            address.valuePages = (const int32_t*)value.cudaData;
            address.pageLen = key.pageLen;
            if ((key.pageLen & (key.pageLen - 1)) == 0) {
                address.pageMask = key.pageLen - 1;
                int sh = 0;
                while ((1 << sh) < key.pageLen) ++sh;
                address.pageShift = sh;
            }
            fastllm::AssertInFastLLM(key.pagedKVCacheData->kvShardHalf == value.pagedKVCacheData->kvShardHalf,
                "Qwen4 paged KV shard half mismatch.\n");
            address.kvShardHalf = key.pagedKVCacheData->kvShardHalf;
        }
        return address;
    }
    __global__ void Qwen4MergeTpGreedyKernel(
            const float *candidates, int *output, float *floatOutput,
            int vocabulary, int ranks) {
        int bestId = 0;
        float bestScore = candidates[1];
        for (int rank = 0; rank < ranks; ++rank) {
            const int offset = (int)((int64_t)(vocabulary / 256) * rank / ranks) * 256;
            const int id = (int)(candidates[rank * 2] + 1e-3f) + offset;
            const float score = candidates[rank * 2 + 1];
            const unsigned order = __brev((unsigned)id & 255);
            const unsigned bestOrder = __brev((unsigned)bestId & 255);
            // CUDA TopK keeps the left side of equal-score reductions:
            // bit-reversed lane order, then the first row in that lane.
            if (rank == 0 || score > bestScore ||
                (score == bestScore &&
                 (order < bestOrder || (order == bestOrder && id < bestId)))) {
                bestId = id;
                bestScore = score;
            }
        }
        *output = bestId;
        *floatOutput = (float)bestId;
    }

    template <typename T>
    __device__ __forceinline__ float Qwen4CudaToFloat(T value) {
        return (float)value;
    }

    template <>
    __device__ __forceinline__ float Qwen4CudaToFloat<half>(half value) {
        return __half2float(value);
    }

    template <>
    __device__ __forceinline__ float Qwen4CudaToFloat<__nv_bfloat16>(
            __nv_bfloat16 value) {
        return __bfloat162float(value);
    }

    template <typename T>
    __device__ __forceinline__ T Qwen4CudaFromFloat(float value);

    template <>
    __device__ __forceinline__ float Qwen4CudaFromFloat<float>(float value) {
        return value;
    }

    template <>
    __device__ __forceinline__ half Qwen4CudaFromFloat<half>(float value) {
        return __float2half_rn(value);
    }

    template <>
    __device__ __forceinline__ __nv_bfloat16
    Qwen4CudaFromFloat<__nv_bfloat16>(float value) {
        return __float2bfloat16_rn(value);
    }

    // Match the public ToDataType conversion kernels. In particular,
    // FastllmCudaFloat2HalfKernel uses round-toward-zero, which is observable
    // when the converted activation feeds the recurrent GDN.
    template <typename T>
    __device__ __forceinline__ T Qwen4CudaCastFromFloat(float value);

    template <>
    __device__ __forceinline__ float Qwen4CudaCastFromFloat<float>(
            float value) {
        return value;
    }

    template <>
    __device__ __forceinline__ half Qwen4CudaCastFromFloat<half>(float value) {
        return __float2half_rz(value);
    }

    template <>
    __device__ __forceinline__ __nv_bfloat16
    Qwen4CudaCastFromFloat<__nv_bfloat16>(float value) {
        return __float2bfloat16_rn(value);
    }

    __device__ __forceinline__ void Qwen4CudaStoreCast(
            void *data, int type, uint64_t index, float value) {
        if (type == (int)fastllm::DataType::FLOAT32) {
            ((float*)data)[index] = value;
        } else if (type == (int)fastllm::DataType::FLOAT16) {
            ((half*)data)[index] =
                Qwen4CudaCastFromFloat<half>(value);
        } else {
            ((__nv_bfloat16*)data)[index] =
                Qwen4CudaCastFromFloat<__nv_bfloat16>(value);
        }
    }

    template <typename T>
    __device__ __forceinline__ float Qwen4CudaRound(float value) {
        return Qwen4CudaToFloat(Qwen4CudaFromFloat<T>(value));
    }

    __device__ __forceinline__ float Qwen4CudaSigmoid(float value) {
        return 1.0f / (1.0f + expf(-value));
    }

    template <typename T>
    __device__ __forceinline__ float Qwen4CudaSigmoidRounded(T value) {
        return Qwen4CudaRound<T>(Qwen4CudaSigmoid(
            Qwen4CudaToFloat(value)));
    }

    template <>
    __device__ __forceinline__ float Qwen4CudaSigmoidRounded<float>(
            float value) {
        return 1.0 / (1.0 + expf(-value));
    }

    template <>
    __device__ __forceinline__ float Qwen4CudaSigmoidRounded<half>(
            half value) {
#ifdef CUDA_NO_TENSOR_CORE
        return __half2float(__float2half_rn(
            1.0f / (1.0f + expf(-__half2float(value)))));
#else
        return __half2float(__hdiv(
            __float2half_rn(1.0f),
            __hadd(__float2half_rn(1.0f), hexp(-value))));
#endif
    }

    template <typename T, int THREADS>
    __global__ void Qwen4GroupedRMSNormKernel(
            const T *input, const float *weight, T *output,
            int rows, int groups, int groupChannels, float eps) {
        const int item = blockIdx.x;
        if (item >= rows * groups) {
            return;
        }
        const int group = item % groups;
        const int row = item / groups;
        const int channels = groups * groupChannels;
        const uint64_t base = (uint64_t)row * channels +
                              (uint64_t)group * groupChannels;

        const T *groupInput = input + base;
        T *groupOutput = output + base;
        const float *groupWeight = weight +
                                   (uint64_t)group * groupChannels;

        // Match the vector mapping used by FastllmCudaRMSNorm.  Besides being
        // faster than scalar loads, keeping the same reduction tree preserves
        // the legacy path's floating-point result when the per-stream width is
        // vector aligned (as it is for Qwen4-Exp).
        float sum = 0.0f;
        if constexpr (std::is_same_v<T, float>) {
            if ((groupChannels & 3) == 0) {
                const int packedChannels = groupChannels / 4;
                const float4 *packedInput =
                    reinterpret_cast<const float4 *>(groupInput);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float4 value = packedInput[index];
                    sum += value.x * value.x + value.y * value.y +
                           value.z * value.z + value.w * value.w;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    const float value = groupInput[channel];
                    sum += value * value;
                }
            }
        } else if constexpr (std::is_same_v<T, half>) {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                const half2 *packedInput =
                    reinterpret_cast<const half2 *>(groupInput);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float2 value = __half22float2(packedInput[index]);
                    sum += value.x * value.x + value.y * value.y;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    const float value = __half2float(groupInput[channel]);
                    sum += value * value;
                }
            }
        } else {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                const __nv_bfloat162 *packedInput =
                    reinterpret_cast<const __nv_bfloat162 *>(groupInput);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const __nv_bfloat162 value = packedInput[index];
                    const float low = __bfloat162float(value.x);
                    const float high = __bfloat162float(value.y);
                    sum += low * low + high * high;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    const float value =
                        __bfloat162float(groupInput[channel]);
                    sum += value * value;
                }
            }
        }
        for (int offset = 16; offset > 0; offset >>= 1) {
            sum += __shfl_down_sync(0xffffffff, sum, offset);
        }
        __shared__ float warpSums[THREADS / 32];
        __shared__ float scale;
        const int lane = threadIdx.x & 31;
        const int warp = threadIdx.x >> 5;
        if (lane == 0) {
            warpSums[warp] = sum;
        }
        __syncthreads();
        if (warp == 0) {
            float total = lane < THREADS / 32 ? warpSums[lane] : 0.0f;
            for (int offset = 16; offset > 0; offset >>= 1) {
                total += __shfl_down_sync(0xffffffff, total, offset);
            }
            if (lane == 0) {
                scale = rsqrtf(total / groupChannels + eps);
            }
        }
        __syncthreads();

        if constexpr (std::is_same_v<T, float>) {
            if ((groupChannels & 3) == 0) {
                const int packedChannels = groupChannels / 4;
                const float4 *packedInput =
                    reinterpret_cast<const float4 *>(groupInput);
                float4 *packedOutput =
                    reinterpret_cast<float4 *>(groupOutput);
                const float4 *packedWeight =
                    reinterpret_cast<const float4 *>(groupWeight);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float4 value = packedInput[index];
                    const float4 currentWeight = packedWeight[index];
                    packedOutput[index] = {
                        value.x * scale * currentWeight.x,
                        value.y * scale * currentWeight.y,
                        value.z * scale * currentWeight.z,
                        value.w * scale * currentWeight.w};
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    groupOutput[channel] = groupInput[channel] * scale *
                                           groupWeight[channel];
                }
            }
        } else if constexpr (std::is_same_v<T, half>) {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                const half2 *packedInput =
                    reinterpret_cast<const half2 *>(groupInput);
                half2 *packedOutput = reinterpret_cast<half2 *>(groupOutput);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float2 value = __half22float2(packedInput[index]);
                    packedOutput[index] = __floats2half2_rn(
                        value.x * scale * groupWeight[index * 2],
                        value.y * scale * groupWeight[index * 2 + 1]);
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    groupOutput[channel] = __float2half_rn(
                        __half2float(groupInput[channel]) * scale *
                        groupWeight[channel]);
                }
            }
        } else {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                const __nv_bfloat162 *packedInput =
                    reinterpret_cast<const __nv_bfloat162 *>(groupInput);
                __nv_bfloat162 *packedOutput =
                    reinterpret_cast<__nv_bfloat162 *>(groupOutput);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const __nv_bfloat162 value = packedInput[index];
                    __nv_bfloat162 result;
                    result.x = __float2bfloat16_rn(
                        __bfloat162float(value.x) * scale *
                        groupWeight[index * 2]);
                    result.y = __float2bfloat16_rn(
                        __bfloat162float(value.y) * scale *
                        groupWeight[index * 2 + 1]);
                    packedOutput[index] = result;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    groupOutput[channel] = __float2bfloat16_rn(
                        __bfloat162float(groupInput[channel]) * scale *
                        groupWeight[channel]);
                }
            }
        }
    }

    template <typename T, typename LogitT>
    __global__ void Qwen4HyperMixKernel(
            const T *normalized, const LogitT *mixLogits, T *output,
            uint64_t count, int groups, int outputChannels) {
        const uint64_t outputIndex = (uint64_t)blockIdx.x * blockDim.x +
                                     threadIdx.x;
        if (outputIndex >= count) {
            return;
        }
        const uint64_t row = outputIndex / outputChannels;
        const int channel = (int)(outputIndex % outputChannels);
        const uint64_t inputBase = row * groups * outputChannels;
        float sum = 0.0f;
        for (int group = 0; group < groups; group++) {
            const uint64_t inputIndex = inputBase +
                (uint64_t)group * outputChannels + channel;
            const float nativeGate = Qwen4CudaSigmoidRounded<LogitT>(
                mixLogits[inputIndex]);
            const float gate = Qwen4CudaRound<T>(nativeGate);
            const float product = Qwen4CudaRound<T>(
                Qwen4CudaToFloat(normalized[inputIndex]) * gate);
            sum = group == 0 ? product : Qwen4CudaRound<T>(sum + product);
        }
        output[outputIndex] = Qwen4CudaFromFloat<T>(
            Qwen4CudaRound<T>(sum / groups));
    }

    __global__ void Qwen4HyperMixFourGroupFloatKernel(
            const float *normalized, const float *mixLogits, float *output,
            uint64_t count, int outputChannels) {
        constexpr int groups = 4;
        const int group = threadIdx.x & (groups - 1);
        const int itemInBlock = threadIdx.x / groups;
        const int itemsPerBlock = blockDim.x / groups;
        const uint64_t outputIndex =
            (uint64_t)blockIdx.x * itemsPerBlock + itemInBlock;
        float inputValue = 0.0f;
        float gate = 0.0f;
        if (outputIndex < count) {
            const uint64_t row = outputIndex / outputChannels;
            const int channel = (int)(outputIndex % outputChannels);
            const uint64_t inputIndex =
                row * groups * outputChannels +
                (uint64_t)group * outputChannels + channel;
            inputValue = normalized[inputIndex];
            gate = Qwen4CudaSigmoidRounded<float>(mixLogits[inputIndex]);
        }

        // Evaluate the expensive sigmoid for all four groups in parallel.
        // The first lane performs the products and additions in the original
        // expression order, allowing the compiler to retain the reference
        // kernel's multiply-add contraction instead of introducing a new
        // float rounding boundary before the shuffle.
        const unsigned int mask = __activemask();
        const float input0 = __shfl_sync(mask, inputValue, 0, groups);
        const float input1 = __shfl_sync(mask, inputValue, 1, groups);
        const float input2 = __shfl_sync(mask, inputValue, 2, groups);
        const float input3 = __shfl_sync(mask, inputValue, 3, groups);
        const float gate0 = __shfl_sync(mask, gate, 0, groups);
        const float gate1 = __shfl_sync(mask, gate, 1, groups);
        const float gate2 = __shfl_sync(mask, gate, 2, groups);
        const float gate3 = __shfl_sync(mask, gate, 3, groups);
        if (group == 0 && outputIndex < count) {
            // The generic float kernel contracts groups 1..3 into the
            // running sum. Spell that sequence explicitly so nvcc cannot
            // swap which group's product receives the standalone round.
            float sum = __fmul_rn(input0, gate0);
            sum = __fmaf_rn(input1, gate1, sum);
            sum = __fmaf_rn(input2, gate2, sum);
            sum = __fmaf_rn(input3, gate3, sum);
            output[outputIndex] = sum / groups;
        }
    }

    template <typename Out>
    __device__ __forceinline__ Out Qwen4StoreMixed(float value) {
        if constexpr (std::is_same_v<Out, half>) return __float2half_rz(value);
        else return value;
    }

    template <typename LogitT, typename Out>
    __global__ void Qwen4HyperMixPromotedFloatKernel(
            const float *normalized, const LogitT *mixLogits, Out *output,
            uint64_t count, int groups, int outputChannels) {
        const uint64_t outputIndex = (uint64_t)blockIdx.x * blockDim.x +
                                     threadIdx.x;
        if (outputIndex >= count) {
            return;
        }
        const uint64_t row = outputIndex / outputChannels;
        const int channel = (int)(outputIndex % outputChannels);
        const uint64_t inputBase = row * groups * outputChannels;
        float sum = 0.0f;
        for (int group = 0; group < groups; group++) {
            const uint64_t inputIndex = inputBase +
                (uint64_t)group * outputChannels + channel;
            const float gate = Qwen4CudaSigmoidRounded<float>(
                Qwen4CudaToFloat(mixLogits[inputIndex]));
            const float product = normalized[inputIndex] * gate;
            sum = group == 0 ? product : sum + product;
        }
        output[outputIndex] = Qwen4StoreMixed<Out>(sum / groups);
    }

    template <typename LogitT, typename Out>
    __global__ void Qwen4HyperMixFourGroupPromotedFloatKernel(
            const float *normalized, const LogitT *mixLogits, Out *output,
            uint64_t count, int outputChannels) {
        constexpr int groups = 4;
        const int group = threadIdx.x & (groups - 1);
        const int itemInBlock = threadIdx.x / groups;
        const int itemsPerBlock = blockDim.x / groups;
        const uint64_t outputIndex =
            (uint64_t)blockIdx.x * itemsPerBlock + itemInBlock;
        float inputValue = 0.0f;
        float gate = 0.0f;
        if (outputIndex < count) {
            const uint64_t row = outputIndex / outputChannels;
            const int channel = (int)(outputIndex % outputChannels);
            const uint64_t inputIndex =
                row * groups * outputChannels +
                (uint64_t)group * outputChannels + channel;
            inputValue = normalized[inputIndex];
            gate = Qwen4CudaSigmoidRounded<float>(
                Qwen4CudaToFloat(mixLogits[inputIndex]));
        }
        const unsigned int mask = __activemask();
        const float input0 = __shfl_sync(mask, inputValue, 0, groups);
        const float input1 = __shfl_sync(mask, inputValue, 1, groups);
        const float input2 = __shfl_sync(mask, inputValue, 2, groups);
        const float input3 = __shfl_sync(mask, inputValue, 3, groups);
        const float gate0 = __shfl_sync(mask, gate, 0, groups);
        const float gate1 = __shfl_sync(mask, gate, 1, groups);
        const float gate2 = __shfl_sync(mask, gate, 2, groups);
        const float gate3 = __shfl_sync(mask, gate, 3, groups);
        if (group == 0 && outputIndex < count) {
            float sum = __fmul_rn(input0, gate0);
            sum = __fmaf_rn(input1, gate1, sum);
            sum = __fmaf_rn(input2, gate2, sum);
            sum = __fmaf_rn(input3, gate3, sum);
            output[outputIndex] = Qwen4StoreMixed<Out>(sum / groups);
        }
    }

#ifndef USE_ROCM
    // FastTwoSum retains the low part of 1 + exp(-x). Correct the
    // approximate reciprocal using both parts before rounding to float.
    __device__ __forceinline__ float Qwen4FastGate(float x) {
        const float e = expf(-x), d = __fadd_rn(1.f, e);
        const float low = e >= 1.f ? __fsub_rn(1.f, __fsub_rn(d, e))
                                  : __fsub_rn(e, __fsub_rn(d, 1.f));
        float y;
        asm("rcp.approx.ftz.f32 %0, %1;" : "=f"(y) : "f"(d));
        const float error = __fmaf_rn(-y, low, __fmaf_rn(-y, d, 1.f));
        return __fmaf_rn(y, error, y);
    }

    __global__ void Qwen4InitPromotedSigmoid(float *table, unsigned *mismatch) {
        const unsigned bits = blockIdx.x * blockDim.x + threadIdx.x;
        const float x = __half2float(__ushort_as_half(bits)), reference = Qwen4CudaSigmoidRounded<float>(x);
        table[bits] = reference;
        if (fabsf(x) <= 16.f && __float_as_uint(Qwen4FastGate(x)) != __float_as_uint(reference))
            atomicOr(mismatch, 1U);
    }

    const float *Qwen4PromotedSigmoidTable(bool *exactFastGate = nullptr) {
        struct Entry { float *table; bool exact; };
        static std::mutex mutex;
        static std::map<int, Entry> tables;
        std::lock_guard<std::mutex> lock(mutex);
        const int device = FastllmCudaGetDevice();
        if (exactFastGate) *exactFastGate = false;
        const auto it = tables.find(device);
        if (it != tables.end()) {
            if (exactFastGate) *exactFastGate = it->second.exact;
            return it->second.table;
        }
        // On first use the caller can be inside an externally captured graph.
        if (FastllmCudaGraphIsCapturing()) return nullptr;
        float *table = nullptr;
        if ((cudaMalloc)((void **)&table, 65536 * sizeof(float) + sizeof(unsigned)) != cudaSuccess) {
            cudaGetLastError();
            return nullptr;
        }
        unsigned *mismatch = reinterpret_cast<unsigned *>(table + 65536), hostMismatch = 1;
        const auto stream = cudaStreamPerThread;
        auto status = cudaMemsetAsync(mismatch, 0, sizeof(unsigned), stream);
        if (status == cudaSuccess) {
            Qwen4InitPromotedSigmoid<<<256, 256, 0, stream>>>(table, mismatch);
            status = cudaGetLastError();
        }
        if (status == cudaSuccess)
            status = cudaMemcpyAsync(&hostMismatch, mismatch, sizeof(unsigned), cudaMemcpyDeviceToHost, stream);
        if (status != cudaSuccess || cudaStreamSynchronize(stream) != cudaSuccess) {
            cudaFree(table);
            return nullptr;
        }
        tables.emplace(device, Entry{table, hostMismatch == 0});
        if (exactFastGate) *exactFastGate = hostMismatch == 0;
        return table;
    }

    enum class Qwen4Gate { Table, Arithmetic, Promoted };

    template<Qwen4Gate Mode>
    __device__ __forceinline__ float Qwen4GateValue(const float *table, unsigned short bits) {
        if constexpr (Mode == Qwen4Gate::Promoted)
            return Qwen4CudaSigmoidRounded<float>(__half2float(__ushort_as_half(bits)));
        if constexpr (Mode == Qwen4Gate::Arithmetic) {
            const float x = __half2float(__ushort_as_half(bits));
            if (fabsf(x) <= 16.f) return Qwen4FastGate(x);
        }
        return __ldg(table + bits);
    }

    template <typename Out>
    __global__ void Qwen4HyperMixTable(const float *normalized, const half *mixLogits,
                                       Out *output, const float *table, uint64_t count,
                                       int channels) {
        const uint64_t i = uint64_t(blockIdx.x) * blockDim.x + threadIdx.x;
        if (i >= count)
            return;
        const uint64_t at = (i / channels) * 4 * channels + i % channels;
        float sum = __fmul_rn(normalized[at], __ldg(table + __half_as_ushort(mixLogits[at])));
#pragma unroll
        for (int g = 1; g < 4; ++g) {
            const uint64_t k = at + uint64_t(g) * channels;
            sum = __fmaf_rn(normalized[k], __ldg(table + __half_as_ushort(mixLogits[k])), sum);
        }
        output[i] = Qwen4StoreMixed<Out>(sum / 4);
    }

    // Assign a warp contiguous channels in one row. Four-wide loads reuse the
    // row address without changing either the sigmoid table or the FMA order.
    template <bool Factored>
    __device__ __forceinline__ float4 Qwen4ReadMixInput(const float4 *input, uint64_t at, const float *scales,
            const float4 *weight, uint64_t item, int channel) {
        float4 x = input[at];
        if constexpr (Factored) {
            const float s = scales[item];
            const float4 w = weight[channel];
            x = {x.x * s * w.x, x.y * s * w.y, x.z * s * w.z, x.w * s * w.w};
        }
        return x;
    }

    template <class Out, Qwen4Gate Gate = Qwen4Gate::Table>
    __global__ void Qwen4HyperMixHalfVector(const ushort4 * __restrict__ halfNorm, const ushort4 * __restrict__ logits,
            Out * __restrict__ output, const float * __restrict__ table, int vectors, uint64_t rows) {
        const int col = int(blockIdx.x) * blockDim.x + threadIdx.x;
        if (col >= vectors) return;
        for (uint64_t row = blockIdx.y; row < rows; row += gridDim.y) {
            const uint64_t item = row * 4 * vectors + col;
            const ushort4 h0 = __ldg(&halfNorm[item]);
            const ushort4 g0 = __ldg(&logits[item]);
            float4 sum = make_float4(
                __fmul_rn(__half2float(__ushort_as_half(h0.x)), Qwen4GateValue<Gate>(table, g0.x)),
                __fmul_rn(__half2float(__ushort_as_half(h0.y)), Qwen4GateValue<Gate>(table, g0.y)),
                __fmul_rn(__half2float(__ushort_as_half(h0.z)), Qwen4GateValue<Gate>(table, g0.z)),
                __fmul_rn(__half2float(__ushort_as_half(h0.w)), Qwen4GateValue<Gate>(table, g0.w)));
#pragma unroll
            for (int group = 1; group < 4; ++group) {
                const uint64_t next = item + uint64_t(group) * vectors;
                const ushort4 h = __ldg(&halfNorm[next]);
                const ushort4 gate = __ldg(&logits[next]);
                sum.x = __fmaf_rn(__half2float(__ushort_as_half(h.x)), Qwen4GateValue<Gate>(table, gate.x), sum.x);
                sum.y = __fmaf_rn(__half2float(__ushort_as_half(h.y)), Qwen4GateValue<Gate>(table, gate.y), sum.y);
                sum.z = __fmaf_rn(__half2float(__ushort_as_half(h.z)), Qwen4GateValue<Gate>(table, gate.z), sum.z);
                sum.w = __fmaf_rn(__half2float(__ushort_as_half(h.w)), Qwen4GateValue<Gate>(table, gate.w), sum.w);
            }
            const uint64_t dst = row * vectors + col;
            if constexpr (std::is_same_v<Out, float>) {
                reinterpret_cast<float4 *>(output)[dst] =
                    make_float4(sum.x * 0.25f, sum.y * 0.25f, sum.z * 0.25f, sum.w * 0.25f);
            } else {
                reinterpret_cast<ushort4 *>(output)[dst] = make_ushort4(
                    __half_as_ushort(Qwen4StoreMixed<Out>(sum.x * 0.25f)),
                    __half_as_ushort(Qwen4StoreMixed<Out>(sum.y * 0.25f)),
                    __half_as_ushort(Qwen4StoreMixed<Out>(sum.z * 0.25f)),
                    __half_as_ushort(Qwen4StoreMixed<Out>(sum.w * 0.25f)));
            }
        }
    }

    template <class Out, bool Factored = false, Qwen4Gate Gate = Qwen4Gate::Table>
    __global__ void Qwen4HyperMixVector(const float4 *normalized, const ushort4 *logits,
            Out *output, const float *table, int vectors, uint64_t rows,
            const float *scales = nullptr, const float4 *weight = nullptr) {
        const int col = int(blockIdx.x) * blockDim.x + threadIdx.x;
        if (col >= vectors) return;
        for (uint64_t row = blockIdx.y; row < rows; row += gridDim.y) {
            const uint64_t item = row * 4 * vectors + col;
            const float4 x = Qwen4ReadMixInput<Factored>(normalized, item, scales, weight, row * 4, col);
            const ushort4 g = logits[item];
            float4 sum = make_float4(__fmul_rn(x.x, Qwen4GateValue<Gate>(table, g.x)), __fmul_rn(x.y, Qwen4GateValue<Gate>(table, g.y)),
                                     __fmul_rn(x.z, Qwen4GateValue<Gate>(table, g.z)), __fmul_rn(x.w, Qwen4GateValue<Gate>(table, g.w)));
#pragma unroll
            for (int group = 1; group < 4; ++group) {
                const uint64_t next = item + uint64_t(group) * vectors;
                const float4 v = Qwen4ReadMixInput<Factored>(normalized, next, scales, weight, row * 4 + group, group * vectors + col);
                const ushort4 gate = logits[next];
                sum.x = __fmaf_rn(v.x, Qwen4GateValue<Gate>(table, gate.x), sum.x);
                sum.y = __fmaf_rn(v.y, Qwen4GateValue<Gate>(table, gate.y), sum.y);
                sum.z = __fmaf_rn(v.z, Qwen4GateValue<Gate>(table, gate.z), sum.z);
                sum.w = __fmaf_rn(v.w, Qwen4GateValue<Gate>(table, gate.w), sum.w);
            }
            const uint64_t dst = row * vectors + col;
            if constexpr (std::is_same_v<Out, float>) {
                reinterpret_cast<float4 *>(output)[dst] =
                    make_float4(sum.x / 4, sum.y / 4, sum.z / 4, sum.w / 4);
            } else {
                reinterpret_cast<ushort4 *>(output)[dst] = make_ushort4(
                    __half_as_ushort(Qwen4StoreMixed<Out>(sum.x / 4)), __half_as_ushort(Qwen4StoreMixed<Out>(sum.y / 4)),
                    __half_as_ushort(Qwen4StoreMixed<Out>(sum.z / 4)), __half_as_ushort(Qwen4StoreMixed<Out>(sum.w / 4)));
            }
        }
    }

#endif

    template <typename T, typename LogitT>
    void Qwen4LaunchHyperMix(const void *normalized, const void *mixLogits,
                             void *output, int blocks, int threads,
                             uint64_t count, int groups,
                             int outputChannels) {
        if constexpr (std::is_same_v<T, float> &&
                      std::is_same_v<LogitT, float>) {
            if (groups == 4) {
                const int itemsPerBlock = threads / groups;
                const int fourGroupBlocks = (int)(
                    (count + itemsPerBlock - 1) / itemsPerBlock);
                Qwen4HyperMixFourGroupFloatKernel<<<
                    fourGroupBlocks, threads, 0, cudaStreamPerThread>>>(
                    (const float*)normalized, (const float*)mixLogits,
                    (float*)output, count, outputChannels);
                return;
            }
        }
        Qwen4HyperMixKernel<T, LogitT><<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const T*)normalized, (const LogitT*)mixLogits, (T*)output,
            count, groups, outputChannels);
    }

    template <typename T>
    __global__ void Qwen4HyperInjectKernel(
            const T *input, T *output, uint64_t count, int groups) {
        const uint64_t index = (uint64_t)blockIdx.x * blockDim.x +
                               threadIdx.x;
        if (index >= count) {
            return;
        }
        const float scaled = Qwen4CudaRound<T>(
            Qwen4CudaToFloat(input[index]) / groups);
        const float gate = Qwen4CudaSigmoidRounded<T>(
            Qwen4CudaFromFloat<T>(scaled));
        output[index] = Qwen4CudaFromFloat<T>(
            Qwen4CudaRound<T>(gate * 2.0f));
    }

    template <typename T>
    __device__ __forceinline__ T Qwen4HyperActivatedValue(
            T input, int groups) {
        const T scale = Qwen4CudaFromFloat<T>(1.0f / groups);
        const float scaled = Qwen4CudaRound<T>(
            Qwen4CudaToFloat(input) * Qwen4CudaToFloat(scale));
        if constexpr (std::is_same_v<T, float>) {
            return scaled / (1.0 + expf(-scaled));
        } else {
            return Qwen4CudaFromFloat<T>(
                scaled / (1.0f + expf(-scaled)));
        }
    }

    template <>
    __device__ __forceinline__ half Qwen4HyperActivatedValue<half>(
            half input, int groups) {
#ifdef CUDA_NO_TENSOR_CORE
        const half scale = __float2half_rn(1.0f / groups);
        const half rounded = __float2half_rn(
            __half2float(input) * __half2float(scale));
        const float value = __half2float(rounded);
        return __float2half_rn(value / (1.0 + expf(-value)));
#else
        const half scaled = __hmul(input, __float2half_rn(1.0f / groups));
        return __hdiv(
            scaled, __hadd(__float2half_rn(1.0f), hexp(-scaled)));
#endif
    }

    template <typename T>
    __global__ void Qwen4HyperPrepareKernel(
            const T *input, T *activated,
            uint64_t count, int groups) {
        const uint64_t index = (uint64_t)blockIdx.x * blockDim.x +
                               threadIdx.x;
        if (index >= count) {
            return;
        }
        activated[index] = Qwen4HyperActivatedValue(input[index], groups);
    }

    template <typename T, int THREADS, bool PARALLEL = false>
    __global__ void Qwen4PLEGateKernel(
            const T *key, const T *query, const T *value,
            float *output, int rows, int groups, int groupChannels) {
        const int item = blockIdx.x;
        if (item >= rows * groups) {
            return;
        }
        const int row = item / groups;
        const int group = item % groups;
        const int channels = groups * groupChannels;
        const uint64_t base = (uint64_t)row * channels +
                              (uint64_t)group * groupChannels;

        __shared__ float probability;
        float dot = 0.0f;
        if constexpr (PARALLEL) {
            for (int channel = threadIdx.x; channel < groupChannels; channel += THREADS)
                dot += Qwen4CudaToFloat(key[base + channel]) * Qwen4CudaToFloat(query[base + channel]);
            for (int shift = 16; shift; shift >>= 1)
                dot += __shfl_down_sync(0xffffffffu, dot, shift);
            __shared__ float sums[THREADS / 32];
            const int lane = threadIdx.x % 32, warp = threadIdx.x / 32;
            if (!lane) sums[warp] = dot;
            __syncthreads();
            if (!warp) {
                dot = lane < THREADS / 32 ? sums[lane] : 0.0f;
                for (int shift = 16; shift; shift >>= 1)
                    dot += __shfl_down_sync(0xffffffffu, dot, shift);
            }
        } else if (threadIdx.x == 0) {
            // The original left-to-right reduction remains selectable when
            // exact legacy routing/rounding is required.
            for (int channel = 0; channel < groupChannels; ++channel)
                dot += Qwen4CudaToFloat(key[base + channel]) * Qwen4CudaToFloat(query[base + channel]);
        }
        if (threadIdx.x == 0) {
            // Match RunPLE's host expression exactly.  rsqrtf differs by one
            // ULP on this model and that is enough to perturb a later MoE tie.
            const float inverseSqrt = 1.0f / sqrtf((float)groupChannels);
            float gate = dot * inverseSqrt;
            if (gate != 0.0f) {
                gate = copysignf(
                    sqrtf(fmaxf(fabsf(gate), 1e-6f)), gate);
            }
            probability = Qwen4CudaSigmoid(gate);
        }
        __syncthreads();

        const uint64_t valueBase = (uint64_t)row * groupChannels;
        for (int channel = threadIdx.x; channel < groupChannels;
             channel += THREADS) {
            output[base + channel] = probability *
                Qwen4CudaToFloat(value[valueBase + channel]);
        }
    }

    struct PLEHistoryRows { float *row[128]; };
    __global__ void Qwen4PLEDecodeBatchKernel(const float *input, const float *gated, const float *weight,
            PLEHistoryRows histories, float *residual, int channels, int taps, int dilation) {
        const int channel = blockIdx.x * blockDim.x + threadIdx.x;
        if (channel >= channels) return;
        const size_t item = size_t(blockIdx.y) * channels + channel;
        float *history = histories.row[blockIdx.y] + channel;
        const int length = (taps - 1) * dilation;
        float sum = 0.0f;
        for (int tap = 0; tap < taps; ++tap) {
            const float sample = tap == taps - 1 ? input[item] : history[size_t(tap) * dilation * channels];
            sum += sample * weight[size_t(channel) * taps + tap];
        }
        residual[item] += gated[item] + sum / (1.0f + expf(-sum));
        // One lane owns this request/channel across all taps, including the shift.
        for (int row = 1; row < length; ++row) history[size_t(row-1)*channels] = history[size_t(row)*channels];
        history[size_t(length-1)*channels] = input[item];
    }

    __global__ void Qwen4PLECausalConv2DKernel(
            const float * __restrict__ input, const float * __restrict__ gated,
            const float * __restrict__ weight, const float * __restrict__ history,
            float * __restrict__ output, int sequence, int channels,
            int kernel, int dilation, int historyLength) {
        const int channel = (int)blockIdx.x * blockDim.x + threadIdx.x;
        const int token = (int)blockIdx.y;
        if (channel >= channels || token >= sequence) return;
        float sum = 0.0f;
        const float *wRow = weight + (uint64_t)channel * kernel;
        for (int tap = 0; tap < kernel; tap++) {
            const int relative = token - historyLength + tap * dilation;
            const float sample = relative >= 0
                ? __ldg(input + (uint64_t)relative * channels + channel)
                : __ldg(history + (uint64_t)(historyLength + relative) * channels + channel);
            sum += sample * __ldg(wRow + tap);
        }
        const uint64_t idx = (uint64_t)token * channels + channel;
        output[idx] = __ldg(gated + idx) + sum * __frcp_rn(1.0f + __expf(-sum));
    }

    __global__ void Qwen4PLECausalConvKernel(
            const float *input, const float *gated, const float *weight,
            const float *history, float *output, uint64_t total,
            int sequence, int channels, int kernel, int dilation,
            int historyLength) {
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int token = (int)(item / channels);
            const int channel = (int)(item % channels);
            float sum = 0.0f;
            for (int tap = 0; tap < kernel; tap++) {
                const int relative =
                    token - historyLength + tap * dilation;
                const float sample = relative >= 0
                    ? input[(uint64_t)relative * channels + channel]
                    : history[(uint64_t)(historyLength + relative) *
                                  channels + channel];
                sum += sample * weight[(uint64_t)channel * kernel + tap];
            }
            output[item] = gated[item] + sum / (1.0f + expf(-sum));
        }
    }

    __global__ void Qwen4PLEUpdateHistoryKernel(
            const float *input, const float *history, float *newHistory,
            uint64_t total, int sequence, int channels,
            int historyLength) {
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int historyIndex = (int)(item / channels);
            const int channel = (int)(item % channels);
            const int sourceToken =
                sequence - historyLength + historyIndex;
            newHistory[item] = sourceToken >= 0
                ? input[(uint64_t)sourceToken * channels + channel]
                : history[(uint64_t)(historyLength + sourceToken) *
                              channels + channel];
        }
    }

    __device__ __forceinline__ float Qwen4CudaLoadActivation(
            const void *data, int type, uint64_t index) {
        if (type == (int)fastllm::DataType::FLOAT32) {
            return ((const float*)data)[index];
        }
        if (type == (int)fastllm::DataType::FLOAT16) {
            return __half2float(((const half*)data)[index]);
        }
        return __bfloat162float(((const __nv_bfloat16*)data)[index]);
    }

    template <typename T>
    __device__ __forceinline__ T Qwen4HyperCombinedValue(
            const T *hyperInput, const void *blockOutput, int blockType,
            const void *injection, int injectionType,
            uint64_t hyperIndex, uint64_t blockIndex,
            uint64_t injectionIndex) {
        const float blockValue = Qwen4CudaRound<T>(
            Qwen4CudaLoadActivation(blockOutput, blockType, blockIndex));
        const float injectionScale = Qwen4CudaRound<T>(
            Qwen4CudaLoadActivation(
                injection, injectionType, injectionIndex));
        const float injected = Qwen4CudaRound<T>(
            blockValue * injectionScale);
        return Qwen4CudaFromFloat<T>(Qwen4CudaRound<T>(
            Qwen4CudaToFloat(hyperInput[hyperIndex]) + injected));
    }

    template <typename T>
    __global__ void Qwen4HyperCombineKernel(
            const T *hyperInput, const void *blockOutput, int blockType,
            const void *injection, int injectionType,
            T *output, uint64_t count, int groups, int blockChannels) {
        const uint64_t index = (uint64_t)blockIdx.x * blockDim.x +
                               threadIdx.x;
        if (index >= count) {
            return;
        }
        const int channels = groups * blockChannels;
        const uint64_t row = index / channels;
        const int withinRow = (int)(index % channels);
        const int group = withinRow / blockChannels;
        const int channel = withinRow % blockChannels;
        output[index] = Qwen4HyperCombinedValue(
            hyperInput, blockOutput, blockType, injection, injectionType,
            index, row * blockChannels + channel, row * groups + group);
    }

    template<class Block>
    __device__ __forceinline__ float4 Qwen4LoadBlock4(const Block *block, uint64_t index) {
        if constexpr (std::is_same_v<Block, float>) {
            return reinterpret_cast<const float4 *>(block)[index];
        } else {
            const ushort4 v = reinterpret_cast<const ushort4 *>(block)[index];
            if constexpr (std::is_same_v<Block, half>)
                return {__half2float(__ushort_as_half(v.x)), __half2float(__ushort_as_half(v.y)),
                        __half2float(__ushort_as_half(v.z)), __half2float(__ushort_as_half(v.w))};
            else
                return {__uint_as_float(unsigned(v.x) << 16), __uint_as_float(unsigned(v.y) << 16),
                        __uint_as_float(unsigned(v.z) << 16), __uint_as_float(unsigned(v.w) << 16)};
        }
    }

#ifndef USE_ROCM
    // Match the ordinary 512-thread RMS reduction. Retain the combined residual
    // until its scale is known, then write the already-rounded projection input.
    // The grouped gate reads the FP32 residual again after the HC projections.
    __device__ __forceinline__ void Qwen4StorePrefillResidual(float4 *dst, float4 v) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ == 1200
        unsigned long long policy;
        asm("createpolicy.fractional.L2::evict_last.b64 %0, 1.0;" : "=l"(policy));
        asm volatile("st.global.L2::cache_hint.v4.f32 [%0], {%1,%2,%3,%4}, %5;"
                     :: "l"(dst), "f"(v.x), "f"(v.y), "f"(v.z), "f"(v.w), "l"(policy) : "memory");
#else
        *dst = v;
#endif
    }
    __device__ __forceinline__ float Qwen4Bf16BitsToFloat(uint16_t b) {
        return __uint_as_float(static_cast<uint32_t>(b) << 16);
    }
    __device__ __forceinline__ uint16_t Qwen4FloatToBf16Bits(float f) {
        uint32_t u = __float_as_uint(f);
        u += 0x7fffu + ((u >> 16) & 1u);
        return static_cast<uint16_t>(u >> 16);
    }
    __global__ void Qwen4Fp32ToBf16Vec4Kernel(const float4 * __restrict__ src, ushort4 * __restrict__ dst, size_t nVec4) {
        const size_t i = size_t(blockIdx.x) * blockDim.x + threadIdx.x;
        if (i < nVec4) {
            const float4 v = src[i];
            dst[i] = make_ushort4(
                Qwen4FloatToBf16Bits(v.x), Qwen4FloatToBf16Bits(v.y),
                Qwen4FloatToBf16Bits(v.z), Qwen4FloatToBf16Bits(v.w));
        }
    }
    __global__ void Qwen4Bf16ToFp32Vec4Kernel(const ushort4 * __restrict__ src, float4 * __restrict__ dst, size_t nVec4) {
        const size_t i = size_t(blockIdx.x) * blockDim.x + threadIdx.x;
        if (i < nVec4) {
            const ushort4 v = src[i];
            dst[i] = make_float4(
                Qwen4Bf16BitsToFloat(v.x), Qwen4Bf16BitsToFloat(v.y),
                Qwen4Bf16BitsToFloat(v.z), Qwen4Bf16BitsToFloat(v.w));
        }
    }
    // 128-bit uint4 4-group-shared BF16 prefill norm for width==2048, block==FP16:
    // 1 CTA (256 threads) processes all 4 groups of 1 token, reading block ONCE instead of 4x!
    // Wave 2a: optionally fuses 4-channel block_inject_weight ([4, 8192] = 64 KiB L2-hot) directly from register prjP,
    // eliminating FastllmSm75HyperInject4Kernel and 2.99 GB/chunk of redundant tileProj HBM reads!
    __global__ __launch_bounds__(256, 4) void Qwen4FactoredPrefillNormBf16Vec8Fp16(
            const uint4 * __restrict__ input, const uint4 * __restrict__ block,
            const void * __restrict__ injection, int injectionType,
            const float4 * __restrict__ weight, uint4 * __restrict__ residual,
            float * __restrict__ scales, uint4 * __restrict__ projection, float eps,
            const uint4 * __restrict__ nextInjectW = nullptr,
            float * __restrict__ nextInjectionOut = nullptr) {
        const int row = blockIdx.x;
        const int tid = threadIdx.x;         // 0..255 (256 * 8 = 2048 elems!)
        const int warp = tid >> 5;
        const int lane = tid & 31;

        const uint4 blkU4 = __ldg(&block[uint64_t(row) * 256 + tid]);
        const half2 *bh2 = reinterpret_cast<const half2 *>(&blkU4);
        const float2 bf0 = __half22float2(bh2[0]);
        const float2 bf1 = __half22float2(bh2[1]);
        const float2 bf2 = __half22float2(bh2[2]);
        const float2 bf3 = __half22float2(bh2[3]);

        __shared__ float warps[8];
        __shared__ float shScale;
        __shared__ float warpsInj[4][8];
        float injAcc[4] = {0.0f, 0.0f, 0.0f, 0.0f};

        #pragma unroll
        for (int g = 0; g < 4; ++g) {
            const int item = row * 4 + g;
            const uint64_t idx = uint64_t(item) * 256 + tid;
            const float gate = Qwen4CudaLoadActivation(injection, injectionType, item);
            const uint4 inU4 = __ldg(&input[idx]);
            const uint16_t *inB = reinterpret_cast<const uint16_t *>(&inU4);
            float y[8];
            y[0] = Qwen4Bf16BitsToFloat(inB[0]) + bf0.x * gate;
            y[1] = Qwen4Bf16BitsToFloat(inB[1]) + bf0.y * gate;
            y[2] = Qwen4Bf16BitsToFloat(inB[2]) + bf1.x * gate;
            y[3] = Qwen4Bf16BitsToFloat(inB[3]) + bf1.y * gate;
            y[4] = Qwen4Bf16BitsToFloat(inB[4]) + bf2.x * gate;
            y[5] = Qwen4Bf16BitsToFloat(inB[5]) + bf2.y * gate;
            y[6] = Qwen4Bf16BitsToFloat(inB[6]) + bf3.x * gate;
            y[7] = Qwen4Bf16BitsToFloat(inB[7]) + bf3.y * gate;

            union { uint16_t b[8]; uint4 u4; } resP;
            #pragma unroll
            for (int k = 0; k < 8; ++k) resP.b[k] = Qwen4FloatToBf16Bits(y[k]);
            residual[idx] = resP.u4;

            float sum = y[0]*y[0] + y[1]*y[1] + y[2]*y[2] + y[3]*y[3] +
                        y[4]*y[4] + y[5]*y[5] + y[6]*y[6] + y[7]*y[7];
            #pragma unroll
            for (int off = 16; off > 0; off >>= 1) sum += __shfl_down_sync(0xffffffffu, sum, off);
            if (lane == 0) warps[warp] = sum;
            __syncthreads();
            if (warp == 0) {
                float wsum = (lane < 8) ? warps[lane] : 0.0f;
                #pragma unroll
                for (int off = 4; off > 0; off >>= 1) wsum += __shfl_down_sync(0xffffffffu, wsum, off);
                if (lane == 0) {
                    const float sc = rsqrtf(wsum * (1.0f / 2048.0f) + eps);
                    shScale = sc;
                    scales[item] = sc;
                }
            }
            __syncthreads();
            const float sc = shScale;
            const float4 w0 = __ldg(&weight[uint64_t(g) * 512 + tid * 2 + 0]);
            const float4 w1 = __ldg(&weight[uint64_t(g) * 512 + tid * 2 + 1]);
            union { half2 h2[4]; uint4 u4; } prjP;
            prjP.h2[0] = __halves2half2(__float2half_rz(y[0] * sc * w0.x), __float2half_rz(y[1] * sc * w0.y));
            prjP.h2[1] = __halves2half2(__float2half_rz(y[2] * sc * w0.z), __float2half_rz(y[3] * sc * w0.w));
            prjP.h2[2] = __halves2half2(__float2half_rz(y[4] * sc * w1.x), __float2half_rz(y[5] * sc * w1.y));
            prjP.h2[3] = __halves2half2(__float2half_rz(y[6] * sc * w1.z), __float2half_rz(y[7] * sc * w1.w));
            projection[idx] = prjP.u4;
            if (nextInjectW != nullptr) {
                const float2 p0 = __half22float2(prjP.h2[0]);
                const float2 p1 = __half22float2(prjP.h2[1]);
                const float2 p2 = __half22float2(prjP.h2[2]);
                const float2 p3 = __half22float2(prjP.h2[3]);
                const uint64_t colBase = uint64_t(g) * 256 + tid;
                #pragma unroll
                for (int k = 0; k < 4; ++k) {
                    const uint4 iw = __ldg(&nextInjectW[uint64_t(k) * 1024 + colBase]);
                    const half2 *ih2 = reinterpret_cast<const half2 *>(&iw);
                    const float2 iw0 = __half22float2(ih2[0]);
                    const float2 iw1 = __half22float2(ih2[1]);
                    const float2 iw2 = __half22float2(ih2[2]);
                    const float2 iw3 = __half22float2(ih2[3]);
                    injAcc[k] = fmaf(p0.x, iw0.x, fmaf(p0.y, iw0.y,
                                fmaf(p1.x, iw1.x, fmaf(p1.y, iw1.y,
                                fmaf(p2.x, iw2.x, fmaf(p2.y, iw2.y,
                                fmaf(p3.x, iw3.x, fmaf(p3.y, iw3.y, injAcc[k]))))))));
                }
            }
            if (g < 3) __syncthreads();
        }
        if (nextInjectW != nullptr) {
            #pragma unroll
            for (int k = 0; k < 4; ++k) {
                float v = injAcc[k];
                #pragma unroll
                for (int off = 16; off > 0; off >>= 1) v += __shfl_down_sync(0xffffffffu, v, off);
                if (lane == 0) warpsInj[k][warp] = v;
            }
            __syncthreads();
            if (warp == 0) {
                const int k = lane >> 3;
                const int w = lane & 7;
                float v = warpsInj[k][w];
                v += __shfl_down_sync(0xffffffffu, v, 4);
                v += __shfl_down_sync(0xffffffffu, v, 2);
                v += __shfl_down_sync(0xffffffffu, v, 1);
                if (w == 0) {
                    const float scaled = __half2float(__float2half_rn(v)) * 0.25f;
                    nextInjectionOut[uint64_t(row) * 4 + k] = (1.0f / (1.0f + expf(-scaled))) * 2.0f;
                }
            }
        }
    }

    template<int Threads, int Tiles, class Block>
    __global__ void Qwen4FactoredPrefillNormBf16(const ushort4 *input, const Block *block,
            const void *injection, int injectionType, const float4 *weight, ushort4 *residual,
            float *scales, ushort4 *projection, int vectors, int groups, float eps) {
        const int item = blockIdx.x, group = item % groups;
        const uint64_t base = uint64_t(item) * vectors, blockBase = uint64_t(item / groups) * vectors;
        const float gate = Qwen4CudaLoadActivation(injection, injectionType, item);
        float4 retained[Tiles];
        float sum = 0;
#pragma unroll
        for (int tile = 0; tile < Tiles; ++tile) {
            const int i = threadIdx.x + tile * Threads;
            if (i >= vectors) continue;
            const ushort4 oldB = input[base + i];
            const float4 b = Qwen4LoadBlock4(block, blockBase + i);
            const float4 y = {
                Qwen4Bf16BitsToFloat(oldB.x) + b.x * gate,
                Qwen4Bf16BitsToFloat(oldB.y) + b.y * gate,
                Qwen4Bf16BitsToFloat(oldB.z) + b.z * gate,
                Qwen4Bf16BitsToFloat(oldB.w) + b.w * gate};
            retained[tile] = y;
            residual[base + i] = make_ushort4(
                Qwen4FloatToBf16Bits(y.x), Qwen4FloatToBf16Bits(y.y),
                Qwen4FloatToBf16Bits(y.z), Qwen4FloatToBf16Bits(y.w));
            sum += y.x * y.x + y.y * y.y + y.z * y.z + y.w * y.w;
        }
        __shared__ float warps[Threads / 32], scale;
        const int lane = threadIdx.x % 32;
#pragma unroll
        for (int offset = 16; offset > 0; offset /= 2) sum += __shfl_down_sync(0xffffffff, sum, offset);
        if (lane == 0) warps[threadIdx.x / 32] = sum;
        __syncthreads();
        if (threadIdx.x < 32) {
            sum = lane < Threads / 32 ? warps[lane] : 0.f;
#pragma unroll
            for (int offset = 16; offset > 0; offset /= 2) sum += __shfl_down_sync(0xffffffff, sum, offset);
            if (lane == 0) scales[item] = scale = rsqrtf(sum / (vectors * 4) + eps);
        }
        __syncthreads();
#pragma unroll
        for (int tile = 0; tile < Tiles; ++tile) {
            const int i = threadIdx.x + tile * Threads;
            if (i >= vectors) continue;
            const float4 x = retained[tile], w = weight[group * vectors + i];
            projection[base + i] = make_ushort4(
                __half_as_ushort(__float2half_rz(x.x * scale * w.x)), __half_as_ushort(__float2half_rz(x.y * scale * w.y)),
                __half_as_ushort(__float2half_rz(x.z * scale * w.z)), __half_as_ushort(__float2half_rz(x.w * scale * w.w)));
        }
    }
    template<int Threads, int Tiles, class Block>
    __global__ void Qwen4FactoredPrefillNorm(const float4 *input, const Block *block,
            const void *injection, int injectionType, const float4 *weight, float4 *residual,
            float *scales, ushort4 *projection, int vectors, int groups, float eps) {
        const int item = blockIdx.x, group = item % groups;
        const uint64_t base = uint64_t(item) * vectors, blockBase = uint64_t(item / groups) * vectors;
        const float gate = Qwen4CudaLoadActivation(injection, injectionType, item);
        float4 retained[Tiles];
        float sum = 0;
#pragma unroll
        for (int tile = 0; tile < Tiles; ++tile) {
            const int i = threadIdx.x + tile * Threads;
            if (i >= vectors) continue;
            const float4 old = input[base + i], b = Qwen4LoadBlock4(block, blockBase + i);
            const float4 y = {old.x + b.x * gate, old.y + b.y * gate,
                              old.z + b.z * gate, old.w + b.w * gate};
            retained[tile] = y;
            Qwen4StorePrefillResidual(residual + base + i, y);
            sum += y.x * y.x + y.y * y.y + y.z * y.z + y.w * y.w;
        }
        __shared__ float warps[Threads / 32], scale;
        const int lane = threadIdx.x % 32;
#pragma unroll
        for (int offset = 16; offset > 0; offset /= 2) sum += __shfl_down_sync(0xffffffff, sum, offset);
        if (lane == 0) warps[threadIdx.x / 32] = sum;
        __syncthreads();
        if (threadIdx.x < 32) {
            sum = lane < Threads / 32 ? warps[lane] : 0.f;
#pragma unroll
            for (int offset = 16; offset > 0; offset /= 2) sum += __shfl_down_sync(0xffffffff, sum, offset);
            if (lane == 0) scales[item] = scale = rsqrtf(sum / (vectors * 4) + eps);
        }
        __syncthreads();
#pragma unroll
        for (int tile = 0; tile < Tiles; ++tile) {
            const int i = threadIdx.x + tile * Threads;
            if (i >= vectors) continue;
            const float4 x = retained[tile], w = weight[group * vectors + i];
            projection[base + i] = make_ushort4(
                __half_as_ushort(__float2half_rz(x.x * scale * w.x)), __half_as_ushort(__float2half_rz(x.y * scale * w.y)),
                __half_as_ushort(__float2half_rz(x.z * scale * w.z)), __half_as_ushort(__float2half_rz(x.w * scale * w.w)));
        }
    }
#endif

    template <typename T, int THREADS, int RegisterTiles = 0, bool PDL = false>
    __global__ void Qwen4HyperCombineRMSNormKernel(
            const T *hyperInput, const void *blockOutput, int blockType,
            const void *injection, int injectionType,
            const float *weight, T *residual, T *normalized,
            void *normalizedStorage, int normalizedStorageType,
            int rows, int groups, int groupChannels, float eps) {
        const int item = blockIdx.x;
        if (item >= rows * groups) {
            return;
        }
        const int group = item % groups;
        const int row = item / groups;
        const int channels = groups * groupChannels;
        const uint64_t hyperBase = (uint64_t)row * channels +
                                   (uint64_t)group * groupChannels;
        const uint64_t blockBase = (uint64_t)row * groupChannels;
        const uint64_t injectionIndex = (uint64_t)row * groups + group;
        T *groupResidual = residual + hyperBase;
        T *groupNormalized = normalized + hyperBase;
        const float *groupWeight = weight +
                                   (uint64_t)group * groupChannels;

        // Keep the same packed channel-to-thread mapping and reduction tree
        // as Qwen4GroupedRMSNormKernel.  The residual is rounded before it
        // contributes to the square sum, matching the unfused operation pair.
        float4 retained[RegisterTiles ? RegisterTiles : 1];
        float4 retainedWeight[RegisterTiles ? RegisterTiles : 1];
        float sum = 0.0f;
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) cudaGridDependencySynchronize();
        // Trigger downstream HyperProject immediately so idle SMs begin cp.async
        // weight DRAM fetches while CombineRMSNorm finishes on 4/32 SMs.
        if constexpr (RegisterTiles > 0) {
            if (rows >= 1 && rows <= 32) {
                cudaTriggerProgrammaticLaunchCompletion();
            }
        }
#endif
        if constexpr (std::is_same_v<T, float>) {
            if ((groupChannels & 3) == 0) {
                const int packedChannels = groupChannels / 4;
                const float injScale = Qwen4CudaLoadActivation(injection, injectionType, injectionIndex);
                const float4 *packedHyper = reinterpret_cast<const float4 *>(hyperInput + hyperBase);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float4 h = packedHyper[index];
                    float4 b;
                    if (blockType == (int)fastllm::DataType::FLOAT32) {
                        b = reinterpret_cast<const float4 *>(static_cast<const float *>(blockOutput) + blockBase)[index];
                    } else if (blockType == (int)fastllm::DataType::FLOAT16) {
                        const ushort4 raw = reinterpret_cast<const ushort4 *>(static_cast<const half *>(blockOutput) + blockBase)[index];
                        b = make_float4(__half2float(__ushort_as_half(raw.x)), __half2float(__ushort_as_half(raw.y)),
                                        __half2float(__ushort_as_half(raw.z)), __half2float(__ushort_as_half(raw.w)));
                    } else {
                        const ushort4 raw = reinterpret_cast<const ushort4 *>(static_cast<const __nv_bfloat16 *>(blockOutput) + blockBase)[index];
                        b = make_float4(__bfloat162float(__ushort_as_bfloat16(raw.x)), __bfloat162float(__ushort_as_bfloat16(raw.y)),
                                        __bfloat162float(__ushort_as_bfloat16(raw.z)), __bfloat162float(__ushort_as_bfloat16(raw.w)));
                    }
                    float4 value;
                    value.x = h.x + b.x * injScale;
                    value.y = h.y + b.y * injScale;
                    value.z = h.z + b.z * injScale;
                    value.w = h.w + b.w * injScale;
                    if constexpr (RegisterTiles) {
                        retained[index / THREADS] = value;
                        retainedWeight[index / THREADS] = reinterpret_cast<const float4*>(groupWeight)[index];
                    }
                    reinterpret_cast<float4*>(groupResidual)[index] = value;
                    sum += value.x * value.x + value.y * value.y +
                           value.z * value.z + value.w * value.w;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    const float value = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel,
                        blockBase + channel, injectionIndex);
                    groupResidual[channel] = value;
                    sum += value * value;
                }
            }
        } else if constexpr (std::is_same_v<T, half>) {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const int channel = index * 2;
                    const half low = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel,
                        blockBase + channel, injectionIndex);
                    const half high = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel + 1,
                        blockBase + channel + 1, injectionIndex);
                    reinterpret_cast<half2*>(groupResidual)[index] =
                        __halves2half2(low, high);
                    const float lowValue = __half2float(low);
                    const float highValue = __half2float(high);
                    sum += lowValue * lowValue + highValue * highValue;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    const half value = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel,
                        blockBase + channel, injectionIndex);
                    groupResidual[channel] = value;
                    const float floatValue = __half2float(value);
                    sum += floatValue * floatValue;
                }
            }
        } else {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const int channel = index * 2;
                    __nv_bfloat162 value;
                    value.x = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel,
                        blockBase + channel, injectionIndex);
                    value.y = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel + 1,
                        blockBase + channel + 1, injectionIndex);
                    reinterpret_cast<__nv_bfloat162*>(
                        groupResidual)[index] = value;
                    const float lowValue = __bfloat162float(value.x);
                    const float highValue = __bfloat162float(value.y);
                    sum += lowValue * lowValue + highValue * highValue;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    const __nv_bfloat16 value = Qwen4HyperCombinedValue(
                        hyperInput, blockOutput, blockType, injection,
                        injectionType, hyperBase + channel,
                        blockBase + channel, injectionIndex);
                    groupResidual[channel] = value;
                    const float floatValue = __bfloat162float(value);
                    sum += floatValue * floatValue;
                }
            }
        }

        for (int offset = 16; offset > 0; offset >>= 1) {
            sum += __shfl_down_sync(0xffffffff, sum, offset);
        }
        __shared__ float warpSums[THREADS / 32];
        __shared__ float normScale;
        const int lane = threadIdx.x & 31;
        const int warp = threadIdx.x >> 5;
        if (lane == 0) {
            warpSums[warp] = sum;
        }
        __syncthreads();
        if (warp == 0) {
            float total = lane < THREADS / 32 ? warpSums[lane] : 0.0f;
            for (int offset = 16; offset > 0; offset >>= 1) {
                total += __shfl_down_sync(0xffffffff, total, offset);
            }
            if (lane == 0) {
                normScale = rsqrtf(total / groupChannels + eps);
            }
        }
        __syncthreads();

        if constexpr (std::is_same_v<T, float>) {
            if ((groupChannels & 3) == 0) {
                const int packedChannels = groupChannels / 4;
                const float4 *packedResidual =
                    reinterpret_cast<const float4*>(groupResidual);
                float4 *packedNormalized =
                    reinterpret_cast<float4*>(groupNormalized);
                const float4 *packedWeight =
                    reinterpret_cast<const float4*>(groupWeight);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float4 value = RegisterTiles ? retained[index / THREADS] : packedResidual[index];
                    const float4 currentWeight = RegisterTiles ? retainedWeight[index / THREADS] : packedWeight[index];
                    const float4 norm = {
                        value.x * normScale * currentWeight.x,
                        value.y * normScale * currentWeight.y,
                        value.z * normScale * currentWeight.z,
                        value.w * normScale * currentWeight.w};
                    packedNormalized[index] = norm;
                    if constexpr (RegisterTiles) {
                        if (normalizedStorage) {
                            auto *packed = reinterpret_cast<ushort4*>(static_cast<half*>(normalizedStorage) + hyperBase);
                            packed[index] = make_ushort4(__half_as_ushort(__float2half_rz(norm.x)),
                                __half_as_ushort(__float2half_rz(norm.y)), __half_as_ushort(__float2half_rz(norm.z)),
                                __half_as_ushort(__float2half_rz(norm.w)));
                        }
                    }
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    groupNormalized[channel] = groupResidual[channel] *
                        normScale * groupWeight[channel];
                }
            }
        } else if constexpr (std::is_same_v<T, half>) {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                const half2 *packedResidual =
                    reinterpret_cast<const half2*>(groupResidual);
                half2 *packedNormalized =
                    reinterpret_cast<half2*>(groupNormalized);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const float2 value =
                        __half22float2(packedResidual[index]);
                    packedNormalized[index] = __floats2half2_rn(
                        value.x * normScale * groupWeight[index * 2],
                        value.y * normScale * groupWeight[index * 2 + 1]);
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    groupNormalized[channel] = __float2half_rn(
                        __half2float(groupResidual[channel]) * normScale *
                        groupWeight[channel]);
                }
            }
        } else {
            if ((groupChannels & 1) == 0) {
                const int packedChannels = groupChannels / 2;
                const __nv_bfloat162 *packedResidual =
                    reinterpret_cast<const __nv_bfloat162*>(groupResidual);
                __nv_bfloat162 *packedNormalized =
                    reinterpret_cast<__nv_bfloat162*>(groupNormalized);
                for (int index = threadIdx.x; index < packedChannels;
                     index += THREADS) {
                    const __nv_bfloat162 value = packedResidual[index];
                    __nv_bfloat162 result;
                    result.x = __float2bfloat16_rn(
                        __bfloat162float(value.x) * normScale *
                        groupWeight[index * 2]);
                    result.y = __float2bfloat16_rn(
                        __bfloat162float(value.y) * normScale *
                        groupWeight[index * 2 + 1]);
                    packedNormalized[index] = result;
                }
            } else {
                for (int channel = threadIdx.x; channel < groupChannels;
                     channel += THREADS) {
                    groupNormalized[channel] = __float2bfloat16_rn(
                        __bfloat162float(groupResidual[channel]) *
                        normScale * groupWeight[channel]);
                }
            }
        }

        if (!RegisterTiles && normalizedStorage != nullptr) {
            __syncthreads();
            for (int channel = threadIdx.x; channel < groupChannels;
                 channel += THREADS) {
                const uint64_t index = hyperBase + channel;
                Qwen4CudaStoreCast(
                    normalizedStorage, normalizedStorageType, index,
                    Qwen4CudaToFloat(groupNormalized[channel]));
            }
        }
    }

    template<bool OUT_OF_PLACE_STATE>
    __global__ void CausalDepthwiseConv1DDecodeKernel(
            const void *input, int inputType, const float *weight,
            float *state, float *output, int total, int channels,
            int kernel, bool silu, float *nextState) {
        const int item = blockIdx.x * blockDim.x + threadIdx.x;
        if (item >= total) {
            return;
        }
        const int channel = item % channels;
        const float *previous = state + (uint64_t)item * kernel;
        float *stateRow = (OUT_OF_PLACE_STATE ? nextState : state) + (uint64_t)item * kernel;
        for (int tap = 0; tap + 1 < kernel; tap++) {
            stateRow[tap] = previous[tap + 1];
        }
        stateRow[kernel - 1] =
            Qwen4CudaLoadActivation(input, inputType, item);
        const float *weightRow = weight + (uint64_t)channel * kernel;
        float value = fastllm::cuda_conv::Dot<float, float, false>(stateRow, weightRow, kernel);
        if (silu) {
            value = value / (1.0 + expf(-value));
        }
        output[item] = value;
    }

    template <typename T, typename OutputT>
    __global__ void CausalDepthwiseConv1DPrefillKernel(
            const T *input, const float *weight, const float *state,
            OutputT *output, uint64_t total, int sequence, int channels,
            int kernel, bool silu) {
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int channel = (int)(item % channels);
            const uint64_t row = item / channels;
            const int token = (int)(row % sequence);
            const int batch = (int)(row / sequence);
            const float *weightRow = weight + (uint64_t)channel * kernel;
            const float *stateRow = state +
                ((uint64_t)batch * channels + channel) * kernel;
            float value = fastllm::cuda_conv::At<T, float, float, false>(
                input + (uint64_t)batch * sequence * channels + channel,
                stateRow, weightRow, token, channels, kernel, kernel);
            if (silu) {
                // Keep bitwise parity with FastllmSiluKernel(float).
                value = value / (1.0 + expf(-value));
            }
            output[item] = Qwen4CudaCastFromFloat<OutputT>(value);
        }
    }

    template <typename T>
    __device__ __forceinline__ void StoreConvHistory(
            const T *input, float *history, int sequence, int channels, int kernel) {
        for (int slot = 0; slot < kernel; ++slot) {
            const int token = sequence - kernel + slot;
            history[slot] = token < 0 ? history[slot + sequence]
                                      : Qwen4CudaToFloat(input[uint64_t(token) * channels]);
        }
    }

    // Only the first tile reads history. It snapshots those three samples
    // before writing the final four, with one owner per batch/channel.
    // Arithmetic order and FP32 history match the general convolution kernel.
    template <typename InputT, typename OutputT, int Tile, bool PDL = false>
    __global__ void CausalDepthwiseConv1DPrefillTileKernel(
            const InputT *input, const float *weight, float *state,
            OutputT *output, int sequence, int channels, int tiles) {
        static_assert(Tile >= 4, "Only the first tile may read the incoming four-tap history");
        const int channel = blockIdx.x * blockDim.x + threadIdx.x;
        if (channel >= channels) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
            if constexpr (PDL) cudaTriggerProgrammaticLaunchCompletion();
#endif
            return;
        }
        const int batch = blockIdx.y / tiles, begin = (blockIdx.y % tiles) * Tile;
        const InputT *x = input + uint64_t(batch) * sequence * channels + channel;
        float *history = state + (uint64_t(batch) * channels + channel) * 4;
        const float *w = weight + uint64_t(channel) * 4;
        const float w0 = w[0], w1 = w[1], w2 = w[2], w3 = w[3];
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) {
            cudaGridDependencySynchronize();
            cudaTriggerProgrammaticLaunchCompletion();
        }
#endif
        float a = begin < 3 ? history[begin + 1] : Qwen4CudaToFloat(x[uint64_t(begin - 3) * channels]);
        float b = begin < 2 ? history[begin + 2] : Qwen4CudaToFloat(x[uint64_t(begin - 2) * channels]);
        float c = begin < 1 ? history[begin + 3] : Qwen4CudaToFloat(x[uint64_t(begin - 1) * channels]);
        if (!begin) StoreConvHistory(x, history, sequence, channels, 4);
#pragma unroll
        for (int offset = 0; offset < Tile; ++offset) {
            const int token = begin + offset;
            if (token >= sequence) break;
            const float d = Qwen4CudaToFloat(x[uint64_t(token) * channels]);
            float value = fastllm::cuda_conv::Accumulate<InputT, false>(0.f, a, w0);
            value = fastllm::cuda_conv::Accumulate<InputT, false>(value, b, w1);
            value = fastllm::cuda_conv::Accumulate<InputT, false>(value, c, w2);
            value = fastllm::cuda_conv::Accumulate<InputT, false>(value, d, w3);
            const auto index = (uint64_t(batch) * sequence + token) * channels + channel;
            if constexpr (std::is_same_v<OutputT, half>)
                output[index] = fastllm::cuda_conv::SiluHalfRZ(value);
            else
                output[index] = Qwen4CudaCastFromFloat<OutputT>(fastllm::cuda_conv::SiluPromoted(value));
            a = b; b = c; c = d;
        }
    }

    template<int Tile, typename OutputT = half>
    __global__ void CausalDepthwiseConv1DPrefillHalfVec4Kernel(
            const half * __restrict__ input, const float * __restrict__ weight,
            float * __restrict__ state, OutputT * __restrict__ output,
            int sequence, int channels, int tiles) {
        static_assert(Tile >= 4, "Tile must cover 4-tap history");
        static_assert(std::is_same_v<OutputT, half> || std::is_same_v<OutputT, float>);
        const int vecIdx = blockIdx.x * blockDim.x + threadIdx.x;
        const int chBase = vecIdx * 4;
        if (chBase >= channels) return;
        const int vecCols = channels >> 2;
        const int batch = blockIdx.y / tiles;
        const int begin = (blockIdx.y % tiles) * Tile;

        const uint2 *x4 = reinterpret_cast<const uint2 *>(input + uint64_t(batch) * sequence * channels);
        using OutVec4 = std::conditional_t<std::is_same_v<OutputT, half>, ushort4, float4>;
        OutVec4 *y4 = reinterpret_cast<OutVec4 *>(output + uint64_t(batch) * sequence * channels);
        float *histBase = state + (uint64_t(batch) * channels + chBase) * 4;
        const float4 *w4 = reinterpret_cast<const float4 *>(weight + uint64_t(chBase) * 4);
        const float4 wc0 = __ldg(w4 + 0), wc1 = __ldg(w4 + 1), wc2 = __ldg(w4 + 2), wc3 = __ldg(w4 + 3);

        auto loadToken4 = [&](int tok) -> float4 {
            const uint2 u = __ldg(x4 + uint64_t(tok) * vecCols + vecIdx);
            const float2 f0 = __half22float2(*reinterpret_cast<const half2 *>(&u.x));
            const float2 f1 = __half22float2(*reinterpret_cast<const half2 *>(&u.y));
            return make_float4(f0.x, f0.y, f1.x, f1.y);
        };
        auto loadHist = [&](int tap) -> float4 {
            return make_float4(
                histBase[0 * 4 + tap],
                histBase[1 * 4 + tap],
                histBase[2 * 4 + tap],
                histBase[3 * 4 + tap]);
        };

        float4 a = (begin < 3) ? loadHist(begin + 1) : loadToken4(begin - 3);
        float4 b = (begin < 2) ? loadHist(begin + 2) : loadToken4(begin - 2);
        float4 c = (begin < 1) ? loadHist(begin + 3) : loadToken4(begin - 1);

        if (begin == 0) {
            const int take = min(sequence, 4);
            float4 h[4];
            for (int k = 0; k < 4; ++k) h[k] = make_float4(0.f, 0.f, 0.f, 0.f);
            for (int i = 0; i < take; ++i) {
                h[4 - take + i] = loadToken4(sequence - take + i);
            }
            if (take < 4) {
                for (int i = 0; i < 4 - take; ++i) {
                    h[i] = loadHist(i + take);
                }
            }
            #pragma unroll
            for (int i = 0; i < 4; ++i) {
                histBase[0 * 4 + i] = h[i].x;
                histBase[1 * 4 + i] = h[i].y;
                histBase[2 * 4 + i] = h[i].z;
                histBase[3 * 4 + i] = h[i].w;
            }
        }

        const int limit = min(Tile, sequence - begin);
        #pragma unroll 4
        for (int offset = 0; offset < limit; ++offset) {
            const int tok = begin + offset;
            const float4 d = loadToken4(tok);
            const float v0 = fmaf(d.x, wc0.w, fmaf(c.x, wc0.z, fmaf(b.x, wc0.y, a.x * wc0.x)));
            const float v1 = fmaf(d.y, wc1.w, fmaf(c.y, wc1.z, fmaf(b.y, wc1.y, a.y * wc1.x)));
            const float v2 = fmaf(d.z, wc2.w, fmaf(c.z, wc2.z, fmaf(b.z, wc2.y, a.z * wc2.x)));
            const float v3 = fmaf(d.w, wc3.w, fmaf(c.w, wc3.z, fmaf(b.w, wc3.y, a.w * wc3.x)));
            if constexpr (std::is_same_v<OutputT, half>) {
                y4[uint64_t(tok) * vecCols + vecIdx] = make_ushort4(
                    __half_as_ushort(fastllm::cuda_conv::SiluHalfRZ(v0)),
                    __half_as_ushort(fastllm::cuda_conv::SiluHalfRZ(v1)),
                    __half_as_ushort(fastllm::cuda_conv::SiluHalfRZ(v2)),
                    __half_as_ushort(fastllm::cuda_conv::SiluHalfRZ(v3)));
            } else {
                y4[uint64_t(tok) * vecCols + vecIdx] = make_float4(
                    fastllm::cuda_conv::SiluPromoted(v0),
                    fastllm::cuda_conv::SiluPromoted(v1),
                    fastllm::cuda_conv::SiluPromoted(v2),
                    fastllm::cuda_conv::SiluPromoted(v3));
            }
            a = b; b = c; c = d;
        }
    }

    static constexpr int kQwen4BatchGdnMaxReqs = 32;

    struct Qwen4BatchConv1DSpec {
        float *states[kQwen4BatchGdnMaxReqs];
        half *captureOut[kQwen4BatchGdnMaxReqs];
        int startRow[kQwen4BatchGdnMaxReqs];
        int seqLen[kQwen4BatchGdnMaxReqs];
        int count;
    };

    struct Qwen4BatchConv1DItem {
        float *state;
        half *captureOut;
        int startRow;
        int seqLen;
    };

    struct Qwen4BatchConv1DSpecVal {
        Qwen4BatchConv1DSpec val;
        __device__ __forceinline__ int Count() const { return val.count; }
        __device__ __forceinline__ float *State(int i) const { return val.states[i]; }
        __device__ __forceinline__ half *CaptureOut(int i) const { return val.captureOut[i]; }
        __device__ __forceinline__ int StartRow(int i) const { return val.startRow[i]; }
        __device__ __forceinline__ int SeqLen(int i) const { return val.seqLen[i]; }
    };
    struct Qwen4BatchConv1DSpecPtr {
        const Qwen4BatchConv1DItem *items;
        int count;
        __device__ __forceinline__ int Count() const { return count; }
        __device__ __forceinline__ float *State(int i) const { return items[i].state; }
        __device__ __forceinline__ half *CaptureOut(int i) const { return items[i].captureOut; }
        __device__ __forceinline__ int StartRow(int i) const { return items[i].startRow; }
        __device__ __forceinline__ int SeqLen(int i) const { return items[i].seqLen; }
    };

    template <int Tile, bool PDL = false, class SpecArg = Qwen4BatchConv1DSpecVal>
    __global__ void CausalDepthwiseConv1DPrefillBatchKernel(
            const half * __restrict__ input, const float * __restrict__ weight,
            SpecArg specArg, float * __restrict__ output,
            int channels, int tiles) {
        static_assert(Tile >= 4, "Only the first tile may read the incoming four-tap history");
        const int channel = blockIdx.x * blockDim.x + threadIdx.x;
        const int req = blockIdx.y / tiles;
        const int begin = (blockIdx.y % tiles) * Tile;
        if (channel >= channels || req >= specArg.Count()) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
            if constexpr (PDL) cudaTriggerProgrammaticLaunchCompletion();
#endif
            return;
        }
        const int sequence = specArg.SeqLen(req);
        if (begin >= sequence) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
            if constexpr (PDL) cudaTriggerProgrammaticLaunchCompletion();
#endif
            return;
        }
        const int rowBase = specArg.StartRow(req);
        const half *x = input + uint64_t(rowBase) * channels + channel;
        float *history = specArg.State(req) + uint64_t(channel) * 4;
        half *capBase = specArg.CaptureOut(req);
        half *cap = capBase ? (capBase + channel) : nullptr;
        const float *w = weight + uint64_t(channel) * 4;
        const float w0 = w[0], w1 = w[1], w2 = w[2], w3 = w[3];
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) {
            cudaGridDependencySynchronize();
            cudaTriggerProgrammaticLaunchCompletion();
        }
#endif
        float a = begin < 3 ? history[begin + 1] : Qwen4CudaToFloat(x[uint64_t(begin - 3) * channels]);
        float b = begin < 2 ? history[begin + 2] : Qwen4CudaToFloat(x[uint64_t(begin - 2) * channels]);
        float c = begin < 1 ? history[begin + 3] : Qwen4CudaToFloat(x[uint64_t(begin - 1) * channels]);
        if (!begin) StoreConvHistory(x, history, sequence, channels, 4);
#pragma unroll
        for (int offset = 0; offset < Tile; ++offset) {
            const int token = begin + offset;
            if (token >= sequence) break;
            const half raw = x[uint64_t(token) * channels];
            if (cap) cap[uint64_t(token) * channels] = raw;
            const float d = Qwen4CudaToFloat(raw);
            float value = fastllm::cuda_conv::Accumulate<half, false>(0.f, a, w0);
            value = fastllm::cuda_conv::Accumulate<half, false>(value, b, w1);
            value = fastllm::cuda_conv::Accumulate<half, false>(value, c, w2);
            value = fastllm::cuda_conv::Accumulate<half, false>(value, d, w3);
            const auto index = uint64_t(rowBase + token) * channels + channel;
            output[index] = fastllm::cuda_conv::SiluPromoted(value);
            a = b; b = c; c = d;
        }
    }

    template <bool PDL = false, class SpecArg = Qwen4BatchConv1DSpecVal>
    __global__ void CausalDepthwiseConv1DPrefillBatchSingleTileKernel(
            const half * __restrict__ input, const float * __restrict__ weight,
            SpecArg specArg, float * __restrict__ output, int channels) {
        const int channel = blockIdx.x * blockDim.x + threadIdx.x;
        const int req = blockIdx.y;
        if (channel >= channels || req >= specArg.Count()) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
            if constexpr (PDL) cudaTriggerProgrammaticLaunchCompletion();
#endif
            return;
        }
        const int sequence = specArg.SeqLen(req);
        if (sequence <= 0) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
            if constexpr (PDL) cudaTriggerProgrammaticLaunchCompletion();
#endif
            return;
        }
        const int rowBase = specArg.StartRow(req);
        const half *x = input + uint64_t(rowBase) * channels + channel;
        float4 *history4 = reinterpret_cast<float4 *>(specArg.State(req)) + channel;
        half *capBase = specArg.CaptureOut(req);
        half *cap = capBase ? (capBase + channel) : nullptr;
        const float4 wv = reinterpret_cast<const float4 *>(weight)[channel];
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) {
            cudaGridDependencySynchronize();
            cudaTriggerProgrammaticLaunchCompletion();
        }
#endif
        const float4 hv = *history4;
        float s0 = hv.x, s1 = hv.y, s2 = hv.z, s3 = hv.w;
        float *outBase = output + uint64_t(rowBase) * channels + channel;
        for (int token = 0; token < sequence; ++token) {
            const half raw = x[uint64_t(token) * channels];
            if (cap) cap[uint64_t(token) * channels] = raw;
            const float d = Qwen4CudaToFloat(raw);
            float value = fastllm::cuda_conv::Accumulate<half, false>(0.f, s1, wv.x);
            value = fastllm::cuda_conv::Accumulate<half, false>(value, s2, wv.y);
            value = fastllm::cuda_conv::Accumulate<half, false>(value, s3, wv.z);
            value = fastllm::cuda_conv::Accumulate<half, false>(value, d, wv.w);
            outBase[uint64_t(token) * channels] = fastllm::cuda_conv::SiluPromoted(value);
            s0 = s1; s1 = s2; s2 = s3; s3 = d;
        }
        *history4 = make_float4(s0, s1, s2, s3);
    }


    struct Qwen4BatchGdnSeqSpec {
        float *states[kQwen4BatchGdnMaxReqs];
        float *nextStates[kQwen4BatchGdnMaxReqs];
        float *updates[kQwen4BatchGdnMaxReqs];
        void *alphaCap[kQwen4BatchGdnMaxReqs];
        void *betaCap[kQwen4BatchGdnMaxReqs];
        const float *pendingUpdates[kQwen4BatchGdnMaxReqs];
        int startRow[kQwen4BatchGdnMaxReqs];
        int seqLen[kQwen4BatchGdnMaxReqs];
        int pendingCommitted[kQwen4BatchGdnMaxReqs];
        int count;
    };

    struct Qwen4BatchGdnSeqItem {
        float *state;
        float *nextState;
        float *updates;
        void *alphaCap;
        void *betaCap;
        const float *pendingUpdates;
        int startRow;
        int seqLen;
        int pendingCommitted;
    };

    struct Qwen4BatchGdnSeqSpecVal {
        Qwen4BatchGdnSeqSpec val;
        __device__ __forceinline__ int Count() const { return val.count; }
        __device__ __forceinline__ float *State(int i) const { return val.states[i]; }
        __device__ __forceinline__ float *NextState(int i) const { return val.nextStates[i]; }
        __device__ __forceinline__ float *Updates(int i) const { return val.updates[i]; }
        __device__ __forceinline__ void *AlphaCap(int i) const { return val.alphaCap[i]; }
        __device__ __forceinline__ void *BetaCap(int i) const { return val.betaCap[i]; }
        __device__ __forceinline__ const float *PendingUpdates(int i) const { return val.pendingUpdates[i]; }
        __device__ __forceinline__ int StartRow(int i) const { return val.startRow[i]; }
        __device__ __forceinline__ int SeqLen(int i) const { return val.seqLen[i]; }
        __device__ __forceinline__ int PendingCommitted(int i) const { return val.pendingCommitted[i]; }
    };
    struct Qwen4BatchGdnSeqSpecPtr {
        const Qwen4BatchGdnSeqItem *items;
        int count;
        __device__ __forceinline__ int Count() const { return count; }
        __device__ __forceinline__ float *State(int i) const { return items[i].state; }
        __device__ __forceinline__ float *NextState(int i) const { return items[i].nextState; }
        __device__ __forceinline__ float *Updates(int i) const { return items[i].updates; }
        __device__ __forceinline__ void *AlphaCap(int i) const { return items[i].alphaCap; }
        __device__ __forceinline__ void *BetaCap(int i) const { return items[i].betaCap; }
        __device__ __forceinline__ const float *PendingUpdates(int i) const { return items[i].pendingUpdates; }
        __device__ __forceinline__ int StartRow(int i) const { return items[i].startRow; }
        __device__ __forceinline__ int SeqLen(int i) const { return items[i].seqLen; }
        __device__ __forceinline__ int PendingCommitted(int i) const { return items[i].pendingCommitted; }
    };

    template <typename T, int VTILE = 16, int KGROUPS = 8, bool PDL = false, class SpecArg = Qwen4BatchGdnSeqSpecVal>
    __global__ __launch_bounds__(VTILE * KGROUPS)
    void Qwen4GatedDeltaRuleSequenceRegBatchKernel(
            const float * __restrict__ qkv, const T * __restrict__ alpha, const T * __restrict__ beta,
            const float * __restrict__ aLog, const float * __restrict__ dtBias,
            SpecArg specArg, float * __restrict__ output,
            int keyHeads, int valueHeads, float recurrentEps, float inverseHead) {
        constexpr int KEY_DIM = 128;
        constexpr int VALUE_DIM = 128;
        constexpr int KPER = KEY_DIM / KGROUPS;
        constexpr int TILES = VALUE_DIM / VTILE;
        static_assert(VTILE * KGROUPS == 128, "RegBatchKernel requires 128 threads per CTA");

        const int req = blockIdx.y;
        if (req >= specArg.Count()) return;
        const int valueHead = blockIdx.x / TILES;
        const int tile = blockIdx.x - valueHead * TILES;
        const int repeat = valueHeads / keyHeads;
        const int keyHead = valueHead / repeat;
        const int qkvChannels = (2 * keyHeads + valueHeads) * KEY_DIM;
        const int tx = threadIdx.x;
        const int ty = threadIdx.y;
        const int tid = ty * VTILE + tx;
        const int lane = tid & 31;
        const int warp = tid >> 5;
        const int valueChannel = tile * VTILE + tx;
        const int kBase = ty * KPER;

        float *headState = specArg.State(req) + (uint64_t)valueHead * KEY_DIM * VALUE_DIM;
        float *rawNextState = specArg.NextState(req);
        float *headNextState = rawNextState ? (rawNextState + (uint64_t)valueHead * KEY_DIM * VALUE_DIM) : nullptr;
        float *reqUpdates = specArg.Updates(req);
        T *reqAlphaCap = static_cast<T *>(specArg.AlphaCap(req));
        T *reqBetaCap = static_cast<T *>(specArg.BetaCap(req));
        const float *pendingUpdates = specArg.PendingUpdates(req);
        const int pendingCommitted = specArg.PendingCommitted(req);
        const int rowBase = specArg.StartRow(req);
        const int sequence = specArg.SeqLen(req);

        float s[KPER];
#pragma unroll
        for (int r = 0; r < KPER; ++r) {
            s[r] = headState[(uint64_t)(kBase + r) * VALUE_DIM + valueChannel];
        }
        if (pendingCommitted > 0 && pendingUpdates) {
            for (int pt = 0; pt < pendingCommitted; ++pt) {
                const float *u = pendingUpdates + ((uint64_t)pt * valueHeads + valueHead) * (KEY_DIM + VALUE_DIM + 1);
                const float decay = __ldg(&u[KEY_DIM + VALUE_DIM]);
                const float delta = __ldg(&u[KEY_DIM + valueChannel]);
#pragma unroll
                for (int r = 0; r < KPER; ++r) {
                    const float k = __ldg(&u[kBase + r]);
                    // Exact match to verifier & Qwen4CommitLinearUpdatesKernel: rounded decay then FMA rank-one update.
                    s[r] = fmaf(k, delta, __fmul_rn(s[r], decay));
                }
            }
#pragma unroll
            for (int r = 0; r < KPER; ++r) {
                headState[(uint64_t)(kBase + r) * VALUE_DIM + valueChannel] = s[r];
            }
        }
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) cudaGridDependencySynchronize();
#endif

        constexpr int RED_STRIDE = (VTILE == 32) ? 32 : (VTILE + 1);
        __shared__ __align__(16) float sQ[8][KEY_DIM];
        __shared__ __align__(16) float sK[8][KEY_DIM];
        __shared__ float sB[8];
        __shared__ float sG[8];
        __shared__ float warpQ[4];
        __shared__ float warpK[4];
        __shared__ float red1[KGROUPS][RED_STRIDE];
        __shared__ float red2[KGROUPS][RED_STRIDE];

        const float aLogNegExp = -expf((double)aLog[valueHead]);
        const float dtBiasVal = dtBias[valueHead];

        if (sequence <= 8 && ((uintptr_t(qkv) & 15) == 0)) {
            // Precompute all <=8 token Q/K RMSNorm and alpha/beta gates in parallel across the 4 warps
            // with a single block barrier instead of 2 barriers + serial tid==0 expf per token.
            for (int token = warp; token < sequence; token += 4) {
                const uint64_t row = (uint64_t)(rowBase + token);
                const uint64_t qkvBase = row * qkvChannels;
                const float4 qv = reinterpret_cast<const float4 *>(qkv + qkvBase + keyHead * KEY_DIM)[lane];
                const float4 kv = reinterpret_cast<const float4 *>(qkv + qkvBase + (keyHeads + keyHead) * KEY_DIM)[lane];
                float qs = qv.x * qv.x + qv.y * qv.y + qv.z * qv.z + qv.w * qv.w;
                float ks = kv.x * kv.x + kv.y * kv.y + kv.z * kv.z + kv.w * kv.w;
#pragma unroll
                for (int offset = 16; offset > 0; offset >>= 1) {
                    qs += __shfl_xor_sync(0xffffffffu, qs, offset);
                    ks += __shfl_xor_sync(0xffffffffu, ks, offset);
                }
                const float qScale = rsqrtf(qs / KEY_DIM + recurrentEps);
                const float kScale = rsqrtf(ks / KEY_DIM + recurrentEps);
                const float4 qn = make_float4(
                    (qv.x * qScale * inverseHead) * inverseHead,
                    (qv.y * qScale * inverseHead) * inverseHead,
                    (qv.z * qScale * inverseHead) * inverseHead,
                    (qv.w * qScale * inverseHead) * inverseHead);
                const float4 kn = make_float4(
                    kv.x * kScale * inverseHead,
                    kv.y * kScale * inverseHead,
                    kv.z * kScale * inverseHead,
                    kv.w * kScale * inverseHead);
                reinterpret_cast<float4 *>(sQ[token])[lane] = qn;
                reinterpret_cast<float4 *>(sK[token])[lane] = kn;

                float gVal = 0.0f;
                if (lane == 0) {
                    const uint64_t gateIndex = row * valueHeads + valueHead;
                    const T rawA = alpha[gateIndex];
                    const T rawB = beta[gateIndex];
                    if (tile == 0) {
                        if (reqAlphaCap) reqAlphaCap[(uint64_t)token * valueHeads + valueHead] = rawA;
                        if (reqBetaCap) reqBetaCap[(uint64_t)token * valueHeads + valueHead] = rawB;
                    }
                    const float biasedAlpha = Qwen4CudaToFloat(rawA) + dtBiasVal;
                    const float softplus = biasedAlpha > 20.0f ? biasedAlpha : log1p(expf(biasedAlpha));
                    const float betaValue = Qwen4CudaToFloat(rawB);
                    sB[token] = 1.0f / (1.0f + expf(-betaValue));
                    gVal = expf(aLogNegExp * softplus);
                    sG[token] = gVal;
                }
                if (reqUpdates && tile == 0) {
                    float *record = reqUpdates + ((uint64_t)token * valueHeads + valueHead) * (KEY_DIM + VALUE_DIM + 1);
                    record[lane * 4 + 0] = kn.x;
                    record[lane * 4 + 1] = kn.y;
                    record[lane * 4 + 2] = kn.z;
                    record[lane * 4 + 3] = kn.w;
                    if (lane == 0) record[KEY_DIM + VALUE_DIM] = gVal;
                }
            }
            __syncthreads();

            for (int token = 0; token < sequence; ++token) {
                const uint64_t row = (uint64_t)(rowBase + token);
                const float *value = qkv + row * qkvChannels + (2 * keyHeads + valueHead) * KEY_DIM;
                const float bVal = sB[token];
                const float gVal = sG[token];
                const float *knRow = sK[token];
                const float *qnRow = sQ[token];

                float partMem = 0.0f;
#pragma unroll
                for (int r = 0; r < KPER; ++r) {
                    s[r] *= gVal;
                    partMem = fmaf(s[r], knRow[kBase + r], partMem);
                }
                red1[ty][tx] = partMem;
                __syncthreads();

                float memory = 0.0f;
#pragma unroll
                for (int g = 0; g < KGROUPS; ++g) {
                    memory += red1[g][tx];
                }
                const float delta = (value[valueChannel] - memory) * bVal;

                if (reqUpdates && ty == 0) {
                    float *record = reqUpdates + ((uint64_t)token * valueHeads + valueHead) * (KEY_DIM + VALUE_DIM + 1);
                    record[KEY_DIM + valueChannel] = delta;
                }

                float partCore = 0.0f;
#pragma unroll
                for (int r = 0; r < KPER; ++r) {
                    s[r] = fmaf(knRow[kBase + r], delta, s[r]);
                    partCore = fmaf(s[r], qnRow[kBase + r], partCore);
                }
                red2[ty][tx] = partCore;
                __syncthreads();
                if (ty == 0) {
                    float core = 0.0f;
#pragma unroll
                    for (int g = 0; g < KGROUPS; ++g) {
                        core += red2[g][tx];
                    }
                    output[(row * valueHeads + valueHead) * VALUE_DIM + valueChannel] = core;
                }
            }
        } else {
            for (int token = 0; token < sequence; ++token) {
                const uint64_t row = (uint64_t)(rowBase + token);
                const uint64_t qkvBase = row * qkvChannels;
                const float *queryRaw = qkv + qkvBase + keyHead * KEY_DIM;
                const float *keyRaw = qkv + qkvBase + (keyHeads + keyHead) * KEY_DIM;
                const float *value = qkv + qkvBase + (2 * keyHeads + valueHead) * KEY_DIM;

                const float qr = queryRaw[tid];
                const float kr = keyRaw[tid];
                float qs = qr * qr;
                float ks = kr * kr;
#pragma unroll
                for (int offset = 16; offset > 0; offset >>= 1) {
                    qs += __shfl_down_sync(0xffffffffu, qs, offset);
                    ks += __shfl_down_sync(0xffffffffu, ks, offset);
                }
                if (lane == 0) {
                    warpQ[warp] = qs;
                    warpK[warp] = ks;
                }
                if (tid == 0) {
                    const uint64_t gateIndex = row * valueHeads + valueHead;
                    const T rawA = alpha[gateIndex];
                    const T rawB = beta[gateIndex];
                    if (tile == 0) {
                        if (reqAlphaCap) reqAlphaCap[(uint64_t)token * valueHeads + valueHead] = rawA;
                        if (reqBetaCap) reqBetaCap[(uint64_t)token * valueHeads + valueHead] = rawB;
                    }
                    const float biasedAlpha = Qwen4CudaToFloat(rawA) + dtBiasVal;
                    const float softplus = biasedAlpha > 20.0f ? biasedAlpha : log1p(expf(biasedAlpha));
                    const float betaValue = Qwen4CudaToFloat(rawB);
                    sB[0] = 1.0f / (1.0f + expf(-betaValue));
                    sG[0] = expf(aLogNegExp * softplus);
                }
                __syncthreads();

                const float qScale = rsqrtf((warpQ[0] + warpQ[1] + warpQ[2] + warpQ[3]) / KEY_DIM + recurrentEps);
                const float kScale = rsqrtf((warpK[0] + warpK[1] + warpK[2] + warpK[3]) / KEY_DIM + recurrentEps);
                const float qn = (qr * qScale * inverseHead) * inverseHead;
                const float kn = kr * kScale * inverseHead;
                sQ[0][tid] = qn;
                sK[0][tid] = kn;
                __syncthreads();

                const float bVal = sB[0];
                const float gVal = sG[0];
                float partMem = 0.0f;
#pragma unroll
                for (int r = 0; r < KPER; ++r) {
                    s[r] *= gVal;
                    partMem += s[r] * sK[0][kBase + r];
                }
                red1[ty][tx] = partMem;
                __syncthreads();

                float memory = 0.0f;
#pragma unroll
                for (int g = 0; g < KGROUPS; ++g) {
                    memory += red1[g][tx];
                }
                const float delta = (value[valueChannel] - memory) * bVal;

                if (reqUpdates) {
                    float *record = reqUpdates + ((uint64_t)token * valueHeads + valueHead) * (KEY_DIM + VALUE_DIM + 1);
                    if (ty == 0) record[KEY_DIM + valueChannel] = delta;
                    if (tile == 0) {
                        record[tid] = kn;
                        if (tid == 0) record[KEY_DIM + VALUE_DIM] = gVal;
                    }
                }

                float partCore = 0.0f;
#pragma unroll
                for (int r = 0; r < KPER; ++r) {
                    s[r] += sK[0][kBase + r] * delta;
                    partCore += s[r] * sQ[0][kBase + r];
                }
                red2[ty][tx] = partCore;
                __syncthreads();
                if (ty == 0) {
                    float core = 0.0f;
#pragma unroll
                    for (int g = 0; g < KGROUPS; ++g) {
                        core += red2[g][tx];
                    }
                    output[(row * valueHeads + valueHead) * VALUE_DIM + valueChannel] = core;
                }
            }
        }

#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        cudaTriggerProgrammaticLaunchCompletion();
#endif
        if (headNextState) {
#pragma unroll
            for (int r = 0; r < KPER; ++r) {
                headNextState[(uint64_t)(kBase + r) * VALUE_DIM + valueChannel] = s[r];
            }
        }
    }

    template <typename T>
    __global__ void CausalDepthwiseConv1DPrefillStateKernel(
            const T *input, float *state, int total, int sequence,
            int channels, int kernel) {
        const int item = blockIdx.x * blockDim.x + threadIdx.x;
        if (item >= total) {
            return;
        }
        const int batch = item / channels;
        const int channel = item % channels;
        StoreConvHistory(input + uint64_t(batch) * sequence * channels + channel,
                         state + uint64_t(item) * kernel, sequence, channels, kernel);
    }

    template <typename InputT, typename OutputT>
    void Qwen4LaunchCausalDepthwiseConv1DPrefill(
            const fastllm::Data &input, const fastllm::Data &weight,
            fastllm::Data &state, fastllm::Data &output,
            uint64_t outputCount, int outputBlocks,
            int stateItems, int stateBlocks,
            int sequence, int channels, int kernel, bool silu) {
        constexpr int threads = 256;
        // Short sequences need more independent channel blocks to fill the GPU.
        // Longer inputs already expose parallelism across time tiles.
        const bool shortSequence = sequence < 64;
        const int tile = shortSequence ? 4 : 8;
        const int tiles = (sequence - 1) / tile + 1;
        if (kernel == 4 && silu && input.cudaData != output.cudaData &&
            uint64_t(input.dims[0]) * tiles <= 65535) {
            const int block = shortSequence ? 32 : threads;
            const dim3 grid((channels - 1) / block + 1, input.dims[0] * tiles);
            const auto *x = static_cast<const InputT *>(input.cudaData);
            const auto *w = static_cast<const float *>(weight.cudaData);
            auto *history = static_cast<float *>(state.cudaData);
            auto *y = static_cast<OutputT *>(output.cudaData);
            if (shortSequence) {
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
                if (sequence <= 16 && FastllmCudaRuntimeArch() >= 90) {
                    cudaLaunchAttribute attr{};
                    attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                    attr.val.programmaticStreamSerializationAllowed = 1;
                    cudaLaunchConfig_t cfg{};
                    cfg.gridDim = grid; cfg.blockDim = dim3(block); cfg.dynamicSmemBytes = 0;
                    cfg.stream = cudaStreamPerThread; cfg.attrs = &attr; cfg.numAttrs = 1;
                    if (cudaLaunchKernelEx(&cfg, CausalDepthwiseConv1DPrefillTileKernel<InputT, OutputT, 4, true>,
                            x, w, history, y, sequence, channels, tiles) == cudaSuccess) return;
                }
#endif
                CausalDepthwiseConv1DPrefillTileKernel<InputT, OutputT, 4, false>
                    <<<grid, block, 0, cudaStreamPerThread>>>(x, w, history, y, sequence, channels, tiles);
            } else {
                if constexpr (std::is_same_v<InputT, half> &&
                              (std::is_same_v<OutputT, half> || std::is_same_v<OutputT, float>)) {
                    const uintptr_t yAlignMask = std::is_same_v<OutputT, float> ? 15u : 7u;
                    if ((channels & 3) == 0 &&
                        (uintptr_t(x) & 7u) == 0u &&
                        (uintptr_t(y) & yAlignMask) == 0u &&
                        (uintptr_t(w) & 15u) == 0u) {
                        constexpr int vecTile = 64;
                        const int vecTiles = (sequence + vecTile - 1) / vecTile;
                        if (uint64_t(input.dims[0]) * vecTiles <= 65535) {
                            const int vecCols = channels >> 2;
                            const dim3 vgrid((vecCols + threads - 1) / threads, input.dims[0] * vecTiles);
                            CausalDepthwiseConv1DPrefillHalfVec4Kernel<vecTile, OutputT>
                                <<<vgrid, threads, 0, cudaStreamPerThread>>>(x, w, history, y, sequence, channels, vecTiles);
                            return;
                        }
                    }
                }
                CausalDepthwiseConv1DPrefillTileKernel<InputT, OutputT, 8>
                    <<<grid, block, 0, cudaStreamPerThread>>>(x, w, history, y, sequence, channels, tiles);
            }
            return;
        }
        CausalDepthwiseConv1DPrefillKernel<InputT, OutputT><<<
            outputBlocks, threads, 0, cudaStreamPerThread>>>(
                (const InputT*)input.cudaData,
                (const float*)weight.cudaData,
                (const float*)state.cudaData, (OutputT*)output.cudaData,
                outputCount, sequence, channels, kernel, silu);
        CausalDepthwiseConv1DPrefillStateKernel<<<
            stateBlocks, threads, 0, cudaStreamPerThread>>>(
                (const InputT*)input.cudaData, (float*)state.cudaData,
                stateItems, sequence, channels, kernel);
    }

    template <typename InputT>
    void Qwen4DispatchCausalDepthwiseConv1DPrefillOutput(
            const fastllm::Data &input, const fastllm::Data &weight,
            fastllm::Data &state, fastllm::Data &output,
            uint64_t outputCount, int outputBlocks,
            int stateItems, int stateBlocks,
            int sequence, int channels, int kernel, bool silu) {
        if (output.dataType == fastllm::DataType::FLOAT32) {
            Qwen4LaunchCausalDepthwiseConv1DPrefill<InputT, float>(
                input, weight, state, output, outputCount, outputBlocks,
                stateItems, stateBlocks, sequence, channels, kernel, silu);
        } else if (output.dataType == fastllm::DataType::FLOAT16) {
            Qwen4LaunchCausalDepthwiseConv1DPrefill<InputT, half>(
                input, weight, state, output, outputCount, outputBlocks,
                stateItems, stateBlocks, sequence, channels, kernel, silu);
        } else {
            Qwen4LaunchCausalDepthwiseConv1DPrefill<
                InputT, __nv_bfloat16>(
                    input, weight, state, output, outputCount,
                    outputBlocks, stateItems, stateBlocks,
                    sequence, channels, kernel, silu);
        }
    }

    __device__ __forceinline__ void Qwen4GdnOutputGateExactDevice(
            const float *input, const float *weight, const half *gate,
            half *output, float eps);

    struct Qwen4LinearReplayPointers {
        const void *convInput;
        const float *convWeight;
        const float *convCheckpoint;
        float *convState;
        float *convolved;
        const void *alpha;
        const void *beta;
        const float *aLog;
        const float *dtBias;
        const float *recurrentCheckpoint;
        float *recurrentState;
        float *coreOutput;
    };

    static_assert(sizeof(Qwen4LinearReplayPointers) == 12 * sizeof(void*),
                  "Qwen4 replay pointer table must not contain padding");

    struct Qwen4GdnDecodePointers {
        const float *qkv;
        const half *alpha, *beta, *gate;
        float *state, *nextState;
        half *output;
    };
    struct Qwen4GdnDecodeBatch {
        // A launch argument tile, not a limit on requests. Fits the 4 KiB
        // parameter space on older CUDA devices without device allocations.
        static constexpr int CAPACITY = (4096 - 256) / sizeof(Qwen4GdnDecodePointers);
        Qwen4GdnDecodePointers requests[CAPACITY];
    };
    struct Qwen4NoGdnDecodeBatch {};
    struct GdnStateRows {
        static constexpr int capacity = 32;
        float *state[capacity];
        int requestStride, gatePitch;
    };

    template <typename T, bool OUT_OF_PLACE_STATE, bool FUSE_OUTPUT = false, bool BATCHED = false,
              bool SEPARATE_STATES = false>
    __global__ __launch_bounds__(128) void Qwen4GatedDeltaRuleDecodeKernel(
            const float *qkv, const T *alpha, const T *beta,
            const float *aLog, const float *dtBias, float *state,
            float *stateOutput, float *output,
            int keyHeads, int valueHeads,
            int sequence, float recurrentEps, float inverseHead,
            bool betaIsProbability = false, const float *normWeight = nullptr, const half *outputGate = nullptr,
            float outputNormEps = 0.0f, bool tiledOutput = false,
            typename std::conditional<BATCHED, Qwen4GdnDecodeBatch, Qwen4NoGdnDecodeBatch>::type requests = {},
            typename std::conditional<SEPARATE_STATES, GdnStateRows, Qwen4NoGdnDecodeBatch>::type states = {}) {
        if constexpr (BATCHED) {
            static_assert(FUSE_OUTPUT && std::is_same<T,half>::value);
            const auto &request = requests.requests[blockIdx.y];
            qkv = request.qkv; alpha = request.alpha; beta = request.beta;
            state = request.state; stateOutput = request.nextState;
            output = reinterpret_cast<float *>(request.output);
            outputGate = request.gate;
        }
        constexpr int KEY_DIM = 128;
        constexpr int VALUE_DIM = 128;
        const int item = blockIdx.x;
        const int batchIndex = item / valueHeads;
        const int valueHead = item - batchIndex * valueHeads;
        const int repeat = valueHeads / keyHeads;
        const int keyHead = valueHead / repeat;
        const int qkvChannels = (2 * keyHeads + valueHeads) * KEY_DIM;
        float *headState;
        if constexpr (SEPARATE_STATES) {
            headState = states.state[batchIndex] + (uint64_t)valueHead * KEY_DIM * VALUE_DIM;
        } else {
            headState = state + (uint64_t)item * KEY_DIM * VALUE_DIM;
        }
        float *headNextState = headState;
        if constexpr (OUT_OF_PLACE_STATE) {
            headNextState = stateOutput +
                (uint64_t)item * KEY_DIM * VALUE_DIM;
        }

        __shared__ __align__(8) float fusedCore[FUSE_OUTPUT ? VALUE_DIM : 1];
        __shared__ float queryNorm[KEY_DIM];
        __shared__ float keyNorm[KEY_DIM];
        __shared__ float normScales[2];
        __shared__ float gateValues[2];

        const int tid = threadIdx.x;
        for (int token = 0; token < sequence; token++) {
            uint64_t row = (uint64_t)batchIndex * sequence + token;
            if constexpr (SEPARATE_STATES) row = (uint64_t)batchIndex * states.requestStride;
            const uint64_t qkvBase = row * qkvChannels;
            const float *queryRaw =
                qkv + qkvBase + keyHead * KEY_DIM;
            const float *keyRaw = qkv + qkvBase +
                (keyHeads + keyHead) * KEY_DIM;
            const float *value = qkv + qkvBase +
                (2 * keyHeads + valueHead) * KEY_DIM;

            if (tid < 32) {
                const float4 queryValue = ((const float4*)queryRaw)[tid];
                const float4 keyValue = ((const float4*)keyRaw)[tid];
                float querySquares = queryValue.x * queryValue.x +
                                     queryValue.y * queryValue.y +
                                     queryValue.z * queryValue.z +
                                     queryValue.w * queryValue.w;
                float keySquares = keyValue.x * keyValue.x +
                                   keyValue.y * keyValue.y +
                                   keyValue.z * keyValue.z +
                                   keyValue.w * keyValue.w;
#pragma unroll
                for (int offset = 16; offset > 0; offset >>= 1) {
                    querySquares += __shfl_down_sync(
                        0xffffffffu, querySquares, offset);
                    keySquares += __shfl_down_sync(
                        0xffffffffu, keySquares, offset);
                }
                if (tid == 0) {
                    normScales[0] = rsqrtf(
                        querySquares / KEY_DIM + recurrentEps);
                    normScales[1] = rsqrtf(
                        keySquares / KEY_DIM + recurrentEps);
                }
            }
            if (tid == 0) {
                uint64_t gateIndex = row * valueHeads + valueHead;
                if constexpr (SEPARATE_STATES) gateIndex = row * states.gatePitch + valueHead;
                const float alphaValue =
                    Qwen4CudaToFloat(alpha[gateIndex]);
                const float biasedAlpha =
                    alphaValue + dtBias[valueHead];
                const float softplus = biasedAlpha > 20.0f
                    ? biasedAlpha : log1p(expf(biasedAlpha));
                const float betaValue =
                    Qwen4CudaToFloat(beta[gateIndex]);
                // Preserve the established single-token expressions exactly.
                gateValues[0] = betaIsProbability ? betaValue : 1.0 / (1.0 + expf(-betaValue));
                gateValues[1] = expf(
                    -expf((double)aLog[valueHead]) * softplus);
            }
            __syncthreads();

            // Preserve the float32 write/read boundary between normalization
            // and the additional query scale used by the decode operation.
            queryNorm[tid] =
                queryRaw[tid] * normScales[0] * inverseHead;
            keyNorm[tid] = keyRaw[tid] * normScales[1] * inverseHead;
            __syncthreads();
            queryNorm[tid] *= inverseHead;
            __syncthreads();

            float memory = 0.0f;
            const float *headPreviousState = headState;
            if constexpr (OUT_OF_PLACE_STATE) {
                if (token > 0) {
                    headPreviousState = headNextState;
                }
            }
#pragma unroll
            for (int keyChannel = 0; keyChannel < KEY_DIM; keyChannel++) {
                const uint64_t stateIndex =
                    (uint64_t)keyChannel * VALUE_DIM + tid;
                const float previous = headPreviousState[stateIndex];
                const float scaled = previous * gateValues[1];
                memory += scaled * keyNorm[keyChannel];
            }
            const float delta =
                (value[tid] - memory) * gateValues[0];
            float core = 0.0f;
#pragma unroll
            for (int keyChannel = 0; keyChannel < KEY_DIM; keyChannel++) {
                const uint64_t stateIndex =
                    (uint64_t)keyChannel * VALUE_DIM + tid;
                // Recompute the rounded float32 decay product instead of
                // writing it to global memory in the first pass and loading
                // it here.  Every thread owns one value column, so the state
                // remains unchanged until this pass without introducing a
                // dependency.  This preserves the established arithmetic
                // while reducing recurrent-state traffic from four to three
                // float words per element.
                const float scaled =
                    headPreviousState[stateIndex] * gateValues[1];
                const float updated = scaled +
                                      keyNorm[keyChannel] * delta;
                headNextState[stateIndex] = updated;
                core += updated * queryNorm[keyChannel];
            }
            if constexpr (FUSE_OUTPUT) {
                // Keep the FP32 core on chip, then apply the same FP16
                // rounding boundaries as the standalone output-gate kernel.
                fusedCore[tid] = core;
                __syncthreads();
                if (tid < 32) {
                    const int outputHead = tiledOutput
                        ? (valueHead % repeat) * keyHeads + keyHead
                        : valueHead;
                    Qwen4GdnOutputGateExactDevice(
                        fusedCore, normWeight,
                        outputGate + (row * valueHeads + valueHead) * VALUE_DIM,
                        (half*)output + (row * valueHeads + outputHead) * VALUE_DIM,
                        outputNormEps);
                }
            } else {
                output[(row * valueHeads + valueHead) * VALUE_DIM + tid] = core;
            }
            __syncthreads();
        }
    }

    #include "strata-gdn.cuh"

    struct Qwen4LinearReplaySequenceBatch {
        static constexpr int MAX_LAYERS = 32;
        Qwen4LinearReplayPointers layers[MAX_LAYERS];
    };
    struct Qwen4NoLinearReplayBatch {};

    // Sequence state tiling. A warp owns 32 adjacent value
    // channels, so each lane retains the generic kernel's strictly increasing
    // K reduction order.  Four independent blocks per value head expose the
    // same 128 lanes to four times as many SMs while caching each state tile
    // across all speculative tokens.
    template <typename T, bool OUT_OF_PLACE_STATE, bool BATCHED_REPLAY = false, bool CAPTURE_UPDATES = false>
    __global__ __launch_bounds__(32)
    void Qwen4GatedDeltaRuleSequenceValueTileKernel(
            const float *qkv, const T *alpha, const T *beta,
            const float *aLog, const float *dtBias, float *state,
            float *stateOutput, float *output,
            int keyHeads, int valueHeads,
            int sequence, float recurrentEps, float inverseHead,
            bool betaIsProbability = false, typename std::conditional<BATCHED_REPLAY,
                Qwen4LinearReplaySequenceBatch, Qwen4NoLinearReplayBatch>::type
                layers = {}, float *updates = nullptr) {
        static_assert(!BATCHED_REPLAY || !OUT_OF_PLACE_STATE);
        if constexpr (BATCHED_REPLAY) {
            const auto &layer = layers.layers[blockIdx.y];
            qkv = layer.convolved;
            alpha = static_cast<const T *>(layer.alpha);
            beta = static_cast<const T *>(layer.beta);
            aLog = layer.aLog;
            dtBias = layer.dtBias;
            state = layer.recurrentState;
            output = layer.coreOutput;
        }
        constexpr int KEY_DIM = 128;
        constexpr int VALUE_DIM = 128;
        constexpr int VALUE_TILE = 32;
        constexpr int TILES = VALUE_DIM / VALUE_TILE;

        const int item = blockIdx.x / TILES;
        const int tile = blockIdx.x - item * TILES;
        const int batchIndex = item / valueHeads;
        const int valueHead = item - batchIndex * valueHeads;
        const int repeat = valueHeads / keyHeads;
        const int keyHead = valueHead / repeat;
        const int qkvChannels = (2 * keyHeads + valueHeads) * KEY_DIM;
        const int lane = threadIdx.x;
        const int valueChannel = tile * VALUE_TILE + lane;
        float *headState = state +
            (uint64_t)item * KEY_DIM * VALUE_DIM;
        float *headNextState = headState;
        if constexpr (OUT_OF_PLACE_STATE) {
            headNextState = stateOutput +
                (uint64_t)item * KEY_DIM * VALUE_DIM;
        }

        __shared__ float stateTile[KEY_DIM * VALUE_TILE];
        __shared__ float queryNorm[KEY_DIM];
        __shared__ float keyNorm[KEY_DIM];
        __shared__ float normScales[2];
        __shared__ float gateValues[2];

#pragma unroll
        for (int keyChannel = 0; keyChannel < KEY_DIM; keyChannel++) {
            const uint64_t stateIndex =
                (uint64_t)keyChannel * VALUE_DIM + valueChannel;
            const float previous = headState[stateIndex];
            stateTile[keyChannel * VALUE_TILE + lane] = previous;
        }
        __syncwarp();

        for (int token = 0; token < sequence; token++) {
            const uint64_t row =
                (uint64_t)batchIndex * sequence + token;
            const uint64_t qkvBase = row * qkvChannels;
            const float *queryRaw =
                qkv + qkvBase + keyHead * KEY_DIM;
            const float *keyRaw = qkv + qkvBase +
                (keyHeads + keyHead) * KEY_DIM;
            const float *value = qkv + qkvBase +
                (2 * keyHeads + valueHead) * KEY_DIM;

            const float4 queryValue =
                reinterpret_cast<const float4 *>(queryRaw)[lane];
            const float4 keyValue =
                reinterpret_cast<const float4 *>(keyRaw)[lane];
            float querySquares = queryValue.x * queryValue.x +
                                 queryValue.y * queryValue.y +
                                 queryValue.z * queryValue.z +
                                 queryValue.w * queryValue.w;
            float keySquares = keyValue.x * keyValue.x +
                               keyValue.y * keyValue.y +
                               keyValue.z * keyValue.z +
                               keyValue.w * keyValue.w;
#pragma unroll
            for (int offset = 16; offset > 0; offset >>= 1) {
                querySquares += __shfl_down_sync(
                    0xffffffffu, querySquares, offset);
                keySquares += __shfl_down_sync(
                    0xffffffffu, keySquares, offset);
            }
            if (lane == 0) {
                normScales[0] = rsqrtf(
                    querySquares / KEY_DIM + recurrentEps);
                normScales[1] = rsqrtf(
                    keySquares / KEY_DIM + recurrentEps);
                const uint64_t gateIndex = row * valueHeads + valueHead;
                const float alphaValue =
                    Qwen4CudaToFloat(alpha[gateIndex]);
                const float biasedAlpha =
                    alphaValue + dtBias[valueHead];
                const float softplus = biasedAlpha > 20.0f
                    ? biasedAlpha : log1p(expf(biasedAlpha));
                const float betaValue =
                    Qwen4CudaToFloat(beta[gateIndex]);
                gateValues[0] = betaIsProbability ? betaValue : 1.0 / (1.0 + expf(-betaValue));
                gateValues[1] = expf(
                    -expf((double)aLog[valueHead]) * softplus);
            }
            __syncwarp();

#pragma unroll
            for (int part = 0; part < 4; part++) {
                const int channel = lane + part * 32;
                queryNorm[channel] =
                    queryRaw[channel] * normScales[0] * inverseHead;
                keyNorm[channel] =
                    keyRaw[channel] * normScales[1] * inverseHead;
            }
            __syncwarp();
#pragma unroll
            for (int part = 0; part < 4; part++) {
                const int channel = lane + part * 32;
                queryNorm[channel] *= inverseHead;
            }
            __syncwarp();

            float memory = 0.0f;
#pragma unroll
            for (int keyChannel = 0; keyChannel < KEY_DIM; keyChannel++) {
                const float scaled =
                    stateTile[keyChannel * VALUE_TILE + lane] *
                    gateValues[1];
                memory += scaled * keyNorm[keyChannel];
            }
            const float delta =
                (value[valueChannel] - memory) * gateValues[0];
            if constexpr (CAPTURE_UPDATES) {
                float *record = updates + (row * valueHeads + valueHead) * (KEY_DIM + VALUE_DIM + 1);
                record[KEY_DIM + valueChannel] = delta;
                if (tile == 0) {
                    for (int channel = lane; channel < KEY_DIM; channel += 32)
                        record[channel] = keyNorm[channel];
                    if (lane == 0) record[KEY_DIM + VALUE_DIM] = gateValues[1];
                }
            }
            float core = 0.0f;
#pragma unroll
            for (int keyChannel = 0; keyChannel < KEY_DIM; keyChannel++) {
                const int stateIndex =
                    keyChannel * VALUE_TILE + lane;
                const float scaled =
                    stateTile[stateIndex] * gateValues[1];
                const float updated = scaled +
                    keyNorm[keyChannel] * delta;
                stateTile[stateIndex] = updated;
                core += updated * queryNorm[keyChannel];
            }
            output[(row * valueHeads + valueHead) * VALUE_DIM +
                   valueChannel] = core;
            __syncwarp();
        }

#pragma unroll
        for (int keyChannel = 0; keyChannel < KEY_DIM; keyChannel++) {
            headNextState[
                (uint64_t)keyChannel * VALUE_DIM + valueChannel] =
                stateTile[keyChannel * VALUE_TILE + lane];
        }
    }

    // Register-resident multi-warp GDN sequence recurrence (SM80+ general path).
    // Grid: batch * valueHeads * (VALUE_DIM / VTILE) CTAs; Block: dim3(VTILE, KGROUPS) = 128 threads.
    // Keeps each (key, value) state tile in per-thread registers across all sequence tokens,
    // eliminating the 16KB shared-memory state tile and exposing 8x more warps per head.
    template <typename T, bool OUT_OF_PLACE_STATE, bool CAPTURE_UPDATES = false,
              int VTILE = 16, int KGROUPS = 8, bool PDL = false>
    __global__ __launch_bounds__(VTILE * KGROUPS)
    void Qwen4GatedDeltaRuleSequenceRegKernel(
            const float * __restrict__ qkv, const T * __restrict__ alpha, const T * __restrict__ beta,
            const float * __restrict__ aLog, const float * __restrict__ dtBias,
            float * __restrict__ state, float * __restrict__ stateOutput, float * __restrict__ output,
            int keyHeads, int valueHeads, int sequence, float recurrentEps, float inverseHead,
            bool betaIsProbability = false, float * __restrict__ updates = nullptr) {
        constexpr int KEY_DIM = 128;
        constexpr int VALUE_DIM = 128;
        constexpr int KPER = KEY_DIM / KGROUPS;
        constexpr int TILES = VALUE_DIM / VTILE;
        static_assert(VTILE * KGROUPS == 128, "RegKernel requires 128 threads per CTA");

        const int item = blockIdx.x / TILES;
        const int tile = blockIdx.x - item * TILES;
        const int batchIndex = item / valueHeads;
        const int valueHead = item - batchIndex * valueHeads;
        const int repeat = valueHeads / keyHeads;
        const int keyHead = valueHead / repeat;
        const int qkvChannels = (2 * keyHeads + valueHeads) * KEY_DIM;
        const int tx = threadIdx.x;
        const int ty = threadIdx.y;
        const int tid = ty * VTILE + tx;
        const int lane = tid & 31;
        const int warp = tid >> 5;
        const int valueChannel = tile * VTILE + tx;
        const int kBase = ty * KPER;

        float *headState = state + (uint64_t)item * KEY_DIM * VALUE_DIM;
        float *headNextState = headState;
        if constexpr (OUT_OF_PLACE_STATE) {
            headNextState = stateOutput + (uint64_t)item * KEY_DIM * VALUE_DIM;
        }

        float s[KPER];
#pragma unroll
        for (int r = 0; r < KPER; ++r) {
            s[r] = headState[(uint64_t)(kBase + r) * VALUE_DIM + valueChannel];
        }
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) cudaGridDependencySynchronize();
#endif

        __shared__ float queryNorm[KEY_DIM];
        __shared__ float keyNorm[KEY_DIM];
        __shared__ float warpQ[4];
        __shared__ float warpK[4];
        __shared__ float gateValues[2];
        __shared__ float red1[KGROUPS][VTILE];
        __shared__ float red2[KGROUPS][VTILE];

        const float aLogNegExp = -expf((double)aLog[valueHead]);
        const float dtBiasVal = dtBias[valueHead];

        for (int token = 0; token < sequence; ++token) {
            const uint64_t row = (uint64_t)batchIndex * sequence + token;
            const uint64_t qkvBase = row * qkvChannels;
            const float *queryRaw = qkv + qkvBase + keyHead * KEY_DIM;
            const float *keyRaw = qkv + qkvBase + (keyHeads + keyHead) * KEY_DIM;
            const float *value = qkv + qkvBase + (2 * keyHeads + valueHead) * KEY_DIM;

            const float qr = queryRaw[tid];
            const float kr = keyRaw[tid];
            float qs = qr * qr;
            float ks = kr * kr;
#pragma unroll
            for (int offset = 16; offset > 0; offset >>= 1) {
                qs += __shfl_down_sync(0xffffffffu, qs, offset);
                ks += __shfl_down_sync(0xffffffffu, ks, offset);
            }
            if (lane == 0) {
                warpQ[warp] = qs;
                warpK[warp] = ks;
            }
            if (tid == 0) {
                const uint64_t gateIndex = row * valueHeads + valueHead;
                const float biasedAlpha = Qwen4CudaToFloat(alpha[gateIndex]) + dtBiasVal;
                const float softplus = biasedAlpha > 20.0f ? biasedAlpha : log1p(expf(biasedAlpha));
                const float betaValue = Qwen4CudaToFloat(beta[gateIndex]);
                gateValues[0] = betaIsProbability ? betaValue : 1.0 / (1.0 + expf(-betaValue));
                gateValues[1] = expf(aLogNegExp * softplus);
            }
            __syncthreads();

            const float qScale = rsqrtf((warpQ[0] + warpQ[1] + warpQ[2] + warpQ[3]) / KEY_DIM + recurrentEps);
            const float kScale = rsqrtf((warpK[0] + warpK[1] + warpK[2] + warpK[3]) / KEY_DIM + recurrentEps);
            const float qn = (qr * qScale * inverseHead) * inverseHead;
            const float kn = kr * kScale * inverseHead;
            queryNorm[tid] = qn;
            keyNorm[tid] = kn;
            __syncthreads();

            const float bVal = gateValues[0];
            const float gVal = gateValues[1];
            float partMem = 0.0f;
#pragma unroll
            for (int r = 0; r < KPER; ++r) {
                s[r] *= gVal;
                partMem += s[r] * keyNorm[kBase + r];
            }
            red1[ty][tx] = partMem;
            __syncthreads();

            float memory = 0.0f;
#pragma unroll
            for (int g = 0; g < KGROUPS; ++g) {
                memory += red1[g][tx];
            }
            const float delta = (value[valueChannel] - memory) * bVal;

            if constexpr (CAPTURE_UPDATES) {
                float *record = updates + (row * valueHeads + valueHead) * (KEY_DIM + VALUE_DIM + 1);
                if (ty == 0) record[KEY_DIM + valueChannel] = delta;
                if (tile == 0) {
                    record[tid] = kn;
                    if (tid == 0) record[KEY_DIM + VALUE_DIM] = gVal;
                }
            }

            float partCore = 0.0f;
#pragma unroll
            for (int r = 0; r < KPER; ++r) {
                s[r] += keyNorm[kBase + r] * delta;
                partCore += s[r] * queryNorm[kBase + r];
            }
            red2[ty][tx] = partCore;
            __syncthreads();
            if (ty == 0) {
                float core = 0.0f;
#pragma unroll
                for (int g = 0; g < KGROUPS; ++g) {
                    core += red2[g][tx];
                }
                output[(row * valueHeads + valueHead) * VALUE_DIM + valueChannel] = core;
            }
        }

#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        cudaTriggerProgrammaticLaunchCompletion();
#endif
#pragma unroll
        for (int r = 0; r < KPER; ++r) {
            headNextState[(uint64_t)(kBase + r) * VALUE_DIM + valueChannel] = s[r];
        }
    }

    __device__ __forceinline__ half2 Qwen4GdnRoundedPair(const half *input) {
        return *reinterpret_cast<const half2 *>(input);
    }
    __device__ __forceinline__ half2 Qwen4GdnRoundedPair(const float *input) {
        const float2 raw = *reinterpret_cast<const float2 *>(input);
        return __halves2half2(__float2half_rz(raw.x), __float2half_rz(raw.y));
    }

    // The verifier starts from FP32, chunk prefill from FP16. Both use the
    // reduction order and intermediate half rounding of the separate operations.
    template <typename T>
    __device__ __forceinline__ void Qwen4GdnNormGate(
            const T *input, const float *weight, const half *gate, half *output, float eps) {
        constexpr int CHANNELS = 128;
        const int lane = threadIdx.x & 31;
        const half2 rounded0 = Qwen4GdnRoundedPair(input + lane * 2);
        const half2 rounded1 = Qwen4GdnRoundedPair(input + (lane + 32) * 2);
        const float2 value0 = __half22float2(rounded0);
        const float2 value1 = __half22float2(rounded1);
        float sum0 = value0.x * value0.x + value0.y * value0.y;
        float sum1 = value1.x * value1.x + value1.y * value1.y;
#pragma unroll
        for (int offset = 16; offset > 0; offset >>= 1) {
            sum0 += __shfl_down_sync(0xffffffffu, sum0, offset);
            sum1 += __shfl_down_sync(0xffffffffu, sum1, offset);
        }
        float scale = 0.0f;
        if (lane == 0) {
            scale = rsqrtf((sum0 + sum1) / CHANNELS + eps);
        }
        scale = __shfl_sync(0xffffffffu, scale, 0);

        const half2 gate0 = reinterpret_cast<const half2 *>(gate)[lane];
        const half2 gate1 =
            reinterpret_cast<const half2 *>(gate)[lane + 32];
        half2 *output2 = reinterpret_cast<half2 *>(output);
        const float2 values[2] = {value0, value1};
        const half2 gates[2] = {gate0, gate1};
#pragma unroll
        for (int part = 0; part < 2; part++) {
            const int index = lane + part * 32;
            const half rms0 = __float2half_rn(
                values[part].x * scale * __ldg(weight + index * 2));
            const half rms1 = __float2half_rn(
                values[part].y * scale * __ldg(weight + index * 2 + 1));
            const half gateInput0 = __low2half(gates[part]);
            const half gateInput1 = __high2half(gates[part]);
#ifdef CUDA_NO_TENSOR_CORE
            const half sigmoid0 = __float2half_rn(
                1.0f / (1.0f + expf(-__half2float(gateInput0))));
            const half sigmoid1 = __float2half_rn(
                1.0f / (1.0f + expf(-__half2float(gateInput1))));
            const half result0 = __float2half_rn(
                __half2float(sigmoid0) * __half2float(rms0));
            const half result1 = __float2half_rn(
                __half2float(sigmoid1) * __half2float(rms1));
#else
            const half one = __float2half_rn(1.0f);
            const half sigmoid0 = __hdiv(
                one, __hadd(one, hexp(-gateInput0)));
            const half sigmoid1 = __hdiv(
                one, __hadd(one, hexp(-gateInput1)));
            const half result0 = __hmul(rms0, sigmoid0);
            const half result1 = __hmul(rms1, sigmoid1);
#endif
            output2[index] = __halves2half2(result0, result1);
        }
    }

    __device__ __forceinline__ void Qwen4GdnOutputGateExactDevice(
            const float *input, const float *weight, const half *gate, half *output, float eps) {
        Qwen4GdnNormGate(input, weight, gate, output, eps);
    }

    __global__ void Qwen4GdnChunkOutputGate(const half *core, const half *gate, const float *weight,
            half *output, int sequence, int padded, int heads, int totalRows, float eps) {
        const int row = blockIdx.x * 4 + threadIdx.x / 32;
        if (row >= totalRows) return;
        const int head = row % heads, token = (row / heads) % sequence;
        const size_t source = (size_t(row / heads / sequence) * heads + head) * padded + token;
        const size_t dest = size_t(row) * 128;
        Qwen4GdnNormGate(core + source * 128, weight, gate + dest, output + dest, eps);
    }

    template <bool PDL = false>
    __global__ __launch_bounds__(32) void Qwen4GdnOutputGateExactKernel(
            const float *input, const float *weight, const half *gate,
            half *output, float eps) {
        const uint64_t offset = (uint64_t)blockIdx.x * 128;
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) cudaGridDependencySynchronize();
#endif
        Qwen4GdnOutputGateExactDevice(input + offset, weight, gate + offset,
                                    output + offset, eps);
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 900 && CUDART_VERSION >= 12000
        if constexpr (PDL) cudaTriggerProgrammaticLaunchCompletion();
#endif
    }

    template <typename InT>
    __global__ __launch_bounds__(128) void Qwen4GdnOutputGateExact4WKernel(
            const InT * __restrict__ input, const float * __restrict__ weight,
            const half * __restrict__ gate, half * __restrict__ output,
            int totalRows, float eps) {
        const int row = blockIdx.x * 4 + (threadIdx.x >> 5);
        if (row >= totalRows) return;
        const int lane = threadIdx.x & 31;
        const uint64_t offset = (uint64_t)row * 128;
        const InT *inRow = input + offset;
        const half *gateRow = gate + offset;
        half *outRow = output + offset;

        half2 r0, r1;
        if constexpr (std::is_same_v<InT, half>) {
            const uint2 raw = *reinterpret_cast<const uint2 *>(inRow + lane * 4);
            r0 = *reinterpret_cast<const half2 *>(&raw.x);
            r1 = *reinterpret_cast<const half2 *>(&raw.y);
        } else {
            const float4 f = *reinterpret_cast<const float4 *>(inRow + lane * 4);
            r0 = __floats2half2_rn(f.x, f.y);
            r1 = __floats2half2_rn(f.z, f.w);
        }
        const float2 v0 = __half22float2(r0);
        const float2 v1 = __half22float2(r1);
        float sum = v0.x * v0.x + v0.y * v0.y + v1.x * v1.x + v1.y * v1.y;
#pragma unroll
        for (int s = 16; s > 0; s >>= 1) sum += __shfl_xor_sync(0xffffffffu, sum, s);
        const float scale = rsqrtf(sum * (1.0f / 128.0f) + eps);

        const float4 w = __ldg(reinterpret_cast<const float4 *>(weight) + lane);
        const uint2 graw = *reinterpret_cast<const uint2 *>(gateRow + lane * 4);
        const float2 g0 = __half22float2(*reinterpret_cast<const half2 *>(&graw.x));
        const float2 g1 = __half22float2(*reinterpret_cast<const half2 *>(&graw.y));
        const float sig0 = 1.0f / (1.0f + __expf(-g0.x));
        const float sig1 = 1.0f / (1.0f + __expf(-g0.y));
        const float sig2 = 1.0f / (1.0f + __expf(-g1.x));
        const float sig3 = 1.0f / (1.0f + __expf(-g1.y));
        const half2 o0 = __floats2half2_rn(v0.x * scale * w.x * sig0, v0.y * scale * w.y * sig1);
        const half2 o1 = __floats2half2_rn(v1.x * scale * w.z * sig2, v1.y * scale * w.w * sig3);
        *reinterpret_cast<uint2 *>(outRow + lane * 4) = make_uint2(
            *reinterpret_cast<const uint32_t *>(&o0), *reinterpret_cast<const uint32_t *>(&o1));
    }

    __global__ void Qwen4LinearReplayRestoreKernel(
            const Qwen4LinearReplayPointers *layers,
            uint64_t totalVectors, int vectorsPerLayer,
            int convVectors) {
        for (uint64_t item =
                 (uint64_t)blockIdx.x * blockDim.x + threadIdx.x;
             item < totalVectors;
             item += (uint64_t)blockDim.x * gridDim.x) {
            const int layer = item / vectorsPerLayer;
            const int local = item - (uint64_t)layer * vectorsPerLayer;
            const Qwen4LinearReplayPointers &pointers = layers[layer];
            if (local < convVectors) {
                ((float4*)pointers.convState)[local] =
                    ((const float4*)pointers.convCheckpoint)[local];
            } else {
                const int recurrentLocal = local - convVectors;
                ((float4*)pointers.recurrentState)[recurrentLocal] =
                    ((const float4*)pointers.recurrentCheckpoint)[
                        recurrentLocal];
            }
        }
    }

    template <typename T>
    __global__ void Qwen4LinearReplayConvOutputKernel(
            const Qwen4LinearReplayPointers *layers,
            uint64_t total, int sequence, int channels,
            int kernel, bool silu) {
        for (uint64_t item =
                 (uint64_t)blockIdx.x * blockDim.x + threadIdx.x;
             item < total;
             item += (uint64_t)blockDim.x * gridDim.x) {
            const uint64_t layerStride =
                (uint64_t)sequence * channels;
            const int layer = item / layerStride;
            const uint64_t local = item - (uint64_t)layer * layerStride;
            const int token = local / channels;
            const int channel = local - (uint64_t)token * channels;
            const Qwen4LinearReplayPointers &pointers = layers[layer];
            const T *input = (const T*)pointers.convInput;
            const float *weightRow = pointers.convWeight +
                (uint64_t)channel * kernel;
            const float *stateRow = pointers.convState +
                (uint64_t)channel * kernel;
            float value = 0.0f;
            for (int tap = 0; tap < kernel; tap++) {
                const int sourceToken = token - kernel + 1 + tap;
                const float sample = sourceToken >= 0
                    ? Qwen4CudaToFloat(input[
                          (uint64_t)sourceToken * channels + channel])
                    : stateRow[kernel + sourceToken];
                value += sample * weightRow[tap];
            }
            if (silu) {
                value = value / (1.0 + expf(-value));
            }
            pointers.convolved[local] = value;
        }
    }

    template <typename T>
    __global__ void Qwen4LinearReplayConvStateKernel(
            const Qwen4LinearReplayPointers *layers,
            int total, int sequence, int channels, int kernel) {
        const int item = blockIdx.x * blockDim.x + threadIdx.x;
        if (item >= total) {
            return;
        }
        const int layer = item / channels;
        const int channel = item - layer * channels;
        const Qwen4LinearReplayPointers &pointers = layers[layer];
        const T *input = (const T*)pointers.convInput;
        float *stateRow = pointers.convState +
            (uint64_t)channel * kernel;
        if (sequence >= kernel) {
            for (int slot = 0; slot < kernel; slot++) {
                stateRow[slot] = Qwen4CudaToFloat(input[
                    ((uint64_t)sequence - kernel + slot) * channels +
                        channel]);
            }
        } else {
            for (int slot = 0; slot < kernel - sequence; slot++) {
                stateRow[slot] = stateRow[slot + sequence];
            }
            for (int token = 0; token < sequence; token++) {
                stateRow[kernel - sequence + token] =
                    Qwen4CudaToFloat(input[
                        (uint64_t)token * channels + channel]);
            }
        }
    }

    template <typename T>
    __global__ __launch_bounds__(128)
    void Qwen4LinearReplayGatedDeltaStateKernel(
            const Qwen4LinearReplayPointers *layers,
            int valueHeads, int keyHeads, int sequence,
            float recurrentEps, float inverseHead) {
        constexpr int KEY_DIM = 128;
        constexpr int VALUE_DIM = 128;
        const int item = blockIdx.x;
        const int layer = item / valueHeads;
        const int valueHead = item - layer * valueHeads;
        const int repeat = valueHeads / keyHeads;
        const int keyHead = valueHead / repeat;
        const int qkvChannels =
            (2 * keyHeads + valueHeads) * KEY_DIM;
        const Qwen4LinearReplayPointers &pointers = layers[layer];
        const float *qkv = pointers.convolved;
        const T *alpha = (const T*)pointers.alpha;
        const T *beta = (const T*)pointers.beta;
        float *headState = pointers.recurrentState +
            (uint64_t)valueHead * KEY_DIM * VALUE_DIM;
        float *output = pointers.coreOutput;

        __shared__ float queryNorm[KEY_DIM];
        __shared__ float keyNorm[KEY_DIM];
        __shared__ float normScales[2];
        __shared__ float gateValues[2];
        const int tid = threadIdx.x;

        for (int token = 0; token < sequence; token++) {
            const uint64_t qkvBase = (uint64_t)token * qkvChannels;
            const float *queryRaw = qkv + qkvBase +
                keyHead * KEY_DIM;
            const float *keyRaw = qkv + qkvBase +
                (keyHeads + keyHead) * KEY_DIM;
            const float *value = qkv + qkvBase +
                (2 * keyHeads + valueHead) * KEY_DIM;
            if (tid < 32) {
                const float4 queryValue = ((const float4*)queryRaw)[tid];
                const float4 keyValue = ((const float4*)keyRaw)[tid];
                float querySquares = queryValue.x * queryValue.x +
                                     queryValue.y * queryValue.y +
                                     queryValue.z * queryValue.z +
                                     queryValue.w * queryValue.w;
                float keySquares = keyValue.x * keyValue.x +
                                   keyValue.y * keyValue.y +
                                   keyValue.z * keyValue.z +
                                   keyValue.w * keyValue.w;
#pragma unroll
                for (int offset = 16; offset > 0; offset >>= 1) {
                    querySquares += __shfl_down_sync(
                        0xffffffffu, querySquares, offset);
                    keySquares += __shfl_down_sync(
                        0xffffffffu, keySquares, offset);
                }
                if (tid == 0) {
                    normScales[0] = rsqrtf(
                        querySquares / KEY_DIM + recurrentEps);
                    normScales[1] = rsqrtf(
                        keySquares / KEY_DIM + recurrentEps);
                }
            }
            if (tid == 0) {
                const uint64_t gateIndex =
                    (uint64_t)token * valueHeads + valueHead;
                const float alphaValue =
                    Qwen4CudaToFloat(alpha[gateIndex]);
                const float biasedAlpha =
                    alphaValue + pointers.dtBias[valueHead];
                const float softplus = biasedAlpha > 20.0f
                    ? biasedAlpha : log1p(expf(biasedAlpha));
                const float betaValue =
                    Qwen4CudaToFloat(beta[gateIndex]);
                gateValues[0] = 1.0 / (1.0 + expf(-betaValue));
                gateValues[1] = expf(
                    -expf((double)pointers.aLog[valueHead]) * softplus);
            }
            __syncthreads();

            queryNorm[tid] =
                queryRaw[tid] * normScales[0] * inverseHead;
            keyNorm[tid] =
                keyRaw[tid] * normScales[1] * inverseHead;
            __syncthreads();
            queryNorm[tid] *= inverseHead;
            __syncthreads();

            float memory = 0.0f;
#pragma unroll
            for (int keyChannel = 0;
                 keyChannel < KEY_DIM; keyChannel++) {
                const uint64_t stateIndex =
                    (uint64_t)keyChannel * VALUE_DIM + tid;
                const float scaled =
                    headState[stateIndex] * gateValues[1];
                memory += scaled * keyNorm[keyChannel];
            }
            const float delta =
                (value[tid] - memory) * gateValues[0];
            float core = 0.0f;
#pragma unroll
            for (int keyChannel = 0;
                 keyChannel < KEY_DIM; keyChannel++) {
                const uint64_t stateIndex =
                    (uint64_t)keyChannel * VALUE_DIM + tid;
                const float scaled =
                    headState[stateIndex] * gateValues[1];
                const float updated = scaled +
                    keyNorm[keyChannel] * delta;
                headState[stateIndex] = updated;
                core += updated * queryNorm[keyChannel];
            }
            output[((uint64_t)token * valueHeads + valueHead) *
                       VALUE_DIM + tid] = core;
            __syncthreads();
        }
    }

    struct Qwen4IndexPages {
        const int *table = nullptr;
        int rowsPerPage = 0;
        int dtypeMode = 0; // 0 = FP32, 1 = FP16, 2 = INT8 planar-per-page (rowsPerPage*128B int8 + rowsPerPage*4B float scale)

        __device__ __forceinline__ int Row(int logical) const {
            if (!table) return logical;
            if (rowsPerPage == 32) return (table[logical >> 5] << 5) | (logical & 31);
            return table[logical / rowsPerPage] * rowsPerPage + logical % rowsPerPage;
        }
        __device__ __forceinline__ uint64_t Int8RowByteOff(uint64_t pRow) const {
            const uint64_t pg = (rowsPerPage == 32) ? (pRow >> 5) : (pRow / uint64_t(rowsPerPage));
            const uint64_t inPg = (rowsPerPage == 32) ? (pRow & 31ULL) : (pRow - pg * uint64_t(rowsPerPage));
            return pg * (uint64_t(rowsPerPage) * 132ULL) + inPg * 128ULL;
        }
        __device__ __forceinline__ uint64_t Int8ScaleByteOff(uint64_t pRow) const {
            const uint64_t pg = (rowsPerPage == 32) ? (pRow >> 5) : (pRow / uint64_t(rowsPerPage));
            const uint64_t inPg = (rowsPerPage == 32) ? (pRow & 31ULL) : (pRow - pg * uint64_t(rowsPerPage));
            return pg * (uint64_t(rowsPerPage) * 132ULL) + uint64_t(rowsPerPage) * 128ULL + inPg * 4ULL;
        }
        __device__ __forceinline__ float Load(const float *base, uint64_t idx) const {
            if (dtypeMode == 2) {
                const uint64_t pRow = idx >> 7;
                const int col = int(idx & 127u);
                const int8_t *baseBytes = reinterpret_cast<const int8_t *>(base);
                const float sc = __ldg(reinterpret_cast<const float *>(baseBytes + Int8ScaleByteOff(pRow)));
                return float(__ldg(baseBytes + Int8RowByteOff(pRow) + col)) * sc;
            }
            return dtypeMode == 1 ? __half2float(reinterpret_cast<const half *>(base)[idx]) : base[idx];
        }
        __device__ __forceinline__ float4 Load4(const float *base, uint64_t rowBase, int vec4Idx) const {
            if (dtypeMode == 2) {
                const uint64_t pRow = rowBase >> 7;
                const int colBase = int(rowBase & 127u) + (vec4Idx << 2);
                const int8_t *baseBytes = reinterpret_cast<const int8_t *>(base);
                const float sc = __ldg(reinterpret_cast<const float *>(baseBytes + Int8ScaleByteOff(pRow)));
                const uint32_t packed = __ldg(reinterpret_cast<const uint32_t *>(baseBytes + Int8RowByteOff(pRow) + colBase));
                const int8_t b0 = static_cast<int8_t>(packed & 0xFFu);
                const int8_t b1 = static_cast<int8_t>((packed >> 8) & 0xFFu);
                const int8_t b2 = static_cast<int8_t>((packed >> 16) & 0xFFu);
                const int8_t b3 = static_cast<int8_t>((packed >> 24) & 0xFFu);
                return make_float4(float(b0) * sc, float(b1) * sc, float(b2) * sc, float(b3) * sc);
            }
            if (dtypeMode == 1) {
                const uint2 u = __ldg(reinterpret_cast<const uint2 *>(
                    reinterpret_cast<const half *>(base) + rowBase) + vec4Idx);
                const half2 h0 = *reinterpret_cast<const half2 *>(&u.x);
                const half2 h1 = *reinterpret_cast<const half2 *>(&u.y);
                const float2 f0 = __half22float2(h0);
                const float2 f1 = __half22float2(h1);
                return make_float4(f0.x, f0.y, f1.x, f1.y);
            }
            return __ldg(reinterpret_cast<const float4 *>(base + rowBase) + vec4Idx);
        }
        __device__ __forceinline__ uint2 LoadHalf4(const float *base, uint64_t elemIdx) const {
            if (dtypeMode == 2) {
                const float4 fv = Load4(base, elemIdx, 0);
                const half2 h0 = __floats2half2_rn(fv.x, fv.y);
                const half2 h1 = __floats2half2_rn(fv.z, fv.w);
                return make_uint2(*reinterpret_cast<const uint32_t *>(&h0),
                                  *reinterpret_cast<const uint32_t *>(&h1));
            }
            if (dtypeMode == 1) {
                return __ldg(reinterpret_cast<const uint2 *>(reinterpret_cast<const half *>(base) + elemIdx));
            }
            const float4 fv = __ldg(reinterpret_cast<const float4 *>(base + elemIdx));
            const half2 h0 = __floats2half2_rn(fv.x, fv.y);
            const half2 h1 = __floats2half2_rn(fv.z, fv.w);
            return make_uint2(*reinterpret_cast<const uint32_t *>(&h0),
                              *reinterpret_cast<const uint32_t *>(&h1));
        }
        __device__ __forceinline__ uint4 LoadHalf8(const float *base, uint64_t elemIdx) const {
            if (dtypeMode == 1) {
                return __ldg(reinterpret_cast<const uint4 *>(reinterpret_cast<const half *>(base) + elemIdx));
            }
            const uint2 lo = LoadHalf4(base, elemIdx);
            const uint2 hi = LoadHalf4(base, elemIdx + 4);
            return make_uint4(lo.x, lo.y, hi.x, hi.y);
        }
        __device__ __forceinline__ void Store(float *base, uint64_t idx, float v) const {
            if (dtypeMode == 1) reinterpret_cast<half *>(base)[idx] = __float2half_rn(v);
            else base[idx] = v;
        }
        template <int Threads>
        __device__ __forceinline__ void StoreRow128(float *base, int physRow, const float *sVals,
                                                    float *sWarpMax, int tid) const {
            if (dtypeMode == 2) {
                float localMax = 0.0f;
#pragma unroll
                for (int d = tid; d < 128; d += Threads) {
                    localMax = fmaxf(localMax, fabsf(sVals[d]));
                }
#pragma unroll
                for (int off = 16; off > 0; off >>= 1) {
                    localMax = fmaxf(localMax, __shfl_xor_sync(0xffffffffu, localMax, off));
                }
                if ((tid & 31) == 0) sWarpMax[tid >> 5] = localMax;
                __syncthreads();
                float absMax = sWarpMax[0];
#pragma unroll
                for (int w = 1; w < (Threads >> 5); ++w) {
                    absMax = fmaxf(absMax, sWarpMax[w]);
                }
                const float scale = (absMax > 1e-8f) ? (absMax * (1.0f / 127.0f)) : 0.0f;
                const float invScale = (absMax > 1e-8f) ? (127.0f / absMax) : 0.0f;
                int8_t *baseBytes = reinterpret_cast<int8_t *>(base);
                int8_t *dstRow = baseBytes + Int8RowByteOff(uint64_t(physRow));
#pragma unroll
                for (int d = tid; d < 128; d += Threads) {
                    const int q = __float2int_rn(fmaxf(-127.0f, fminf(127.0f, sVals[d] * invScale)));
                    dstRow[d] = static_cast<int8_t>(q);
                }
                if (tid == 0) *reinterpret_cast<float *>(baseBytes + Int8ScaleByteOff(uint64_t(physRow))) = scale;
            } else {
                const uint64_t dstBase = uint64_t(physRow) * 128ULL;
#pragma unroll
                for (int d = tid; d < 128; d += Threads) {
                    Store(base, dstBase + d, sVals[d]);
                }
            }
        }
    };

    static bool Qwen4HasIndexPages(const fastllm::Data &index) {
        return index.isFake && !index.isPagedKVCache && index.pagedKVCacheData && index.pagedKVCacheData->auxiliaryPages;
    }

    static bool Qwen4ValidIndexDataType(const fastllm::Data &index) {
        return index.dataType == fastllm::DataType::FLOAT32 ||
               (Qwen4HasIndexPages(index) &&
                (index.dataType == fastllm::DataType::FLOAT16 || index.dataType == fastllm::DataType::INT8));
    }

    static Qwen4IndexPages Qwen4IndexMapping(const fastllm::Data &index) {
        if (!Qwen4HasIndexPages(index)) return {};
        const auto dt = index.pagedKVCacheData->auxiliaryPages->dataType;
        const int mode = (dt == fastllm::DataType::INT8) ? 2 : (dt == fastllm::DataType::FLOAT16 ? 1 : 0);
        return {(const int*)index.cudaData, index.pageLen, mode};
    }

    static float *Qwen4IndexPayload(const fastllm::Data &index) {
        return static_cast<float*>(Qwen4HasIndexPages(index)
            ? index.pagedKVCacheData->auxiliaryPages->cudaData : index.cudaData);
    }

    template <typename T>
    __global__ void Qwen4QSAScoreKernel(
            const T *query, const float *compressedKeys, Qwen4IndexPages pages, float *scores,
            int rows, int blocks, int heads, int headDim,
            float inverseSqrt, int queryStart, int compressRatio,
            const int32_t *decodeMeta) {
        const int lane = threadIdx.x & 31;
        const int warpInBlock = threadIdx.x >> 5;
        const int warpsPerBlock = blockDim.x >> 5;
        const uint64_t total = (uint64_t)rows * blocks;
        const int dynamicQueryStart =
            queryStart == -2 && decodeMeta != nullptr
                ? decodeMeta[0] : queryStart;
        const int actualBlocks = decodeMeta == nullptr
            ? blocks : (decodeMeta[0] + 1) / compressRatio;
        for (uint64_t item =
                 (uint64_t)blockIdx.x * warpsPerBlock + warpInBlock;
             item < total;
             item += (uint64_t)warpsPerBlock * gridDim.x) {
            const int row = item / blocks;
            const int block = item - (uint64_t)row * blocks;
            const int rowBlocks = dynamicQueryStart >= 0
                ? (dynamicQueryStart + row + 1) / compressRatio
                : actualBlocks;
            if (block >= rowBlocks) {
                continue;
            }
            const uint64_t blockBase = (uint64_t)pages.Row(block) * headDim;
            float dot = 0.0f;
            if (lane < heads) {
                const T *headQuery = query +
                    ((uint64_t)row * heads + lane) * headDim;
                // One lane owns one indexer head and retains the reference's
                // serial column accumulation order. The warp only parallelizes
                // independent heads, so score values and TopK ties stay stable.
                for (int column = 0; column < headDim; column++) {
                    dot += Qwen4CudaToFloat(headQuery[column]) *
                           pages.Load(compressedKeys, blockBase + column);
                }
            }
            float score = 0.0f;
            for (int head = 0; head < heads; head++) {
                score += fmaxf(__shfl_sync(0xffffffffu, dot, head), 0.0f);
            }
            if (lane == 0) {
                scores[item] = score * inverseSqrt;
            }
        }
    }

    template <typename T>
    __global__ void Qwen4QSAScoreSerialKernel(
            const T *query, const float *compressedKeys, Qwen4IndexPages pages, float *scores,
            int rows, int blocks, int heads, int headDim,
            float inverseSqrt, int queryStart, int compressRatio,
            const int32_t *decodeMeta) {
        const uint64_t total = (uint64_t)rows * blocks;
        const int dynamicQueryStart =
            queryStart == -2 && decodeMeta != nullptr
                ? decodeMeta[0] : queryStart;
        const int actualBlocks = decodeMeta == nullptr
            ? blocks : (decodeMeta[0] + 1) / compressRatio;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int row = item / blocks;
            const int block = item - (uint64_t)row * blocks;
            const int rowBlocks = dynamicQueryStart >= 0
                ? (dynamicQueryStart + row + 1) / compressRatio
                : actualBlocks;
            if (block >= rowBlocks) {
                continue;
            }
            const uint64_t blockBase = (uint64_t)pages.Row(block) * headDim;
            float score = 0.0f;
            for (int head = 0; head < heads; head++) {
                const T *headQuery = query +
                    ((uint64_t)row * heads + head) * headDim;
                float dot = 0.0f;
                // Match the reference and warp kernel's per-head serial
                // accumulation order exactly. A thread owns the independent
                // score item, avoiding a mostly idle warp when heads is four.
                for (int column = 0; column < headDim; column++) {
                    dot += Qwen4CudaToFloat(headQuery[column]) *
                           pages.Load(compressedKeys, blockBase + column);
                }
                score += fmaxf(dot, 0.0f);
            }
            scores[item] = score * inverseSqrt;
        }
    }

    template <typename T>
    __global__ void Qwen4QSAScoreFourHeadKernel(
            const T *query, const float *compressedKeys, Qwen4IndexPages pages, float *scores,
            int rows, int blocks, int heads, int headDim,
            float inverseSqrt, int queryStart, int compressRatio,
            const int32_t *decodeMeta) {
        constexpr int lanesPerItem = 4;
        const int lane = threadIdx.x & (lanesPerItem - 1);
        const int itemInBlock = threadIdx.x / lanesPerItem;
        const int itemsPerBlock = blockDim.x / lanesPerItem;
        const uint64_t total = (uint64_t)rows * blocks;
        const int dynamicQueryStart =
            queryStart == -2 && decodeMeta != nullptr
                ? decodeMeta[0] : queryStart;
        const int actualBlocks = decodeMeta == nullptr
            ? blocks : (decodeMeta[0] + 1) / compressRatio;
        for (uint64_t item =
                 (uint64_t)blockIdx.x * itemsPerBlock + itemInBlock;
             item < total;
             item += (uint64_t)itemsPerBlock * gridDim.x) {
            const int row = item / blocks;
            const int block = item - (uint64_t)row * blocks;
            const int rowBlocks = dynamicQueryStart >= 0
                ? (dynamicQueryStart + row + 1) / compressRatio
                : actualBlocks;
            if (block >= rowBlocks) {
                continue;
            }
            const uint64_t blockBase = (uint64_t)pages.Row(block) * headDim;
            float dot = 0.0f;
            if (lane < heads) {
                const T *headQuery = query +
                    ((uint64_t)row * heads + lane) * headDim;
                if (headDim == 128) {
#pragma unroll
                    for (int column = 0; column < 128; column++) {
                        dot += Qwen4CudaToFloat(headQuery[column]) *
                               pages.Load(compressedKeys, blockBase + column);
                    }
                } else {
                    for (int column = 0; column < headDim; column++) {
                        dot += Qwen4CudaToFloat(headQuery[column]) *
                               pages.Load(compressedKeys, blockBase + column);
                    }
                }
            }
            float score = 0.0f;
            for (int head = 0; head < heads; head++) {
                score += fmaxf(__shfl_sync(
                    0xffffffffu, dot, head, lanesPerItem), 0.0f);
            }
            if (lane == 0) {
                scores[item] = score * inverseSqrt;
            }
        }
    }

    // Coalesced key loads for one decode query. Shared-memory transposition
    // retains the original serial FP32 dot order and ordered head reduction,
    // including exact score ties, while avoiding strided global loads.
    template <typename T>
    __global__ void Qwen4QSAScoreDecodeKernel(
            const T *query, const float *compressedKeys, Qwen4IndexPages pages, float *scores,
            int blocks, float inverseSqrt, int queryStart, int compressRatio,
            const int32_t *decodeMeta) {
        constexpr int tileKeys = 32, heads = 4, dim = 128;
        __shared__ float keys[dim][tileKeys + 1];
        __shared__ float queries[dim][heads + 1];
        const int position = queryStart == -2 && decodeMeta ? decodeMeta[0] : queryStart;
        const int actual = position >= 0 ? (position + 1) / compressRatio :
            (decodeMeta ? (decodeMeta[0] + 1) / compressRatio : blocks);
        const int valid = min(blocks, actual);
        const int firstKey = blockIdx.x * tileKeys;
        if (firstKey >= valid) return;
        #pragma unroll
        for (int i = threadIdx.x; i < tileKeys * dim; i += tileKeys * heads) {
            const int key = i / dim, column = i % dim;
            keys[column][key] = firstKey + key < valid
                ? pages.Load(compressedKeys, (uint64_t)pages.Row(firstKey + key) * dim + column) : 0.0f;
        }
        #pragma unroll
        for (int i = threadIdx.x; i < heads * dim; i += tileKeys * heads)
            queries[i % dim][i / dim] = Qwen4CudaToFloat(query[i]);
        __syncthreads();
        const int head = threadIdx.x % heads;
        const int key = threadIdx.x / heads;
        float dot = 0.0f;
#pragma unroll
        for (int column = 0; column < dim; ++column)
            dot += queries[column][head] * keys[column][key];
        float score = 0.0f;
#pragma unroll
        for (int h = 0; h < heads; ++h)
            score += fmaxf(__shfl_sync(0xffffffffu, dot, h, heads), 0.0f);
        if (head == 0 && firstKey + key < valid)
            scores[firstKey + key] = score * inverseSqrt;
    }

    // Reuse keys across queries while preserving the FP32 FMA and head order.
    template <typename T, bool PackedLoads = false>
    __global__ void Qwen4QSAScorePrefillKernel(
            const T *query, const float *compressedKeys, Qwen4IndexPages pages, float *scores,
            int rows, int blocks, int queryStart, int compressRatio) {
        static_assert(!PackedLoads || std::is_same_v<T, half>);
        constexpr int rowsPerThread = PackedLoads ? 4 : 2, keysPerThread = 4;
        constexpr int tileRows = 4 * rowsPerThread, tileKeys = 128, heads = 4, dim = 128, depth = 16;
        __shared__ float keys[depth][tileKeys + 1];
        __shared__ float queries[depth][tileRows * heads + 1];
        const int firstRow = blockIdx.y * tileRows, firstKey = blockIdx.x * tileKeys;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + tileRows)) / compressRatio)
            return;
        const int keyLane = threadIdx.x % 32;
        const int rowLane = threadIdx.x / 32 * rowsPerThread;
        float dots[rowsPerThread * heads][keysPerThread] = {};
        for (int d = 0; d < dim; d += depth) {
            if constexpr (PackedLoads) {
                // SM75: resolve one physical row per float4 and reuse this key tile for 16 queries.
                for (int i = threadIdx.x; i < tileKeys * depth / 4; i += blockDim.x) {
                    const int key = i / (depth / 4), c = (i % (depth / 4)) * 4;
                    const float4 v = firstKey + key < blocks
                        ? pages.Load4(compressedKeys, uint64_t(pages.Row(firstKey + key)) * dim + d, c / 4)
                        : make_float4(0.f, 0.f, 0.f, 0.f);
                    keys[c][key] = v.x;
                    keys[c + 1][key] = v.y;
                    keys[c + 2][key] = v.z;
                    keys[c + 3][key] = v.w;
                }
                for (int i = threadIdx.x; i < tileRows * heads * depth / 4; i += blockDim.x) {
                    const int q = i / (depth / 4), c = (i % (depth / 4)) * 4;
                    const float4 v = firstRow + q / heads < rows
                        ? Qwen4LoadBlock4(query + (uint64_t(firstRow) * heads + q) * dim + d, c / 4)
                        : make_float4(0.f, 0.f, 0.f, 0.f);
                    queries[c][q] = v.x;
                    queries[c + 1][q] = v.y;
                    queries[c + 2][q] = v.z;
                    queries[c + 3][q] = v.w;
                }
            } else {
                for (int i = threadIdx.x; i < tileKeys * depth; i += blockDim.x) {
                    const int key = i / depth, c = i % depth;
                    keys[c][key] = firstKey + key < blocks
                        ? pages.Load(compressedKeys, uint64_t(pages.Row(firstKey + key)) * dim + d + c) : 0.f;
                }
                for (int i = threadIdx.x; i < tileRows * heads * depth; i += blockDim.x) {
                    const int q = i / depth, c = i % depth;
                    queries[c][q] = firstRow + q / heads < rows
                        ? Qwen4CudaToFloat(query[(uint64_t(firstRow) * heads + q) * dim + d + c]) : 0.f;
                }
            }
            __syncthreads();
#pragma unroll
            for (int c = 0; c < depth; ++c) {
                float k[keysPerThread];
#pragma unroll
                for (int t = 0; t < keysPerThread; ++t) k[t] = keys[c][keyLane + t * 32];
#pragma unroll
                for (int q = 0; q < rowsPerThread * heads; ++q) {
                    const float v = queries[c][rowLane * heads + q];
#pragma unroll
                    for (int t = 0; t < keysPerThread; ++t)
                        dots[q][t] = __fmaf_rn(v, k[t], dots[q][t]);
                }
            }
            __syncthreads();
        }
#pragma unroll
        for (int r = 0; r < rowsPerThread; ++r) {
            const int row = firstRow + rowLane + r;
            const int valid = queryStart < 0 ? blocks : min(blocks, (queryStart + row + 1) / compressRatio);
#pragma unroll
            for (int t = 0; t < keysPerThread; ++t) {
                const int key = firstKey + keyLane + t * 32;
                if (row < rows && key < valid) {
                    float score = 0.f;
#pragma unroll
                    for (int h = 0; h < heads; ++h) score += fmaxf(dots[r * heads + h][t], 0.f);
                    scores[uint64_t(row) * blocks + key] = score * (1.f / sqrtf(float(dim)));
                }
            }
        }
    }

    // SM70 WMMA FP16 QSA score prefill: 16 queries (64 head-rows) x 64 keys, 4 warps.
    // Uses SM70 WMMA FP32 accumulator layout where even/odd lane pairs hold all 4 heads of the same query.
    __global__ __launch_bounds__(128, 4) void Qwen4QSAScorePrefillSm70Kernel(
            const half * __restrict__ query, const float * __restrict__ compressedKeys,
            Qwen4IndexPages pages, float * __restrict__ scores,
            int rows, int blocks, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 700
        using namespace nvcuda;
        constexpr int BQ = 16;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 32;
        constexpr int STR = KD + 8;

        const int firstRow = blockIdx.y * BQ;
        const int firstKey = blockIdx.x * BK;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) half shQ[BQ * HEADS][STR];
        __shared__ __align__(32) half shK[BK][STR];
        __shared__ int shPageRow[BK];

        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;

        if (tid < BK) {
            const int gkey = firstKey + tid;
            shPageRow[tid] = gkey < blocks ? pages.Row(gkey) : -1;
        }
        __syncthreads();

        wmma::fragment<wmma::accumulator, 16, 16, 16, float> acc[4];
#pragma unroll
        for (int j = 0; j < 4; ++j) wmma::fill_fragment(acc[j], 0.0f);

        const int qRow0 = tid >> 2;
        const int qCol = (tid & 3) << 3;
        const int kRow0 = tid >> 3;
        const int kCol = (tid & 7) << 2;

        for (int d = 0; d < DIM; d += KD) {
#pragma unroll
            for (int s = 0; s < 2; ++s) {
                const int qr = qRow0 + s * 32;
                const int grow = firstRow + (qr >> 2);
                if (grow < rows) {
                    *reinterpret_cast<uint4 *>(&shQ[qr][qCol]) =
                        *reinterpret_cast<const uint4 *>(query + (uint64_t(firstRow) * HEADS + qr) * DIM + d + qCol);
                } else {
                    *reinterpret_cast<uint4 *>(&shQ[qr][qCol]) = make_uint4(0, 0, 0, 0);
                }
            }
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int kr = kRow0 + s * 16;
                const int prow = shPageRow[kr];
                if (prow >= 0) {
                    *reinterpret_cast<uint2 *>(&shK[kr][kCol]) =
                        pages.LoadHalf4(compressedKeys, uint64_t(prow) * DIM + d + kCol);
                } else {
                    *reinterpret_cast<uint2 *>(&shK[kr][kCol]) = make_uint2(0, 0);
                }
            }
            __syncthreads();

#pragma unroll
            for (int kk = 0; kk < KD; kk += 16) {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> qa;
                wmma::load_matrix_sync(qa, &shQ[warp * 16][kk], STR);
#pragma unroll
                for (int j = 0; j < 4; ++j) {
                    wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> kb;
                    wmma::load_matrix_sync(kb, &shK[j * 16][kk], STR);
                    wmma::mma_sync(acc[j], qa, kb, acc[j]);
                }
            }
            __syncthreads();
        }

        const int lr0 = (lane & 1) + ((lane & 4) << 1) + ((lane & 16) >> 2);
        const int lc0 = (lane & 2) + (lane & 8);
        const int qLocal = (warp << 2) + (lr0 >> 2);
        const int grow = firstRow + qLocal;
        if (grow >= rows) return;
        const int valid = queryStart < 0 ? blocks : min(blocks, (queryStart + grow + 1) / compressRatio);
        constexpr float invSqrtDim = 0.08838834764831845f;

#pragma unroll
        for (int j = 0; j < 4; ++j) {
            float s0 = fmaxf(acc[j].x[0], 0.f) + fmaxf(acc[j].x[2], 0.f);
            float s1 = fmaxf(acc[j].x[1], 0.f) + fmaxf(acc[j].x[3], 0.f);
            float s4 = fmaxf(acc[j].x[4], 0.f) + fmaxf(acc[j].x[6], 0.f);
            float s5 = fmaxf(acc[j].x[5], 0.f) + fmaxf(acc[j].x[7], 0.f);
            s0 += __shfl_xor_sync(0xffffffffu, s0, 1);
            s1 += __shfl_xor_sync(0xffffffffu, s1, 1);
            s4 += __shfl_xor_sync(0xffffffffu, s4, 1);
            s5 += __shfl_xor_sync(0xffffffffu, s5, 1);
            if ((lane & 1) == 0) {
                const int baseKey = firstKey + j * 16 + lc0;
                float *out = scores + uint64_t(grow) * blocks;
                if (baseKey + 0 < valid) out[baseKey + 0] = s0 * invSqrtDim;
                if (baseKey + 1 < valid) out[baseKey + 1] = s1 * invSqrtDim;
                if (baseKey + 4 < valid) out[baseKey + 4] = s4 * invSqrtDim;
                if (baseKey + 5 < valid) out[baseKey + 5] = s5 * invSqrtDim;
            }
        }
#endif
    }

    // SM75 WMMA FP16 QSA score prefill (BQ=64 queries = 256 head-rows x BK=64 keys, 8 warps = 256 threads):
    // 4x fewer compressedKeys HBM loads vs BQ=16 -> slashes 32K-256K indexer bandwidth by 4x!
    __global__ __launch_bounds__(256, 2) void Qwen4QSAScorePrefillSm75Bq64Kernel(
            const half * __restrict__ query, const float * __restrict__ compressedKeys,
            Qwen4IndexPages pages, float * __restrict__ scores,
            int rows, int blocks, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        using namespace nvcuda;
        constexpr int BQ = 64;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 32;
        constexpr int STR = KD + 8;

        const int firstRow = blockIdx.y * BQ;
        const int firstKey = blockIdx.x * BK;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) half shQ[BQ * HEADS][STR]; // 20,480 B
        __shared__ __align__(32) half shK[BK][STR];         //  5,120 B
        __shared__ int shPageRow[BK];                       //    256 B

        const int tid = threadIdx.x;
        const int warp = tid >> 5;                          // 0..7
        const int lane = tid & 31;

        if (tid < BK) {
            const int gkey = firstKey + tid;
            shPageRow[tid] = gkey < blocks ? pages.Row(gkey) : -1;
        }
        __syncthreads();

        wmma::fragment<wmma::accumulator, 16, 16, 16, float> acc[2][4];
        #pragma unroll
        for (int t = 0; t < 2; ++t)
            #pragma unroll
            for (int j = 0; j < 4; ++j)
                wmma::fill_fragment(acc[t][j], 0.0f);

        const int qRow0 = tid >> 2;                         // 0..63
        const int qCol = (tid & 3) << 3;                    // 0, 8, 16, 24
        const int kRow0 = tid >> 3;                         // 0..31
        const int kCol = (tid & 7) << 2;                    // 0, 4, ..., 28

        for (int d = 0; d < DIM; d += KD) {
            #pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int qr = qRow0 + s * 64;
                const int grow = firstRow + (qr >> 2);
                if (grow < rows) {
                    *reinterpret_cast<uint4 *>(&shQ[qr][qCol]) =
                        *reinterpret_cast<const uint4 *>(query + (uint64_t(firstRow) * HEADS + qr) * DIM + d + qCol);
                } else {
                    *reinterpret_cast<uint4 *>(&shQ[qr][qCol]) = make_uint4(0, 0, 0, 0);
                }
            }
            #pragma unroll
            for (int s = 0; s < 2; ++s) {
                const int kr = kRow0 + s * 32;
                const int prow = shPageRow[kr];
                if (prow >= 0) {
                    *reinterpret_cast<uint2 *>(&shK[kr][kCol]) =
                        pages.LoadHalf4(compressedKeys, uint64_t(prow) * DIM + d + kCol);
                } else {
                    *reinterpret_cast<uint2 *>(&shK[kr][kCol]) = make_uint2(0, 0);
                }
            }
            __syncthreads();

            #pragma unroll
            for (int kk = 0; kk < KD; kk += 16) {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> qa0, qa1;
                wmma::load_matrix_sync(qa0, &shQ[(warp * 2 + 0) * 16][kk], STR);
                wmma::load_matrix_sync(qa1, &shQ[(warp * 2 + 1) * 16][kk], STR);
                #pragma unroll
                for (int j = 0; j < 4; ++j) {
                    wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> kb;
                    wmma::load_matrix_sync(kb, &shK[j * 16][kk], STR);
                    wmma::mma_sync(acc[0][j], qa0, kb, acc[0][j]);
                    wmma::mma_sync(acc[1][j], qa1, kb, acc[1][j]);
                }
            }
            __syncthreads();
        }

        constexpr float invSqrtDim = 0.08838834764831845f;
        const int colOff = (lane & 3) * 2;
        const bool writer = ((lane & 12) == 0);

        #pragma unroll
        for (int t = 0; t < 2; ++t) {
            const int qBase = firstRow + (warp * 2 + t) * 4 + (lane >> 4);
            const int qHi = qBase + 2;
            const int valid0 = (qBase < rows)
                ? (queryStart < 0 ? blocks : min(blocks, (queryStart + qBase + 1) / compressRatio)) : 0;
            const int valid2 = (qHi < rows)
                ? (queryStart < 0 ? blocks : min(blocks, (queryStart + qHi + 1) / compressRatio)) : 0;
            float *out0 = (qBase < rows) ? (scores + uint64_t(qBase) * blocks) : nullptr;
            float *out2 = (qHi < rows) ? (scores + uint64_t(qHi) * blocks) : nullptr;
            #pragma unroll
            for (int j = 0; j < 4; ++j) {
                float r0c0 = fmaxf(acc[t][j].x[0], 0.f);
                float r0c1 = fmaxf(acc[t][j].x[1], 0.f);
                float r8c0 = fmaxf(acc[t][j].x[2], 0.f);
                float r8c1 = fmaxf(acc[t][j].x[3], 0.f);
                float r0c8 = fmaxf(acc[t][j].x[4], 0.f);
                float r0c9 = fmaxf(acc[t][j].x[5], 0.f);
                float r8c8 = fmaxf(acc[t][j].x[6], 0.f);
                float r8c9 = fmaxf(acc[t][j].x[7], 0.f);
                #pragma unroll
                for (int off = 4; off <= 8; off <<= 1) {
                    r0c0 += __shfl_xor_sync(0xffffffffu, r0c0, off);
                    r0c1 += __shfl_xor_sync(0xffffffffu, r0c1, off);
                    r8c0 += __shfl_xor_sync(0xffffffffu, r8c0, off);
                    r8c1 += __shfl_xor_sync(0xffffffffu, r8c1, off);
                    r0c8 += __shfl_xor_sync(0xffffffffu, r0c8, off);
                    r0c9 += __shfl_xor_sync(0xffffffffu, r0c9, off);
                    r8c8 += __shfl_xor_sync(0xffffffffu, r8c8, off);
                    r8c9 += __shfl_xor_sync(0xffffffffu, r8c9, off);
                }
                if (writer) {
                    const int baseKey = firstKey + j * 16 + colOff;
                    if (out0) {
                        if (baseKey + 0 < valid0) out0[baseKey + 0] = r0c0 * invSqrtDim;
                        if (baseKey + 1 < valid0) out0[baseKey + 1] = r0c1 * invSqrtDim;
                        if (baseKey + 8 < valid0) out0[baseKey + 8] = r0c8 * invSqrtDim;
                        if (baseKey + 9 < valid0) out0[baseKey + 9] = r0c9 * invSqrtDim;
                    }
                    if (out2) {
                        if (baseKey + 0 < valid2) out2[baseKey + 0] = r8c0 * invSqrtDim;
                        if (baseKey + 1 < valid2) out2[baseKey + 1] = r8c1 * invSqrtDim;
                        if (baseKey + 8 < valid2) out2[baseKey + 8] = r8c8 * invSqrtDim;
                        if (baseKey + 9 < valid2) out2[baseKey + 9] = r8c9 * invSqrtDim;
                    }
                }
            }
        }
#endif
    }

    // M10D-1: SM75 WMMA FP16 QSA score prefill outputting coalesced uint4 half scores (2x less HBM traffic,
    // 100% FP32 accumulation & ReLU+4-head sum, clamped to 65504.0f so non-negative half bits are strictly in [0..0x7BFF]).
    __global__ __launch_bounds__(256, 2) void Qwen4QSAScorePrefillSm75Bq64HalfKernel(
            const half * __restrict__ query, const float * __restrict__ compressedKeys,
            Qwen4IndexPages pages, half * __restrict__ scores,
            int rows, int blocks, int scoreStride, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        using namespace nvcuda;
        constexpr int BQ = 64;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 32;
        constexpr int STR = KD + 8;

        const int firstRow = blockIdx.y * BQ;
        const int firstKey = blockIdx.x * BK;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) union {
            struct {
                half shQ[BQ * HEADS][STR]; // 20,480 B
                half shK[BK][STR];         //  5,120 B
            } mma;
            half shOut[BQ][BK];            //  8,192 B (reuses shQ after K-loop!)
        } smem;
        __shared__ int shPageRow[BK];

        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;

        if (tid < BK) {
            const int gkey = firstKey + tid;
            shPageRow[tid] = gkey < blocks ? pages.Row(gkey) : -1;
        }
        __syncthreads();

        wmma::fragment<wmma::accumulator, 16, 16, 16, float> acc[2][4];
#pragma unroll
        for (int t = 0; t < 2; ++t)
#pragma unroll
            for (int j = 0; j < 4; ++j)
                wmma::fill_fragment(acc[t][j], 0.0f);

        const int qRow0 = tid >> 2;
        const int qCol = (tid & 3) << 3;
        const int kRow = tid >> 2;
        const int kCol = (tid & 3) << 3;

        for (int d = 0; d < DIM; d += KD) {
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int qr = qRow0 + s * 64;
                const int grow = firstRow + (qr >> 2);
                if (grow < rows) {
                    *reinterpret_cast<uint4 *>(&smem.mma.shQ[qr][qCol]) =
                        *reinterpret_cast<const uint4 *>(query + (uint64_t(firstRow) * HEADS + qr) * DIM + d + qCol);
                } else {
                    *reinterpret_cast<uint4 *>(&smem.mma.shQ[qr][qCol]) = make_uint4(0, 0, 0, 0);
                }
            }
            {
                const int prow = shPageRow[kRow];
                if (prow >= 0) {
                    *reinterpret_cast<uint4 *>(&smem.mma.shK[kRow][kCol]) =
                        pages.LoadHalf8(compressedKeys, uint64_t(prow) * DIM + d + kCol);
                } else {
                    *reinterpret_cast<uint4 *>(&smem.mma.shK[kRow][kCol]) = make_uint4(0, 0, 0, 0);
                }
            }
            __syncthreads();

#pragma unroll
            for (int kk = 0; kk < KD; kk += 16) {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> qa0, qa1;
                wmma::load_matrix_sync(qa0, &smem.mma.shQ[(warp * 2 + 0) * 16][kk], STR);
                wmma::load_matrix_sync(qa1, &smem.mma.shQ[(warp * 2 + 1) * 16][kk], STR);
#pragma unroll
                for (int j = 0; j < 4; ++j) {
                    wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> kb;
                    wmma::load_matrix_sync(kb, &smem.mma.shK[j * 16][kk], STR);
                    wmma::mma_sync(acc[0][j], qa0, kb, acc[0][j]);
                    wmma::mma_sync(acc[1][j], qa1, kb, acc[1][j]);
                }
            }
            __syncthreads();
        }

        constexpr float invSqrtDim = 0.08838834764831845f;
        const int colOff = (lane & 3) * 2;
        const bool writer = ((lane & 12) == 0);

#pragma unroll
        for (int t = 0; t < 2; ++t) {
            const int rBase = (warp * 2 + t) * 4 + (lane >> 4);
            const int rHi = rBase + 2;
#pragma unroll
            for (int j = 0; j < 4; ++j) {
                float r0c0 = fmaxf(acc[t][j].x[0], 0.f);
                float r0c1 = fmaxf(acc[t][j].x[1], 0.f);
                float r8c0 = fmaxf(acc[t][j].x[2], 0.f);
                float r8c1 = fmaxf(acc[t][j].x[3], 0.f);
                float r0c8 = fmaxf(acc[t][j].x[4], 0.f);
                float r0c9 = fmaxf(acc[t][j].x[5], 0.f);
                float r8c8 = fmaxf(acc[t][j].x[6], 0.f);
                float r8c9 = fmaxf(acc[t][j].x[7], 0.f);
#pragma unroll
                for (int off = 4; off <= 8; off <<= 1) {
                    r0c0 += __shfl_xor_sync(0xffffffffu, r0c0, off);
                    r0c1 += __shfl_xor_sync(0xffffffffu, r0c1, off);
                    r8c0 += __shfl_xor_sync(0xffffffffu, r8c0, off);
                    r8c1 += __shfl_xor_sync(0xffffffffu, r8c1, off);
                    r0c8 += __shfl_xor_sync(0xffffffffu, r0c8, off);
                    r0c9 += __shfl_xor_sync(0xffffffffu, r0c9, off);
                    r8c8 += __shfl_xor_sync(0xffffffffu, r8c8, off);
                    r8c9 += __shfl_xor_sync(0xffffffffu, r8c9, off);
                }
                if (writer) {
                    const int c = j * 16 + colOff;
                    *reinterpret_cast<half2 *>(&smem.shOut[rBase][c + 0]) =
                        __floats2half2_rn(fminf(r0c0 * invSqrtDim, 65504.0f), fminf(r0c1 * invSqrtDim, 65504.0f));
                    *reinterpret_cast<half2 *>(&smem.shOut[rBase][c + 8]) =
                        __floats2half2_rn(fminf(r0c8 * invSqrtDim, 65504.0f), fminf(r0c9 * invSqrtDim, 65504.0f));
                    *reinterpret_cast<half2 *>(&smem.shOut[rHi][c + 0]) =
                        __floats2half2_rn(fminf(r8c0 * invSqrtDim, 65504.0f), fminf(r8c1 * invSqrtDim, 65504.0f));
                    *reinterpret_cast<half2 *>(&smem.shOut[rHi][c + 8]) =
                        __floats2half2_rn(fminf(r8c8 * invSqrtDim, 65504.0f), fminf(r8c9 * invSqrtDim, 65504.0f));
                }
            }
        }
        __syncthreads();

        // Coalesced 128-bit uint4 stores (scoreStride is 8-aligned!)
        const int oRow0 = tid >> 3;
        const int oCol = (tid & 7) << 3;
#pragma unroll
        for (int s = 0; s < 2; ++s) {
            const int r = oRow0 + s * 32;
            const int grow = firstRow + r;
            if (grow < rows) {
                const int valid = queryStart < 0
                    ? blocks : min(blocks, (queryStart + grow + 1) / compressRatio);
                const int gkey = firstKey + oCol;
                if (gkey + 8 <= valid) {
                    *reinterpret_cast<uint4 *>(scores + uint64_t(grow) * scoreStride + gkey) =
                        *reinterpret_cast<const uint4 *>(&smem.shOut[r][oCol]);
                } else if (gkey < valid) {
                    half *dst = scores + uint64_t(grow) * scoreStride + gkey;
                    for (int k = 0; k < 8 && gkey + k < valid; ++k) {
                        dst[k] = smem.shOut[r][oCol + k];
                    }
                }
            }
        }
#endif
    }

    // M12C-3 Knife B: Full-rate 130 TFLOP/s SM75 FP16-accum QSA Score kernel (2x MMA throughput + half2 ReLU/reduce!)
    __global__ __launch_bounds__(256, 2) void Qwen4QSAScorePrefillSm75Bq64HalfF16AccKernel(
            const half * __restrict__ query, const float * __restrict__ compressedKeys,
            Qwen4IndexPages pages, half * __restrict__ scores,
            int rows, int blocks, int scoreStride, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        using namespace nvcuda;
        constexpr int BQ = 64;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 32;
        constexpr int STR = KD + 8;

        // Coalesced scores writes: blockIdx.x = K-tiles, blockIdx.y = Q-tiles (verified faster than swapped!).
        const int firstRow = blockIdx.y * BQ;
        const int firstKey = blockIdx.x * BK;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) union {
            struct {
                half shQ[BQ * HEADS][STR]; // 20,480 B
                half shK[BK][STR];         //  5,120 B
            } mma;
            half shOut[BQ][BK];            //  8,192 B
        } smem;
        __shared__ int shPageRow[BK];

        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;

        if (tid < BK) {
            const int gkey = firstKey + tid;
            shPageRow[tid] = gkey < blocks ? pages.Row(gkey) : -1;
        }
        __syncthreads();

        wmma::fragment<wmma::accumulator, 16, 16, 16, half> acc[2][4];
        const half hZero = __float2half(0.0f);
#pragma unroll
        for (int t = 0; t < 2; ++t)
#pragma unroll
            for (int j = 0; j < 4; ++j)
                wmma::fill_fragment(acc[t][j], hZero);

        const int qRow0 = tid >> 2;
        const int qCol = (tid & 3) << 3;
        const int kRow = tid >> 2;
        const int kCol = (tid & 3) << 3;
        const half2 hInvSqrt = __float2half2_rn(0.08838834764831845f);

        for (int d = 0; d < DIM; d += KD) {
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int qr = qRow0 + s * 64;
                const int grow = firstRow + (qr >> 2);
                union { uint4 u4; half2 h2[4]; } qv;
                if (grow < rows) {
                    qv.u4 = __ldg(reinterpret_cast<const uint4 *>(query + (uint64_t(firstRow) * HEADS + qr) * DIM + d + qCol));
                    qv.h2[0] = __hmul2(qv.h2[0], hInvSqrt);
                    qv.h2[1] = __hmul2(qv.h2[1], hInvSqrt);
                    qv.h2[2] = __hmul2(qv.h2[2], hInvSqrt);
                    qv.h2[3] = __hmul2(qv.h2[3], hInvSqrt);
                } else {
                    qv.u4 = make_uint4(0, 0, 0, 0);
                }
                *reinterpret_cast<uint4 *>(&smem.mma.shQ[qr][qCol]) = qv.u4;
            }
            {
                const int prow = shPageRow[kRow];
                if (prow >= 0) {
                    *reinterpret_cast<uint4 *>(&smem.mma.shK[kRow][kCol]) =
                        pages.LoadHalf8(compressedKeys, uint64_t(prow) * DIM + d + kCol);
                } else {
                    *reinterpret_cast<uint4 *>(&smem.mma.shK[kRow][kCol]) = make_uint4(0, 0, 0, 0);
                }
            }
            __syncthreads();

#pragma unroll
            for (int kk = 0; kk < KD; kk += 16) {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> qa0, qa1;
                wmma::load_matrix_sync(qa0, &smem.mma.shQ[(warp * 2 + 0) * 16][kk], STR);
                wmma::load_matrix_sync(qa1, &smem.mma.shQ[(warp * 2 + 1) * 16][kk], STR);
#pragma unroll
                for (int j = 0; j < 4; ++j) {
                    wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> kb;
                    wmma::load_matrix_sync(kb, &smem.mma.shK[j * 16][kk], STR);
                    wmma::mma_sync(acc[0][j], qa0, kb, acc[0][j]);
                    wmma::mma_sync(acc[1][j], qa1, kb, acc[1][j]);
                }
            }
            __syncthreads();
        }

        const int colOff = (lane & 3) * 2;
        const bool writer = ((lane & 12) == 0);
        auto reluH2 = [](half2 v) -> half2 {
            const uint32_t b = *reinterpret_cast<const uint32_t *>(&v);
            const uint32_t r = ((b & 0x8000u) ? 0u : (b & 0xFFFFu)) |
                               ((b & 0x80000000u) ? 0u : (b & 0xFFFF0000u));
            return *reinterpret_cast<const half2 *>(&r);
        };
        auto shflXorH2 = [](half2 v, int mask) -> half2 {
            const uint32_t b = *reinterpret_cast<const uint32_t *>(&v);
            const uint32_t r = __shfl_xor_sync(0xffffffffu, b, mask);
            return *reinterpret_cast<const half2 *>(&r);
        };

#pragma unroll
        for (int t = 0; t < 2; ++t) {
            const int rBase = (warp * 2 + t) * 4 + (lane >> 4);
            const int rHi = rBase + 2;
#pragma unroll
            for (int j = 0; j < 4; ++j) {
                half2 h0 = reluH2(*reinterpret_cast<const half2 *>(&acc[t][j].x[0]));
                half2 h1 = reluH2(*reinterpret_cast<const half2 *>(&acc[t][j].x[2]));
                half2 h2 = reluH2(*reinterpret_cast<const half2 *>(&acc[t][j].x[4]));
                half2 h3 = reluH2(*reinterpret_cast<const half2 *>(&acc[t][j].x[6]));
#pragma unroll
                for (int off = 4; off <= 8; off <<= 1) {
                    h0 = __hadd2(h0, shflXorH2(h0, off));
                    h1 = __hadd2(h1, shflXorH2(h1, off));
                    h2 = __hadd2(h2, shflXorH2(h2, off));
                    h3 = __hadd2(h3, shflXorH2(h3, off));
                }
                if (writer) {
                    const int c = j * 16 + colOff;
                    *reinterpret_cast<half2 *>(&smem.shOut[rBase][c + 0]) = h0;
                    *reinterpret_cast<half2 *>(&smem.shOut[rBase][c + 8]) = h2;
                    *reinterpret_cast<half2 *>(&smem.shOut[rHi][c + 0]) = h1;
                    *reinterpret_cast<half2 *>(&smem.shOut[rHi][c + 8]) = h3;
                }
            }
        }
        __syncthreads();

        const int oRow0 = tid >> 3;
        const int oCol = (tid & 7) << 3;
#pragma unroll
        for (int s = 0; s < 2; ++s) {
            const int r = oRow0 + s * 32;
            const int grow = firstRow + r;
            if (grow < rows) {
                const int valid = queryStart < 0
                    ? blocks : min(blocks, (queryStart + grow + 1) / compressRatio);
                const int gkey = firstKey + oCol;
                if (gkey + 8 <= valid) {
                    *reinterpret_cast<uint4 *>(scores + uint64_t(grow) * scoreStride + gkey) =
                        *reinterpret_cast<const uint4 *>(&smem.shOut[r][oCol]);
                } else if (gkey < valid) {
                    half *dst = scores + uint64_t(grow) * scoreStride + gkey;
                    for (int k = 0; k < 8 && gkey + k < valid; ++k) {
                        dst[k] = smem.shOut[r][oCol + k];
                    }
                }
            }
        }
#endif
    }

    // M13-F: Per-head symmetric INT8 quantization of FP16 indexer queries [rows, 4, 128] -> int8[rows, 4, 128] + qScale[rows, 4]
    // qScale is premultiplied by 1/sqrt(128) so IMMA epilogue avoids an extra multiply.
    __global__ __launch_bounds__(256, 4) void Qwen4QuantizeIndexQueryInt8Kernel(
            const half * __restrict__ query, int8_t * __restrict__ qInt8,
            float * __restrict__ qScale, int totalHeads) {
        const int warp = (blockIdx.x * blockDim.x + threadIdx.x) >> 5;
        if (warp >= totalHeads) return;
        const int lane = threadIdx.x & 31;
        const uint2 raw = __ldg(reinterpret_cast<const uint2 *>(query + uint64_t(warp) * 128) + lane);
        const half2 h0 = *reinterpret_cast<const half2 *>(&raw.x);
        const half2 h1 = *reinterpret_cast<const half2 *>(&raw.y);
        const float2 f0 = __half22float2(h0);
        const float2 f1 = __half22float2(h1);
        float amax = fmaxf(fmaxf(fabsf(f0.x), fabsf(f0.y)), fmaxf(fabsf(f1.x), fabsf(f1.y)));
#pragma unroll
        for (int off = 16; off > 0; off >>= 1) {
            amax = fmaxf(amax, __shfl_xor_sync(0xffffffffu, amax, off));
        }
        const float invScale = (amax > 1e-8f) ? (127.0f / amax) : 0.0f;
        if (lane == 0) {
            constexpr float invSqrtDim = 0.08838834764831845f;
            qScale[warp] = (amax > 1e-8f) ? ((amax * (1.0f / 127.0f)) * invSqrtDim) : 0.0f;
        }
        auto quantB = [&](float v) -> uint32_t {
            const int q = __float2int_rn(fmaxf(-127.0f, fminf(127.0f, v * invScale)));
            return static_cast<uint32_t>(static_cast<uint8_t>(static_cast<int8_t>(q)));
        };
        const uint32_t packed = quantB(f0.x) | (quantB(f0.y) << 8) | (quantB(f1.x) << 16) | (quantB(f1.y) << 24);
        reinterpret_cast<uint32_t *>(qInt8 + uint64_t(warp) * 128)[lane] = packed;
    }

    // M13-F: SM75 INT8 IMMA (mma.sync.aligned.m8n8k16.row.col.s32.s8.s8.s32, 150 TOPS) QSA Score kernel.
    // BQ=64 queries (256 head-rows) x BK=64 keys, KD=64 (2 K-iters), STR4=20 (0 bank conflicts, 26.5 KiB SMEM -> 2 CTAs/SM).
    // Supports K-chunking via (kOffset, kLen) so 1M context keeps tileRows=512 with 14x less K_idx HBM traffic!
    __global__ __launch_bounds__(256, 2) void Qwen4QSAScorePrefillSm75ImmaKernel(
            const int8_t * __restrict__ qInt8, const float * __restrict__ qScale,
            const int8_t * __restrict__ kInt8Base, Qwen4IndexPages pages,
            half * __restrict__ scores, int rows, int blocks, int scoreStride,
            int kOffset, int kLen, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        constexpr int BQ = 64;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 64;
        constexpr int STR4 = 20; // 80 bytes/row: 16B-aligned & 32-way conflict-free across 8 groupIDs!

        const int firstRow = blockIdx.x * BQ;
        const int localKeyBase = blockIdx.y * BK;
        const int firstKey = kOffset + localKeyBase;
        if (localKeyBase >= kLen) return;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) union {
            struct {
                uint32_t shQ[BQ * HEADS][STR4]; // 20,480 B
                uint32_t shK[BK][STR4];         //  5,120 B
            } mma;
            half shOut[BQ][BK];                 //  8,192 B
        } smem;
        __shared__ float shQScale[BQ * HEADS];  //  1,024 B
        __shared__ float shKScale[BK];          //    256 B
        __shared__ int shPageRow[BK];           //    256 B

        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;
        const int warpM = warp >> 1;            // 0..3 (16 queries = 64 head-rows = 8 M-tiles)
        const int warpN = warp & 1;             // 0..1 (32 keys = 4 N-tiles)
        const int groupID = lane >> 2;          // 0..7
        const int tidInG = lane & 3;            // 0..3

        if (tid < BK) {
            const int gkey = firstKey + tid;
            const int prow = (localKeyBase + tid < kLen && gkey < blocks) ? pages.Row(gkey) : -1;
            shPageRow[tid] = prow;
            shKScale[tid] = (prow >= 0)
                ? __ldg(reinterpret_cast<const float *>(kInt8Base + pages.Int8ScaleByteOff(uint64_t(prow))))
                : 0.0f;
        }
        {
            const int grow = firstRow + (tid >> 2);
            shQScale[tid] = (grow < rows) ? __ldg(&qScale[firstRow * HEADS + tid]) : 0.0f;
        }
        __syncthreads();

        int32_t acc[8][4][2];
#pragma unroll
        for (int m = 0; m < 8; ++m)
#pragma unroll
            for (int n = 0; n < 4; ++n) {
                acc[m][n][0] = 0;
                acc[m][n][1] = 0;
            }

        const int ldRow = tid >> 2;             // 0..63
        const int ldVec4 = tid & 3;             // 0..3 (16 bytes each -> 64 bytes/row)
        const int ldCol4 = ldVec4 << 2;         // 0, 4, 8, 12

        for (int d = 0; d < DIM; d += KD) {
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int qr = ldRow + s * 64;
                const int grow = firstRow + (qr >> 2);
                uint4 v = make_uint4(0, 0, 0, 0);
                if (grow < rows) {
                    v = __ldg(reinterpret_cast<const uint4 *>(
                        qInt8 + (uint64_t(firstRow) * HEADS + qr) * DIM + d + ldVec4 * 16));
                }
                *reinterpret_cast<uint4 *>(&smem.mma.shQ[qr][ldCol4]) = v;
            }
            {
                const int prow = shPageRow[ldRow];
                uint4 v = make_uint4(0, 0, 0, 0);
                if (prow >= 0) {
                    v = __ldg(reinterpret_cast<const uint4 *>(
                        kInt8Base + pages.Int8RowByteOff(uint64_t(prow)) + d + ldVec4 * 16));
                }
                *reinterpret_cast<uint4 *>(&smem.mma.shK[ldRow][ldCol4]) = v;
            }
            __syncthreads();

#pragma unroll
            for (int kk = 0; kk < 4; ++kk) {
                const int col4 = kk * 4 + tidInG;
                uint32_t aReg[8];
                uint32_t bReg[4];
#pragma unroll
                for (int m = 0; m < 8; ++m) {
                    aReg[m] = smem.mma.shQ[warpM * 64 + m * 8 + groupID][col4];
                }
#pragma unroll
                for (int n = 0; n < 4; ++n) {
                    bReg[n] = smem.mma.shK[warpN * 32 + n * 8 + groupID][col4];
                }
#pragma unroll
                for (int m = 0; m < 8; ++m) {
#pragma unroll
                    for (int n = 0; n < 4; ++n) {
                        asm volatile(
                            "mma.sync.aligned.m8n8k16.row.col.s32.s8.s8.s32 {%0, %1}, {%2}, {%3}, {%0, %1};\n"
                            : "+r"(acc[m][n][0]), "+r"(acc[m][n][1])
                            : "r"(aReg[m]), "r"(bReg[n]));
                    }
                }
            }
            __syncthreads();
        }

        const bool writer = ((lane & 12) == 0);
#pragma unroll
        for (int m = 0; m < 8; ++m) {
            const float qSc = shQScale[warpM * 64 + m * 8 + groupID];
            const int r = warpM * 16 + m * 2 + (lane >> 4);
#pragma unroll
            for (int n = 0; n < 4; ++n) {
                float s0 = (acc[m][n][0] > 0) ? (float(acc[m][n][0]) * qSc) : 0.0f;
                float s1 = (acc[m][n][1] > 0) ? (float(acc[m][n][1]) * qSc) : 0.0f;
                s0 += __shfl_xor_sync(0xffffffffu, s0, 4);
                s0 += __shfl_xor_sync(0xffffffffu, s0, 8);
                s1 += __shfl_xor_sync(0xffffffffu, s1, 4);
                s1 += __shfl_xor_sync(0xffffffffu, s1, 8);
                if (writer) {
                    const int c = warpN * 32 + n * 8 + tidInG * 2;
                    const float v0 = fminf(s0 * shKScale[c + 0], 65504.0f);
                    const float v1 = fminf(s1 * shKScale[c + 1], 65504.0f);
                    *reinterpret_cast<half2 *>(&smem.shOut[r][c]) = __floats2half2_rn(v0, v1);
                }
            }
        }
        __syncthreads();

        const int oRow0 = tid >> 3;
        const int oCol = (tid & 7) << 3;
#pragma unroll
        for (int s = 0; s < 2; ++s) {
            const int r = oRow0 + s * 32;
            const int grow = firstRow + r;
            if (grow < rows) {
                const int valid = queryStart < 0
                    ? blocks : min(blocks, (queryStart + grow + 1) / compressRatio);
                const int validLocal = min(kLen, max(0, valid - kOffset));
                const int lkey = localKeyBase + oCol;
                if (lkey + 8 <= validLocal) {
                    *reinterpret_cast<uint4 *>(scores + uint64_t(grow) * scoreStride + lkey) =
                        *reinterpret_cast<const uint4 *>(&smem.shOut[r][oCol]);
                } else if (lkey < validLocal) {
                    half *dst = scores + uint64_t(grow) * scoreStride + lkey;
                    for (int k = 0; k < 8 && lkey + k < validLocal; ++k) {
                        dst[k] = smem.shOut[r][oCol + k];
                    }
                }
            }
        }
#endif
    }

    // M14-W4: 512-thread (16 warps/SM, 1 CTA/SM) Persistent Q-Pinned K-Loop + Double-Buffered XOR-Swizzled shK +
    // Register-Level Early-Reject IMMA Sparse-Emit Kernel (100% bit-exact with ImmaSparseBq64Kernel).
    // Loads shQ[256][32] (32 KiB) ONCE per CTA across all K-tiles (cuts ~38 GB/chunk redundant Q traffic -> <0.6 GB),
    // eliminates smem.shOut & post-MMA __syncthreads() via warp-register early-reject, and halves acc regs (64 -> 32).
    __global__ __launch_bounds__(512, 1) void Qwen4QSAScorePrefillSm75ImmaSparsePersistBq64Kernel(
            const int8_t * __restrict__ qInt8, const float * __restrict__ qScale,
            const int8_t * __restrict__ kInt8Base, Qwen4IndexPages pages,
            const uint16_t * __restrict__ rowMinCarry,
            uint32_t * __restrict__ candPacked, uint32_t * __restrict__ candCount,
            int rows, int blocks, int kOffset, int kLen, int maxCand,
            int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        constexpr int BQ = 64;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;

        const int firstRow = blockIdx.x * BQ;
        if (firstRow >= rows || kLen <= 0) return;

        int maxValidKey = kLen;
        if (queryStart >= 0) {
            const int maxBlk = (queryStart + min(rows, firstRow + BQ)) / compressRatio;
            maxValidKey = min(kLen, max(0, maxBlk - kOffset));
        }
        const int activeKTiles = (maxValidKey + BK - 1) / BK;
        if (activeKTiles <= 0) return;

        const int tilesPerCta = (activeKTiles + int(gridDim.y) - 1) / int(gridDim.y);
        const int kTileStart = int(blockIdx.y) * tilesPerCta;
        const int kTileEnd = min(activeKTiles, kTileStart + tilesPerCta);
        if (kTileStart >= kTileEnd) return;

        extern __shared__ uint32_t dynSmem[];
        uint32_t (*shQ)[32] = reinterpret_cast<uint32_t (*)[32]>(dynSmem);                        // 32,768 B (256x32 uint32)
        uint32_t (*shK)[BK][32] = reinterpret_cast<uint32_t (*)[BK][32]>(dynSmem + BQ * HEADS * 32); // 16,384 B (2x64x32 uint32)
        float (*shKScale)[BK] = reinterpret_cast<float (*)[BK]>(dynSmem + BQ * HEADS * 32 + 2 * BK * 32); // 512 B (Total = 49,664 B)

        const int tid = threadIdx.x;
        const int warp = tid >> 5;              // 0..15
        const int lane = tid & 31;              // 0..31
        const int warpM = warp >> 2;            // 0..3 (16 queries = 64 head-rows = 8 M-tiles)
        const int warpN = warp & 3;             // 0..3 (16 keys = 2 N-tiles)
        const int groupID = lane >> 2;          // 0..7
        const int tidInG = lane & 3;            // 0..3

        // Load Q[256, 128B] ONCE for the entire K-loop (2048 uint4s / 512 threads = 4 loads/thread).
        const int qC16 = tid & 7;               // 0..7
        const int qRowBase = tid >> 3;          // 0..63
#pragma unroll
        for (int s = 0; s < 4; ++s) {
            const int qr = qRowBase + s * 64;
            const int grow = firstRow + (qr >> 2);
            uint4 v = make_uint4(0, 0, 0, 0);
            if (grow < rows) {
                v = __ldg(reinterpret_cast<const uint4 *>(
                    qInt8 + (uint64_t(firstRow) * HEADS + qr) * DIM + qC16 * 16));
            }
            const int swizC16 = qC16 ^ (qr & 7);
            *reinterpret_cast<uint4 *>(&shQ[qr][swizC16 << 2]) = v;
        }

        const int kRow = tid >> 3;              // 0..63
        const int kC16 = tid & 7;               // 0..7
        const int kSwizCol4 = (kC16 ^ (kRow & 7)) << 2;
        const bool fastPage32 = (pages.table != nullptr && pages.rowsPerPage == 32 && (kOffset & 31) == 0);
        auto loadKReg = [&](int kt, uint4 &kVec, float &kSc) {
            const int lkey = kt * BK + kRow;
            const int gkey = kOffset + lkey;
            int prow = -1;
            if (fastPage32) {
                int pgPhys = -1;
                if (lane == 0) {
                    const int g0 = kOffset + kt * BK + (warp << 2);
                    if ((kt * BK + (warp << 2)) < kLen && g0 < blocks) {
                        pgPhys = __ldg(&pages.table[g0 >> 5]);
                    }
                }
                pgPhys = __shfl_sync(0xffffffffu, pgPhys, 0);
                if (pgPhys >= 0 && lkey < kLen && gkey < blocks) {
                    prow = (pgPhys << 5) | (gkey & 31);
                }
            } else {
                prow = (lkey < kLen && gkey < blocks) ? pages.Row(gkey) : -1;
            }
            if (prow >= 0) {
                kVec = __ldg(reinterpret_cast<const uint4 *>(
                    kInt8Base + pages.Int8RowByteOff(uint64_t(prow)) + kC16 * 16));
                if (kC16 == 0) {
                    kSc = __ldg(reinterpret_cast<const float *>(
                        kInt8Base + pages.Int8ScaleByteOff(uint64_t(prow))));
                }
            } else {
                kVec = make_uint4(0, 0, 0, 0);
                if (kC16 == 0) kSc = 0.0f;
            }
        };

        uint4 curKVec;
        float curKSc = 0.0f;
        loadKReg(kTileStart, curKVec, curKSc);
        *reinterpret_cast<uint4 *>(&shK[0][kRow][kSwizCol4]) = curKVec;
        if (kC16 == 0) shKScale[0][kRow] = curKSc;
        __syncthreads();

        // Pre-cache per-M query scales, thresholds, and causal limits in registers across the entire K-loop.
        const bool writer = ((lane & 12) == 0);
        const bool hiHalf = (lane >= 16);
        const uint32_t halfMask = hiHalf ? 0xFFFF0000u : 0x0000FFFFu;
        const uint32_t laneMaskLt = (1u << lane) - 1u;
        const int leader = hiHalf ? 16 : 0;
        const int qRowBaseM = warpM * 64 + groupID;
        const int kRowBaseN = warpN * 16 + groupID;
        const int c0 = warpN * 16 + tidInG * 2;
        const int c1 = c0 + 8;

        float qScReg[8];
        uint16_t minCarryReg[8];
        int validLocalReg[8];
        int growReg[8];
#pragma unroll
        for (int m = 0; m < 8; ++m) {
            const int r = warpM * 16 + m * 2 + (hiHalf ? 1 : 0);
            const int grow = firstRow + r;
            const int qhIdx = warpM * 64 + m * 8 + groupID;
            qScReg[m] = (grow < rows) ? __ldg(&qScale[firstRow * HEADS + qhIdx]) : 0.0f;
            growReg[m] = grow;
            minCarryReg[m] = (grow < rows) ? __ldg(&rowMinCarry[grow]) : 0x7FFFu;
            if (grow < rows) {
                const int valid = queryStart < 0
                    ? blocks : min(blocks, (queryStart + grow + 1) / compressRatio);
                validLocalReg[m] = min(kLen, max(0, valid - kOffset));
            } else {
                validLocalReg[m] = 0;
            }
        }

        int stage = 0;
        for (int kt = kTileStart; kt < kTileEnd; ++kt) {
            uint4 nextKVec;
            float nextKSc = 0.0f;
            const bool hasNext = (kt + 1 < kTileEnd);
            if (hasNext) {
                loadKReg(kt + 1, nextKVec, nextKSc);
            }

            int32_t acc[8][2][2];
#pragma unroll
            for (int m = 0; m < 8; ++m) {
                acc[m][0][0] = 0; acc[m][0][1] = 0;
                acc[m][1][0] = 0; acc[m][1][1] = 0;
            }

#pragma unroll
            for (int kk = 0; kk < 8; ++kk) {
                const int swizCol4 = ((kk ^ groupID) << 2) | tidInG;
                uint32_t aReg[8];
                uint32_t b0 = shK[stage][kRowBaseN + 0][swizCol4];
                uint32_t b1 = shK[stage][kRowBaseN + 8][swizCol4];
#pragma unroll
                for (int m = 0; m < 8; ++m) {
                    aReg[m] = shQ[qRowBaseM + m * 8][swizCol4];
                }
#pragma unroll
                for (int m = 0; m < 8; ++m) {
                    asm volatile(
                        "mma.sync.aligned.m8n8k16.row.col.s32.s8.s8.s32 {%0, %1}, {%2}, {%3}, {%0, %1};\n"
                        : "+r"(acc[m][0][0]), "+r"(acc[m][0][1])
                        : "r"(aReg[m]), "r"(b0));
                    asm volatile(
                        "mma.sync.aligned.m8n8k16.row.col.s32.s8.s8.s32 {%0, %1}, {%2}, {%3}, {%0, %1};\n"
                        : "+r"(acc[m][1][0]), "+r"(acc[m][1][1])
                        : "r"(aReg[m]), "r"(b1));
                }
            }

            const int localKeyBase = kt * BK;
            const int lkey00 = localKeyBase + c0;
            const int lkey01 = lkey00 + 1;
            const int lkey10 = localKeyBase + c1;
            const int lkey11 = lkey10 + 1;
            const float kSc00 = writer ? shKScale[stage][c0 + 0] : 0.0f;
            const float kSc01 = writer ? shKScale[stage][c0 + 1] : 0.0f;
            const float kSc10 = writer ? shKScale[stage][c1 + 0] : 0.0f;
            const float kSc11 = writer ? shKScale[stage][c1 + 1] : 0.0f;

#pragma unroll
            for (int m = 0; m < 8; ++m) {
                const float qSc = qScReg[m];
                float s00 = (acc[m][0][0] > 0) ? (float(acc[m][0][0]) * qSc) : 0.0f;
                float s01 = (acc[m][0][1] > 0) ? (float(acc[m][0][1]) * qSc) : 0.0f;
                float s10 = (acc[m][1][0] > 0) ? (float(acc[m][1][0]) * qSc) : 0.0f;
                float s11 = (acc[m][1][1] > 0) ? (float(acc[m][1][1]) * qSc) : 0.0f;
                s00 += __shfl_xor_sync(0xffffffffu, s00, 4); s00 += __shfl_xor_sync(0xffffffffu, s00, 8);
                s01 += __shfl_xor_sync(0xffffffffu, s01, 4); s01 += __shfl_xor_sync(0xffffffffu, s01, 8);
                s10 += __shfl_xor_sync(0xffffffffu, s10, 4); s10 += __shfl_xor_sync(0xffffffffu, s10, 8);
                s11 += __shfl_xor_sync(0xffffffffu, s11, 4); s11 += __shfl_xor_sync(0xffffffffu, s11, 8);

                uint16_t h00 = 0u, h01 = 0u, h10 = 0u, h11 = 0u;
                bool p00 = false, p01 = false, p10 = false, p11 = false;
                if (writer) {
                    const int vLoc = validLocalReg[m];
                    const uint16_t thresh = minCarryReg[m];
                    const half2 hv0 = __floats2half2_rn(fminf(s00 * kSc00, 65504.0f), fminf(s01 * kSc01, 65504.0f));
                    const half2 hv1 = __floats2half2_rn(fminf(s10 * kSc10, 65504.0f), fminf(s11 * kSc11, 65504.0f));
                    const uint32_t b0 = (*reinterpret_cast<const uint32_t *>(&hv0)) & 0x7FFF7FFFu;
                    const uint32_t b1 = (*reinterpret_cast<const uint32_t *>(&hv1)) & 0x7FFF7FFFu;
                    h00 = static_cast<uint16_t>(b0 & 0xFFFFu);
                    h01 = static_cast<uint16_t>(b0 >> 16);
                    h10 = static_cast<uint16_t>(b1 & 0xFFFFu);
                    h11 = static_cast<uint16_t>(b1 >> 16);
                    p00 = (lkey00 < vLoc) && (h00 > thresh);
                    p01 = (lkey01 < vLoc) && (h01 > thresh);
                    p10 = (lkey10 < vLoc) && (h10 > thresh);
                    p11 = (lkey11 < vLoc) && (h11 > thresh);
                }
                if (!__any_sync(0xffffffffu, p00 || p01 || p10 || p11)) continue;

                const uint32_t m00 = __ballot_sync(0xffffffffu, p00) & halfMask;
                const uint32_t m01 = __ballot_sync(0xffffffffu, p01) & halfMask;
                const uint32_t m10 = __ballot_sync(0xffffffffu, p10) & halfMask;
                const uint32_t m11 = __ballot_sync(0xffffffffu, p11) & halfMask;
                const uint32_t c00 = __popc(m00);
                const uint32_t c01 = __popc(m01);
                const uint32_t c10 = __popc(m10);
                const uint32_t tot = c00 + c01 + c10 + __popc(m11);
                const int grow = growReg[m];
                uint32_t base = 0u;
                if (tot > 0u && lane == leader) {
                    base = atomicAdd(&candCount[grow], tot);
                }
                base = __shfl_sync(0xffffffffu, base, leader);
                if (p00) {
                    const uint32_t pos = base + __popc(m00 & laneMaskLt);
                    if (pos < (uint32_t)maxCand) candPacked[uint64_t(grow) * maxCand + pos] = (uint32_t(h00) << 16) | uint32_t(lkey00);
                }
                if (p01) {
                    const uint32_t pos = base + c00 + __popc(m01 & laneMaskLt);
                    if (pos < (uint32_t)maxCand) candPacked[uint64_t(grow) * maxCand + pos] = (uint32_t(h01) << 16) | uint32_t(lkey01);
                }
                if (p10) {
                    const uint32_t pos = base + c00 + c01 + __popc(m10 & laneMaskLt);
                    if (pos < (uint32_t)maxCand) candPacked[uint64_t(grow) * maxCand + pos] = (uint32_t(h10) << 16) | uint32_t(lkey10);
                }
                if (p11) {
                    const uint32_t pos = base + c00 + c01 + c10 + __popc(m11 & laneMaskLt);
                    if (pos < (uint32_t)maxCand) candPacked[uint64_t(grow) * maxCand + pos] = (uint32_t(h11) << 16) | uint32_t(lkey11);
                }
            }

            if (hasNext) {
                const int nxt = stage ^ 1;
                *reinterpret_cast<uint4 *>(&shK[nxt][kRow][kSwizCol4]) = nextKVec;
                if (kC16 == 0) shKScale[nxt][kRow] = nextKSc;
                __syncthreads();
                stage = nxt;
            }
        }
#endif
    }

    // M14-W3: BQ=64, BK=64, 2 CTAs/SM L2-shared IMMA + Warp-Ballot 1-atomic/64-keys uint32 Sparse-Emit!
    // Keeps exact proven BQ=64 K-reuse (2x less K HBM than BQ=32), packs (h<<16)|localKey into uint32_t (2x maxCand=4096
    // in the same scoresH buffer), and emits 0 HBM traffic when cnt==0 under reverse-order newest-first seeding.
    __global__ __launch_bounds__(256, 2) void Qwen4QSAScorePrefillSm75ImmaSparseBq64Kernel(
            const int8_t * __restrict__ qInt8, const float * __restrict__ qScale,
            const int8_t * __restrict__ kInt8Base, Qwen4IndexPages pages,
            const uint16_t * __restrict__ rowMinCarry,
            uint32_t * __restrict__ candPacked, uint32_t * __restrict__ candCount,
            int rows, int blocks, int kOffset, int kLen, int maxCand,
            int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        constexpr int BQ = 64;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 64;
        constexpr int STR4 = 20;

        const int firstRow = blockIdx.x * BQ;
        const int localKeyBase = blockIdx.y * BK;
        const int firstKey = kOffset + localKeyBase;
        if (localKeyBase >= kLen) return;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) union {
            struct {
                uint32_t shQ[BQ * HEADS][STR4]; // 20,480 B
                uint32_t shK[BK][STR4];         //  5,120 B
            } mma;
            uint16_t shOut[BQ][BK];             //  8,192 B (positive half bits)
        } smem;
        __shared__ float shQScale[BQ * HEADS];  //  1,024 B
        __shared__ float shKScale[BK];          //    256 B
        __shared__ int shPageRow[BK];           //    256 B
        __shared__ uint16_t shMinCarry[BQ];     //    128 B

        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;
        const int warpM = warp >> 1;            // 0..3 (16 queries = 64 head-rows = 8 M-tiles)
        const int warpN = warp & 1;             // 0..1 (32 keys = 4 N-tiles)
        const int groupID = lane >> 2;          // 0..7
        const int tidInG = lane & 3;            // 0..3

        if (tid < BK) {
            const int gkey = firstKey + tid;
            const int prow = (localKeyBase + tid < kLen && gkey < blocks) ? pages.Row(gkey) : -1;
            shPageRow[tid] = prow;
            shKScale[tid] = (prow >= 0)
                ? __ldg(reinterpret_cast<const float *>(kInt8Base + pages.Int8ScaleByteOff(uint64_t(prow))))
                : 0.0f;
            const int grow = firstRow + tid;
            shMinCarry[tid] = (grow < rows) ? __ldg(&rowMinCarry[grow]) : 0x7FFFu;
        }
        {
            const int grow = firstRow + (tid >> 2);
            shQScale[tid] = (grow < rows) ? __ldg(&qScale[firstRow * HEADS + tid]) : 0.0f;
        }
        __syncthreads();

        int32_t acc[8][4][2];
#pragma unroll
        for (int m = 0; m < 8; ++m)
#pragma unroll
            for (int n = 0; n < 4; ++n) {
                acc[m][n][0] = 0;
                acc[m][n][1] = 0;
            }

        const int ldRow = tid >> 2;             // 0..63
        const int ldVec4 = tid & 3;             // 0..3
        const int ldCol4 = ldVec4 << 2;

        for (int d = 0; d < DIM; d += KD) {
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int qr = ldRow + s * 64;
                const int grow = firstRow + (qr >> 2);
                uint4 v = make_uint4(0, 0, 0, 0);
                if (grow < rows) {
                    v = __ldg(reinterpret_cast<const uint4 *>(
                        qInt8 + (uint64_t(firstRow) * HEADS + qr) * DIM + d + ldVec4 * 16));
                }
                *reinterpret_cast<uint4 *>(&smem.mma.shQ[qr][ldCol4]) = v;
            }
            {
                const int prow = shPageRow[ldRow];
                uint4 v = make_uint4(0, 0, 0, 0);
                if (prow >= 0) {
                    v = __ldg(reinterpret_cast<const uint4 *>(
                        kInt8Base + pages.Int8RowByteOff(uint64_t(prow)) + d + ldVec4 * 16));
                }
                *reinterpret_cast<uint4 *>(&smem.mma.shK[ldRow][ldCol4]) = v;
            }
            __syncthreads();

#pragma unroll
            for (int kk = 0; kk < 4; ++kk) {
                const int col4 = kk * 4 + tidInG;
                uint32_t aReg[8];
                uint32_t bReg[4];
#pragma unroll
                for (int m = 0; m < 8; ++m) {
                    aReg[m] = smem.mma.shQ[warpM * 64 + m * 8 + groupID][col4];
                }
#pragma unroll
                for (int n = 0; n < 4; ++n) {
                    bReg[n] = smem.mma.shK[warpN * 32 + n * 8 + groupID][col4];
                }
#pragma unroll
                for (int m = 0; m < 8; ++m) {
#pragma unroll
                    for (int n = 0; n < 4; ++n) {
                        asm volatile(
                            "mma.sync.aligned.m8n8k16.row.col.s32.s8.s8.s32 {%0, %1}, {%2}, {%3}, {%0, %1};\n"
                            : "+r"(acc[m][n][0]), "+r"(acc[m][n][1])
                            : "r"(aReg[m]), "r"(bReg[n]));
                    }
                }
            }
            __syncthreads();
        }

        const bool writer = ((lane & 12) == 0);
#pragma unroll
        for (int m = 0; m < 8; ++m) {
            const float qSc = shQScale[warpM * 64 + m * 8 + groupID];
            const int r = warpM * 16 + m * 2 + (lane >> 4);
#pragma unroll
            for (int n = 0; n < 4; ++n) {
                float s0 = (acc[m][n][0] > 0) ? (float(acc[m][n][0]) * qSc) : 0.0f;
                float s1 = (acc[m][n][1] > 0) ? (float(acc[m][n][1]) * qSc) : 0.0f;
                s0 += __shfl_xor_sync(0xffffffffu, s0, 4);
                s0 += __shfl_xor_sync(0xffffffffu, s0, 8);
                s1 += __shfl_xor_sync(0xffffffffu, s1, 4);
                s1 += __shfl_xor_sync(0xffffffffu, s1, 8);
                if (writer) {
                    const int c = warpN * 32 + n * 8 + tidInG * 2;
                    const float v0 = fminf(s0 * shKScale[c + 0], 65504.0f);
                    const float v1 = fminf(s1 * shKScale[c + 1], 65504.0f);
                    const half2 hv = __floats2half2_rn(v0, v1);
                    const uint32_t bits = *reinterpret_cast<const uint32_t *>(&hv);
                    *reinterpret_cast<uint32_t *>(&smem.shOut[r][c]) = bits & 0x7FFF7FFFu;
                }
            }
        }
        __syncthreads();

        // Warp-aggregated coalesced sparse emit: 8 warps x 8 rows, 1 LDS.32 + <=1 atomicAdd per 64-key row!
        const uint32_t laneMaskLt = (1u << lane) - 1u;
        const int lkey0 = localKeyBase + (lane << 1);
        const int lkey1 = lkey0 + 1;
#pragma unroll
        for (int rs = 0; rs < 8; ++rs) {
            const int r = warp * 8 + rs;
            const int grow = firstRow + r;
            if (grow >= rows) continue;
            const int valid = queryStart < 0
                ? blocks : min(blocks, (queryStart + grow + 1) / compressRatio);
            const int validLocal = min(kLen, max(0, valid - kOffset));
            const uint16_t thresh = shMinCarry[r];
            const uint32_t pair = *reinterpret_cast<const uint32_t *>(&smem.shOut[r][lane << 1]);
            const uint16_t h0 = static_cast<uint16_t>(pair & 0xFFFFu);
            const uint16_t h1 = static_cast<uint16_t>(pair >> 16);
            const bool p0 = (lkey0 < validLocal) && (h0 > thresh);
            const bool p1 = (lkey1 < validLocal) && (h1 > thresh);
            const uint32_t m0 = __ballot_sync(0xffffffffu, p0);
            const uint32_t m1 = __ballot_sync(0xffffffffu, p1);
            const uint32_t c0 = __popc(m0);
            const uint32_t cnt = c0 + __popc(m1);
            if (cnt == 0u) continue;
            uint32_t base = 0u;
            if (lane == 0) base = atomicAdd(&candCount[grow], cnt);
            base = __shfl_sync(0xffffffffu, base, 0);
            if (p0) {
                const uint32_t pos = base + __popc(m0 & laneMaskLt);
                if (pos < (uint32_t)maxCand) {
                    candPacked[uint64_t(grow) * maxCand + pos] = (uint32_t(h0) << 16) | uint32_t(lkey0);
                }
            }
            if (p1) {
                const uint32_t pos = base + c0 + __popc(m1 & laneMaskLt);
                if (pos < (uint32_t)maxCand) {
                    candPacked[uint64_t(grow) * maxCand + pos] = (uint32_t(h1) << 16) | uint32_t(lkey1);
                }
            }
        }
#endif
    }
    // Computes sin/cos ONCE per token (4x fewer trig ops) with precomputed SMEM invFreq[32].
    __global__ __launch_bounds__(256, 4) void Qwen4PrepareIndexerVec8Kernel(
            const half * __restrict__ packed, const float * __restrict__ weight,
            const float * __restrict__ positions, half * __restrict__ queryOut,
            half * __restrict__ rawKeyOut, int sequence, int posStride,
            int heads, int rotary, float eps, float theta) {
        constexpr int CH = 128;
        __shared__ float shInvFreq[64];
        __shared__ float shWeight[CH];
        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;
        const int halfRot = rotary >> 1;
        if (tid < halfRot) {
            shInvFreq[tid] = static_cast<float>(1.0 / ::pow(static_cast<double>(theta),
                                                            static_cast<double>(2 * tid) / static_cast<double>(rotary)));
        }
        if (tid < CH) {
            shWeight[tid] = weight[tid];
        }
        __syncthreads();

        const int token = blockIdx.x * 8 + warp;
        if (token >= sequence) return;

        const half *tokIn = packed + size_t(token) * (heads + 1) * CH;
        // 1. Copy rawKey (head == heads) vectorized (32 lanes x 4 halves = 128 halves)
        reinterpret_cast<uint2 *>(rawKeyOut + size_t(token) * CH)[lane] =
            __ldg(reinterpret_cast<const uint2 *>(tokIn + size_t(heads) * CH) + lane);

        // 2. Compute sin/cos ONCE for this token across all heads (rotary == 64 -> halfRot == 32 -> 1 per lane!)
        const float pos = float(int(__ldg(&positions[token])));
        float c0 = 1.0f, s0 = 0.0f;
        if (lane < halfRot) {
            __sincosf(pos * shInvFreq[lane], &s0, &c0);
        }

        // 3. RMSNorm + RoPE for each query head of this token (4 heads)
        __shared__ half shNorm[8][CH];
        half *myNorm = shNorm[warp];
        half2 *myNorm2 = reinterpret_cast<half2 *>(myNorm);
        for (int h = 0; h < heads; ++h) {
            const half2 *in2 = reinterpret_cast<const half2 *>(tokIn + size_t(h) * CH);
            const float2 v0 = __half22float2(__ldg(&in2[lane]));
            const float2 v1 = __half22float2(__ldg(&in2[lane + 32]));
            float sum0 = v0.x * v0.x + v0.y * v0.y;
            float sum1 = v1.x * v1.x + v1.y * v1.y;
#pragma unroll
            for (int off = 16; off > 0; off >>= 1) {
                sum0 += __shfl_down_sync(0xffffffffu, sum0, off);
                sum1 += __shfl_down_sync(0xffffffffu, sum1, off);
            }
            float sc = (lane == 0) ? rsqrtf((sum0 + sum1) * (1.0f / 128.0f) + eps) : 0.0f;
            sc = __shfl_sync(0xffffffffu, sc, 0);
            myNorm2[lane] = __floats2half2_rn(v0.x * sc * shWeight[lane * 2],
                                             v0.y * sc * shWeight[lane * 2 + 1]);
            myNorm2[lane + 32] = __floats2half2_rn(v1.x * sc * shWeight[(lane + 32) * 2],
                                                   v1.y * sc * shWeight[(lane + 32) * 2 + 1]);
            __syncwarp();
            half *outH = queryOut + (size_t(token) * heads + h) * CH;
            if (lane < halfRot) {
                const float x = __half2float(myNorm[lane]);
                const float y = __half2float(myNorm[lane + halfRot]);
                outH[lane] = __float2half_rn(__fmaf_rn(x, c0, -__fmul_rn(y, s0)));
                outH[lane + halfRot] = __float2half_rn(__fmaf_rn(x, s0, __fmul_rn(y, c0)));
            }
            for (int col = rotary + lane; col < CH; col += 32) {
                outH[col] = myNorm[col];
            }
            __syncwarp();
        }
    }

    // SM75 WMMA FP16 QSA score prefill: 16 queries (64 head-rows) x 64 keys, 4 warps.
    // Exploits SM75 m16n16k16 accumulator layout where lanes differing by xor 4 & xor 8
    // hold the 4 heads of the same query and key column, enabling register-only ReLU+sum.
    __global__ __launch_bounds__(128, 4) void Qwen4QSAScorePrefillSm75Kernel(
            const half * __restrict__ query, const float * __restrict__ compressedKeys,
            Qwen4IndexPages pages, float * __restrict__ scores,
            int rows, int blocks, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        using namespace nvcuda;
        constexpr int BQ = 16;
        constexpr int BK = 64;
        constexpr int HEADS = 4;
        constexpr int DIM = 128;
        constexpr int KD = 32;
        constexpr int STR = KD + 8;

        const int firstRow = blockIdx.y * BQ;
        const int firstKey = blockIdx.x * BK;
        if (queryStart >= 0 && firstKey >= (queryStart + min(rows, firstRow + BQ)) / compressRatio)
            return;

        __shared__ __align__(32) half shQ[BQ * HEADS][STR];
        __shared__ __align__(32) half shK[BK][STR];
        __shared__ int shPageRow[BK];

        const int tid = threadIdx.x;
        const int warp = tid >> 5;
        const int lane = tid & 31;

        if (tid < BK) {
            const int gkey = firstKey + tid;
            shPageRow[tid] = gkey < blocks ? pages.Row(gkey) : -1;
        }
        __syncthreads();

        wmma::fragment<wmma::accumulator, 16, 16, 16, float> acc[4];
#pragma unroll
        for (int j = 0; j < 4; ++j) wmma::fill_fragment(acc[j], 0.0f);

        const int qRow0 = tid >> 2;
        const int qCol = (tid & 3) << 3;
        const int kRow0 = tid >> 3;
        const int kCol = (tid & 7) << 2;

        for (int d = 0; d < DIM; d += KD) {
#pragma unroll
            for (int s = 0; s < 2; ++s) {
                const int qr = qRow0 + s * 32;
                const int grow = firstRow + (qr >> 2);
                if (grow < rows) {
                    *reinterpret_cast<uint4 *>(&shQ[qr][qCol]) =
                        *reinterpret_cast<const uint4 *>(query + (uint64_t(firstRow) * HEADS + qr) * DIM + d + qCol);
                } else {
                    *reinterpret_cast<uint4 *>(&shQ[qr][qCol]) = make_uint4(0, 0, 0, 0);
                }
            }
#pragma unroll
            for (int s = 0; s < 4; ++s) {
                const int kr = kRow0 + s * 16;
                const int prow = shPageRow[kr];
                if (prow >= 0) {
                    *reinterpret_cast<uint2 *>(&shK[kr][kCol]) =
                        pages.LoadHalf4(compressedKeys, uint64_t(prow) * DIM + d + kCol);
                } else {
                    *reinterpret_cast<uint2 *>(&shK[kr][kCol]) = make_uint2(0, 0);
                }
            }
            __syncthreads();

#pragma unroll
            for (int kk = 0; kk < KD; kk += 16) {
                wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> qa;
                wmma::load_matrix_sync(qa, &shQ[warp * 16][kk], STR);
#pragma unroll
                for (int j = 0; j < 4; ++j) {
                    wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> kb;
                    wmma::load_matrix_sync(kb, &shK[j * 16][kk], STR);
                    wmma::mma_sync(acc[j], qa, kb, acc[j]);
                }
            }
            __syncthreads();
        }

        constexpr float invSqrtDim = 0.08838834764831845f;
        const int qBase = firstRow + warp * 4 + (lane >> 4);
        const int qHi = qBase + 2;
        const int valid0 = (qBase < rows)
            ? (queryStart < 0 ? blocks : min(blocks, (queryStart + qBase + 1) / compressRatio)) : 0;
        const int valid2 = (qHi < rows)
            ? (queryStart < 0 ? blocks : min(blocks, (queryStart + qHi + 1) / compressRatio)) : 0;
        float *out0 = (qBase < rows) ? (scores + uint64_t(qBase) * blocks) : nullptr;
        float *out2 = (qHi < rows) ? (scores + uint64_t(qHi) * blocks) : nullptr;
        const int colOff = (lane & 3) * 2;
        const bool writer = ((lane & 12) == 0);

#pragma unroll
        for (int j = 0; j < 4; ++j) {
            float r0c0 = fmaxf(acc[j].x[0], 0.f);
            float r0c1 = fmaxf(acc[j].x[1], 0.f);
            float r8c0 = fmaxf(acc[j].x[2], 0.f);
            float r8c1 = fmaxf(acc[j].x[3], 0.f);
            float r0c8 = fmaxf(acc[j].x[4], 0.f);
            float r0c9 = fmaxf(acc[j].x[5], 0.f);
            float r8c8 = fmaxf(acc[j].x[6], 0.f);
            float r8c9 = fmaxf(acc[j].x[7], 0.f);
#pragma unroll
            for (int off = 4; off <= 8; off <<= 1) {
                r0c0 += __shfl_xor_sync(0xffffffffu, r0c0, off);
                r0c1 += __shfl_xor_sync(0xffffffffu, r0c1, off);
                r8c0 += __shfl_xor_sync(0xffffffffu, r8c0, off);
                r8c1 += __shfl_xor_sync(0xffffffffu, r8c1, off);
                r0c8 += __shfl_xor_sync(0xffffffffu, r0c8, off);
                r0c9 += __shfl_xor_sync(0xffffffffu, r0c9, off);
                r8c8 += __shfl_xor_sync(0xffffffffu, r8c8, off);
                r8c9 += __shfl_xor_sync(0xffffffffu, r8c9, off);
            }
            if (writer) {
                const int baseKey = firstKey + j * 16 + colOff;
                if (out0) {
                    if (baseKey + 0 < valid0) out0[baseKey + 0] = r0c0 * invSqrtDim;
                    if (baseKey + 1 < valid0) out0[baseKey + 1] = r0c1 * invSqrtDim;
                    if (baseKey + 8 < valid0) out0[baseKey + 8] = r0c8 * invSqrtDim;
                    if (baseKey + 9 < valid0) out0[baseKey + 9] = r0c9 * invSqrtDim;
                }
                if (out2) {
                    if (baseKey + 0 < valid2) out2[baseKey + 0] = r8c0 * invSqrtDim;
                    if (baseKey + 1 < valid2) out2[baseKey + 1] = r8c1 * invSqrtDim;
                    if (baseKey + 8 < valid2) out2[baseKey + 8] = r8c8 * invSqrtDim;
                    if (baseKey + 9 < valid2) out2[baseKey + 9] = r8c9 * invSqrtDim;
                }
            }
        }
#endif
    }

    __device__ __forceinline__ uint32_t Qwen4QSAOrderedFloatBits(
            float value) {
        uint32_t bits = __float_as_uint(value);
        return (bits & 0x80000000u) ? ~bits : (bits | 0x80000000u);
    }

    // Cache a decode row in registers across the four radix passes and
    // compaction. Each warp owns a contiguous block range and reads adjacent
    // scores in each iteration. cachedItems == 0 handles arbitrary row sizes.
    template <int cachedItems, int threads = 256>
    __device__ __forceinline__ void Qwen4QSARadixSelectRow(
            const float *row, int32_t *output, int rowBlocks, int selectedK) {
        constexpr int warps = threads / 32;
        const int lane = threadIdx.x % 32;
        const int warp = threadIdx.x / 32;
        if (rowBlocks <= selectedK) {
            for (int block = threadIdx.x; block < selectedK;
                 block += blockDim.x) {
                output[block] = block < rowBlocks ? block : -1;
            }
            return;
        }

        const int items = cachedItems > 0
            ? cachedItems : (rowBlocks + blockDim.x - 1) / blockDim.x;
        const int begin = warp * items * 32 + lane;
        uint32_t keys[cachedItems > 0 ? cachedItems : 1];
#pragma unroll
        for (int item = 0; item < cachedItems; item++) {
            const int block = begin + item * 32;
            keys[item] = block < rowBlocks
                ? Qwen4QSAOrderedFloatBits(row[block]) : 0u;
        }
        auto keyAt = [&](int item) {
            const int block = begin + item * 32;
            return cachedItems > 0 ? keys[item] : (block < rowBlocks
                ? Qwen4QSAOrderedFloatBits(row[block]) : 0u);
        };
        // Private warp histograms avoid inter-warp atomic contention.
        __shared__ uint32_t histogram[warps][256];
        __shared__ uint32_t prefix;
        __shared__ uint32_t remaining;
        __shared__ uint32_t foundUnique;
        __shared__ typename cub::BlockScan<uint32_t, threads>::TempStorage scan;
        __shared__ uint32_t warpHigher[warps];
        __shared__ uint32_t warpEqual[warps];
        __shared__ uint32_t warpPivotChosen[warps];
        __shared__ uint32_t warpOutputOffset[warps];
        if (threadIdx.x == 0) {
            prefix = 0;
            remaining = selectedK;
            foundUnique = 0;
        }
        __syncthreads();
        // Expanding all radix passes also keeps their derived keys live and
        // causes large register spills at long-context capacities.
#pragma unroll 1
        for (int round = 0; round < 4; round++) {
#pragma unroll
            for (int i = threadIdx.x; i < warps * 256; i += threads) {
                histogram[i / 256][i % 256] = 0;
            }
            __syncthreads();
            const int shift = 24 - round * 8;
            const uint32_t mask = round == 0
                ? 0u : (~0u << (32 - round * 8));
            const uint32_t currentPrefix = prefix;
#pragma unroll
            for (int item = 0; item < items; item++) {
                const int block = begin + item * 32;
                const uint32_t ordered = keyAt(item);
                if (block < rowBlocks &&
                    (ordered & mask) == currentPrefix) {
                    atomicAdd(
                        &histogram[warp][(ordered >> shift) & 0xffu], 1u);
                }
            }
            __syncthreads();
            const int bucket = 255 - threadIdx.x;
            const uint32_t currentRemaining = remaining;
            uint32_t count = 0;
            if (threadIdx.x < 256) {
#pragma unroll
                for (int w = 0; w < warps; w++) {
                    count += histogram[w][bucket];
                }
            }
            uint32_t higher;
            cub::BlockScan<uint32_t, threads>(scan).ExclusiveSum(count, higher);
            if (higher < currentRemaining &&
                higher + count >= currentRemaining) {
                prefix = currentPrefix | ((uint32_t)bucket << shift);
                remaining = currentRemaining - higher;
                if (count == 1 && round < 3) foundUnique = 1;
            }
            __syncthreads();
            if (foundUnique) {
                const uint32_t nextMask = ~0u << shift;
                const uint32_t target = prefix;
                __syncthreads(); // All warps read the same prefix before publishing the full key.
#pragma unroll
                for (int item = 0; item < items; item++) {
                    const int block = begin + item * 32;
                    if (block < rowBlocks) {
                        const uint32_t ordered = keyAt(item);
                        if ((ordered & nextMask) == target) {
                            prefix = ordered;
                        }
                    }
                }
                __syncthreads();
                break;
            }
        }

        const uint32_t pivot = prefix;
        uint32_t higher = 0;
        uint32_t equal = 0;
#pragma unroll
        for (int item = 0; item < items; item++) {
            const int block = begin + item * 32;
            const uint32_t ordered = keyAt(item);
            higher += block < rowBlocks && ordered > pivot;
            equal += block < rowBlocks && ordered == pivot;
        }
#pragma unroll
        for (int offset = 16; offset > 0; offset /= 2) {
            higher += __shfl_down_sync(0xffffffffu, higher, offset);
            equal += __shfl_down_sync(0xffffffffu, equal, offset);
        }
        if (lane == 0) {
            warpHigher[warp] = higher;
            warpEqual[warp] = equal;
        }
        __syncthreads();
        if (threadIdx.x == 0) {
            uint32_t higherTotal = 0;
#pragma unroll
            for (int w = 0; w < warps; w++) {
                higherTotal += warpHigher[w];
            }
            uint32_t pivotRemaining = selectedK - higherTotal;
            uint32_t outputOffset = 0;
#pragma unroll
            for (int w = 0; w < warps; w++) {
                const uint32_t chosen = min(warpEqual[w], pivotRemaining);
                warpPivotChosen[w] = chosen;
                warpOutputOffset[w] = outputOffset;
                outputOffset += warpHigher[w] + chosen;
                pivotRemaining -= chosen;
            }
        }
        __syncthreads();

        // Compact in physical cache order. Earlier block ids win pivot ties,
        // both across warps and across successive ballots within a warp.
        uint32_t outputOffset = warpOutputOffset[warp];
        uint32_t pivotRemaining = warpPivotChosen[warp];
        const uint32_t lowerLanes = (1u << lane) - 1u;
#pragma unroll
        for (int item = 0; item < items; item++) {
            const int block = begin + item * 32;
            const uint32_t ordered = keyAt(item);
            const uint32_t equalMask = __ballot_sync(
                0xffffffffu, block < rowBlocks && ordered == pivot);
            const bool chosen = block < rowBlocks &&
                (ordered > pivot ||
                 (ordered == pivot &&
                  __popc(equalMask & lowerLanes) < pivotRemaining));
            const uint32_t chosenMask = __ballot_sync(0xffffffffu, chosen);
            if (chosen) {
                output[outputOffset + __popc(chosenMask & lowerLanes)] = block;
            }
            outputOffset += __popc(chosenMask);
            pivotRemaining -= min(pivotRemaining, (uint32_t)__popc(equalMask));
        }
    }

    template <int cachedItems, int threads = 256>
    __global__ __launch_bounds__(threads) void Qwen4QSARadixSelectKernel(
            const float *scores, int32_t *selectedBlocks,
            int rows, int blocks, int selectedK,
            int queryStart, int compressRatio,
            const int32_t *decodeMeta) {
        const int rowIndex = blockIdx.x;
        if (rowIndex >= rows) {
            return;
        }
        const float *row = scores + (uint64_t)rowIndex * blocks;
        int32_t *output = selectedBlocks +
                          (uint64_t)rowIndex * selectedK;
        const int dynamicQueryStart =
            queryStart == -2 && decodeMeta != nullptr
                ? decodeMeta[0] : queryStart;
        const int rowBlocks = dynamicQueryStart >= 0
            ? (dynamicQueryStart + rowIndex + 1) / compressRatio
            : (decodeMeta == nullptr
                ? blocks : (decodeMeta[0] + 1) / compressRatio);
        Qwen4QSARadixSelectRow<cachedItems, threads>(row, output, rowBlocks, selectedK);
    }

    // M10D-1: 0-spill 2-Pass FP16 TopK (2048-bin 11-bit hist + direct emit + 16-subbin refinement + SMEM ascending sort)
    // Eliminates STACK:200..608 local-memory spills and cuts 256K QSA RadixSelect by >15x!
    __global__ __launch_bounds__(256, 3) void Qwen4QSAHalfTopK2PassKernel(
            const half * __restrict__ scores, int32_t * __restrict__ selectedBlocks,
            int rows, int scoreStride, int blocks, int selectedK,
            int queryStart, int compressRatio) {
        const int rowIndex = blockIdx.x;
        if (rowIndex >= rows) return;
        const int tid = threadIdx.x;
        const int rowBlocks = queryStart >= 0
            ? min(blocks, (queryStart + rowIndex + 1) / compressRatio) : blocks;
        int32_t *output = selectedBlocks + (uint64_t)rowIndex * selectedK;

        if (rowBlocks <= selectedK) {
            for (int b = tid; b < selectedK; b += 256) {
                output[b] = b < rowBlocks ? b : -1;
            }
            return;
        }

        const uint16_t *row = reinterpret_cast<const uint16_t *>(scores + (uint64_t)rowIndex * scoreStride);
        constexpr int NBINS = 2048;
        __shared__ uint32_t hist[NBINS];    // 8,192 B (reused as candIdx/candSub in Pass 2)
        __shared__ int32_t shOut[512];      // 2,048 B (used when selectedK <= 512 for ascending sort)
        __shared__ uint32_t subHist[16];
        __shared__ uint32_t shPivotBin;
        __shared__ uint32_t shGreaterCount;
        __shared__ uint32_t shWritePos;
        __shared__ uint32_t shPivotVal;
        __shared__ uint32_t shCandCount;
        __shared__ typename cub::BlockScan<uint32_t, 256>::TempStorage scan;

#pragma unroll
        for (int i = tid; i < NBINS; i += 256) hist[i] = 0u;
        if (tid < 16) subHist[tid] = 0u;
        if (tid == 0) {
            shPivotBin = 0u; shGreaterCount = 0u; shWritePos = 0u;
            shPivotVal = 0u; shCandCount = 0u;
        }
        __syncthreads();

        // Pass 1: Coalesced uint4 (8 halfs) scan -> 11-bit histogram (skip v==0 for zero bucket-0 contention)
        const int vecCount = rowBlocks >> 3;
        const uint4 *rowVec = reinterpret_cast<const uint4 *>(row);
        uint32_t nzCount = 0u;
        for (int vi = tid; vi < vecCount; vi += 256) {
            const uint4 v = rowVec[vi];
            const uint32_t words[4] = {v.x, v.y, v.z, v.w};
#pragma unroll
            for (int k = 0; k < 4; ++k) {
                const uint32_t lo = words[k] & 0x7FFFu;
                const uint32_t hi = (words[k] >> 16) & 0x7FFFu;
                if (lo > 0u) { atomicAdd(&hist[lo >> 4], 1u); nzCount++; }
                if (hi > 0u) { atomicAdd(&hist[hi >> 4], 1u); nzCount++; }
            }
        }
        for (int i = (vecCount << 3) + tid; i < rowBlocks; i += 256) {
            const uint32_t val = row[i] & 0x7FFFu;
            if (val > 0u) { atomicAdd(&hist[val >> 4], 1u); nzCount++; }
        }
        uint32_t totNz = 0u;
        cub::BlockScan<uint32_t, 256>(scan).InclusiveSum(nzCount, totNz);
        __syncthreads();
        if (tid == 255) {
            hist[0] += (uint32_t)rowBlocks - totNz;
        }
        __syncthreads();

        // Find pivotBin in descending order (2047 down to 0)
        uint32_t chunkSum = 0u;
        const int bStart = (255 - tid) * 8;
#pragma unroll
        for (int k = 7; k >= 0; --k) chunkSum += hist[bStart + k];
        uint32_t excl = 0u;
        cub::BlockScan<uint32_t, 256>(scan).ExclusiveSum(chunkSum, excl);
        if (excl < (uint32_t)selectedK && excl + chunkSum >= (uint32_t)selectedK) {
            uint32_t acc = excl;
            for (int k = 7; k >= 0; --k) {
                const uint32_t c = hist[bStart + k];
                if (acc + c >= (uint32_t)selectedK) {
                    shPivotBin = (uint32_t)(bStart + k);
                    shGreaterCount = acc;
                    break;
                }
                acc += c;
            }
        }
        __syncthreads();

        const uint32_t pivotBin = shPivotBin;
        const uint32_t pivotThresh = pivotBin << 4;
        const uint32_t pivotEnd = pivotThresh + 16u;
        const uint32_t pivotBinCount = hist[pivotBin];
        const uint32_t remInBin = (uint32_t)selectedK - shGreaterCount;
        const bool exactBin = (remInBin == pivotBinCount);
        const bool canBuffer = (!exactBin) && (pivotBinCount <= 1024u);
        const bool useSmemOut = (selectedK <= 512);
        int32_t *dstOut = useSmemOut ? shOut : output;
        int32_t *candIdx = reinterpret_cast<int32_t *>(hist);
        uint32_t *candSub = hist + 1024;
        __syncthreads();

        auto handlePass2 = [&](uint32_t val, int idx) {
            if (val >= pivotEnd || (exactBin && val >= pivotThresh)) {
                const uint32_t pos = atomicAdd(&shWritePos, 1u);
                if (pos < (uint32_t)selectedK) dstOut[pos] = idx;
            } else if (!exactBin && val >= pivotThresh) {
                const uint32_t sub = val & 15u;
                atomicAdd(&subHist[sub], 1u);
                if (canBuffer) {
                    const uint32_t cpos = atomicAdd(&shCandCount, 1u);
                    if (cpos < 1024u) { candIdx[cpos] = idx; candSub[cpos] = sub; }
                }
            }
        };

        for (int vi = tid; vi < vecCount; vi += 256) {
            const uint4 v = rowVec[vi];
            const uint32_t words[4] = {v.x, v.y, v.z, v.w};
            const int base = vi << 3;
#pragma unroll
            for (int k = 0; k < 4; ++k) {
                handlePass2(words[k] & 0x7FFFu, base + k * 2);
                handlePass2((words[k] >> 16) & 0x7FFFu, base + k * 2 + 1);
            }
        }
        for (int i = (vecCount << 3) + tid; i < rowBlocks; i += 256) {
            handlePass2(row[i] & 0x7FFFu, i);
        }
        __syncthreads();

        if (!exactBin) {
            if (tid == 0) {
                uint32_t acc = 0u;
                for (int s = 15; s >= 0; --s) {
                    const uint32_t c = subHist[s];
                    if (acc + c >= remInBin) {
                        shPivotVal = pivotThresh + (uint32_t)s;
                        break;
                    }
                    acc += c;
                }
            }
            __syncthreads();

            const uint32_t pivotVal = shPivotVal;
            const uint32_t pivotSub = pivotVal & 15u;

            if (canBuffer) {
                const uint32_t nCand = min(shCandCount, 1024u);
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (candSub[i] > pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) dstOut[pos] = candIdx[i];
                    }
                }
                __syncthreads();
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (candSub[i] == pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) dstOut[pos] = candIdx[i];
                    }
                }
            } else {
                auto handlePass3Gt = [&](uint32_t val, int idx) {
                    if (val > pivotVal && val < pivotEnd) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) dstOut[pos] = idx;
                    }
                };
                for (int vi = tid; vi < vecCount; vi += 256) {
                    const uint4 v = rowVec[vi];
                    const uint32_t words[4] = {v.x, v.y, v.z, v.w};
                    const int base = vi << 3;
#pragma unroll
                    for (int k = 0; k < 4; ++k) {
                        handlePass3Gt(words[k] & 0x7FFFu, base + k * 2);
                        handlePass3Gt((words[k] >> 16) & 0x7FFFu, base + k * 2 + 1);
                    }
                }
                for (int i = (vecCount << 3) + tid; i < rowBlocks; i += 256) {
                    handlePass3Gt(row[i] & 0x7FFFu, i);
                }
                __syncthreads();
                volatile uint32_t *vWritePos = &shWritePos;
                for (int vi = tid; vi < vecCount; vi += 256) {
                    if (*vWritePos >= (uint32_t)selectedK) break;
                    const uint4 v = rowVec[vi];
                    const uint32_t words[4] = {v.x, v.y, v.z, v.w};
                    const int base = vi << 3;
#pragma unroll
                    for (int k = 0; k < 4; ++k) {
                        if ((words[k] & 0x7FFFu) == pivotVal) {
                            const uint32_t pos = atomicAdd(&shWritePos, 1u);
                            if (pos < (uint32_t)selectedK) dstOut[pos] = base + k * 2;
                        }
                        if (((words[k] >> 16) & 0x7FFFu) == pivotVal) {
                            const uint32_t pos = atomicAdd(&shWritePos, 1u);
                            if (pos < (uint32_t)selectedK) dstOut[pos] = base + k * 2 + 1;
                        }
                    }
                }
                for (int i = (vecCount << 3) + tid; i < rowBlocks; i += 256) {
                    if (*vWritePos >= (uint32_t)selectedK) break;
                    if ((row[i] & 0x7FFFu) == pivotVal) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) dstOut[pos] = i;
                    }
                }
            }
            __syncthreads();
        }

        if (useSmemOut) {
            if (tid >= selectedK) shOut[tid] = 0x7fffffff;
            if (tid + 256 >= selectedK) shOut[tid + 256] = 0x7fffffff;
            __syncthreads();
            // 9-stage bitonic sort in SMEM -> strictly ascending block IDs for KV L2/TLB locality & determinism
            for (int k = 2; k <= 512; k <<= 1) {
                for (int j = k >> 1; j > 0; j >>= 1) {
                    const int lowMask = j - 1;
                    const int lo = ((tid & ~lowMask) << 1) | (tid & lowMask);
                    const int hi = lo | j;
                    const bool asc = ((lo & k) == 0);
                    const int32_t a = shOut[lo];
                    const int32_t b = shOut[hi];
                    if (asc ? (a > b) : (a < b)) {
                        shOut[lo] = b;
                        shOut[hi] = a;
                    }
                    __syncthreads();
                }
            }
            if (tid < selectedK) output[tid] = shOut[tid];
            if (tid + 256 < selectedK) output[tid + 256] = shOut[tid + 256];
        }
    }

    // M13-F: Streaming K-Chunked 2-Pass FP16 TopK (selectedK <= 512, 0 spills).
    // Merges previous chunk top-K carry (carryScoresIn, carryIdxIn) with new chunk scores[0..newCount).
    // Enables constant 32 MiB workspace & tileRows=512 at 1M context (14x fewer K_idx reads)!
    __global__ __launch_bounds__(256, 3) void Qwen4QSAHalfTopKChunkKernel(
            const half * __restrict__ scores,
            const uint16_t * __restrict__ carryScoresIn, const int32_t * __restrict__ carryIdxIn,
            uint16_t * __restrict__ carryScoresOut, int32_t * __restrict__ carryIdxOut,
            int32_t * __restrict__ selectedBlocks,
            int rows, int scoreStride, int blocks, int kOffset, int kLen,
            int selectedK, int queryStart, int compressRatio, int isLastChunk,
            uint16_t * __restrict__ rowMinCarryOut = nullptr) {
        const int rowIndex = blockIdx.x;
        if (rowIndex >= rows) return;
        const int tid = threadIdx.x;
        const int rowBlocks = queryStart >= 0
            ? min(blocks, (queryStart + rowIndex + 1) / compressRatio) : blocks;
        const int prevTotal = (carryScoresIn != nullptr) ? min(rowBlocks, kOffset) : 0;
        const int carryCount = min(selectedK, prevTotal);
        const int newCount = max(0, min(kLen, rowBlocks - kOffset));
        const int totalItems = carryCount + newCount;

        const uint16_t *row = reinterpret_cast<const uint16_t *>(scores + uint64_t(rowIndex) * scoreStride);
        const uint16_t *cScoresIn = carryScoresIn ? (carryScoresIn + uint64_t(rowIndex) * selectedK) : nullptr;
        const int32_t *cIdxIn = carryIdxIn ? (carryIdxIn + uint64_t(rowIndex) * selectedK) : nullptr;
        uint16_t *cScoresOut = carryScoresOut ? (carryScoresOut + uint64_t(rowIndex) * selectedK) : nullptr;
        int32_t *cIdxOut = carryIdxOut ? (carryIdxOut + uint64_t(rowIndex) * selectedK) : nullptr;
        int32_t *output = selectedBlocks ? (selectedBlocks + uint64_t(rowIndex) * selectedK) : nullptr;

        if (totalItems <= selectedK) {
            if (isLastChunk) {
                for (int b = tid; b < selectedK; b += 256) {
                    output[b] = b < rowBlocks ? b : -1;
                }
            } else {
                for (int i = tid; i < carryCount; i += 256) {
                    cIdxOut[i] = cIdxIn[i];
                    cScoresOut[i] = cScoresIn[i];
                }
                for (int i = tid; i < newCount; i += 256) {
                    cIdxOut[carryCount + i] = kOffset + i;
                    cScoresOut[carryCount + i] = row[i] & 0x7FFFu;
                }
                if (rowMinCarryOut && tid == 0) rowMinCarryOut[rowIndex] = 0u;
            }
            return;
        }

        __shared__ uint32_t hist[2048];     // 8,192 B (reused as candIdx/candSub in Pass 2)
        __shared__ int32_t shOut[512];      // 2,048 B
        __shared__ uint16_t shOutScore[512];// 1,024 B
        __shared__ uint32_t subHist[16];
        __shared__ uint32_t shPivotBin;
        __shared__ uint32_t shGreaterCount;
        __shared__ uint32_t shWritePos;
        __shared__ uint32_t shPivotVal;
        __shared__ uint32_t shCandCount;
        __shared__ uint32_t shMinCarry;
        __shared__ uint32_t shWarpMin[8];
        __shared__ typename cub::BlockScan<uint32_t, 256>::TempStorage scan;

        auto emitCarryOnly = [&]() {
            if (!isLastChunk) {
                for (int i = tid; i < selectedK; i += 256) {
                    cIdxOut[i] = cIdxIn[i];
                    cScoresOut[i] = cScoresIn[i];
                }
                return;
            }
            if (tid < selectedK) shOut[tid] = cIdxIn[tid];
            else shOut[tid] = 0x7fffffff;
            if (tid + 256 < selectedK) shOut[tid + 256] = cIdxIn[tid + 256];
            else shOut[tid + 256] = 0x7fffffff;
            __syncthreads();
            for (int k = 2; k <= 512; k <<= 1) {
                for (int j = k >> 1; j > 0; j >>= 1) {
                    const int lowMask = j - 1;
                    const int lo = ((tid & ~lowMask) << 1) | (tid & lowMask);
                    const int hi = lo | j;
                    const bool asc = ((lo & k) == 0);
                    const int32_t a = shOut[lo], b = shOut[hi];
                    if (asc ? (a > b) : (a < b)) { shOut[lo] = b; shOut[hi] = a; }
                    __syncthreads();
                }
            }
            if (tid < selectedK) output[tid] = shOut[tid];
            if (tid + 256 < selectedK) output[tid + 256] = shOut[tid + 256];
        };

        if (newCount == 0 && carryCount == selectedK) {
            emitCarryOnly();
            return;
        }

        // M14-W1: Compute minCarry when carry is full so Pass 1 skips all val <= minCarry (cuts >95% SMEM atomics
        // and early-exits Pass 2/3 completely on chunks where no new block beats minCarry!).
        uint32_t pruneMin = 0u;
        if (carryCount == selectedK && cScoresIn != nullptr) {
            uint32_t locMin = 0x7FFFu;
            for (int i = tid; i < selectedK; i += 256) {
                locMin = min(locMin, uint32_t(cScoresIn[i] & 0x7FFFu));
            }
#pragma unroll
            for (int off = 16; off > 0; off >>= 1) {
                locMin = min(locMin, __shfl_down_sync(0xffffffffu, locMin, off));
            }
            const int lane = tid & 31;
            const int warp = tid >> 5;
            if (lane == 0) shWarpMin[warp] = locMin;
            __syncthreads();
            if (tid == 0) {
                uint32_t m = shWarpMin[0];
#pragma unroll
                for (int w = 1; w < 8; ++w) m = min(m, shWarpMin[w]);
                shMinCarry = m;
            }
            __syncthreads();
            pruneMin = shMinCarry;
        }
        const bool usePrune = (carryCount == selectedK && pruneMin > 0u);

#pragma unroll
        for (int i = tid; i < 2048; i += 256) hist[i] = 0u;
        if (tid < 16) subHist[tid] = 0u;
        if (tid == 0) {
            shPivotBin = 0u; shGreaterCount = 0u; shWritePos = 0u;
            shPivotVal = 0u; shCandCount = 0u;
        }
        __syncthreads();

        const int vecCount = newCount >> 3;
        const uint4 *rowVec = reinterpret_cast<const uint4 *>(row);
        uint32_t nzCount = 0u;
        uint32_t newAbove = 0u;
        if (usePrune) {
            for (int vi = tid; vi < vecCount; vi += 256) {
                const uint4 v = rowVec[vi];
                const uint32_t words[4] = {v.x, v.y, v.z, v.w};
#pragma unroll
                for (int k = 0; k < 4; ++k) {
                    const uint32_t lo = words[k] & 0x7FFFu;
                    const uint32_t hi = (words[k] >> 16) & 0x7FFFu;
                    if (lo > pruneMin) { atomicAdd(&hist[lo >> 4], 1u); newAbove++; }
                    if (hi > pruneMin) { atomicAdd(&hist[hi >> 4], 1u); newAbove++; }
                }
            }
            for (int i = (vecCount << 3) + tid; i < newCount; i += 256) {
                const uint32_t val = row[i] & 0x7FFFu;
                if (val > pruneMin) { atomicAdd(&hist[val >> 4], 1u); newAbove++; }
            }
            if (!__syncthreads_or(newAbove != 0u)) {
                emitCarryOnly();
                return;
            }
            for (int i = tid; i < carryCount; i += 256) {
                const uint32_t val = cScoresIn[i] & 0x7FFFu;
                atomicAdd(&hist[val >> 4], 1u);
            }
            __syncthreads();
        } else {
            for (int vi = tid; vi < vecCount; vi += 256) {
                const uint4 v = rowVec[vi];
                const uint32_t words[4] = {v.x, v.y, v.z, v.w};
#pragma unroll
                for (int k = 0; k < 4; ++k) {
                    const uint32_t lo = words[k] & 0x7FFFu;
                    const uint32_t hi = (words[k] >> 16) & 0x7FFFu;
                    if (lo > 0u) { atomicAdd(&hist[lo >> 4], 1u); nzCount++; }
                    if (hi > 0u) { atomicAdd(&hist[hi >> 4], 1u); nzCount++; }
                }
            }
            for (int i = (vecCount << 3) + tid; i < newCount; i += 256) {
                const uint32_t val = row[i] & 0x7FFFu;
                if (val > 0u) { atomicAdd(&hist[val >> 4], 1u); nzCount++; }
            }
            for (int i = tid; i < carryCount; i += 256) {
                const uint32_t val = cScoresIn[i] & 0x7FFFu;
                if (val > 0u) { atomicAdd(&hist[val >> 4], 1u); nzCount++; }
            }
            uint32_t totNz = 0u;
            cub::BlockScan<uint32_t, 256>(scan).InclusiveSum(nzCount, totNz);
            __syncthreads();
            if (tid == 255) {
                hist[0] += (uint32_t)totalItems - totNz;
            }
            __syncthreads();
        }

        uint32_t chunkSum = 0u;
        const int bStart = (255 - tid) * 8;
#pragma unroll
        for (int k = 7; k >= 0; --k) chunkSum += hist[bStart + k];
        uint32_t excl = 0u;
        cub::BlockScan<uint32_t, 256>(scan).ExclusiveSum(chunkSum, excl);
        if (excl < (uint32_t)selectedK && excl + chunkSum >= (uint32_t)selectedK) {
            uint32_t acc = excl;
            for (int k = 7; k >= 0; --k) {
                const uint32_t c = hist[bStart + k];
                if (acc + c >= (uint32_t)selectedK) {
                    shPivotBin = (uint32_t)(bStart + k);
                    shGreaterCount = acc;
                    break;
                }
                acc += c;
            }
        }
        __syncthreads();

        const uint32_t pivotBin = shPivotBin;
        const uint32_t pivotThresh = pivotBin << 4;
        const uint32_t pivotEnd = pivotThresh + 16u;
        const uint32_t pivotBinCount = hist[pivotBin];
        const uint32_t remInBin = (uint32_t)selectedK - shGreaterCount;
        const bool exactBin = (remInBin == pivotBinCount);
        const bool canBuffer = (!exactBin) && (pivotBinCount <= 1024u);
        int32_t *candIdx = reinterpret_cast<int32_t *>(hist);
        uint32_t *candSub = hist + 1024;
        __syncthreads();

        auto handlePass2 = [&](uint32_t val, int gidx) {
            if (val >= pivotEnd || (exactBin && val >= pivotThresh)) {
                const uint32_t pos = atomicAdd(&shWritePos, 1u);
                if (pos < (uint32_t)selectedK) {
                    shOut[pos] = gidx;
                    shOutScore[pos] = static_cast<uint16_t>(val);
                }
            } else if (!exactBin && val >= pivotThresh) {
                const uint32_t sub = val & 15u;
                atomicAdd(&subHist[sub], 1u);
                if (canBuffer) {
                    const uint32_t cpos = atomicAdd(&shCandCount, 1u);
                    if (cpos < 1024u) { candIdx[cpos] = gidx; candSub[cpos] = sub; }
                }
            }
        };

        for (int vi = tid; vi < vecCount; vi += 256) {
            const uint4 v = rowVec[vi];
            const uint32_t words[4] = {v.x, v.y, v.z, v.w};
            const int base = kOffset + (vi << 3);
#pragma unroll
            for (int k = 0; k < 4; ++k) {
                const uint32_t lo = words[k] & 0x7FFFu;
                const uint32_t hi = (words[k] >> 16) & 0x7FFFu;
                if (!usePrune || lo > pruneMin) handlePass2(lo, base + k * 2);
                if (!usePrune || hi > pruneMin) handlePass2(hi, base + k * 2 + 1);
            }
        }
        for (int i = (vecCount << 3) + tid; i < newCount; i += 256) {
            const uint32_t val = row[i] & 0x7FFFu;
            if (!usePrune || val > pruneMin) handlePass2(val, kOffset + i);
        }
        for (int i = tid; i < carryCount; i += 256) {
            handlePass2(cScoresIn[i] & 0x7FFFu, cIdxIn[i]);
        }
        __syncthreads();

        if (!exactBin) {
            if (tid == 0) {
                uint32_t acc = 0u;
                for (int s = 15; s >= 0; --s) {
                    const uint32_t c = subHist[s];
                    if (acc + c >= remInBin) {
                        shPivotVal = pivotThresh + (uint32_t)s;
                        break;
                    }
                    acc += c;
                }
            }
            __syncthreads();

            const uint32_t pivotVal = shPivotVal;
            const uint32_t pivotSub = pivotVal & 15u;

            if (canBuffer) {
                const uint32_t nCand = min(shCandCount, 1024u);
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (candSub[i] > pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOut[pos] = candIdx[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotThresh + candSub[i]);
                        }
                    }
                }
                __syncthreads();
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (candSub[i] == pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOut[pos] = candIdx[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                        }
                    }
                }
            } else {
                auto handlePass3Gt = [&](uint32_t val, int gidx) {
                    if (val > pivotVal && val < pivotEnd) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOut[pos] = gidx;
                            shOutScore[pos] = static_cast<uint16_t>(val);
                        }
                    }
                };
                for (int vi = tid; vi < vecCount; vi += 256) {
                    const uint4 v = rowVec[vi];
                    const uint32_t words[4] = {v.x, v.y, v.z, v.w};
                    const int base = kOffset + (vi << 3);
#pragma unroll
                    for (int k = 0; k < 4; ++k) {
                        handlePass3Gt(words[k] & 0x7FFFu, base + k * 2);
                        handlePass3Gt((words[k] >> 16) & 0x7FFFu, base + k * 2 + 1);
                    }
                }
                for (int i = (vecCount << 3) + tid; i < newCount; i += 256) {
                    handlePass3Gt(row[i] & 0x7FFFu, kOffset + i);
                }
                for (int i = tid; i < carryCount; i += 256) {
                    handlePass3Gt(cScoresIn[i] & 0x7FFFu, cIdxIn[i]);
                }
                __syncthreads();
                volatile uint32_t *vWritePos = &shWritePos;
                if (!usePrune || pivotVal > pruneMin) {
                    for (int vi = tid; vi < vecCount; vi += 256) {
                        if (*vWritePos >= (uint32_t)selectedK) break;
                        const uint4 v = rowVec[vi];
                        const uint32_t words[4] = {v.x, v.y, v.z, v.w};
                        const int base = kOffset + (vi << 3);
#pragma unroll
                        for (int k = 0; k < 4; ++k) {
                            if ((words[k] & 0x7FFFu) == pivotVal) {
                                const uint32_t pos = atomicAdd(&shWritePos, 1u);
                                if (pos < (uint32_t)selectedK) {
                                    shOut[pos] = base + k * 2;
                                    shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                                }
                            }
                            if (((words[k] >> 16) & 0x7FFFu) == pivotVal) {
                                const uint32_t pos = atomicAdd(&shWritePos, 1u);
                                if (pos < (uint32_t)selectedK) {
                                    shOut[pos] = base + k * 2 + 1;
                                    shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                                }
                            }
                        }
                    }
                    for (int i = (vecCount << 3) + tid; i < newCount; i += 256) {
                        if (*vWritePos >= (uint32_t)selectedK) break;
                        if ((row[i] & 0x7FFFu) == pivotVal) {
                            const uint32_t pos = atomicAdd(&shWritePos, 1u);
                            if (pos < (uint32_t)selectedK) {
                                shOut[pos] = kOffset + i;
                                shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                            }
                        }
                    }
                }
                for (int i = tid; i < carryCount; i += 256) {
                    if (*vWritePos >= (uint32_t)selectedK) break;
                    if ((cScoresIn[i] & 0x7FFFu) == pivotVal) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOut[pos] = cIdxIn[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                        }
                    }
                }
            }
            __syncthreads();
        }

        if (!isLastChunk) {
            uint32_t locMin = 0x7FFFu;
            if (tid < selectedK) {
                cIdxOut[tid] = shOut[tid];
                cScoresOut[tid] = shOutScore[tid];
                locMin = min(locMin, uint32_t(shOutScore[tid] & 0x7FFFu));
            }
            if (tid + 256 < selectedK) {
                cIdxOut[tid + 256] = shOut[tid + 256];
                cScoresOut[tid + 256] = shOutScore[tid + 256];
                locMin = min(locMin, uint32_t(shOutScore[tid + 256] & 0x7FFFu));
            }
            if (rowMinCarryOut) {
#pragma unroll
                for (int off = 16; off > 0; off >>= 1) {
                    locMin = min(locMin, __shfl_down_sync(0xffffffffu, locMin, off));
                }
                if ((tid & 31) == 0) shWarpMin[tid >> 5] = locMin;
                __syncthreads();
                if (tid == 0) {
                    uint32_t m = shWarpMin[0];
#pragma unroll
                    for (int w = 1; w < 8; ++w) m = min(m, shWarpMin[w]);
                    rowMinCarryOut[rowIndex] = static_cast<uint16_t>(m);
                }
            }
            return;
        }

        if (tid >= selectedK) shOut[tid] = 0x7fffffff;
        if (tid + 256 >= selectedK) shOut[tid + 256] = 0x7fffffff;
        __syncthreads();
        for (int k = 2; k <= 512; k <<= 1) {
            for (int j = k >> 1; j > 0; j >>= 1) {
                const int lowMask = j - 1;
                const int lo = ((tid & ~lowMask) << 1) | (tid & lowMask);
                const int hi = lo | j;
                const bool asc = ((lo & k) == 0);
                const int32_t a = shOut[lo];
                const int32_t b = shOut[hi];
                if (asc ? (a > b) : (a < b)) {
                    shOut[lo] = b;
                    shOut[hi] = a;
                }
                __syncthreads();
            }
        }
        if (tid < selectedK) output[tid] = shOut[tid];
        if (tid + 256 < selectedK) output[tid + 256] = shOut[tid + 256];
    }

    // M14-W2: Zero-host-sync GPU-side exact fallback for any row that overflows maxCand in Sparse-Emit IMMA.
    // Exits on instruction 1 (<3 us) whenever candCount[row] <= maxCand (99.99% of calls!).
    __global__ __launch_bounds__(256, 2) void Qwen4QSAOverflowRecomputeKernel(
            const int8_t * __restrict__ qInt8, const float * __restrict__ qScale,
            const int8_t * __restrict__ kInt8Base, Qwen4IndexPages pages,
            uint16_t * __restrict__ carryScores, int32_t * __restrict__ carryIdx,
            uint16_t * __restrict__ rowMinCarry, uint32_t * __restrict__ candCount,
            int rows, int blocks, int kOffset, int kLen, int maxCand,
            int selectedK, int queryStart, int compressRatio) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ >= 750
        const int rowIndex = blockIdx.x;
        if (rowIndex >= rows || candCount[rowIndex] <= (uint32_t)maxCand) return;
        const int tid = threadIdx.x;
        const int rowBlocks = queryStart >= 0
            ? min(blocks, (queryStart + rowIndex + 1) / compressRatio) : blocks;
        if (rowBlocks <= selectedK) {
            if (tid == 0) candCount[rowIndex] = 0u;
            return;
        }
        const int newCount = max(0, min(kLen, rowBlocks - kOffset));
        if (newCount <= 0) {
            if (tid == 0) candCount[rowIndex] = 0u;
            return;
        }

        __shared__ int32_t shQ[4][32];        //   512 B
        __shared__ float shQSc[4];            //    16 B
        __shared__ uint32_t hist[2048];       // 8,192 B
        __shared__ int32_t shCIdx[512];       // 2,048 B
        __shared__ uint16_t shCScore[512];    // 1,024 B
        __shared__ int32_t shOutIdx[512];     // 2,048 B
        __shared__ uint16_t shOutScore[512];  // 1,024 B
        __shared__ uint64_t shSubCand[256];   // 2,048 B
        __shared__ uint32_t subHist[16];
        __shared__ uint32_t shSubCnt;
        __shared__ uint32_t shPivotBin;
        __shared__ uint32_t shGreaterCount;
        __shared__ uint32_t shWritePos;
        __shared__ uint32_t shPivotVal;
        __shared__ uint32_t shCandCount;
        __shared__ uint32_t shWarpMin[8];
        __shared__ uint32_t shCurMin;
        __shared__ typename cub::BlockScan<uint32_t, 256>::TempStorage scan;

        if (tid < 128) {
            shQ[tid >> 5][tid & 31] = reinterpret_cast<const int32_t *>(qInt8 + uint64_t(rowIndex) * 512)[tid];
        }
        if (tid < 4) shQSc[tid] = qScale[uint64_t(rowIndex) * 4 + tid];
        uint16_t *cScores = carryScores + uint64_t(rowIndex) * selectedK;
        int32_t *cIdx = carryIdx + uint64_t(rowIndex) * selectedK;
        if (tid < selectedK) { shCIdx[tid] = cIdx[tid]; shCScore[tid] = cScores[tid] & 0x7FFFu; }
        if (tid + 256 < selectedK) { shCIdx[tid + 256] = cIdx[tid + 256]; shCScore[tid + 256] = cScores[tid + 256] & 0x7FFFu; }
        if (tid == 0) shCurMin = rowMinCarry[rowIndex] & 0x7FFFu;
        __syncthreads();

        for (int subOff = 0; subOff < newCount; subOff += 256) {
            if (tid == 0) shSubCnt = 0u;
            __syncthreads();
            const uint32_t curMin = shCurMin;
            const int j = subOff + tid;
            if (j < newCount) {
                const int gkey = kOffset + j;
                const int prow = pages.Row(gkey);
                const int32_t *kRow4 = reinterpret_cast<const int32_t *>(kInt8Base + pages.Int8RowByteOff(uint64_t(prow)));
                int32_t d0 = 0, d1 = 0, d2 = 0, d3 = 0;
#pragma unroll 4
                for (int w = 0; w < 32; ++w) {
                    const int32_t kv = __ldg(&kRow4[w]);
                    d0 = __dp4a(shQ[0][w], kv, d0);
                    d1 = __dp4a(shQ[1][w], kv, d1);
                    d2 = __dp4a(shQ[2][w], kv, d2);
                    d3 = __dp4a(shQ[3][w], kv, d3);
                }
                float s = 0.0f;
                if (d0 > 0) s += float(d0) * shQSc[0];
                if (d1 > 0) s += float(d1) * shQSc[1];
                if (d2 > 0) s += float(d2) * shQSc[2];
                if (d3 > 0) s += float(d3) * shQSc[3];
                const float kSc = __ldg(reinterpret_cast<const float *>(kInt8Base + pages.Int8ScaleByteOff(uint64_t(prow))));
                const uint32_t hVal = __half_as_ushort(__float2half_rn(fminf(s * kSc, 65504.0f))) & 0x7FFFu;
                if (hVal > curMin) {
                    const uint32_t pos = atomicAdd(&shSubCnt, 1u);
                    if (pos < 256u) shSubCand[pos] = (uint64_t(hVal) << 32) | uint32_t(gkey);
                }
            }
            __syncthreads();
            const uint32_t nSub = shSubCnt;
            if (nSub == 0u) continue;

            // Merge selectedK carry + nSub (total <= 768 <= 1024 -> canBuffer is always true!)
#pragma unroll
            for (int i = tid; i < 2048; i += 256) hist[i] = 0u;
            if (tid < 16) subHist[tid] = 0u;
            if (tid == 0) {
                shPivotBin = 0u; shGreaterCount = 0u; shWritePos = 0u;
                shPivotVal = 0u; shCandCount = 0u;
            }
            __syncthreads();

            if (tid < selectedK) atomicAdd(&hist[shCScore[tid] >> 4], 1u);
            if (tid + 256 < selectedK) atomicAdd(&hist[shCScore[tid + 256] >> 4], 1u);
            if ((uint32_t)tid < nSub) {
                const uint32_t v = static_cast<uint32_t>(shSubCand[tid] >> 32);
                atomicAdd(&hist[v >> 4], 1u);
            }
            __syncthreads();

            uint32_t chunkSum = 0u;
            const int bStart = (255 - tid) * 8;
#pragma unroll
            for (int k = 7; k >= 0; --k) chunkSum += hist[bStart + k];
            uint32_t excl = 0u;
            cub::BlockScan<uint32_t, 256>(scan).ExclusiveSum(chunkSum, excl);
            if (excl < (uint32_t)selectedK && excl + chunkSum >= (uint32_t)selectedK) {
                uint32_t acc = excl;
                for (int k = 7; k >= 0; --k) {
                    const uint32_t c = hist[bStart + k];
                    if (acc + c >= (uint32_t)selectedK) {
                        shPivotBin = (uint32_t)(bStart + k);
                        shGreaterCount = acc;
                        break;
                    }
                    acc += c;
                }
            }
            __syncthreads();

            const uint32_t pivotBin = shPivotBin;
            const uint32_t pivotThresh = pivotBin << 4;
            const uint32_t pivotEnd = pivotThresh + 16u;
            const uint32_t pivotBinCount = hist[pivotBin];
            const uint32_t remInBin = (uint32_t)selectedK - shGreaterCount;
            const bool exactBin = (remInBin == pivotBinCount);
            int32_t *candIdxBuf = reinterpret_cast<int32_t *>(hist);
            uint32_t *candSubBuf = hist + 1024;
            __syncthreads();

            auto handleItem = [&](uint32_t val, int32_t gidx) {
                if (val >= pivotEnd || (exactBin && val >= pivotThresh)) {
                    const uint32_t pos = atomicAdd(&shWritePos, 1u);
                    if (pos < (uint32_t)selectedK) { shOutIdx[pos] = gidx; shOutScore[pos] = static_cast<uint16_t>(val); }
                } else if (!exactBin && val >= pivotThresh) {
                    const uint32_t sub = val & 15u;
                    atomicAdd(&subHist[sub], 1u);
                    const uint32_t cpos = atomicAdd(&shCandCount, 1u);
                    if (cpos < 1024u) { candIdxBuf[cpos] = gidx; candSubBuf[cpos] = sub; }
                }
            };
            if (tid < selectedK) handleItem(shCScore[tid], shCIdx[tid]);
            if (tid + 256 < selectedK) handleItem(shCScore[tid + 256], shCIdx[tid + 256]);
            if ((uint32_t)tid < nSub) {
                const uint64_t pk = shSubCand[tid];
                handleItem(static_cast<uint32_t>(pk >> 32), static_cast<int32_t>(pk & 0xFFFFFFFFULL));
            }
            __syncthreads();

            if (!exactBin) {
                if (tid == 0) {
                    uint32_t acc = 0u;
                    for (int s = 15; s >= 0; --s) {
                        const uint32_t c = subHist[s];
                        if (acc + c >= remInBin) { shPivotVal = pivotThresh + (uint32_t)s; break; }
                        acc += c;
                    }
                }
                __syncthreads();
                const uint32_t pivotVal = shPivotVal;
                const uint32_t pivotSub = pivotVal & 15u;
                const uint32_t nCand = min(shCandCount, 1024u);
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (candSubBuf[i] > pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOutIdx[pos] = candIdxBuf[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotThresh + candSubBuf[i]);
                        }
                    }
                }
                __syncthreads();
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (candSubBuf[i] == pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOutIdx[pos] = candIdxBuf[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                        }
                    }
                }
                __syncthreads();
            }

            uint32_t locMin = 0x7FFFu;
            if (tid < selectedK) {
                shCIdx[tid] = shOutIdx[tid];
                shCScore[tid] = shOutScore[tid];
                locMin = min(locMin, uint32_t(shOutScore[tid]));
            }
            if (tid + 256 < selectedK) {
                shCIdx[tid + 256] = shOutIdx[tid + 256];
                shCScore[tid + 256] = shOutScore[tid + 256];
                locMin = min(locMin, uint32_t(shOutScore[tid + 256]));
            }
#pragma unroll
            for (int off = 16; off > 0; off >>= 1) locMin = min(locMin, __shfl_down_sync(0xffffffffu, locMin, off));
            if ((tid & 31) == 0) shWarpMin[tid >> 5] = locMin;
            __syncthreads();
            if (tid == 0) {
                uint32_t m = shWarpMin[0];
#pragma unroll
                for (int w = 1; w < 8; ++w) m = min(m, shWarpMin[w]);
                shCurMin = m;
            }
            __syncthreads();
        }

        if (tid < selectedK) { cIdx[tid] = shCIdx[tid]; cScores[tid] = shCScore[tid]; }
        if (tid + 256 < selectedK) { cIdx[tid + 256] = shCIdx[tid + 256]; cScores[tid + 256] = shCScore[tid + 256]; }
        if (tid == 0) {
            rowMinCarry[rowIndex] = static_cast<uint16_t>(shCurMin);
            candCount[rowIndex] = 0u;
        }
#endif
    }

    // M14-W3: In-place Sparse Candidate Top-K Merge (merges 512 carry + nCand <= 4096 uint32 packed candidates).
    // Instant O(1) early-exit when nCand == 0 (no copy!).
    __global__ __launch_bounds__(256, 3) void Qwen4QSAHalfTopKCandMergeKernel(
            const uint32_t * __restrict__ candPacked, const uint32_t * __restrict__ candCount,
            uint16_t * __restrict__ carryScores, int32_t * __restrict__ carryIdx,
            uint16_t * __restrict__ rowMinCarry, int32_t * __restrict__ selectedBlocks,
            int rows, int blocks, int kOffset, int maxCand, int selectedK,
            int queryStart, int compressRatio, int isLastChunk) {
        const int rowIndex = blockIdx.x;
        if (rowIndex >= rows) return;
        const int tid = threadIdx.x;
        const int rowBlocks = queryStart >= 0
            ? min(blocks, (queryStart + rowIndex + 1) / compressRatio) : blocks;
        int32_t *output = selectedBlocks ? (selectedBlocks + uint64_t(rowIndex) * selectedK) : nullptr;
        if (rowBlocks <= selectedK) {
            if (isLastChunk) {
                for (int b = tid; b < selectedK; b += 256) output[b] = b < rowBlocks ? b : -1;
            }
            return;
        }

        const uint32_t nCand = min(candCount[rowIndex], (uint32_t)maxCand);
        uint16_t *cScores = carryScores + uint64_t(rowIndex) * selectedK;
        int32_t *cIdx = carryIdx + uint64_t(rowIndex) * selectedK;

        if (nCand == 0u && !isLastChunk) return;

        __shared__ uint32_t hist[2048];      // 8,192 B (reused as candIdx/candSub)
        __shared__ int32_t shCIdx[512];      // 2,048 B
        __shared__ uint16_t shCScore[512];   // 1,024 B
        __shared__ int32_t shOut[512];       // 2,048 B
        __shared__ uint16_t shOutScore[512]; // 1,024 B
        __shared__ uint32_t subHist[16];
        __shared__ uint32_t shPivotBin;
        __shared__ uint32_t shGreaterCount;
        __shared__ uint32_t shWritePos;
        __shared__ uint32_t shPivotVal;
        __shared__ uint32_t shCandCount;
        __shared__ uint32_t shWarpMin[8];
        __shared__ typename cub::BlockScan<uint32_t, 256>::TempStorage scan;

        auto sortAndEmit = [&]() {
            if (tid >= selectedK) shOut[tid] = 0x7fffffff;
            if (tid + 256 >= selectedK) shOut[tid + 256] = 0x7fffffff;
            __syncthreads();
            for (int k = 2; k <= 512; k <<= 1) {
                for (int j = k >> 1; j > 0; j >>= 1) {
                    const int lowMask = j - 1;
                    const int lo = ((tid & ~lowMask) << 1) | (tid & lowMask);
                    const int hi = lo | j;
                    const bool asc = ((lo & k) == 0);
                    const int32_t a = shOut[lo], b = shOut[hi];
                    if (asc ? (a > b) : (a < b)) { shOut[lo] = b; shOut[hi] = a; }
                    __syncthreads();
                }
            }
            if (tid < selectedK) output[tid] = shOut[tid];
            if (tid + 256 < selectedK) output[tid + 256] = shOut[tid + 256];
        };

        if (nCand == 0u) {
            if (tid < selectedK) shOut[tid] = cIdx[tid];
            if (tid + 256 < selectedK) shOut[tid + 256] = cIdx[tid + 256];
            sortAndEmit();
            return;
        }

        const uint32_t *myCands = candPacked + uint64_t(rowIndex) * maxCand;
#pragma unroll
        for (int i = tid; i < 2048; i += 256) hist[i] = 0u;
        if (tid < 16) subHist[tid] = 0u;
        if (tid == 0) {
            shPivotBin = 0u; shGreaterCount = 0u; shWritePos = 0u;
            shPivotVal = 0u; shCandCount = 0u;
        }
        if (tid < selectedK) { shCIdx[tid] = cIdx[tid]; shCScore[tid] = cScores[tid] & 0x7FFFu; }
        if (tid + 256 < selectedK) { shCIdx[tid + 256] = cIdx[tid + 256]; shCScore[tid + 256] = cScores[tid + 256] & 0x7FFFu; }
        __syncthreads();

        if (tid < selectedK) atomicAdd(&hist[shCScore[tid] >> 4], 1u);
        if (tid + 256 < selectedK) atomicAdd(&hist[shCScore[tid + 256] >> 4], 1u);
        for (uint32_t i = tid; i < nCand; i += 256) {
            const uint32_t val = (myCands[i] >> 16) & 0x7FFFu;
            atomicAdd(&hist[val >> 4], 1u);
        }
        __syncthreads();

        uint32_t chunkSum = 0u;
        const int bStart = (255 - tid) * 8;
#pragma unroll
        for (int k = 7; k >= 0; --k) chunkSum += hist[bStart + k];
        uint32_t excl = 0u;
        cub::BlockScan<uint32_t, 256>(scan).ExclusiveSum(chunkSum, excl);
        if (excl < (uint32_t)selectedK && excl + chunkSum >= (uint32_t)selectedK) {
            uint32_t acc = excl;
            for (int k = 7; k >= 0; --k) {
                const uint32_t c = hist[bStart + k];
                if (acc + c >= (uint32_t)selectedK) {
                    shPivotBin = (uint32_t)(bStart + k);
                    shGreaterCount = acc;
                    break;
                }
                acc += c;
            }
        }
        __syncthreads();

        const uint32_t pivotBin = shPivotBin;
        const uint32_t pivotThresh = pivotBin << 4;
        const uint32_t pivotEnd = pivotThresh + 16u;
        const uint32_t pivotBinCount = hist[pivotBin];
        const uint32_t remInBin = (uint32_t)selectedK - shGreaterCount;
        const bool exactBin = (remInBin == pivotBinCount);
        const bool canBuffer = (!exactBin) && (pivotBinCount <= 1024u);
        int32_t *candIdxBuf = reinterpret_cast<int32_t *>(hist);
        uint32_t *candSubBuf = hist + 1024;
        __syncthreads();

        auto handlePass2 = [&](uint32_t val, int32_t gidx) {
            if (val >= pivotEnd || (exactBin && val >= pivotThresh)) {
                const uint32_t pos = atomicAdd(&shWritePos, 1u);
                if (pos < (uint32_t)selectedK) { shOut[pos] = gidx; shOutScore[pos] = static_cast<uint16_t>(val); }
            } else if (!exactBin && val >= pivotThresh) {
                const uint32_t sub = val & 15u;
                atomicAdd(&subHist[sub], 1u);
                if (canBuffer) {
                    const uint32_t cpos = atomicAdd(&shCandCount, 1u);
                    if (cpos < 1024u) { candIdxBuf[cpos] = gidx; candSubBuf[cpos] = sub; }
                }
            }
        };

        if (tid < selectedK) handlePass2(shCScore[tid], shCIdx[tid]);
        if (tid + 256 < selectedK) handlePass2(shCScore[tid + 256], shCIdx[tid + 256]);
        for (uint32_t i = tid; i < nCand; i += 256) {
            const uint32_t pk = myCands[i];
            handlePass2((pk >> 16) & 0x7FFFu, kOffset + int32_t(pk & 0xFFFFu));
        }
        __syncthreads();

        if (!exactBin) {
            if (tid == 0) {
                uint32_t acc = 0u;
                for (int s = 15; s >= 0; --s) {
                    const uint32_t c = subHist[s];
                    if (acc + c >= remInBin) { shPivotVal = pivotThresh + (uint32_t)s; break; }
                    acc += c;
                }
            }
            __syncthreads();

            const uint32_t pivotVal = shPivotVal;
            const uint32_t pivotSub = pivotVal & 15u;
            if (canBuffer) {
                const uint32_t nBuf = min(shCandCount, 1024u);
                for (uint32_t i = tid; i < nBuf; i += 256) {
                    if (candSubBuf[i] > pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOut[pos] = candIdxBuf[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotThresh + candSubBuf[i]);
                        }
                    }
                }
                __syncthreads();
                for (uint32_t i = tid; i < nBuf; i += 256) {
                    if (candSubBuf[i] == pivotSub) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) {
                            shOut[pos] = candIdxBuf[i];
                            shOutScore[pos] = static_cast<uint16_t>(pivotVal);
                        }
                    }
                }
            } else {
                auto handleGt = [&](uint32_t val, int32_t gidx) {
                    if (val > pivotVal && val < pivotEnd) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) { shOut[pos] = gidx; shOutScore[pos] = static_cast<uint16_t>(val); }
                    }
                };
                if (tid < selectedK) handleGt(shCScore[tid], shCIdx[tid]);
                if (tid + 256 < selectedK) handleGt(shCScore[tid + 256], shCIdx[tid + 256]);
                for (uint32_t i = tid; i < nCand; i += 256) {
                    const uint32_t pk = myCands[i];
                    handleGt((pk >> 16) & 0x7FFFu, kOffset + int32_t(pk & 0xFFFFu));
                }
                __syncthreads();
                volatile uint32_t *vWritePos = &shWritePos;
                auto handleEq = [&](uint32_t val, int32_t gidx) {
                    if (*vWritePos < (uint32_t)selectedK && val == pivotVal) {
                        const uint32_t pos = atomicAdd(&shWritePos, 1u);
                        if (pos < (uint32_t)selectedK) { shOut[pos] = gidx; shOutScore[pos] = static_cast<uint16_t>(pivotVal); }
                    }
                };
                if (tid < selectedK) handleEq(shCScore[tid], shCIdx[tid]);
                if (tid + 256 < selectedK) handleEq(shCScore[tid + 256], shCIdx[tid + 256]);
                for (uint32_t i = tid; i < nCand; i += 256) {
                    if (*vWritePos >= (uint32_t)selectedK) break;
                    const uint32_t pk = myCands[i];
                    handleEq((pk >> 16) & 0x7FFFu, kOffset + int32_t(pk & 0xFFFFu));
                }
            }
            __syncthreads();
        }

        if (!isLastChunk) {
            uint32_t locMin = 0x7FFFu;
            if (tid < selectedK) {
                cIdx[tid] = shOut[tid];
                cScores[tid] = shOutScore[tid];
                locMin = min(locMin, uint32_t(shOutScore[tid] & 0x7FFFu));
            }
            if (tid + 256 < selectedK) {
                cIdx[tid + 256] = shOut[tid + 256];
                cScores[tid + 256] = shOutScore[tid + 256];
                locMin = min(locMin, uint32_t(shOutScore[tid + 256] & 0x7FFFu));
            }
#pragma unroll
            for (int off = 16; off > 0; off >>= 1) locMin = min(locMin, __shfl_down_sync(0xffffffffu, locMin, off));
            if ((tid & 31) == 0) shWarpMin[tid >> 5] = locMin;
            __syncthreads();
            if (tid == 0) {
                uint32_t m = shWarpMin[0];
#pragma unroll
                for (int w = 1; w < 8; ++w) m = min(m, shWarpMin[w]);
                rowMinCarry[rowIndex] = static_cast<uint16_t>(m);
            }
            return;
        }
        sortAndEmit();
    }

    __global__ void Qwen4QSAExpandIndicesKernel(
            const int32_t *selectedBlocks, int32_t *indices,
            int rows, int selectedK, int compressRatio,
            int completeBlocks, int keyLength, int outputWidth,
            int queryStart, const int32_t *decodeMeta,
            const int32_t *pageTable = nullptr, int pageLen = 0) {
        const int dynamicQueryStart =
            queryStart == -2 && decodeMeta != nullptr
                ? decodeMeta[0] : queryStart;
        if (decodeMeta != nullptr) {
            keyLength = decodeMeta[0] + 1;
            completeBlocks = keyLength / compressRatio;
        }
        const uint64_t total = (uint64_t)rows * outputWidth;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int row = item / outputWidth;
            const int column = item - (uint64_t)row * outputWidth;
            const int visibleLength = dynamicQueryStart >= 0
                ? dynamicQueryStart + row + 1 : keyLength;
            const int rowBlocks = dynamicQueryStart >= 0
                ? visibleLength / compressRatio : completeBlocks;
            const int selectedTokens = min(selectedK, rowBlocks) *
                                       compressRatio;
            if (column < selectedTokens) {
                const int block = selectedBlocks[
                    (uint64_t)row * selectedK + column / compressRatio];
                indices[item] = block * compressRatio +
                                column % compressRatio;
            } else {
                const int tail = column - selectedTokens;
                const int remainder = visibleLength -
                                      rowBlocks * compressRatio;
                indices[item] = tail < remainder
                    ? rowBlocks * compressRatio + tail : -1;
            }
            if (pageTable != nullptr && indices[item] >= 0) {
                const int token = indices[item];
                indices[item] = pageTable[token / pageLen] * pageLen + token % pageLen;
            }
        }
    }

    template <typename T>
    __global__ void Qwen4QSAFillMaskKernel(T *mask, uint64_t count) {
        for (uint64_t index = (uint64_t)blockIdx.x * blockDim.x +
                              threadIdx.x;
             index < count; index += (uint64_t)blockDim.x * gridDim.x) {
            mask[index] = Qwen4CudaFromFloat<T>(1.0f);
        }
    }

    template <typename T>
    __global__ void Qwen4QSAScatterMaskKernel(
            const int32_t *indices, T *mask, int rows,
            int width, int keyLength) {
        const int count = rows * width;
        for (int index = blockIdx.x * blockDim.x + threadIdx.x;
             index < count; index += blockDim.x * gridDim.x) {
            const int row = index / width;
            const int token = indices[index];
            if (token >= 0 && token < keyLength) {
                mask[(uint64_t)row * keyLength + token] =
                    Qwen4CudaFromFloat<T>(0.0f);
            }
        }
    }

    template <typename T>
    __global__ void Qwen4GatherKVKernel(
            const T *key, const T *value, const int32_t *indices,
            T *compactKey, T *compactValue, int keyHeads,
            int keyLength, int keyHeadStride, int valueHeadStride,
            int headDim, int width, const int32_t *decodeMeta, Qwen4CacheAddress address) {
        if (decodeMeta != nullptr) {
            keyLength = decodeMeta[0] + 1;
        }
        const uint64_t total =
            (uint64_t)keyHeads * width * headDim;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int column = item % headDim;
            const int selected = (item / headDim) % width;
            const int head = item / ((uint64_t)width * headDim);
            const int sourceToken = indices[selected];
            if (sourceToken >= 0 && sourceToken < keyLength && address.OwnsToken(sourceToken)) {
                compactKey[item] = address.Load(false, key, head, sourceToken, keyHeadStride, column);
                compactValue[item] = address.Load(true, value, head, sourceToken, valueHeadStride, column);
            } else {
                compactKey[item] = Qwen4CudaFromFloat<T>(0.0f);
                compactValue[item] = Qwen4CudaFromFloat<T>(0.0f);
            }
        }
    }

    __global__ void Qwen4QSAAppendGraphKernel(
            const float *rawKey, const float *position,
            const int32_t *decodeMeta, float *tailKeys,
            float *tailPositions, int headDim, int tokenOffset,
            int compressRatio, const int32_t *validRows) {
        if (validRows && tokenOffset >= *validRows) return;
        const int slot = (decodeMeta[0] + tokenOffset) % compressRatio;
        for (int column = threadIdx.x; column < headDim;
             column += blockDim.x) {
            tailKeys[(uint64_t)slot * headDim + column] =
                rawKey[column];
        }
        if (threadIdx.x == 0) {
            tailPositions[slot] = position[0];
        }
    }

    __global__ void Qwen4QSACommitGraphKernel(
            const float *compressedKey, const int32_t *decodeMeta,
            float *compressedKeys, Qwen4IndexPages pages, int headDim, int compressRatio,
            int tokenOffset, int compressedCapacity, const int32_t *validRows) {
        if (validRows && tokenOffset >= *validRows) return;
        const int keyLength = decodeMeta[0] + tokenOffset + 1;
        if (keyLength % compressRatio != 0) {
            return;
        }
        const int block = keyLength / compressRatio - 1;
        if (block < 0 || block >= compressedCapacity) {
            return;
        }
        if (pages.dtypeMode == 2 && headDim == 128 && blockDim.x == 128) {
            __shared__ float sRow[128];
            __shared__ float sMax[4];
            sRow[threadIdx.x] = compressedKey[threadIdx.x];
            __syncthreads();
            pages.StoreRow128<128>(compressedKeys, pages.Row(block), sRow, sMax, threadIdx.x);
            return;
        }
        for (int column = threadIdx.x; column < headDim;
             column += blockDim.x) {
            pages.Store(compressedKeys, (uint64_t)pages.Row(block) * headDim + column,
                        compressedKey[column]);
        }
    }

    // Append up to one compression group's worth of rows. Both ordinary
    // decode and verification retain the separate operators' accumulation,
    // RMSNorm reduction and RoPE arithmetic when a group becomes complete.
    template<bool FullGroups = false>
    __global__ __launch_bounds__(64)
    void Qwen4QSAAppendCompress4ExactKernel(
            const float *rawKeys, const float *positions,
            const float *normWeight, float ropeTheta,
            const int32_t *decodeMeta, int previousLength,
            float *tailKeys,
            float *tailPositions, float *compressedKeys,
            int compressedCapacity, int sequence, float eps, const int32_t *validRows,
            Qwen4IndexPages pages = {}, int positionStride = 0, int axes = 1,
            int sectionH = 0, int sectionW = 0) {
        if constexpr (FullGroups) {
            if (blockIdx.x) {
                const int offset = int(blockIdx.x) * 4 - previousLength % 4;
                rawKeys += uint64_t(offset) * 128;
                positions += offset;
                previousLength += offset;
            }
        }
        if (validRows) sequence = min(sequence, *validRows);
        constexpr int kSequence = 4;
        constexpr int kHeadDim = 128;
        constexpr int kRotaryPart = 64;
        constexpr int kThreads = 64;
        const int tid = threadIdx.x;
        const int lane = tid & 31;
        const int warp = tid >> 5;
        const int baseLength = decodeMeta == nullptr
            ? previousLength : decodeMeta[0];
        const int oldTail = baseLength & (kSequence - 1);
        const int commitToken = kSequence - oldTail - 1;

        __shared__ __align__(16) float averaged[kHeadDim];
        __shared__ __align__(16) float normalized[kHeadDim];
        __shared__ float warpSums[2];
        __shared__ float scale;
        __shared__ int ropeIndex[3];
        __shared__ int commitBlock;

        if (oldTail + sequence >= kSequence) {
            // Reconstruct the tail exactly as it appears immediately after the
            // row that closes this compression group.  Slots before oldTail are
            // the persistent old tail; the rest come from the new token rows.
            for (int column = tid; column < kHeadDim;
                 column += kThreads) {
                float pooled = oldTail > 0
                    ? tailKeys[column]
                    : rawKeys[column];
#pragma unroll
                for (int slot = 1; slot < kSequence; slot++) {
                    const float member = slot < oldTail
                        ? tailKeys[(uint64_t)slot * kHeadDim + column]
                        : rawKeys[(uint64_t)(slot - oldTail) * kHeadDim +
                                  column];
                    pooled += member * 1.0f;
                }
                averaged[column] = pooled * (1.0f / (float)kSequence);
            }
            if (tid == 0) {
                for (int axis = 0; axis < axes; ++axis)
                    ropeIndex[axis] = int(oldTail ? tailPositions[axis] : positions[axis * positionStride]);
                commitBlock =
                    (baseLength + commitToken + 1) / kSequence - 1;
            }
            __syncthreads();

            // Match FastllmRMSNormKernelInner1<64>(float, channels=128):
            // lanes 0..31 each reduce one float4, the second warp contributes 0,
            // and warp 0 performs the same two-warp final reduction.
            float sum2 = 0.0f;
            if (tid < kHeadDim / 4) {
                const float4 value =
                    reinterpret_cast<const float4 *>(averaged)[tid];
                sum2 += value.x * value.x + value.y * value.y +
                        value.z * value.z + value.w * value.w;
            }
#pragma unroll
            for (int offset = 16; offset > 0; offset >>= 1) {
                sum2 += __shfl_down_sync(0xffffffffu, sum2, offset);
            }
            if (lane == 0) {
                warpSums[warp] = sum2;
            }
            __syncthreads();
            if (warp == 0) {
                float value = lane < 2 ? warpSums[lane] : 0.0f;
#pragma unroll
                for (int offset = 16; offset > 0; offset >>= 1) {
                    value += __shfl_down_sync(
                        0xffffffffu, value, offset);
                }
                if (lane == 0) {
                    scale = rsqrtf(value / kHeadDim + eps);
                }
            }
            __syncthreads();

            if (tid < kHeadDim / 4) {
                const float4 value =
                    reinterpret_cast<const float4 *>(averaged)[tid];
                const float4 weight =
                    reinterpret_cast<const float4 *>(normWeight)[tid];
                float4 output;
                output.x = value.x * scale * weight.x;
                output.y = value.y * scale * weight.y;
                output.z = value.z * scale * weight.z;
                output.w = value.w * scale * weight.w;
                reinterpret_cast<float4 *>(normalized)[tid] = output;
            }
            __syncthreads();

            if (commitBlock >= 0 && commitBlock < compressedCapacity) {
                const int block = pages.Row(commitBlock);
                if (pages.dtypeMode == 2) {
                    if (tid < kRotaryPart / 2) {
                        const float angle = FastllmPreciseRopeAngle(
                            (float)ropeIndex[axes == 3 && tid % 3 == 1 && tid < 3 * sectionH ? 1 :
                                                axes == 3 && tid % 3 == 2 && tid < 3 * sectionW ? 2 : 0],
                            tid, kRotaryPart, ropeTheta);
                        const float currentSin = sinf(angle);
                        const float currentCos = cosf(angle);
                        const float low = normalized[tid];
                        const float high = normalized[tid + kRotaryPart / 2];
                        averaged[tid] = low * currentCos - high * currentSin;
                        averaged[tid + kRotaryPart / 2] = low * currentSin + high * currentCos;
                    }
                    averaged[kRotaryPart + tid] = normalized[kRotaryPart + tid];
                    __syncthreads();
                    pages.StoreRow128<kThreads>(compressedKeys, block, averaged, warpSums, tid);
                } else {
                    if (tid < kRotaryPart / 2) {
                        const float angle = FastllmPreciseRopeAngle(
                            (float)ropeIndex[axes == 3 && tid % 3 == 1 && tid < 3 * sectionH ? 1 :
                                                axes == 3 && tid % 3 == 2 && tid < 3 * sectionW ? 2 : 0],
                            tid, kRotaryPart, ropeTheta);
                        const float currentSin = sinf(angle);
                        const float currentCos = cosf(angle);
                        const float low = normalized[tid];
                        const float high = normalized[
                            tid + kRotaryPart / 2];
                        pages.Store(compressedKeys, (uint64_t)block * kHeadDim + tid,
                                    low * currentCos - high * currentSin);
                        pages.Store(compressedKeys, (uint64_t)block * kHeadDim + tid + kRotaryPart / 2,
                                    low * currentSin + high * currentCos);
                    }
                    pages.Store(compressedKeys, (uint64_t)block * kHeadDim + kRotaryPart + tid,
                                normalized[kRotaryPart + tid]);
                }
            }
            __syncthreads();
        }

        if constexpr (FullGroups) return;
        // Only the incoming rows overwrite tail slots. Delay these writes
        // until compression has consumed the old prefix, if any.
        for (int item = tid; item < sequence * kHeadDim;
             item += kThreads) {
            const int token = item / kHeadDim;
            const int column = item - token * kHeadDim;
            const int slot = (oldTail + token) & (kSequence - 1);
            tailKeys[(uint64_t)slot * kHeadDim + column] =
                rawKeys[(uint64_t)token * kHeadDim + column];
        }
        if (tid < sequence) {
            const int slot = (oldTail + tid) & (kSequence - 1);
            tailPositions[slot] = positions[tid];
        }
    }

    // All heads of the same token share the rotary angles. A warp owns one
    // head and reproduces the two 32-lane partial sums of the 64-thread kernel.
    template <bool Fp8 = false>
    __global__ void Qwen4PreparePrefillHeads(const half *qGate, const half *key, const half *value,
            const float *qWeight, const float *kWeight, const float *positions,
            half *query, half *gate, half *keyCache, half *valueCache, int sequence, int qHeads, int kvHeads,
            int posStride, bool interleaved, int sectionH, int sectionW, float eps, float theta,
            int previous, uint64_t keyStride, uint64_t valueStride, Qwen4CacheAddress address) {
        const int row = blockIdx.x, token = row % sequence, batch = row / sequence;
        const int lane = threadIdx.x % 32, warp = threadIdx.x / 32;
        __shared__ float sine[32], cosine[32];
        if (!warp) {
            const int axis = lane % 3 == 1 && lane < sectionH * 3 ? 1 :
                             lane % 3 == 2 && lane < sectionW * 3 ? 2 : 0;
            const float angle = interleaved ? positions[axis * posStride + token] / powf(theta, float(lane) / 32) :
                FastllmPreciseRopeAngle(float(int(positions[batch * posStride + token])), lane, 64, theta);
            sine[lane] = sinf(angle);
            cosine[lane] = cosf(angle);
        }
        __syncthreads();
        for (int head = warp; head < qHeads + kvHeads; head += blockDim.x / 32) {
            const bool isQuery = head < qHeads;
            if (!isQuery && !address.OwnsToken(previous + token)) continue;
            const int h = isQuery ? head : head - qHeads;
            const half *input = isQuery ? qGate + (uint64_t(row) * qHeads + h) * 512 :
                                          key + (uint64_t(row) * kvHeads + h) * 256;
            const float *weight = isQuery ? qWeight : kWeight;
            float2 x[4];
#pragma unroll
            for (int t = 0; t < 4; ++t)
                x[t] = __half22float2(*reinterpret_cast<const half2 *>(input + 64 * t + 2 * lane));
            float sums[2] = {};
#pragma unroll
            for (int t = 0; t < 4; ++t) sums[t % 2] += x[t].x * x[t].x + x[t].y * x[t].y;
#pragma unroll
            for (int offset = 16; offset; offset >>= 1) {
                sums[0] += __shfl_down_sync(0xffffffffu, sums[0], offset);
                sums[1] += __shfl_down_sync(0xffffffffu, sums[1], offset);
            }
            const float scale = rsqrtf(__shfl_sync(0xffffffffu, sums[0] + sums[1], 0) / 256 + eps);
            const uint64_t cacheHead = batch * kvHeads + h;
            const uint64_t keyOff = isQuery ? 0ULL : address.Offset(false, cacheHead, previous + token, keyStride);
            const uint64_t valOff = isQuery ? 0ULL : address.Offset(true, cacheHead, previous + token, valueStride);
            half *qDst = query + ((uint64_t(batch * qHeads + h) * sequence + token) * 256);
            half *gDst = gate + (uint64_t(row) * qHeads + h) * 256;
            const half *sideInput = isQuery ? input + 256 : value + (uint64_t(row) * kvHeads + h) * 256;
#pragma unroll
            for (int t = 0; t < 4; ++t) {
                const int col = t * 64 + 2 * lane;
                const float2 w = *reinterpret_cast<const float2 *>(weight + col);
                half2 result = __floats2half2_rn(x[t].x * scale * w.x, x[t].y * scale * w.y);
                if (t == 0) {
                    const float2 self = __half22float2(result);
                    const float2 peer = make_float2(__shfl_xor_sync(0xffffffff, self.x, 16),
                                                    __shfl_xor_sync(0xffffffff, self.y, 16));
                    const int j = col % 32;
                    result = lane < 16 ?
                        __floats2half2_rn(self.x*cosine[j]-peer.x*sine[j], self.y*cosine[j+1]-peer.y*sine[j+1]) :
                        __floats2half2_rn(peer.x*sine[j]+self.x*cosine[j], peer.y*sine[j+1]+self.y*cosine[j+1]);
                }
                const half2 sVal = *reinterpret_cast<const half2 *>(sideInput + col);
                if (isQuery) {
                    *reinterpret_cast<half2 *>(qDst + col) = result;
                    *reinterpret_cast<half2 *>(gDst + col) = sVal;
                } else if constexpr (Fp8) {
                    const float2 kv = __half22float2(result);
                    const float2 vv = __half22float2(sVal);
                    auto *kFp8 = reinterpret_cast<__nv_fp8_e4m3 *>(keyCache) + keyOff + col;
                    auto *vFp8 = reinterpret_cast<__nv_fp8_e4m3 *>(valueCache) + valOff + col;
                    kFp8[0] = __nv_fp8_e4m3(kv.x);
                    kFp8[1] = __nv_fp8_e4m3(kv.y);
                    vFp8[0] = __nv_fp8_e4m3(vv.x);
                    vFp8[1] = __nv_fp8_e4m3(vv.y);
                } else {
                    *reinterpret_cast<half2 *>(keyCache + keyOff + col) = result;
                    *reinterpret_cast<half2 *>(valueCache + valOff + col) = sVal;
                }
            }
        }
    }

    // Each block owns one Q or K head of one token. The 64-thread reduction
    // matches the public RMSNorm kernels for head widths below 512, including
    // their pair/quad grouping. Materialize the normalized activation in its
    // original dtype before applying RoPE, just as the unfused path does.
    template <typename T>
    __global__ void Qwen4AttentionPrepareKernel(
            const T *qGate, const T *key, const T *value,
            const float *qWeight, const float *kWeight,
            const float *positions, T *query, T *gate,
            T *keyCache, T *valueCache, int sequence,
            int qHeads, int kvHeads, int headDim, int rotaryDim,
            int positionStride, bool interleaved, int sectionH, int sectionW,
            float eps, float ropeTheta, int previousLength,
            uint64_t keyHeadStride, uint64_t valueHeadStride, Qwen4CacheAddress address) {
        const int tid = threadIdx.x, lane = tid & 31, warp = tid >> 5;
        const int row = blockIdx.x / (qHeads + kvHeads);
        const int head = blockIdx.x % (qHeads + kvHeads);
        const bool isQuery = head < qHeads;
        const int h = isQuery ? head : head - qHeads;
        const int batch = row / sequence, token = row % sequence;
        const T *input = isQuery
            ? qGate + ((uint64_t)row * qHeads + h) * headDim * 2
            : key + ((uint64_t)row * kvHeads + h) * headDim;
        const float *weight = isQuery ? qWeight : kWeight;
        __shared__ float warpSums[2], scale, normalized[512];
        float sum = 0.0f;
        if constexpr (std::is_same<T, float>::value) {
            for (int i = tid * 4; i < headDim; i += 64 * 4) {
                const float x = input[i], y = input[i + 1];
                const float z = input[i + 2], w = input[i + 3];
                sum += x * x + y * y + z * z + w * w;
            }
        } else {
            for (int i = tid * 2; i < headDim; i += 64 * 2) {
                const float x = Qwen4CudaToFloat(input[i]);
                const float y = Qwen4CudaToFloat(input[i + 1]);
                sum += x * x + y * y;
            }
        }
        for (int offset = 16; offset > 0; offset >>= 1) {
            sum += __shfl_down_sync(0xffffffffu, sum, offset);
        }
        if (lane == 0) warpSums[warp] = sum;
        __syncthreads();
        if (warp == 0) {
            float total = lane < 2 ? warpSums[lane] : 0.0f;
            for (int offset = 16; offset > 0; offset >>= 1) {
                total += __shfl_down_sync(0xffffffffu, total, offset);
            }
            if (lane == 0) scale = rsqrtf(total / headDim + eps);
        }
        __syncthreads();
        for (int d = tid; d < headDim; d += 64) {
            normalized[d] = Qwen4CudaToFloat(Qwen4CudaFromFloat<T>(
                Qwen4CudaToFloat(input[d]) * scale * weight[d]));
        }
        __syncthreads();
        auto storeKey = [&](int d, T v) {
            if (isQuery) query[((uint64_t)(batch * qHeads + h) * sequence + token) * headDim + d] = v;
            else address.Store(false, keyCache, batch * kvHeads + h, previousLength + token,
                               keyHeadStride, d, v);
        };
        const int halfDim = rotaryDim / 2;
        for (int d = tid; d < halfDim; d += 64) {
            float angle;
            if (interleaved) {
                const int axis = d % 3 == 1 && d < sectionH * 3 ? 1 :
                                 d % 3 == 2 && d < sectionW * 3 ? 2 : 0;
                angle = positions[axis * positionStride + token] /
                        powf(ropeTheta, (float)(2 * d) / rotaryDim);
            } else {
                const float position = (float)(int)positions[batch * positionStride + token];
                angle = FastllmPreciseRopeAngle(position, d, rotaryDim, ropeTheta);
            }
            const float sn = sinf(angle), cs = cosf(angle);
            const float a = normalized[d], b = normalized[d + halfDim];
            storeKey(d, Qwen4CudaFromFloat<T>(a * cs - b * sn));
            storeKey(d + halfDim, Qwen4CudaFromFloat<T>(a * sn + b * cs));
        }
        for (int d = rotaryDim + tid; d < headDim; d += 64) {
            storeKey(d, Qwen4CudaFromFloat<T>(normalized[d]));
        }
        for (int d = tid; d < headDim; d += 64) {
            if (isQuery) {
                gate[((uint64_t)row * qHeads + h) * headDim + d] = input[headDim + d];
            } else {
                address.Store(true, valueCache, batch * kvHeads + h, previousLength + token,
                    valueHeadStride, d, value[((uint64_t)row * kvHeads + h) * headDim + d]);
            }
        }
    }

    template <typename T>
    __device__ __forceinline__ T Qwen4AttentionGate(T x, T gate) {
        if constexpr (std::is_same<T, half>::value) {
#ifdef CUDA_NO_TENSOR_CORE
            const half probability = __float2half_rn(1.0 / (1.0 + expf(-__half2float(gate))));
            return __float2half_rn(__half2float(x) * __half2float(probability));
#else
            return __hmul(x, __hdiv(__float2half(1.0f),
                __hadd(__float2half(1.0f), hexp(-gate))));
#endif
        } else if constexpr (std::is_same<T, float>::value) {
            const float probability = 1.0 / (1.0 + expf(-gate));
            return x * probability;
        } else {
            const T probability = Qwen4CudaFromFloat<T>(
                1.0f / (1.0f + expf(-Qwen4CudaToFloat(gate))));
            return Qwen4CudaFromFloat<T>(
                Qwen4CudaToFloat(x) * Qwen4CudaToFloat(probability));
        }
    }

    template <typename T>
    __global__ void Qwen4AttentionOutputKernel(
            const T *context, const T *gate, T *output,
            uint64_t count, int heads, int sequence, int headDim,
            uint64_t contextHeadStride) {
        for (uint64_t i = (uint64_t)blockIdx.x * blockDim.x + threadIdx.x;
             i < count; i += (uint64_t)blockDim.x * gridDim.x) {
            const int d = i % headDim, head = (i / headDim) % heads;
            const uint64_t row = i / (headDim * heads);
            const int token = row % sequence, batch = row / sequence;
            const uint64_t source = (batch * heads + head) * contextHeadStride +
                                    (uint64_t)token * headDim + d;
            output[i] = Qwen4AttentionGate(context[source], gate[i]);
        }
    }

    template <typename T>
    __global__ void Qwen4KVAppendKernel(
            const T *key, const T *value, const int32_t *decodeMeta,
            T *keyCache, T *valueCache, int heads, int headDim,
            int sequence, int previousLength,
            int keyInputHeadStride, int valueInputHeadStride,
            int keyCacheHeadStride, int valueCacheHeadStride,
            int capacity, Qwen4CacheAddress address) {
        const int tokenBase = decodeMeta == nullptr
            ? previousLength : decodeMeta[0];
        if (tokenBase < 0 || tokenBase + sequence > capacity) {
            return;
        }
        const int count = heads * sequence * headDim;
        for (int item = blockIdx.x * blockDim.x + threadIdx.x;
             item < count; item += blockDim.x * gridDim.x) {
            const int column = item % headDim;
            const int token = (item / headDim) % sequence;
            const int head = item / (sequence * headDim);
            address.Store(false, keyCache, head, tokenBase + token, keyCacheHeadStride, column,
                key[(uint64_t)head * keyInputHeadStride + (uint64_t)token * headDim + column]);
            address.Store(true, valueCache, head, tokenBase + token, valueCacheHeadStride, column,
                value[(uint64_t)head * valueInputHeadStride + (uint64_t)token * headDim + column]);
        }
    }

#if !defined(USE_ROCM) && !defined(CUDA_NO_TENSOR_CORE)
#include "qwen4-sparse-prefill.cuh"
#include "qwen4-sparse-prefill-bulk.cuh"
#include "qwen4-gated-sparse-prefill.cuh"
#endif

    template <typename T>
    __global__ void Qwen4PackSparseQueryKernel(
            const T *query, T *packedQuery, int queryHeads,
            int sequence, int headDim, int rowStart, int rows) {
        const uint64_t total = (uint64_t)rows * queryHeads * headDim;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int column = item % headDim;
            const uint64_t rowHead = item / headDim;
            const int head = rowHead % queryHeads;
            const int row = rowHead / queryHeads;
            const uint64_t source =
                ((uint64_t)head * sequence + rowStart + row) * headDim +
                column;
            packedQuery[item] = query[source];
        }
    }

    template <typename T>
    __global__ void Qwen4GatherSparseBatchKVKernel(
            const T *key, const T *value, const int32_t *indices,
            T *compactKey, T *compactValue, T *paddingMask, int keyHeads,
            int keyLength, int keyHeadStride, int valueHeadStride,
            int headDim, int width,
            int rowStart, int rows, const int32_t *decodeMeta,
            int appendedSequence, Qwen4CacheAddress address) {
        if (decodeMeta != nullptr) {
            keyLength = decodeMeta[0] + appendedSequence;
        }
        const uint64_t total =
            (uint64_t)rows * keyHeads * width * headDim;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int column = item % headDim;
            const uint64_t vector = item / headDim;
            const int selected = vector % width;
            const int head = (vector / width) % keyHeads;
            const int row = vector / ((uint64_t)width * keyHeads);
            const int sourceToken = indices[
                (uint64_t)(rowStart + row) * width + selected];
            // Dense graph indices include every allocated column. A verifier
            // row must not see later draft rows already appended to the KV.
            const int rowLength = decodeMeta != nullptr
                ? decodeMeta[0] + rowStart + row + 1 : keyLength;
            const bool valid = sourceToken >= 0 && sourceToken < rowLength;
            if (valid) {
                compactKey[item] = address.Load(false, key, head, sourceToken, keyHeadStride, column);
                compactValue[item] = address.Load(true, value, head, sourceToken, valueHeadStride, column);
            } else {
                compactKey[item] = Qwen4CudaFromFloat<T>(0.0f);
                compactValue[item] = Qwen4CudaFromFloat<T>(0.0f);
            }
            if (column == 0 && head == 0) {
                paddingMask[(uint64_t)row * width + selected] =
                    Qwen4CudaFromFloat<T>(valid ? 0.0f : 1.0f);
            }
        }
    }

    template<bool COPY_VALUE = true>
    __global__ void Qwen4GatherSparseBatchKVHalf8Kernel(
            const half *key, const half *value, const int32_t *indices,
            half *compactKey, half *compactValue, half *paddingMask,
            int keyHeads, int keyLength, int keyHeadStride,
            int valueHeadStride, int headDim, int width,
            int rowStart, int rows, const int32_t *decodeMeta,
            int appendedSequence, Qwen4CacheAddress address) {
        if (decodeMeta != nullptr) {
            keyLength = decodeMeta[0] + appendedSequence;
        }
        constexpr int valuesPerVector = sizeof(uint4) / sizeof(half);
        const int vectorsPerToken = headDim / valuesPerVector;
        const uint64_t total =
            (uint64_t)rows * keyHeads * width * vectorsPerToken;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int vectorColumn = item % vectorsPerToken;
            const uint64_t tokenVector = item / vectorsPerToken;
            const int selected = tokenVector % width;
            const int head = (tokenVector / width) % keyHeads;
            const int row = tokenVector / ((uint64_t)width * keyHeads);
            const int sourceToken = indices[
                (uint64_t)(rowStart + row) * width + selected];
            const int rowLength = decodeMeta != nullptr
                ? decodeMeta[0] + rowStart + row + 1 : keyLength;
            const bool valid = sourceToken >= 0 && sourceToken < rowLength;
            uint4 keyVector = make_uint4(0, 0, 0, 0);
            uint4 valueVector = make_uint4(0, 0, 0, 0);
            if (valid) {
                const int column = vectorColumn * valuesPerVector;
                keyVector = address.LoadHalf8(false, key, head, sourceToken, keyHeadStride, column);
                if (COPY_VALUE)
                    valueVector = address.LoadHalf8(true, value, head, sourceToken, valueHeadStride, column);
            }
            reinterpret_cast<uint4 *>(compactKey)[item] = keyVector;
            if (COPY_VALUE) reinterpret_cast<uint4 *>(compactValue)[item] = valueVector;
            if (vectorColumn == 0 && head == 0) {
                paddingMask[(uint64_t)row * width + selected] =
                    __float2half_rn(valid ? 0.0f : 1.0f);
            }
        }
    }

    template <typename T>
    __global__ void Qwen4UnpackSparseOutputKernel(
            const T *packedOutput, T *output, int queryHeads,
            int sequence, int headDim, int rowStart, int rows) {
        const uint64_t total = (uint64_t)rows * queryHeads * headDim;
        for (uint64_t item = (uint64_t)blockIdx.x * blockDim.x +
                             threadIdx.x;
             item < total; item += (uint64_t)blockDim.x * gridDim.x) {
            const int column = item % headDim;
            const uint64_t rowHead = item / headDim;
            const int head = rowHead % queryHeads;
            const int row = rowHead / queryHeads;
            const uint64_t destination =
                ((uint64_t)head * sequence + rowStart + row) * headDim +
                column;
            output[destination] = packedOutput[item];
        }
    }

    bool Qwen4CudaActivationType(fastllm::DataType type) {
        return type == fastllm::DataType::FLOAT32 ||
               type == fastllm::DataType::FLOAT16 ||
               type == fastllm::DataType::BFLOAT16;
    }

    template <typename T, bool OUT_OF_PLACE_STATE>
    void Qwen4LaunchGatedDeltaRule(
            const fastllm::Data &qkv, const fastllm::Data &alpha,
            const fastllm::Data &beta, const fastllm::Data &aLog,
            const fastllm::Data &dtBias, fastllm::Data &state,
            fastllm::Data *stateOutput, fastllm::Data &output,
            int blocks, int keyHeads, int valueHeads, int sequence,
            float recurrentEps, float inverseHead,
            bool useValueTile, bool betaIsProbability) {
        float *nextState = OUT_OF_PLACE_STATE
            ? (float*)stateOutput->cudaData : nullptr;
        if (useValueTile) {
            Qwen4GatedDeltaRuleSequenceValueTileKernel<
                T, OUT_OF_PLACE_STATE><<<
                    blocks * 4, 32, 0, cudaStreamPerThread>>>(
                (const float*)qkv.cudaData, (const T*)alpha.cudaData,
                (const T*)beta.cudaData,
                (const float*)aLog.cudaData,
                (const float*)dtBias.cudaData,
                (float*)state.cudaData, nextState,
                (float*)output.cudaData, keyHeads, valueHeads,
                sequence, recurrentEps, inverseHead, betaIsProbability);
        } else {
            Qwen4GatedDeltaRuleDecodeKernel<T, OUT_OF_PLACE_STATE><<<
                blocks, 128, 0, cudaStreamPerThread>>>(
                (const float*)qkv.cudaData, (const T*)alpha.cudaData,
                (const T*)beta.cudaData,
                (const float*)aLog.cudaData,
                (const float*)dtBias.cudaData,
                (float*)state.cudaData, nextState,
                (float*)output.cudaData, keyHeads, valueHeads,
                sequence, recurrentEps, inverseHead, betaIsProbability);
        }
    }

    template <typename T>
    void Qwen4LaunchLinearReplaySequence(
            const std::vector<FastllmCudaQwen4LinearReplayItem> &items,
            int keyHeads, int valueHeads, int sequence, float recurrentEps) {
        Qwen4LinearReplaySequenceBatch layers{};
        for (size_t i = 0; i < items.size(); ++i) {
            auto &layer = layers.layers[i];
            const auto &item = items[i];
            layer.convolved = (float*)item.convolved->cudaData;
            layer.alpha = item.alpha->cudaData;
            layer.beta = item.beta->cudaData;
            layer.aLog = (float*)item.aLog->cudaData;
            layer.dtBias = (float*)item.dtBias->cudaData;
            layer.recurrentState = (float*)item.recurrentState->cudaData;
            layer.coreOutput = (float*)item.coreOutput->cudaData;
        }
        const float inverseHead = 1.0f / std::sqrt(128.0f);
        // Only the pointer source and independent layer grid differ from
        // separate sequence replays; retain the same kernel and lane mapping.
        Qwen4GatedDeltaRuleSequenceValueTileKernel<T, false, true><<<
            dim3(valueHeads * 4, items.size()), 32, 0, cudaStreamPerThread>>>(
            nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
            nullptr, nullptr, keyHeads, valueHeads, sequence,
            recurrentEps, inverseHead, false, layers);
    }

    bool Qwen4CanRunGatedDeltaRule(
            const fastllm::Data &qkv, const fastllm::Data &alpha,
            const fastllm::Data &beta,
            const fastllm::Data &aLog, const fastllm::Data &dtBias,
            const fastllm::Data &state, const fastllm::Data &output,
            int keyHeads, int valueHeads, int keyDim, int valueDim,
            fastllm::DataType outputType) {
        for (const fastllm::Data *data :
                {&qkv, &alpha, &beta, &aLog, &dtBias, &state, &output}) {
            if (data->dataDevice != fastllm::DataDevice::CUDA ||
                data->cudaData == nullptr) {
                return false;
            }
        }
        const int batch = qkv.dims.empty() ? 0 : qkv.dims[0];
        const int sequence = qkv.dims.size() == 3 ? qkv.dims[1] : 0;
        const int qkvChannels = 2 * keyHeads * keyDim +
                                valueHeads * valueDim;
        if (qkv.dataType != fastllm::DataType::FLOAT32 ||
            state.dataType != fastllm::DataType::FLOAT32 ||
            aLog.dataType != fastllm::DataType::FLOAT32 ||
            dtBias.dataType != fastllm::DataType::FLOAT32 ||
            !Qwen4CudaActivationType(alpha.dataType) ||
            beta.dataType != alpha.dataType ||
            output.dataType != outputType || keyHeads <= 0 ||
            valueHeads <= 0 || valueHeads % keyHeads != 0 ||
            keyDim != 128 || valueDim != 128 || qkv.dims.size() != 3 ||
            sequence <= 0 || qkv.dims[2] != qkvChannels ||
            alpha.Count(0) !=
                (uint64_t)batch * sequence * valueHeads ||
            beta.Count(0) !=
                (uint64_t)batch * sequence * valueHeads ||
            aLog.Count(0) != (uint64_t)valueHeads ||
            dtBias.Count(0) != (uint64_t)valueHeads ||
            state.dims != std::vector<int>({batch, valueHeads, keyDim, valueDim})) {
            return false;
        }
        return true;
    }

}

bool FastllmCudaQwen4TopProbability(const float *logits, float *output,
                                   int vocabulary, float maxLogit) {
    if (logits == nullptr || output == nullptr || vocabulary <= 0) return false;
    Qwen4TopProbabilityKernel<false><<<1, 1024, 0, cudaStreamPerThread>>>(
        logits, output, vocabulary, maxLogit, nullptr);
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4TopProbabilityFromTopK(const float *logits, float *output,
                                           int vocabulary, const float *top) {
    if (logits == nullptr || output == nullptr || top == nullptr || vocabulary <= 0)
        return false;
    Qwen4TopProbabilityKernel<true><<<1, 1024, 0, cudaStreamPerThread>>>(
        logits, output, vocabulary, 0.0f, top);
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4MergeTpGreedy(const float *candidates, int *output,
                                 float *floatOutput, int vocabulary, int ranks) {
    if (candidates == nullptr || output == nullptr || floatOutput == nullptr ||
        ranks <= 0 || vocabulary / 256 < ranks) {
        return false;
    }
    Qwen4MergeTpGreedyKernel<<<1, 1, 0, cudaStreamPerThread>>>(
        candidates, output, floatOutput, vocabulary, ranks);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4GroupedRMSNorm(
        const fastllm::Data &input, const fastllm::Data &weight,
        fastllm::Data &output, float eps, int groups) {
    if (input.dataDevice != fastllm::DataDevice::CUDA ||
        weight.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        input.cudaData == nullptr || weight.cudaData == nullptr ||
        output.cudaData == nullptr || input.dims.empty() || groups <= 0 ||
        input.dims.back() % groups != 0 ||
        !Qwen4CudaActivationType(input.dataType) ||
        weight.dataType != fastllm::DataType::FLOAT32 ||
        weight.Count(0) != (uint64_t)input.dims.back() ||
        output.dataType != input.dataType || output.dims != input.dims) {
        return false;
    }
    const int channels = input.dims.back();
    const int groupChannels = channels / groups;
    const int rows = (int)(input.Count(0) / channels);
    // Qwen4-Exp uses 2560 channels per hyper stream; FastLLM's regular
    // RMSNorm maps widths in [512, 4096) to 512 threads.  Use the same launch
    // geometry so the fused grouped form has identical reduction order.
    constexpr int threads = 512;
    if (input.dataType == fastllm::DataType::FLOAT32) {
        Qwen4GroupedRMSNormKernel<float, threads><<<
            rows * groups, threads, 0, cudaStreamPerThread>>>(
            (const float*)input.cudaData, (const float*)weight.cudaData,
            (float*)output.cudaData, rows, groups, groupChannels, eps);
    } else if (input.dataType == fastllm::DataType::FLOAT16) {
        Qwen4GroupedRMSNormKernel<half, threads><<<
            rows * groups, threads, 0, cudaStreamPerThread>>>(
            (const half*)input.cudaData, (const float*)weight.cudaData,
            (half*)output.cudaData, rows, groups, groupChannels, eps);
    } else {
        Qwen4GroupedRMSNormKernel<__nv_bfloat16, threads><<<
            rows * groups, threads, 0, cudaStreamPerThread>>>(
            (const __nv_bfloat16*)input.cudaData,
            (const float*)weight.cudaData,
            (__nv_bfloat16*)output.cudaData, rows, groups,
            groupChannels, eps);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

namespace {
struct PLEGateCase {
    const fastllm::Data *key, *query, *value;
    fastllm::Data *output;
    int rows, groups, width;
};
const fastllm::kernels::Family pleGateFamily{10, "qwen4.ple_gate", "2", {
    {"cuda.ple_gate.serial", json11::Json::object{{"backend","cuda"},{"reduction","reference left-to-right"},{"rows","arbitrary"}}},
    {"cuda.ple_gate.block256", json11::Json::object{{"backend","cuda"},{"reduction","parallel FP32 block/warp"},{"rows","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}}
}};
const bool pleGateRegistered = [] { fastllm::kernels::Register(&pleGateFamily); return true; }();
bool RunPLEGate(void *opaque, int implementation) {
    const auto &c = *static_cast<PLEGateCase *>(opaque);
    auto launch = [&](auto scalar) {
        using T = decltype(scalar);
        if (implementation == 1)
            Qwen4PLEGateKernel<T, 256, true><<<c.rows*c.groups,256,0,cudaStreamPerThread>>>(
                (const T*)c.key->cudaData,(const T*)c.query->cudaData,(const T*)c.value->cudaData,
                (float*)c.output->cudaData,c.rows,c.groups,c.width);
        else
            Qwen4PLEGateKernel<T, 512, false><<<c.rows*c.groups,512,0,cudaStreamPerThread>>>(
                (const T*)c.key->cudaData,(const T*)c.query->cudaData,(const T*)c.value->cudaData,
                (float*)c.output->cudaData,c.rows,c.groups,c.width);
    };
    if (c.key->dataType == fastllm::FLOAT32) launch(float{});
    else if (c.key->dataType == fastllm::FLOAT16) launch(half{});
    else launch(__nv_bfloat16{});
    return cudaPeekAtLastError() == cudaSuccess;
}
}

bool FastllmCudaQwen4PLEGate(
        const fastllm::Data &key, const fastllm::Data &query,
        const fastllm::Data &value, fastllm::Data &output, int groups) {
    const int channels = key.dims.empty() ? 0 : key.dims.back();
    const int groupChannels = groups > 0 ? channels / groups : 0;
    const int rows = channels > 0
        ? (int)(key.Count(0) / channels) : 0;
    if (key.dataDevice != fastllm::DataDevice::CUDA ||
        query.dataDevice != fastllm::DataDevice::CUDA ||
        value.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        key.cudaData == nullptr || query.cudaData == nullptr ||
        value.cudaData == nullptr || output.cudaData == nullptr ||
        key.dims.empty() || key.dims != query.dims || groups <= 0 ||
        channels % groups != 0 || rows <= 0 ||
        key.dataType != query.dataType || key.dataType != value.dataType ||
        !Qwen4CudaActivationType(key.dataType) ||
        value.Count(0) != (uint64_t)rows * groupChannels ||
        output.dataType != fastllm::DataType::FLOAT32 ||
        output.dims != key.dims) {
        return false;
    }
    PLEGateCase operation{&key, &query, &value, &output, rows, groups, groupChannels};
    int selected = 1;
    if (fastllm::kernels::Enabled()) {
        fastllm::kernels::Signature signature{{10, FastllmCudaRuntimeArch(), FastllmCudaGetDevice(),
            rows, groups, groupChannels, int(key.dataType)}};
        fastllm::kernels::CudaOutputsCase benchmark{{&operation, RunPLEGate, [](void *, int) { return std::string{}; }, nullptr, 0, false},
            {{output.cudaData, output.Count(0), fastllm::FLOAT32}}};
        selected = fastllm::kernels::SelectCudaOutputs(pleGateFamily, signature, benchmark, 1);
    }
    if (!RunPLEGate(&operation, selected < 0 ? 0 : selected)) return false;
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4PLEDecodeBatch(const fastllm::Data &normalized, const fastllm::Data &gated,
        const fastllm::Data &weight, const std::vector<float*> &histories, fastllm::Data &residual,
        int taps, int dilation) {
    using namespace fastllm;
    if (histories.empty() || taps < 2 || dilation <= 0 || residual.dims.size() != 3 ||
        residual.dims[0] != 1 || residual.dims[1] != histories.size() || residual.dims[2] <= 0 ||
        normalized.dims != residual.dims || gated.dims != residual.dims) return false;
    for (const Data *v : {&normalized, &gated, &weight, static_cast<const Data*>(&residual)})
        if (v->dataType != FLOAT32 || v->dataDevice != CUDA || !v->cudaData) return false;
    const int channels = residual.dims.back();
    if (weight.Count(0) != size_t(taps) * channels) return false;
    for (size_t first = 0; first < histories.size();) {
        PLEHistoryRows pack{};
        const size_t count = std::min(sizeof(pack.row)/sizeof(pack.row[0]), histories.size()-first);
        std::copy_n(histories.begin()+first, count, pack.row);
        const size_t offset = first * channels;
        Qwen4PLEDecodeBatchKernel<<<dim3((channels+255)/256, count),256,0,cudaStreamPerThread>>>(
            static_cast<const float*>(normalized.cudaData)+offset, static_cast<const float*>(gated.cudaData)+offset,
            static_cast<const float*>(weight.cudaData), pack, static_cast<float*>(residual.cudaData)+offset,
            channels, taps, dilation);
        if (cudaGetLastError() != cudaSuccess) return false;
        first += count;
    }
    return true;
}

bool FastllmCudaQwen4PLECausalConv(
        const fastllm::Data &normalized, const fastllm::Data &gated,
        const fastllm::Data &weight, const fastllm::Data &history,
        fastllm::Data &output, fastllm::Data &newHistory,
        int kernel, int dilation) {
    const int channels = normalized.dims.size() == 3
        ? normalized.dims[2] : 0;
    const int sequence = normalized.dims.size() == 3
        ? normalized.dims[1] : 0;
    const int historyLength = (kernel - 1) * dilation;
    if (normalized.dataDevice != fastllm::DataDevice::CUDA ||
        gated.dataDevice != fastllm::DataDevice::CUDA ||
        weight.dataDevice != fastllm::DataDevice::CUDA ||
        history.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        newHistory.dataDevice != fastllm::DataDevice::CUDA ||
        normalized.cudaData == nullptr || gated.cudaData == nullptr ||
        weight.cudaData == nullptr || history.cudaData == nullptr ||
        output.cudaData == nullptr || newHistory.cudaData == nullptr ||
        normalized.dims.size() != 3 || normalized.dims[0] != 1 ||
        normalized.dims != gated.dims || sequence <= 0 || channels <= 0 ||
        kernel <= 1 || dilation <= 0 ||
        normalized.dataType != fastllm::DataType::FLOAT32 ||
        gated.dataType != fastllm::DataType::FLOAT32 ||
        weight.dataType != fastllm::DataType::FLOAT32 ||
        history.dataType != fastllm::DataType::FLOAT32 ||
        output.dataType != fastllm::DataType::FLOAT32 ||
        newHistory.dataType != fastllm::DataType::FLOAT32 ||
        weight.Count(0) != (uint64_t)channels * kernel ||
        history.dims != std::vector<int>({historyLength, channels}) ||
        output.dims != normalized.dims ||
        newHistory.dims != history.dims) {
        return false;
    }

    constexpr int threads = 256;
    const uint64_t outputCount = (uint64_t)sequence * channels;
    const uint64_t historyCount = (uint64_t)historyLength * channels;
    const int historyBlocks = std::min<uint64_t>(
        65535, (historyCount + threads - 1) / threads);
    if (sequence <= 65535 && ((channels + threads - 1) / threads) <= 65535) {
        Qwen4PLECausalConv2DKernel<<<
            dim3((channels + threads - 1) / threads, sequence), threads, 0, cudaStreamPerThread>>>(
            (const float*)normalized.cudaData,
            (const float*)gated.cudaData,
            (const float*)weight.cudaData,
            (const float*)history.cudaData,
            (float*)output.cudaData, sequence, channels,
            kernel, dilation, historyLength);
    } else {
        const int outputBlocks = std::min<uint64_t>(
            65535, (outputCount + threads - 1) / threads);
        Qwen4PLECausalConvKernel<<<
            outputBlocks, threads, 0, cudaStreamPerThread>>>(
            (const float*)normalized.cudaData,
            (const float*)gated.cudaData,
            (const float*)weight.cudaData,
            (const float*)history.cudaData,
            (float*)output.cudaData, outputCount, sequence, channels,
            kernel, dilation, historyLength);
    }
    Qwen4PLEUpdateHistoryKernel<<<
        historyBlocks, threads, 0, cudaStreamPerThread>>>(
        (const float*)normalized.cudaData,
        (const float*)history.cudaData,
        (float*)newHistory.cudaData, historyCount, sequence, channels,
        historyLength);
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4PLECausalConvOnlyNoSync(
        const fastllm::Data &normalized, const fastllm::Data &gated,
        const fastllm::Data &weight, const fastllm::Data &history,
        fastllm::Data &output, int kernel, int dilation) {
    const int channels = normalized.dims.size() == 3 ? normalized.dims[2] : 0;
    const int sequence = normalized.dims.size() == 3 ? normalized.dims[1] : 0;
    const int historyLength = (kernel - 1) * dilation;
    if (normalized.dataDevice != fastllm::DataDevice::CUDA ||
        gated.dataDevice != fastllm::DataDevice::CUDA ||
        weight.dataDevice != fastllm::DataDevice::CUDA ||
        history.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        !normalized.cudaData || !gated.cudaData || !weight.cudaData ||
        !history.cudaData || !output.cudaData ||
        normalized.dims.size() != 3 || normalized.dims[0] != 1 ||
        normalized.dims != gated.dims || output.dims != normalized.dims ||
        sequence <= 0 || channels <= 0 || kernel <= 1 || dilation <= 0 ||
        normalized.dataType != fastllm::DataType::FLOAT32 ||
        gated.dataType != fastllm::DataType::FLOAT32 ||
        weight.dataType != fastllm::DataType::FLOAT32 ||
        history.dataType != fastllm::DataType::FLOAT32 ||
        output.dataType != fastllm::DataType::FLOAT32 ||
        weight.Count(0) != (uint64_t)channels * kernel ||
        history.dims != std::vector<int>({historyLength, channels})) {
        return false;
    }
    constexpr int threads = 256;
    if (sequence <= 65535 && ((channels + threads - 1) / threads) <= 65535) {
        Qwen4PLECausalConv2DKernel<<<
            dim3((channels + threads - 1) / threads, sequence), threads, 0, cudaStreamPerThread>>>(
            (const float*)normalized.cudaData, (const float*)gated.cudaData,
            (const float*)weight.cudaData, (const float*)history.cudaData,
            (float*)output.cudaData, sequence, channels, kernel, dilation, historyLength);
    } else {
        const uint64_t outputCount = (uint64_t)sequence * channels;
        const int outputBlocks = std::min<uint64_t>(65535, (outputCount + threads - 1) / threads);
        Qwen4PLECausalConvKernel<<<outputBlocks, threads, 0, cudaStreamPerThread>>>(
            (const float*)normalized.cudaData, (const float*)gated.cudaData,
            (const float*)weight.cudaData, (const float*)history.cudaData,
            (float*)output.cudaData, outputCount, sequence, channels, kernel, dilation, historyLength);
    }
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperMix(
        const fastllm::Data &normalized,
        const fastllm::Data &mixLogits,
        fastllm::Data &output, int groups) {
    if (normalized.dataDevice != fastllm::DataDevice::CUDA ||
        mixLogits.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        normalized.cudaData == nullptr || mixLogits.cudaData == nullptr ||
        output.cudaData == nullptr || normalized.dims.empty() || groups <= 0 ||
        normalized.dims != mixLogits.dims ||
        normalized.dims.back() % groups != 0 ||
        output.dataType != normalized.dataType ||
        !Qwen4CudaActivationType(normalized.dataType) ||
        !Qwen4CudaActivationType(mixLogits.dataType)) {
        return false;
    }
    const int outputChannels = normalized.dims.back() / groups;
    const uint64_t count = normalized.Count(0) / groups;
    constexpr int threads = 256;
    const int blocks = (int)((count + threads - 1) / threads);
    if (normalized.dataType == fastllm::DataType::FLOAT32) {
        if (mixLogits.dataType == fastllm::DataType::FLOAT32) {
            Qwen4LaunchHyperMix<float, float>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        } else if (mixLogits.dataType == fastllm::DataType::FLOAT16) {
            Qwen4LaunchHyperMix<float, half>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        } else {
            Qwen4LaunchHyperMix<float, __nv_bfloat16>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        }
    } else if (normalized.dataType == fastllm::DataType::FLOAT16) {
        if (mixLogits.dataType == fastllm::DataType::FLOAT32) {
            Qwen4LaunchHyperMix<half, float>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        } else if (mixLogits.dataType == fastllm::DataType::FLOAT16) {
            Qwen4LaunchHyperMix<half, half>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        } else {
            Qwen4LaunchHyperMix<half, __nv_bfloat16>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        }
    } else {
        if (mixLogits.dataType == fastllm::DataType::FLOAT32) {
            Qwen4LaunchHyperMix<__nv_bfloat16, float>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        } else if (mixLogits.dataType == fastllm::DataType::FLOAT16) {
            Qwen4LaunchHyperMix<__nv_bfloat16, half>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        } else {
            Qwen4LaunchHyperMix<__nv_bfloat16, __nv_bfloat16>(
                normalized.cudaData, mixLogits.cudaData, output.cudaData,
                blocks, threads, count, groups, outputChannels);
        }
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperMixPromotedFloatLogits(
        const fastllm::Data &normalized,
        const fastllm::Data &mixLogits,
        fastllm::Data &output, int groups) {
    if (normalized.dataDevice != fastllm::DataDevice::CUDA ||
        mixLogits.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        normalized.dataType != fastllm::DataType::FLOAT32 ||
        mixLogits.dataType != fastllm::DataType::FLOAT16 ||
        (output.dataType != fastllm::FLOAT32 && output.dataType != fastllm::FLOAT16) ||
        normalized.cudaData == nullptr || mixLogits.cudaData == nullptr ||
        output.cudaData == nullptr || normalized.dims.empty() || groups <= 0 ||
        normalized.dims != mixLogits.dims ||
        normalized.dims.back() % groups != 0 || output.Count(0) != normalized.Count(0) / groups) {
        return false;
    }
    const int outputChannels = normalized.dims.back() / groups;
    const uint64_t count = normalized.Count(0) / groups;
    constexpr int threads = 256;
    auto launch = [&](auto *dst) {
#ifndef USE_ROCM
        if (groups == 4 && count >= 65536) {
            if (const float *table = Qwen4PromotedSigmoidTable()) {
                const uint64_t rows = count / outputChannels;
                if (rows >= 32 && outputChannels % 4 == 0 &&
                    (reinterpret_cast<uintptr_t>(normalized.cudaData) & 15) == 0 &&
                    (reinterpret_cast<uintptr_t>(mixLogits.cudaData) & 7) == 0 &&
                    (reinterpret_cast<uintptr_t>(dst) & (4 * sizeof(*dst) - 1)) == 0) {
                    constexpr int blockSize = 128;
                    const int vectors = outputChannels / 4;
                    const dim3 grid((vectors + blockSize - 1) / blockSize, std::min<uint64_t>(rows, 65535));
                    Qwen4HyperMixVector<<<grid, blockSize, 0, cudaStreamPerThread>>>(
                        static_cast<const float4 *>(normalized.cudaData), static_cast<const ushort4 *>(mixLogits.cudaData),
                        dst, table, vectors, rows);
                    return;
                }
                Qwen4HyperMixTable<<<(count + threads - 1) / threads, threads, 0, cudaStreamPerThread>>>(
                    (const float*)normalized.cudaData, (const half*)mixLogits.cudaData,
                    dst, table, count, outputChannels);
                return;
            }
        }
#endif
        if (groups == 4) {
            const int itemsPerBlock = threads / groups;
            const int blocks = (int)((count + itemsPerBlock - 1) /
                                     itemsPerBlock);
            Qwen4HyperMixFourGroupPromotedFloatKernel<half><<<
                blocks, threads, 0, cudaStreamPerThread>>>(
                (const float*)normalized.cudaData,
                (const half*)mixLogits.cudaData,
                dst, count, outputChannels);
        } else {
            const int blocks = (int)((count + threads - 1) / threads);
            Qwen4HyperMixPromotedFloatKernel<half><<<
                blocks, threads, 0, cudaStreamPerThread>>>(
                (const float*)normalized.cudaData,
                (const half*)mixLogits.cudaData,
                dst, count, groups, outputChannels);
        }
    };
    if (output.dataType == fastllm::FLOAT16) launch(static_cast<half *>(output.cudaData));
    else launch(static_cast<float *>(output.cudaData));
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperPrepare(
        const fastllm::Data &input,
        fastllm::Data &activated, int groups) {
    if (input.dataDevice != fastllm::DataDevice::CUDA ||
        activated.dataDevice != fastllm::DataDevice::CUDA ||
        input.cudaData == nullptr || activated.cudaData == nullptr ||
        input.dims.empty() || groups <= 0 ||
        input.dataType != activated.dataType ||
        !Qwen4CudaActivationType(input.dataType)) {
        return false;
    }
    const uint64_t count = input.Count(0);
    if (activated.Count(0) != count) {
        return false;
    }
    constexpr int threads = 256;
    const int blocks = (int)((count + threads - 1) / threads);
    if (input.dataType == fastllm::DataType::FLOAT32) {
        Qwen4HyperPrepareKernel<<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const float*)input.cudaData, (float*)activated.cudaData,
            count, groups);
    } else if (input.dataType == fastllm::DataType::FLOAT16) {
        Qwen4HyperPrepareKernel<<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)input.cudaData, (half*)activated.cudaData,
            count, groups);
    } else {
        Qwen4HyperPrepareKernel<<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const __nv_bfloat16*)input.cudaData,
            (__nv_bfloat16*)activated.cudaData,
            count, groups);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperInject(
        const fastllm::Data &input, fastllm::Data &output, int groups) {
    if (input.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        input.cudaData == nullptr || output.cudaData == nullptr ||
        input.dims.empty() || groups <= 0 || input.dims.back() != groups ||
        input.dataType != output.dataType ||
        !Qwen4CudaActivationType(input.dataType)) {
        return false;
    }
    const uint64_t count = input.Count(0);
    constexpr int threads = 256;
    const int blocks = (int)((count + threads - 1) / threads);
    if (input.dataType == fastllm::DataType::FLOAT32) {
        Qwen4HyperInjectKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const float*)input.cudaData, (float*)output.cudaData,
            count, groups);
    } else if (input.dataType == fastllm::DataType::FLOAT16) {
        Qwen4HyperInjectKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)input.cudaData, (half*)output.cudaData,
            count, groups);
    } else {
        Qwen4HyperInjectKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const __nv_bfloat16*)input.cudaData,
            (__nv_bfloat16*)output.cudaData, count, groups);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperCombine(
        const fastllm::Data &hyperInput,
        const fastllm::Data &blockOutput,
        const fastllm::Data &injection,
        fastllm::Data &output, int groups) {
    if (hyperInput.dataDevice != fastllm::DataDevice::CUDA ||
        blockOutput.dataDevice != fastllm::DataDevice::CUDA ||
        injection.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        hyperInput.cudaData == nullptr || blockOutput.cudaData == nullptr ||
        injection.cudaData == nullptr || output.cudaData == nullptr ||
        hyperInput.dims.empty() || groups <= 0 ||
        hyperInput.dims.back() % groups != 0 ||
        hyperInput.dataType != output.dataType ||
        !Qwen4CudaActivationType(hyperInput.dataType) ||
        !Qwen4CudaActivationType(blockOutput.dataType) ||
        !Qwen4CudaActivationType(injection.dataType)) {
        return false;
    }
    const int blockChannels = hyperInput.dims.back() / groups;
    const int rows = (int)(hyperInput.Count(0) / hyperInput.dims.back());
    if (blockOutput.Count(0) != (uint64_t)rows * blockChannels ||
        injection.Count(0) != (uint64_t)rows * groups) {
        return false;
    }
    const uint64_t count = hyperInput.Count(0);
    constexpr int threads = 256;
    const int blocks = (int)((count + threads - 1) / threads);
    if (hyperInput.dataType == fastllm::DataType::FLOAT32) {
        Qwen4HyperCombineKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const float*)hyperInput.cudaData,
            blockOutput.cudaData, (int)blockOutput.dataType,
            injection.cudaData, (int)injection.dataType,
            (float*)output.cudaData, count, groups, blockChannels);
    } else if (hyperInput.dataType == fastllm::DataType::FLOAT16) {
        Qwen4HyperCombineKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)hyperInput.cudaData,
            blockOutput.cudaData, (int)blockOutput.dataType,
            injection.cudaData, (int)injection.dataType,
            (half*)output.cudaData, count, groups, blockChannels);
    } else {
        Qwen4HyperCombineKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const __nv_bfloat16*)hyperInput.cudaData,
            blockOutput.cudaData, (int)blockOutput.dataType,
            injection.cudaData, (int)injection.dataType,
            (__nv_bfloat16*)output.cudaData, count, groups,
            blockChannels);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperCombineRMSNorm(
        const fastllm::Data &hyperInput,
        const fastllm::Data &blockOutput,
        const fastllm::Data &injection,
        const fastllm::Data &normWeight,
        fastllm::Data &residual,
        fastllm::Data &normalized,
        float eps, int groups,
        fastllm::Data *normalizedStorage) {
    if (hyperInput.dataDevice != fastllm::DataDevice::CUDA ||
        blockOutput.dataDevice != fastllm::DataDevice::CUDA ||
        injection.dataDevice != fastllm::DataDevice::CUDA ||
        normWeight.dataDevice != fastllm::DataDevice::CUDA ||
        residual.dataDevice != fastllm::DataDevice::CUDA ||
        normalized.dataDevice != fastllm::DataDevice::CUDA ||
        hyperInput.cudaData == nullptr || blockOutput.cudaData == nullptr ||
        injection.cudaData == nullptr || normWeight.cudaData == nullptr ||
        residual.cudaData == nullptr || normalized.cudaData == nullptr ||
        hyperInput.dims.empty() || groups <= 0 ||
        hyperInput.dims.back() % groups != 0 ||
        hyperInput.dataType != residual.dataType ||
        hyperInput.dataType != normalized.dataType ||
        residual.dims != hyperInput.dims ||
        normalized.dims != hyperInput.dims ||
        (normalizedStorage != nullptr &&
         (normalizedStorage->dataDevice != fastllm::DataDevice::CUDA ||
          normalizedStorage->cudaData == nullptr ||
          normalizedStorage->dims != hyperInput.dims ||
          !Qwen4CudaActivationType(normalizedStorage->dataType))) ||
        normWeight.dataType != fastllm::DataType::FLOAT32 ||
        !Qwen4CudaActivationType(hyperInput.dataType) ||
        !Qwen4CudaActivationType(blockOutput.dataType) ||
        !Qwen4CudaActivationType(injection.dataType)) {
        return false;
    }
    const int groupChannels = hyperInput.dims.back() / groups;
    const int rows = (int)(hyperInput.Count(0) / hyperInput.dims.back());
    if (blockOutput.Count(0) != (uint64_t)rows * groupChannels ||
        injection.Count(0) != (uint64_t)rows * groups ||
        normWeight.Count(0) != (uint64_t)hyperInput.dims.back()) {
        return false;
    }

    constexpr int threads = 512;
    const int blocks = rows * groups;
    void *storageData = normalizedStorage == nullptr
        ? nullptr : normalizedStorage->cudaData;
    const int storageType = normalizedStorage == nullptr
        ? (int)fastllm::DataType::FLOAT16
        : (int)normalizedStorage->dataType;
    if (hyperInput.dataType == fastllm::DataType::FLOAT32) {
        auto launch = [&](auto tiles) {
            constexpr int TILES = decltype(tiles)::value;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
            if constexpr (TILES > 0) {
                if (rows >= 1 && rows <= 8 && FastllmCudaRuntimeArch() >= 90) {
                    static thread_local int prevDev = -1;
                    static thread_local bool pdlOk = false;
                    const int dev = FastllmCudaGetDevice();
                    if (dev != prevDev) {
                        cudaFuncAttributes attr{};
                        auto rc = cudaFuncGetAttributes(&attr, Qwen4HyperCombineRMSNormKernel<float, threads, TILES, true>);
                        pdlOk = (rc == cudaSuccess && attr.binaryVersion >= 90 && attr.ptxVersion >= 90);
                        if (rc != cudaSuccess) cudaGetLastError();
                        prevDev = dev;
                    }
                    if (pdlOk) {
                        cudaLaunchAttribute attr{};
                        attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                        attr.val.programmaticStreamSerializationAllowed = 1;
                        cudaLaunchConfig_t cfg{};
                        cfg.gridDim = dim3(blocks);
                        cfg.blockDim = dim3(threads);
                        cfg.dynamicSmemBytes = 0;
                        cfg.stream = cudaStreamPerThread;
                        cfg.attrs = &attr;
                        cfg.numAttrs = 1;
                        if (cudaLaunchKernelEx(&cfg, Qwen4HyperCombineRMSNormKernel<float, threads, TILES, true>,
                                (const float*)hyperInput.cudaData,
                                blockOutput.cudaData, (int)blockOutput.dataType,
                                injection.cudaData, (int)injection.dataType,
                                (const float*)normWeight.cudaData,
                                (float*)residual.cudaData, (float*)normalized.cudaData,
                                storageData, storageType,
                                rows, groups, groupChannels, eps) == cudaSuccess) {
                            return;
                        }
                    }
                }
            }
#endif
            Qwen4HyperCombineRMSNormKernel<float, threads, TILES, false><<<
                blocks, threads, 0, cudaStreamPerThread>>>(
                (const float*)hyperInput.cudaData,
                blockOutput.cudaData, (int)blockOutput.dataType,
                injection.cudaData, (int)injection.dataType,
                (const float*)normWeight.cudaData,
                (float*)residual.cudaData, (float*)normalized.cudaData,
                storageData, storageType,
                rows, groups, groupChannels, eps);
        };
        // Keep each thread's residual in registers through the RMS reduction.
        // Emit its FP16 projection view from the same FP32 normalized values.
        if (rows >= 1 && groupChannels % 4 == 0 && groupChannels <= 2 * 4 * threads &&
            (!storageData || storageType == int(fastllm::FLOAT16)))
            launch(std::integral_constant<int, 2>{});
        else launch(std::integral_constant<int, 0>{});
    } else if (hyperInput.dataType == fastllm::DataType::FLOAT16) {
        Qwen4HyperCombineRMSNormKernel<half, threads><<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)hyperInput.cudaData,
            blockOutput.cudaData, (int)blockOutput.dataType,
            injection.cudaData, (int)injection.dataType,
            (const float*)normWeight.cudaData,
            (half*)residual.cudaData, (half*)normalized.cudaData,
            storageData, storageType,
            rows, groups, groupChannels, eps);
    } else {
        Qwen4HyperCombineRMSNormKernel<__nv_bfloat16, threads><<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const __nv_bfloat16*)hyperInput.cudaData,
            blockOutput.cudaData, (int)blockOutput.dataType,
            injection.cudaData, (int)injection.dataType,
            (const float*)normWeight.cudaData,
            (__nv_bfloat16*)residual.cudaData,
            (__nv_bfloat16*)normalized.cudaData,
            storageData, storageType,
            rows, groups, groupChannels, eps);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

#ifndef USE_ROCM
namespace fastllm::qwen4 {
bool ConvertFp32ToBf16(const Data &src, Data &dst) {
    if (src.dataDevice != CUDA || src.dataType != FLOAT32 || !src.cudaData ||
        src.dataDeviceIds.size() != 1 || src.dataDeviceIds.front() != FastllmCudaGetDevice()) return false;
    const size_t total = src.Count(0);
    if ((total & 3) != 0) return false;
    const int device = src.dataDeviceIds.front();
    if (!PrepareOutput(dst, BFLOAT16, src.dims, device)) return false;
    const size_t nVec4 = total >> 2;
    Qwen4Fp32ToBf16Vec4Kernel<<<(nVec4 + 255) / 256, 256, 0, cudaStreamPerThread>>>(
        static_cast<const float4 *>(src.cudaData), static_cast<ushort4 *>(dst.cudaData), nVec4);
    return cudaGetLastError() == cudaSuccess;
}

bool ConvertBf16ToFp32(const Data &src, Data &dst) {
    if (src.dataDevice != CUDA || src.dataType != BFLOAT16 || !src.cudaData ||
        src.dataDeviceIds.size() != 1 || src.dataDeviceIds.front() != FastllmCudaGetDevice()) return false;
    const size_t total = src.Count(0);
    if ((total & 3) != 0) return false;
    const int device = src.dataDeviceIds.front();
    if (!PrepareOutput(dst, FLOAT32, src.dims, device)) return false;
    const size_t nVec4 = total >> 2;
    Qwen4Bf16ToFp32Vec4Kernel<<<(nVec4 + 255) / 256, 256, 0, cudaStreamPerThread>>>(
        static_cast<const ushort4 *>(src.cudaData), static_cast<float4 *>(dst.cudaData), nVec4);
    return cudaGetLastError() == cudaSuccess;
}

bool TryFactoredNorm(const Data &input, const Data &block, const Data &injection, const Data &weight,
                     int groups, float eps, Data &residual, Data &scales, Data &projection,
                     const Data *nextInjectWeight, Data *nextInjectionOut, bool *fusedInjectOut) {
    if (fusedInjectOut) *fusedInjectOut = false;
    constexpr int threads = 512, tiles = 2;
    if (&input == &residual && (input.isFake || input.cudaDataBorrowed || !input.cudaData ||
        input.expansionBytes < input.GetBytes())) return false;
    const bool isBf16 = (input.dataType == BFLOAT16);
    if (groups != 4 || input.dims.empty() || input.dims.back() <= 0 ||
        input.dims.back() % (4 * groups) || (input.dataType != FLOAT32 && !isBf16) || weight.dataType != FLOAT32 ||
        !Qwen4CudaActivationType(block.dataType) || !Qwen4CudaActivationType(injection.dataType) ||
        input.dataDeviceIds.size() != 1 || input.dataDeviceIds.front() != FastllmCudaGetDevice()) return false;
    const int width = input.dims.back() / groups;
    const auto n = input.Count(0) / input.dims.back();
    if (n < 32 || n > INT_MAX / groups || width > tiles * threads * 4 ||
        block.Count(0) != n * width || injection.Count(0) != n * groups ||
        weight.Count(0) != size_t(input.dims.back())) return false;
    for (const Data *tensor : {&input, &block, &injection, &weight})
        if (!DenseOn(*tensor, input.dataDeviceIds) || uintptr_t(tensor->cudaData) % 16) return false;
    const int device = input.dataDeviceIds.front(), rows = int(n);
    const DataType resType = isBf16 ? BFLOAT16 : FLOAT32;
    if (!PrepareOutput(residual, resType, input.dims, device) ||
        !PrepareOutput(scales, FLOAT32, {rows, groups}, device) ||
        !PrepareOutput(projection, FLOAT16, input.dims, device)) return false;
    if (isBf16 && width == 2048 && block.dataType == FLOAT16 &&
        (uintptr_t(residual.cudaData) & 15) == 0 && (uintptr_t(projection.cudaData) & 15) == 0) {
        const uint4 *injWPtr = nullptr;
        float *injOutPtr = nullptr;
        if (nextInjectWeight && nextInjectionOut &&
            nextInjectWeight->dataType == FLOAT16 &&
            nextInjectWeight->dims == std::vector<int>{4, 8192} &&
            DenseOn(*nextInjectWeight, input.dataDeviceIds) &&
            (uintptr_t(nextInjectWeight->cudaData) & 15) == 0) {
            bool injOutOk = nextInjectionOut->cudaData != nullptr &&
                nextInjectionOut->dataType == FLOAT32 &&
                nextInjectionOut->Count(0) == size_t(rows) * 4 &&
                DenseOn(*nextInjectionOut, input.dataDeviceIds);
            if (!injOutOk && !nextInjectionOut->cudaDataBorrowed) {
                auto injDims = input.dims;
                injDims.back() = 4;
                injOutOk = PrepareOutput(*nextInjectionOut, FLOAT32, injDims, device);
            }
            if (injOutOk) {
                injWPtr = static_cast<const uint4 *>(nextInjectWeight->cudaData);
                injOutPtr = static_cast<float *>(nextInjectionOut->cudaData);
                if (fusedInjectOut) *fusedInjectOut = true;
            }
        }
        Qwen4FactoredPrefillNormBf16Vec8Fp16<<<rows, 256, 0, cudaStreamPerThread>>>(
            static_cast<const uint4 *>(input.cudaData), static_cast<const uint4 *>(block.cudaData),
            injection.cudaData, int(injection.dataType),
            static_cast<const float4 *>(weight.cudaData), static_cast<uint4 *>(residual.cudaData),
            static_cast<float *>(scales.cudaData), static_cast<uint4 *>(projection.cudaData), eps,
            injWPtr, injOutPtr);
        AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen HC prefill vec8 normalization failed.");
        return true;
    }
    auto launch = [&](auto *values) {
        if (isBf16) {
            Qwen4FactoredPrefillNormBf16<threads, tiles><<<rows * groups, threads, 0, cudaStreamPerThread>>>(
                static_cast<const ushort4 *>(input.cudaData), values, injection.cudaData, int(injection.dataType),
                static_cast<const float4 *>(weight.cudaData), static_cast<ushort4 *>(residual.cudaData),
                static_cast<float *>(scales.cudaData), static_cast<ushort4 *>(projection.cudaData), width / 4, groups, eps);
        } else {
            Qwen4FactoredPrefillNorm<threads, tiles><<<rows * groups, threads, 0, cudaStreamPerThread>>>(
                static_cast<const float4 *>(input.cudaData), values, injection.cudaData, int(injection.dataType),
                static_cast<const float4 *>(weight.cudaData), static_cast<float4 *>(residual.cudaData),
                static_cast<float *>(scales.cudaData), static_cast<ushort4 *>(projection.cudaData), width / 4, groups, eps);
        }
    };
    if (block.dataType == FLOAT32) launch(static_cast<const float *>(block.cudaData));
    else if (block.dataType == FLOAT16) launch(static_cast<const half *>(block.cudaData));
    else launch(static_cast<const __nv_bfloat16 *>(block.cudaData));
    AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen HC prefill normalization failed.");
    return true;
}

bool FinishFactoredMix(const Data &residual, const Data &scales, const Data &weight, const Data &logits,
                       int groups, Data &mixed) {
    bool arithmetic;
    const float *table = Qwen4PromotedSigmoidTable(&arithmetic);
    const int vectors = residual.dims.back() / (4 * groups), rows = scales.dims[0];
    constexpr int threads = 128;
    auto launch = [&](auto fast, auto *out) {
        using Out = std::remove_pointer_t<decltype(out)>;
        Qwen4HyperMixVector<Out, true, decltype(fast)::value><<<
            dim3((vectors + threads - 1) / threads, std::min(rows, 65535)), threads, 0, cudaStreamPerThread>>>(
            static_cast<const float4 *>(residual.cudaData), static_cast<const ushort4 *>(logits.cudaData),
            out, table, vectors, rows, static_cast<const float *>(scales.cudaData),
            static_cast<const float4 *>(weight.cudaData));
    };
    auto dispatch = [&](auto *out) {
        if (!table) launch(std::integral_constant<Qwen4Gate, Qwen4Gate::Promoted>{}, out);
        else if (arithmetic) launch(std::integral_constant<Qwen4Gate, Qwen4Gate::Arithmetic>{}, out);
        else launch(std::integral_constant<Qwen4Gate, Qwen4Gate::Table>{}, out);
    };
    if (mixed.dataType == FLOAT16) dispatch(static_cast<half *>(mixed.cudaData));
    else if (mixed.dataType == FLOAT32) dispatch(static_cast<float *>(mixed.cudaData));
    else return false;
    return cudaGetLastError() == cudaSuccess;
}

bool FinishHalfMix(const Data &halfNormalized, const Data &logits, int groups, Data &mixed) {
    if (groups != 4 || halfNormalized.dataType != FLOAT16 || logits.dataType != FLOAT16 ||
        halfNormalized.dims.empty() || halfNormalized.dims.back() % 16) return false;
    bool arithmetic;
    const float *table = Qwen4PromotedSigmoidTable(&arithmetic);
    const int vectors = halfNormalized.dims.back() / (4 * groups);
    const int rows = int(halfNormalized.Count(0) / halfNormalized.dims.back());
    constexpr int threads = 128;
    auto launch = [&](auto fast, auto *out) {
        using Out = std::remove_pointer_t<decltype(out)>;
        Qwen4HyperMixHalfVector<Out, decltype(fast)::value><<<
            dim3((vectors + threads - 1) / threads, std::min(rows, 65535)), threads, 0, cudaStreamPerThread>>>(
            static_cast<const ushort4 *>(halfNormalized.cudaData),
            static_cast<const ushort4 *>(logits.cudaData),
            out, table, vectors, rows);
    };
    auto dispatch = [&](auto *out) {
        if (!table) launch(std::integral_constant<Qwen4Gate, Qwen4Gate::Promoted>{}, out);
        else if (arithmetic) launch(std::integral_constant<Qwen4Gate, Qwen4Gate::Arithmetic>{}, out);
        else launch(std::integral_constant<Qwen4Gate, Qwen4Gate::Table>{}, out);
    };
    if (mixed.dataType == FLOAT16) dispatch(static_cast<half *>(mixed.cudaData));
    else if (mixed.dataType == FLOAT32) dispatch(static_cast<float *>(mixed.cudaData));
    else return false;
    return cudaGetLastError() == cudaSuccess;
}
}
#endif

static bool Qwen4SelectBlocksRaw(const float *scores, int32_t *selectedBlocks,
        int rows, int scoreCapacity, int selectedK, int queryStart,
        int compressRatio, const int32_t *decodeMeta) {
    // Bound the per-thread row cache as capacity grows. Wider blocks spread
    // long decode rows across more warps; batched prefill keeps one small
    // block per row. Dispatch uses physical capacity so graph replay can
    // advance the logical length without overrunning a cached specialization.
    auto selectKernel = Qwen4QSARadixSelectKernel<0>;
    int selectThreads = 256;
    static const struct {
        int threads;
        int items;
        decltype(selectKernel) kernel;
    } kernels[] = {
        {256, 8, Qwen4QSARadixSelectKernel<8>},
        {256, 16, Qwen4QSARadixSelectKernel<16>},
        {256, 24, Qwen4QSARadixSelectKernel<24>},
        {256, 32, Qwen4QSARadixSelectKernel<32>},
        {256, 40, Qwen4QSARadixSelectKernel<40>},
        {512, 32, Qwen4QSARadixSelectKernel<32, 512>},
        {512, 40, Qwen4QSARadixSelectKernel<40, 512>}
    };
    if (rows == 1) {
        selectKernel = Qwen4QSARadixSelectKernel<0, 1024>;
        selectThreads = 1024;
        for (const auto &entry : kernels) {
            if (scoreCapacity <= entry.threads * entry.items) {
                selectKernel = entry.kernel;
                selectThreads = entry.threads;
                break;
            }
        }
    } else {
        selectKernel = Qwen4QSARadixSelectKernel<0, 256>;
        selectThreads = 256;
        for (const auto &entry : kernels) {
            if (scoreCapacity <= entry.threads * entry.items) {
                selectKernel = entry.kernel;
                selectThreads = entry.threads;
                break;
            }
        }
    }
    selectKernel<<<rows, selectThreads, 0, cudaStreamPerThread>>>(
        scores, selectedBlocks, rows, scoreCapacity, selectedK,
        queryStart, compressRatio, decodeMeta);
    const cudaError_t selectError = cudaGetLastError();
    if (selectError != cudaSuccess) {
        // Configuration/resource errors enqueue no work. Preserve a small
        // generic fallback on devices that cannot launch the wider variant.
        if (selectError != cudaErrorInvalidConfiguration &&
            selectError != cudaErrorLaunchOutOfResources) {
            return false;
        }
        Qwen4QSARadixSelectKernel<0><<<rows, 256, 0, cudaStreamPerThread>>>(
            scores, selectedBlocks, rows, scoreCapacity, selectedK,
            queryStart, compressRatio, decodeMeta);
        if (cudaGetLastError() != cudaSuccess) return false;
    }
    return true;
}

static bool Qwen4QsaFp16SelectEnabled() {
    static const bool enabled = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_FP16_SELECT");
        return !(e && e[0] == '0');
    }();
    return enabled;
}

static bool FastllmCudaQwen4QSASelectHalfSm75Slice(
        const fastllm::Data &query, const fastllm::Data &compressedKeys,
        int32_t *selectedOut, int sliceStart, int myRows,
        int completeBlocks, int selectedK, int heads, int headDim,
        int compressRatio, int queryStart, cudaStream_t stream) {
    if (!Qwen4QsaFp16SelectEnabled() || FastllmCudaRuntimeArch() != 75 ||
        query.dataType != fastllm::DataType::FLOAT16 || heads != 4 || headDim != 128 ||
        myRows < 64 || completeBlocks <= selectedK) {
        return false;
    }
    const half *qBase = reinterpret_cast<const half *>(query.cudaData) + size_t(sliceStart) * heads * headDim;
    const float *kPayload = Qwen4IndexPayload(compressedKeys);
    if (((uintptr_t(qBase) | uintptr_t(kPayload)) & 15u) != 0u) return false;
    const auto pages = Qwen4IndexMapping(compressedKeys);
    static const bool useImma = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_IMMA");
        return !(e && e[0] == '0');
    }();
    const bool runImma = (pages.dtypeMode == 2 && useImma);
    constexpr int kPersistSmemBytes = (64 * 4 * 32 + 2 * 64 * 32) * int(sizeof(uint32_t)) + 2 * 64 * int(sizeof(float)); // 49,664 B
    static thread_local int immaCarveDev = -1;
    static thread_local int immaSmCount = 40;
    if (runImma) {
        int curDev = 0;
        cudaGetDevice(&curDev);
        if (immaCarveDev != curDev) {
            cudaFuncSetAttribute(Qwen4QSAScorePrefillSm75ImmaKernel,
                                 cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4QSAScorePrefillSm75ImmaSparseBq64Kernel,
                                 cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4QSAScorePrefillSm75ImmaSparsePersistBq64Kernel,
                                 cudaFuncAttributeMaxDynamicSharedMemorySize, kPersistSmemBytes);
            cudaFuncSetAttribute(Qwen4QSAScorePrefillSm75ImmaSparsePersistBq64Kernel,
                                 cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            int sms = 40;
            if (cudaDeviceGetAttribute(&sms, cudaDevAttrMultiProcessorCount, curDev) == cudaSuccess && sms > 0) {
                immaSmCount = sms;
            }
            cudaGetLastError();
            immaCarveDev = curDev;
        }
    }

    // M14-W3/W4: Reverse-Order (Newest-First) BQ=64 Persistent Q-Pinned IMMA + Warp-Ballot Sparse-Emit Streaming TopK:
    // Seeds carry + rowMinCarry from MOST RECENT 8192 blocks [activeBlocks-8192, activeBlocks) so RoPE/local peaks set
    // a high initial threshold; scans older 32K super-chunks backwards with maxCand=4096 uint32_t (exact alias of scoresH).
    static const bool useSparseEmit = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_SPARSE_TOPK");
        return !(e && e[0] == '0');
    }();
    static const bool usePersistImma = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_PERSIST_IMMA");
        return !(e && e[0] == '0');
    }();
    static const int cfgSuperChunk = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_SUPER_CHUNK");
        int v = (e && e[0] != '\0') ? atoi(e) : 65536;
        if (v < 8192) v = 8192;
        if (v > 65536) v = 65536;
        return (v / 64) * 64;
    }();
    static const int cfgSparseMinBlocks = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_SPARSE_MIN_BLOCKS");
        return (e && e[0] != '\0') ? atoi(e) : 10240;
    }();
    static const bool sparseStats = (std::getenv("FASTLLM_QWEN4_QSA_SPARSE_STATS") != nullptr);
    if (runImma && completeBlocks >= (useSparseEmit ? cfgSparseMinBlocks : 24576) && selectedK <= 512) {
        constexpr int kInitChunk = 8192;
        const int kSuperChunk = cfgSuperChunk;
        constexpr int maxCand = 4096; // 4096 * 4 B == 8192 * 2 B -> exact alias of scoresH!
        const int scoreStride = kInitChunk;
        int tileRows = 0;
        half *scoresH = nullptr;
        int8_t *qInt8 = nullptr;
        float *qScale = nullptr;
        uint16_t *carryScores = nullptr;
        int32_t *carryIdx = nullptr;
        uint16_t *rowMinCarry = nullptr;
        uint32_t *candCount = nullptr;
        const size_t carryBufMult = useSparseEmit ? 1u : 2u;
        const int tryTiles[] = {2304, 2048, 1024, 512, 256, 128};
        for (int cand : tryTiles) {
            const int tr = std::min(myRows, cand);
            if (tr <= 0 || tr == tileRows) continue;
            tileRows = tr;
            scoresH = (half *)FastllmCudaMalloc(size_t(tileRows) * scoreStride * sizeof(half));
            qInt8 = scoresH ? (int8_t *)FastllmCudaMalloc(size_t(tileRows) * heads * headDim) : nullptr;
            qScale = qInt8 ? (float *)FastllmCudaMalloc(size_t(tileRows) * heads * sizeof(float)) : nullptr;
            carryScores = qScale ? (uint16_t *)FastllmCudaMalloc(carryBufMult * tileRows * selectedK * sizeof(uint16_t)) : nullptr;
            carryIdx = carryScores ? (int32_t *)FastllmCudaMalloc(carryBufMult * tileRows * selectedK * sizeof(int32_t)) : nullptr;
            if (useSparseEmit && carryIdx) {
                rowMinCarry = (uint16_t *)FastllmCudaMalloc(size_t(tileRows) * sizeof(uint16_t));
                candCount = rowMinCarry ? (uint32_t *)FastllmCudaMalloc(size_t(tileRows) * sizeof(uint32_t)) : nullptr;
                if (candCount) break;
                if (rowMinCarry) { FastllmCudaFree(rowMinCarry); rowMinCarry = nullptr; }
            } else if (carryIdx) {
                break;
            }
            if (carryIdx) { FastllmCudaFree(carryIdx); carryIdx = nullptr; }
            if (carryScores) { FastllmCudaFree(carryScores); carryScores = nullptr; }
            if (qScale) { FastllmCudaFree(qScale); qScale = nullptr; }
            if (qInt8) { FastllmCudaFree(qInt8); qInt8 = nullptr; }
            if (scoresH) { FastllmCudaFree(scoresH); scoresH = nullptr; }
        }
        if (!carryIdx || (useSparseEmit && !candCount)) return false;
        const size_t carryStride = size_t(tileRows) * selectedK;
        bool ok = true;
        for (int localFirst = 0; localFirst < myRows && ok; localFirst += tileRows) {
            const int curRows = std::min(tileRows, myRows - localFirst);
            const int curQueryStart = queryStart < 0 ? queryStart : (queryStart + sliceStart + localFirst);
            const int activeBlocks = curQueryStart < 0
                ? completeBlocks : std::min(completeBlocks, (curQueryStart + curRows) / compressRatio);
            if (activeBlocks <= selectedK) {
                Qwen4QSAHalfTopKChunkKernel<<<curRows, 256, 0, stream>>>(
                    scoresH, nullptr, nullptr, nullptr, nullptr,
                    selectedOut + size_t(localFirst) * selectedK,
                    curRows, scoreStride, completeBlocks, 0, std::max(0, activeBlocks),
                    selectedK, curQueryStart, compressRatio, 1);
                ok = (cudaGetLastError() == cudaSuccess);
                continue;
            }
            const int totalQHeads = curRows * heads;
            Qwen4QuantizeIndexQueryInt8Kernel<<<(totalQHeads + 7) / 8, 256, 0, stream>>>(
                qBase + size_t(localFirst) * heads * headDim, qInt8, qScale, totalQHeads);
            if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
            const bool canReverseSparse = useSparseEmit && activeBlocks > kInitChunk &&
                (curRows / std::max(1, compressRatio)) <= (kInitChunk - selectedK - 64);
            if (canReverseSparse) {
                // Seed from MOST RECENT kInitChunk blocks [kInitStart, activeBlocks) -> high initial rowMinCarry!
                const int kInitStart = activeBlocks - kInitChunk;
                const int kLen0 = kInitChunk;
                const dim3 grid0((curRows + 63) / 64, (kLen0 + 63) / 64);
                Qwen4QSAScorePrefillSm75ImmaKernel<<<grid0, 256, 0, stream>>>(
                    qInt8, qScale, reinterpret_cast<const int8_t *>(kPayload), pages, scoresH,
                    curRows, completeBlocks, scoreStride, kInitStart, kLen0, curQueryStart, compressRatio);
                if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
                Qwen4QSAHalfTopKChunkKernel<<<curRows, 256, 0, stream>>>(
                    scoresH, nullptr, nullptr,
                    carryScores, carryIdx, nullptr,
                    curRows, scoreStride, completeBlocks, kInitStart, kLen0,
                    selectedK, curQueryStart, compressRatio, 0, rowMinCarry);
                if (cudaGetLastError() != cudaSuccess) { ok = false; break; }

                // Scan older blocks BACKWARDS in 32K super-chunks with BQ=64 Warp-Ballot uint32 Sparse-Emit!
                uint32_t *candPacked = reinterpret_cast<uint32_t *>(scoresH);
                const int qTilesSp = (curRows + 63) / 64;
                for (int kEnd = kInitStart; kEnd > 0 && ok; ) {
                    const int kOff = std::max(0, kEnd - kSuperChunk);
                    const int kLen = kEnd - kOff;
                    const int isLast = (kOff == 0) ? 1 : 0;
                    if (cudaMemsetAsync(candCount, 0, size_t(curRows) * sizeof(uint32_t), stream) != cudaSuccess) {
                        ok = false; break;
                    }
                    const int kTilesSp = (kLen + 63) / 64;
                    if (usePersistImma && kTilesSp >= 8) {
                        const int smCnt = std::max(1, immaSmCount);
                        int splitK = std::min(kTilesSp, std::max(1, (4 * smCnt + qTilesSp - 1) / qTilesSp));
                        int bestCost = INT_MAX;
                        const int maxSk = std::min(kTilesSp, std::max(splitK, (8 * smCnt + qTilesSp - 1) / qTilesSp));
                        const int minSk = std::min(maxSk, std::max(1, (2 * smCnt + qTilesSp - 1) / qTilesSp));
                        for (int sk = minSk; sk <= maxSk; ++sk) {
                            const int ctas = qTilesSp * sk;
                            const int waves = (ctas + smCnt - 1) / smCnt;
                            const int tilesPerCta = (kTilesSp + sk - 1) / sk;
                            // Penalize extra waves + Q-load overhead (approx 1 tile equiv per wave)
                            const int cost = waves * (tilesPerCta + 1);
                            if (cost < bestCost) { bestCost = cost; splitK = sk; }
                        }
                        Qwen4QSAScorePrefillSm75ImmaSparsePersistBq64Kernel<<<dim3(qTilesSp, splitK), 512, kPersistSmemBytes, stream>>>(
                            qInt8, qScale, reinterpret_cast<const int8_t *>(kPayload), pages,
                            rowMinCarry, candPacked, candCount,
                            curRows, completeBlocks, kOff, kLen, maxCand, curQueryStart, compressRatio);
                    } else {
                        Qwen4QSAScorePrefillSm75ImmaSparseBq64Kernel<<<dim3(qTilesSp, kTilesSp), 256, 0, stream>>>(
                            qInt8, qScale, reinterpret_cast<const int8_t *>(kPayload), pages,
                            rowMinCarry, candPacked, candCount,
                            curRows, completeBlocks, kOff, kLen, maxCand, curQueryStart, compressRatio);
                    }
                    if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
                    if (sparseStats && sliceStart == 0 && localFirst == 0) {
                        std::vector<uint32_t> hCnt(curRows);
                        cudaMemcpyAsync(hCnt.data(), candCount, size_t(curRows) * sizeof(uint32_t), cudaMemcpyDeviceToHost, stream);
                        cudaStreamSynchronize(stream);
                        uint64_t sumC = 0, ovf = 0, zeroC = 0, mxC = 0;
                        for (uint32_t c : hCnt) { sumC += c; if (c > (uint32_t)maxCand) ovf++; if (c == 0) zeroC++; if (c > mxC) mxC = c; }
                        static int statPrints = 0;
                        if (statPrints < 24) {
                            statPrints++;
                            printf("[QSA-SparseV2] active=%d kOff=%d kLen=%d rows=%d avgCand=%.1f maxCand=%llu zero=%llu ovf=%llu\n",
                                   activeBlocks, kOff, kLen, curRows, double(sumC) / curRows,
                                   (unsigned long long)mxC, (unsigned long long)zeroC, (unsigned long long)ovf);
                            fflush(stdout);
                        }
                    }
                    Qwen4QSAOverflowRecomputeKernel<<<curRows, 256, 0, stream>>>(
                        qInt8, qScale, reinterpret_cast<const int8_t *>(kPayload), pages,
                        carryScores, carryIdx, rowMinCarry, candCount,
                        curRows, completeBlocks, kOff, kLen, maxCand, selectedK, curQueryStart, compressRatio);
                    if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
                    Qwen4QSAHalfTopKCandMergeKernel<<<curRows, 256, 0, stream>>>(
                        candPacked, candCount, carryScores, carryIdx, rowMinCarry,
                        isLast ? (selectedOut + size_t(localFirst) * selectedK) : nullptr,
                        curRows, completeBlocks, kOff, maxCand, selectedK, curQueryStart, compressRatio, isLast);
                    if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
                    kEnd = kOff;
                }
            } else {
                const int qTiles = (curRows + 63) / 64;
                int ping = 0;
                for (int kOff = 0; kOff < activeBlocks && ok; kOff += kInitChunk) {
                    const int kLen = std::min(kInitChunk, activeBlocks - kOff);
                    const int isLast = (kOff + kInitChunk >= activeBlocks) ? 1 : 0;
                    const int kTiles = (kLen + 63) / 64;
                    const dim3 grid(qTiles, kTiles);
                    Qwen4QSAScorePrefillSm75ImmaKernel<<<grid, 256, 0, stream>>>(
                        qInt8, qScale, reinterpret_cast<const int8_t *>(kPayload), pages, scoresH,
                        curRows, completeBlocks, scoreStride, kOff, kLen, curQueryStart, compressRatio);
                    if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
                    const int pong = ping ^ 1;
                    Qwen4QSAHalfTopKChunkKernel<<<curRows, 256, 0, stream>>>(
                        scoresH,
                        kOff > 0 ? (carryScores + size_t(ping) * carryStride) : nullptr,
                        kOff > 0 ? (carryIdx + size_t(ping) * carryStride) : nullptr,
                        isLast ? nullptr : (carryScores + size_t(pong) * carryStride),
                        isLast ? nullptr : (carryIdx + size_t(pong) * carryStride),
                        isLast ? (selectedOut + size_t(localFirst) * selectedK) : nullptr,
                        curRows, scoreStride, completeBlocks, kOff, kLen,
                        selectedK, curQueryStart, compressRatio, isLast);
                    if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
                    ping = pong;
                }
            }
        }
        if (candCount) FastllmCudaFree(candCount);
        if (rowMinCarry) FastllmCudaFree(rowMinCarry);
        FastllmCudaFree(carryIdx);
        FastllmCudaFree(carryScores);
        FastllmCudaFree(qScale);
        FastllmCudaFree(qInt8);
        FastllmCudaFree(scoresH);
        return ok;
    }

    const int scoreStride = (completeBlocks + 7) & ~7;
    static const int scoreBufMb = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_QSA_SCORE_MB");
        int v = (e && e[0] != '\0') ? atoi(e) : 48;
        return (v >= 8 && v <= 128) ? v : 48;
    }();
    int maxHalfElems = (scoreBufMb << 20) / int(sizeof(half));
    int rawTile = std::max(64, maxHalfElems / std::max(1, scoreStride));
    int alignedTile = std::max(64, rawTile & ~63);
    int tileRows = std::min(myRows, alignedTile);
    half *scoresH = (half *)FastllmCudaMalloc(size_t(tileRows) * scoreStride * sizeof(half));
    if (!scoresH && scoreBufMb > 16) {
        maxHalfElems = (16 << 20) / int(sizeof(half));
        rawTile = std::max(64, maxHalfElems / std::max(1, scoreStride));
        alignedTile = std::max(64, rawTile & ~63);
        tileRows = std::min(myRows, alignedTile);
        scoresH = (half *)FastllmCudaMalloc(size_t(tileRows) * scoreStride * sizeof(half));
    }
    if (!scoresH) return false;

    int8_t *qInt8 = nullptr;
    float *qScale = nullptr;
    if (runImma) {
        qInt8 = (int8_t *)FastllmCudaMalloc(size_t(tileRows) * heads * headDim);
        qScale = (float *)FastllmCudaMalloc(size_t(tileRows) * heads * sizeof(float));
        if (!qInt8 || !qScale) {
            if (qScale) FastllmCudaFree(qScale);
            if (qInt8) FastllmCudaFree(qInt8);
            qInt8 = nullptr; qScale = nullptr;
        }
    }

    bool ok = true;
    for (int localFirst = 0; localFirst < myRows && ok; localFirst += tileRows) {
        const int curRows = std::min(tileRows, myRows - localFirst);
        const int curQueryStart = queryStart < 0 ? queryStart : (queryStart + sliceStart + localFirst);
        const int activeBlocks = curQueryStart < 0
            ? completeBlocks : std::min(completeBlocks, (curQueryStart + curRows) / compressRatio);
        if (activeBlocks < 1) {
            Qwen4QSAHalfTopK2PassKernel<<<curRows, 256, 0, stream>>>(
                scoresH, selectedOut + size_t(localFirst) * selectedK,
                curRows, scoreStride, completeBlocks, selectedK, curQueryStart, compressRatio);
            ok = (cudaGetLastError() == cudaSuccess);
            continue;
        }
        const int kTiles = (activeBlocks - 1) / 64 + 1;
        const int qTiles = (curRows + 63) / 64;
        const dim3 grid(kTiles, qTiles);
        if (runImma && qInt8 && qScale) {
            const int totalQHeads = curRows * heads;
            Qwen4QuantizeIndexQueryInt8Kernel<<<(totalQHeads + 7) / 8, 256, 0, stream>>>(
                qBase + size_t(localFirst) * heads * headDim, qInt8, qScale, totalQHeads);
            if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
            const dim3 gridImma(qTiles, kTiles);
            Qwen4QSAScorePrefillSm75ImmaKernel<<<gridImma, 256, 0, stream>>>(
                qInt8, qScale, reinterpret_cast<const int8_t *>(kPayload), pages, scoresH,
                curRows, completeBlocks, scoreStride, 0, activeBlocks, curQueryStart, compressRatio);
        } else {
            static const bool useQsaScoreFp16 = []() {
                const char *e = std::getenv("FASTLLM_QWEN4_QSA_SCORE_FP16");
                return !(e && e[0] == '0');
            }();
            if (useQsaScoreFp16) {
                Qwen4QSAScorePrefillSm75Bq64HalfF16AccKernel<<<grid, 256, 0, stream>>>(
                    qBase + size_t(localFirst) * heads * headDim, kPayload, pages, scoresH,
                    curRows, completeBlocks, scoreStride, curQueryStart, compressRatio);
            } else {
                Qwen4QSAScorePrefillSm75Bq64HalfKernel<<<grid, 256, 0, stream>>>(
                    qBase + size_t(localFirst) * heads * headDim, kPayload, pages, scoresH,
                    curRows, completeBlocks, scoreStride, curQueryStart, compressRatio);
            }
        }
        if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
        Qwen4QSAHalfTopK2PassKernel<<<curRows, 256, 0, stream>>>(
            scoresH, selectedOut + size_t(localFirst) * selectedK,
            curRows, scoreStride, completeBlocks, selectedK, curQueryStart, compressRatio);
        if (cudaGetLastError() != cudaSuccess) { ok = false; break; }
    }
    if (qScale) FastllmCudaFree(qScale);
    if (qInt8) FastllmCudaFree(qInt8);
    FastllmCudaFree(scoresH);
    return ok;
}

static bool FastllmCudaQwen4QSASelectLaunch(
        const fastllm::Data &query,
        const fastllm::Data &compressedKeys,
        const int32_t *decodeMeta,
        float *scores, int32_t *selectedBlocks,
        fastllm::Data &indices,
        int rows, int scoreCapacity, int selectedK, int outputWidth,
        int heads, int headDim,
        int compressRatio, int queryStart, int keyLength, int firstRow = 0) {
    constexpr int threads = 256;
    constexpr int warpsPerBlock = threads / 32;
    const int scoreItemsPerBlock = heads == 4
        ? threads / 4 : (heads < 4 ? threads : warpsPerBlock);
    const int scoreBlocks = std::min<uint64_t>(
        1024,
        ((uint64_t)rows * scoreCapacity + scoreItemsPerBlock - 1) /
            scoreItemsPerBlock);
    const float inverseSqrt = 1.0f / std::sqrt((float)headDim);
    const int activeBlocks = queryStart < 0 ? scoreCapacity
        : std::min(scoreCapacity, (queryStart + rows) / compressRatio);
    bool tiledPrefill = decodeMeta == nullptr && rows >= 16 &&
        rows <= 8 * 65535 && activeBlocks >= 64 && heads == 4 && headDim == 128;
    if (tiledPrefill) {
        // No SM-specific instructions or reduced-precision math are required.
        // Retain the established kernel on devices that cannot fit the tile.
        static thread_local int checkedDevice = -1;
        static thread_local bool supported = false;
        int device = -1;
        if (cudaGetDevice(&device) != cudaSuccess) {
            tiledPrefill = false;
        } else {
            if (checkedDevice != device) {
                cudaDeviceProp properties{};
                supported = cudaGetDeviceProperties(&properties, device) == cudaSuccess &&
                    properties.warpSize == 32 && properties.maxThreadsPerBlock >= threads &&
                    properties.sharedMemPerBlock >= 16 * (129 + 33) * sizeof(float);
                checkedDevice = device;
            }
            tiledPrefill = supported;
        }
    }
    auto launchScore = [&](const auto *typedQuery) {
        typedQuery += (size_t)firstRow * heads * headDim;
        using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedQuery)>>;
        if (rows == 1 && heads == 4 && headDim == 128) {
            Qwen4QSAScoreDecodeKernel<<<(scoreCapacity + 31) / 32, 128, 0, cudaStreamPerThread>>>(
                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                scoreCapacity, inverseSqrt, queryStart, compressRatio, decodeMeta);
            const cudaError_t error = cudaGetLastError();
            if (error == cudaSuccess) return true;
            if (error != cudaErrorInvalidConfiguration && error != cudaErrorLaunchOutOfResources &&
                error != cudaErrorNoKernelImageForDevice && error != cudaErrorInvalidDeviceFunction)
                return false;
        }
        if (tiledPrefill) {
            if constexpr (std::is_same_v<T, half>) {
                const int arch = FastllmCudaRuntimeArch();
                const bool wmma75 = arch == 75 && (uintptr_t(typedQuery) & 15u) == 0u;
                const bool packed = !wmma75 && arch == 75 && (uintptr_t(typedQuery) & 7u) == 0u;
                const bool wmma70 = arch == 70 && (uintptr_t(typedQuery) & 15u) == 0u;
                if ((wmma75 || packed || wmma70) && (uintptr_t(Qwen4IndexPayload(compressedKeys)) & 15u) == 0u) {
                    if (wmma75 && rows >= 64) {
                        const dim3 grid((activeBlocks - 1) / 64 + 1, (rows + 63) / 64);
                        Qwen4QSAScorePrefillSm75Bq64Kernel<<<grid, 256, 0, cudaStreamPerThread>>>(
                            typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                            rows, scoreCapacity, queryStart, compressRatio);
                        const cudaError_t err64 = cudaGetLastError();
                        if (err64 == cudaSuccess) return true;
                    }
                    const int tileKeys = packed ? 128 : 64;
                    const dim3 grid((activeBlocks - 1) / tileKeys + 1, (rows + 15) / 16);
                    auto kernel = wmma75 ? Qwen4QSAScorePrefillSm75Kernel
                                         : (packed ? Qwen4QSAScorePrefillKernel<T, true> : Qwen4QSAScorePrefillSm70Kernel);
                    kernel<<<grid, 128, 0, cudaStreamPerThread>>>(
                        typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                        rows, scoreCapacity, queryStart, compressRatio);
                    const cudaError_t error = cudaGetLastError();
                    if (error == cudaSuccess) return true;
                    if (error != cudaErrorInvalidConfiguration && error != cudaErrorLaunchOutOfResources &&
                        error != cudaErrorNoKernelImageForDevice && error != cudaErrorInvalidDeviceFunction) {
                        return false;
                    }
                }
            }
            const dim3 grid((activeBlocks - 1) / 128 + 1, (rows + 7) / 8);
            Qwen4QSAScorePrefillKernel<<<grid, 128, 0, cudaStreamPerThread>>>(
                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                rows, scoreCapacity, queryStart, compressRatio);
            const cudaError_t error = cudaGetLastError();
            if (error == cudaSuccess) return true;
            // These launch failures enqueue no work; retry the generic score
            // kernel. Execution faults must propagate, not be hidden by retry.
            if (error != cudaErrorInvalidConfiguration && error != cudaErrorLaunchOutOfResources &&
                error != cudaErrorNoKernelImageForDevice && error != cudaErrorInvalidDeviceFunction) {
                return false;
            }
        }
        auto kernel = heads == 4
            ? Qwen4QSAScoreFourHeadKernel<T>
            : (heads < 4 ? Qwen4QSAScoreSerialKernel<T> : Qwen4QSAScoreKernel<T>);
        kernel<<<scoreBlocks, threads, 0, cudaStreamPerThread>>>(
            typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
            rows, scoreCapacity, heads, headDim, inverseSqrt,
            queryStart, compressRatio, decodeMeta);
        return true;
    };
    const bool scored = query.dataType == fastllm::DataType::FLOAT32
        ? launchScore((const float*)query.cudaData)
        : query.dataType == fastllm::DataType::FLOAT16
            ? launchScore((const half*)query.cudaData)
            : launchScore((const __nv_bfloat16*)query.cudaData);
    if (!scored) return false;
    if (!Qwen4SelectBlocksRaw(scores, selectedBlocks, rows, scoreCapacity,
            selectedK, queryStart, compressRatio, decodeMeta)) return false;
    const int expandBlocks = std::min<uint64_t>(
        1024,
        ((uint64_t)rows * outputWidth + threads - 1) / threads);
    Qwen4QSAExpandIndicesKernel<<<
        expandBlocks, threads, 0, cudaStreamPerThread>>>(
        selectedBlocks, (int32_t*)indices.cudaData + (size_t)firstRow * outputWidth,
        rows, selectedK, compressRatio, scoreCapacity,
        keyLength, outputWidth, queryStart, decodeMeta);
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4SelectBlocks(const fastllm::Data &scores,
        int selectedK, int queryStart, int compressRatio, fastllm::Data &selected) {
    using namespace fastllm;
    if (scores.dataDevice != DataDevice::CUDA || scores.dataType != FLOAT32 ||
        !scores.cudaData || scores.dims.size() != 3 || scores.dims[0] != 1 ||
        scores.dims[1] != 1 || scores.dims[2] <= 0 || selectedK <= 0 ||
        compressRatio <= 0 || queryStart < 0 ||
        (queryStart + 1) / compressRatio > scores.dims[2]) return false;
    selected.dataType = INT32;
    selected.UpdateUnitSize();
    selected.Resize({1, selectedK});
    selected.ToDevice(DataDevice::CUDA, scores.dataDeviceIds, false);
    selected.Allocate(false);
    return Qwen4SelectBlocksRaw((const float*)scores.cudaData,
        (int32_t*)selected.cudaData, 1, scores.dims[2], selectedK,
        queryStart, compressRatio, nullptr);
}

bool FastllmCudaQwen4ExpandSelectedBlocks(const fastllm::Data &selected,
        int keyLength, int queryStart, int compressRatio, fastllm::Data &indices,
        const fastllm::Data *pageTable, int pageLen) {
    using namespace fastllm;
    if (selected.dataDevice != DataDevice::CUDA || selected.dataType != INT32 ||
        !selected.cudaData || selected.dims.size() != 2 || selected.dims[0] <= 0 ||
        selected.dims[1] <= 0 || compressRatio <= 0 || queryStart < 0 ||
        (int64_t)queryStart + selected.dims[0] > keyLength) return false;
    if (pageTable != nullptr && (pageLen <= 0 ||
        pageTable->dataDevice != DataDevice::CUDA || pageTable->dataType != INT32 ||
        !pageTable->cudaData || pageTable->Count(0) < (uint64_t)(keyLength + pageLen - 1) / pageLen ||
        pageTable->dataDeviceIds != selected.dataDeviceIds)) return false;
    const int rows = selected.dims[0], count = selected.dims[1];
    const int width = count * compressRatio + compressRatio - 1;
    indices.dataType = INT32;
    indices.Resize({rows, width});
    indices.ToDevice(DataDevice::CUDA, selected.dataDeviceIds, false);
    indices.Allocate(false);
    const int blocks = std::min<uint64_t>(1024, ((uint64_t)rows * width + 255) / 256);
    Qwen4QSAExpandIndicesKernel<<<blocks, 256, 0, cudaStreamPerThread>>>(
        (const int32_t *)selected.cudaData, (int32_t *)indices.cudaData,
        rows, count, compressRatio, keyLength / compressRatio,
        keyLength, width, queryStart, nullptr,
        pageTable == nullptr ? nullptr : (const int32_t*)pageTable->cudaData, pageLen);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaHybridDsaSelect(const fastllm::Data &scores, const fastllm::Data &position,
        const fastllm::Data &pageTable, int pageLen, fastllm::Data &indices) {
    using namespace fastllm;
    if (scores.dataDevice != DataDevice::CUDA || scores.dataType != FLOAT32 || !scores.cudaData ||
        scores.dims.size() != 3 || scores.dims[0] != 1 || scores.dims[1] != 1 || scores.dims[2] < 512 ||
        position.dataDevice != DataDevice::CUDA || position.dataType != INT32 || !position.cudaData ||
        position.Count(0) != 1 || position.dataDeviceIds != scores.dataDeviceIds ||
        pageTable.dataDevice != DataDevice::CUDA || pageTable.dataType != INT32 || !pageTable.cudaData ||
        pageTable.dataDeviceIds != scores.dataDeviceIds || pageLen <= 0) return false;
    Data selected(INT32);
    selected.Resize({1, 512});
    selected.ToDevice(DataDevice::CUDA, scores.dataDeviceIds, false);
    selected.Allocate(false);
    const auto *meta = (const int32_t *)position.cudaData;
    if (!Qwen4SelectBlocksRaw((const float*)scores.cudaData, (int32_t*)selected.cudaData,
            1, scores.dims[2], 512, -2, 4, meta)) return false;
    indices.dataType = INT32;
    indices.UpdateUnitSize();
    indices.Resize({1, 2051});
    indices.ToDevice(DataDevice::CUDA, scores.dataDeviceIds, false);
    indices.Allocate(false);
    Qwen4QSAExpandIndicesKernel<<<9, 256, 0, cudaStreamPerThread>>>(
        (const int32_t *)selected.cudaData, (int32_t *)indices.cudaData,
        1, 512, 4, scores.dims[2], 0, 2051, -2, meta,
        (const int32_t *)pageTable.cudaData, pageLen);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4QSASelect(
        const fastllm::Data &query,
        const fastllm::Data &compressedKeys,
        fastllm::Data &indices, int keyLength,
        int heads, int headDim, int tokenBudget,
        int compressRatio, int queryStart) {
    const int completeBlocks = compressRatio > 0
        ? keyLength / compressRatio : 0;
    const int selectedK = compressRatio > 0
        ? tokenBudget / compressRatio : 0;
    const int rows = heads > 0 && headDim > 0
        ? (int)(query.Count(0) / ((uint64_t)heads * headDim)) : 0;
    const int outputWidth = compressRatio > 0
        ? (queryStart >= 0
            ? tokenBudget + compressRatio - 1
            : tokenBudget + keyLength % compressRatio)
        : 0;
    if (query.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKeys.dataDevice != fastllm::DataDevice::CUDA ||
        indices.dataDevice != fastllm::DataDevice::CUDA ||
        query.cudaData == nullptr || compressedKeys.cudaData == nullptr ||
        indices.cudaData == nullptr || !Qwen4CudaActivationType(query.dataType) ||
        !Qwen4ValidIndexDataType(compressedKeys) ||
        indices.dataType != fastllm::DataType::INT32 ||
        compressedKeys.dims.size() != 2 ||
        compressedKeys.dims[0] < completeBlocks ||
        compressedKeys.dims[1] != headDim || rows <= 0 || heads <= 0 ||
        heads > 32 ||
        headDim <= 0 || tokenBudget <= 0 || compressRatio <= 0 ||
        tokenBudget % compressRatio != 0 || completeBlocks < selectedK ||
        (queryStart != -1 &&
         (queryStart < 0 || queryStart + rows > keyLength)) ||
        indices.dims != std::vector<int>({rows, outputWidth})) {
        return false;
    }

    // A query's top-K uses all its visible blocks, independently of other
    // query rows. Reuse the score storage on the same stream across tiles.
    if (rows >= 64 && completeBlocks > selectedK) {
        int32_t *selectedAll = (int32_t *)FastllmCudaMalloc(size_t(rows) * selectedK * sizeof(int32_t));
        if (selectedAll != nullptr) {
            if (FastllmCudaQwen4QSASelectHalfSm75Slice(
                    query, compressedKeys, selectedAll, 0, rows,
                    completeBlocks, selectedK, heads, headDim,
                    compressRatio, queryStart, cudaStreamPerThread)) {
                const int expandBlocks = std::min<uint64_t>(1024, (uint64_t(rows) * outputWidth + 255) / 256);
                Qwen4QSAExpandIndicesKernel<<<expandBlocks, 256, 0, cudaStreamPerThread>>>(
                    selectedAll, reinterpret_cast<int32_t *>(indices.cudaData),
                    rows, selectedK, compressRatio, completeBlocks,
                    keyLength, outputWidth, queryStart, nullptr);
                const bool expandOk = (cudaGetLastError() == cudaSuccess);
                FastllmCudaFree(selectedAll);
                return expandOk;
            }
            FastllmCudaFree(selectedAll);
        }
    }
    const int tileRows = fastllm::qwen4::QsaScoreTileRows(rows, completeBlocks);
    float *scores = (float*)FastllmCudaMalloc(
        (size_t)tileRows * completeBlocks * sizeof(float));
    int32_t *selectedBlocks = (int32_t*)FastllmCudaMalloc(
        (size_t)tileRows * selectedK * sizeof(int32_t));
    if (scores == nullptr || selectedBlocks == nullptr) {
        FastllmCudaFree(scores);
        FastllmCudaFree(selectedBlocks);
        return false;
    }
    bool success = true;
    for (int first = 0; first < rows && success; first += tileRows) {
        success = FastllmCudaQwen4QSASelectLaunch(
            query, compressedKeys, nullptr, scores, selectedBlocks, indices,
            std::min(tileRows, rows - first), completeBlocks, selectedK, outputWidth,
            heads, headDim, compressRatio, queryStart < 0 ? queryStart : queryStart + first,
            keyLength, first);
    }
    FastllmCudaFree(scores);
    FastllmCudaFree(selectedBlocks);
    return success;
}

bool FastllmCudaQwen4QSAAppendRaggedGraph(
        const fastllm::Data &rawKey,
        const fastllm::Data &position,
        const int32_t *decodeMeta, int tokenOffset,
        int compressRatio,
        fastllm::Data &tailKeys,
        fastllm::Data &tailPositions, const int32_t *validRows) {
    const int headDim = tailKeys.dims.size() == 2
        ? tailKeys.dims[1] : 0;
    const int tailCapacity = tailKeys.expansionDims.size() == 2
        ? tailKeys.expansionDims[0]
        : (tailKeys.dims.size() == 2 ? tailKeys.dims[0] : 0);
    const int positionCapacity = tailPositions.expansionDims.size() == 1
        ? tailPositions.expansionDims[0]
        : (tailPositions.dims.size() == 1 ? tailPositions.dims[0] : 0);
    if (decodeMeta == nullptr || tokenOffset < 0 || compressRatio <= 0 ||
        rawKey.dataDevice != fastllm::DataDevice::CUDA ||
        position.dataDevice != fastllm::DataDevice::CUDA ||
        tailKeys.dataDevice != fastllm::DataDevice::CUDA ||
        tailPositions.dataDevice != fastllm::DataDevice::CUDA ||
        rawKey.cudaData == nullptr || position.cudaData == nullptr ||
        tailKeys.cudaData == nullptr || tailPositions.cudaData == nullptr ||
        rawKey.dataType != fastllm::DataType::FLOAT32 ||
        position.dataType != fastllm::DataType::FLOAT32 ||
        tailKeys.dataType != fastllm::DataType::FLOAT32 ||
        tailPositions.dataType != fastllm::DataType::FLOAT32 ||
        headDim <= 0 || rawKey.Count(0) != (uint64_t)headDim ||
        position.Count(0) < 1 || tailCapacity < compressRatio ||
        positionCapacity < compressRatio || tailKeys.strides.size() != 2 ||
        tailKeys.strides[0] != (uint64_t)headDim) {
        return false;
    }
    constexpr int threads = 128;
    Qwen4QSAAppendGraphKernel<<<
        1, threads, 0, cudaStreamPerThread>>>(
        (const float*)rawKey.cudaData,
        (const float*)position.cudaData, decodeMeta,
        (float*)tailKeys.cudaData,
        (float*)tailPositions.cudaData, headDim, tokenOffset,
        compressRatio, validRows);
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4QSACommitRaggedGraph(
        const fastllm::Data &compressedKey,
        const int32_t *decodeMeta, int tokenOffset,
        int compressRatio,
        fastllm::Data &compressedKeys, const int32_t *validRows) {
    const int headDim = compressedKeys.dims.size() == 2
        ? compressedKeys.dims[1] : 0;
    const int capacity = compressedKeys.expansionDims.size() == 2
        ? compressedKeys.expansionDims[0]
        : (compressedKeys.dims.size() == 2
            ? compressedKeys.dims[0] : 0);
    if (decodeMeta == nullptr || tokenOffset < 0 || compressRatio <= 0 ||
        compressedKey.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKeys.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKey.cudaData == nullptr ||
        compressedKeys.cudaData == nullptr ||
        compressedKey.dataType != fastllm::DataType::FLOAT32 ||
        !Qwen4ValidIndexDataType(compressedKeys) ||
        headDim <= 0 || capacity <= 0 ||
        compressedKey.Count(0) != (uint64_t)headDim ||
        compressedKeys.strides.size() != 2 ||
        compressedKeys.strides[0] != (uint64_t)headDim) {
        return false;
    }
    constexpr int threads = 128;
    Qwen4QSACommitGraphKernel<<<
        1, threads, 0, cudaStreamPerThread>>>(
        (const float*)compressedKey.cudaData, decodeMeta,
        Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), headDim,
        compressRatio, tokenOffset, capacity, validRows);
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

static bool FastllmCudaQwen4QSAAppendCompress4Launch(
        const fastllm::Data &rawKeys,
        const fastllm::Data &positions,
        const fastllm::Data &normWeight,
        float ropeTheta,
        const int32_t *decodeMeta, int previousLength,
        fastllm::Data &tailKeys,
        fastllm::Data &tailPositions,
        fastllm::Data &compressedKeys,
        float eps, const int32_t *validRows) {
    const int sequence = rawKeys.dims.size() == 2 ? rawKeys.dims[0] : 0;
    constexpr int ratio = 4;
    constexpr int headDim = 128;
    const int tailCapacity = tailKeys.expansionDims.size() == 2
        ? tailKeys.expansionDims[0]
        : (tailKeys.dims.size() == 2 ? tailKeys.dims[0] : 0);
    const int positionCapacity = tailPositions.expansionDims.size() == 1
        ? tailPositions.expansionDims[0]
        : (tailPositions.dims.size() == 1
            ? tailPositions.dims[0] : 0);
    const int compressedCapacity =
        compressedKeys.expansionDims.size() == 2
            ? compressedKeys.expansionDims[0]
            : (compressedKeys.dims.size() == 2
                ? compressedKeys.dims[0] : 0);
    if ((decodeMeta == nullptr && previousLength < 0) ||
        rawKeys.dataDevice != fastllm::DataDevice::CUDA ||
        positions.dataDevice != fastllm::DataDevice::CUDA ||
        normWeight.dataDevice != fastllm::DataDevice::CUDA ||
        tailKeys.dataDevice != fastllm::DataDevice::CUDA ||
        tailPositions.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKeys.dataDevice != fastllm::DataDevice::CUDA ||
        rawKeys.cudaData == nullptr || positions.cudaData == nullptr ||
        normWeight.cudaData == nullptr || tailKeys.cudaData == nullptr ||
        tailPositions.cudaData == nullptr ||
        compressedKeys.cudaData == nullptr ||
        rawKeys.dataType != fastllm::DataType::FLOAT32 ||
        positions.dataType != fastllm::DataType::FLOAT32 ||
        normWeight.dataType != fastllm::DataType::FLOAT32 ||
        tailKeys.dataType != fastllm::DataType::FLOAT32 ||
        tailPositions.dataType != fastllm::DataType::FLOAT32 ||
        !Qwen4ValidIndexDataType(compressedKeys) ||
        sequence < 1 || sequence > ratio ||
        rawKeys.dims != std::vector<int>({sequence, headDim}) ||
        positions.Count(0) < sequence ||
        normWeight.Count(0) != headDim ||
        ropeTheta <= 0.0f || tailCapacity < ratio ||
        positionCapacity < ratio || compressedCapacity <= 0 ||
        (decodeMeta == nullptr &&
         ((int64_t)previousLength + sequence) / ratio > compressedCapacity) ||
        tailKeys.strides.size() != 2 ||
        tailKeys.strides[0] != headDim ||
        compressedKeys.strides.size() != 2 ||
        compressedKeys.strides[0] != headDim) {
        return false;
    }
    Qwen4QSAAppendCompress4ExactKernel<<<
        1, 64, 0, cudaStreamPerThread>>>(
        (const float *)rawKeys.cudaData,
        (const float *)positions.cudaData,
        (const float *)normWeight.cudaData,
        ropeTheta,
        decodeMeta, previousLength,
        (float *)tailKeys.cudaData,
        (float *)tailPositions.cudaData,
        Qwen4IndexPayload(compressedKeys),
        compressedCapacity, sequence, eps, validRows, Qwen4IndexMapping(compressedKeys));
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4QSAAppendCompress4(
        const fastllm::Data &rawKeys,
        const fastllm::Data &positions,
        const fastllm::Data &normWeight,
        float ropeTheta,
        int previousLength,
        fastllm::Data &tailKeys,
        fastllm::Data &tailPositions,
        fastllm::Data &compressedKeys,
        float eps) {
    return FastllmCudaQwen4QSAAppendCompress4Launch(
        rawKeys, positions, normWeight, ropeTheta,
        nullptr, previousLength, tailKeys, tailPositions,
        compressedKeys, eps, nullptr);
}

bool FastllmCudaQwen4QSAAppendCompress4RaggedGraph(
        const fastllm::Data &rawKeys,
        const fastllm::Data &positions,
        const fastllm::Data &normWeight,
        float ropeTheta,
        const int32_t *decodeMeta,
        fastllm::Data &tailKeys,
        fastllm::Data &tailPositions,
        fastllm::Data &compressedKeys,
        float eps, const int32_t *validRows) {
    if (decodeMeta == nullptr) {
        return false;
    }
    return FastllmCudaQwen4QSAAppendCompress4Launch(
        rawKeys, positions, normWeight, ropeTheta,
        decodeMeta, 0, tailKeys, tailPositions,
        compressedKeys, eps, validRows);
}

bool FastllmCudaQwen4QSASelectGraph(
        const fastllm::Data &query,
        const fastllm::Data &compressedKeys,
        const int32_t *decodeMeta, fastllm::Data &scores,
        fastllm::Data &selectedBlocks, fastllm::Data &indices,
        int heads, int headDim, int tokenBudget,
        int compressRatio) {
    const int selectedK = compressRatio > 0
        ? tokenBudget / compressRatio : 0;
    const int rows = heads > 0 && headDim > 0
        ? (int)(query.Count(0) / ((uint64_t)heads * headDim)) : 0;
    const int outputWidth = indices.dims.size() == 2
        ? indices.dims[1] : 0;
    const int capacity = compressedKeys.expansionDims.size() == 2
        ? compressedKeys.expansionDims[0]
        : (compressedKeys.dims.size() == 2
            ? compressedKeys.dims[0] : 0);
    if (decodeMeta == nullptr ||
        query.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKeys.dataDevice != fastllm::DataDevice::CUDA ||
        scores.dataDevice != fastllm::DataDevice::CUDA ||
        selectedBlocks.dataDevice != fastllm::DataDevice::CUDA ||
        indices.dataDevice != fastllm::DataDevice::CUDA ||
        query.cudaData == nullptr || compressedKeys.cudaData == nullptr ||
        scores.cudaData == nullptr || selectedBlocks.cudaData == nullptr ||
        indices.cudaData == nullptr || !Qwen4CudaActivationType(query.dataType) ||
        !Qwen4ValidIndexDataType(compressedKeys) ||
        scores.dataType != fastllm::DataType::FLOAT32 ||
        selectedBlocks.dataType != fastllm::DataType::INT32 ||
        indices.dataType != fastllm::DataType::INT32 ||
        compressedKeys.dims.size() != 2 ||
        compressedKeys.dims[1] != headDim ||
        compressedKeys.strides.size() != 2 ||
        compressedKeys.strides[0] != (uint64_t)headDim ||
        rows <= 0 || heads <= 0 || heads > 32 || headDim <= 0 ||
        tokenBudget <= 0 || compressRatio <= 0 ||
        tokenBudget % compressRatio != 0 || capacity < selectedK ||
        outputWidth < tokenBudget ||
        outputWidth >= tokenBudget + compressRatio ||
        scores.dims != std::vector<int>({rows, capacity}) ||
        selectedBlocks.dims != std::vector<int>({rows, selectedK}) ||
        indices.dims != std::vector<int>({rows, outputWidth})) {
        return false;
    }

    const int queryStart = rows > 1 ? -2 : -1;
    return FastllmCudaQwen4QSASelectLaunch(
        query, compressedKeys, decodeMeta,
        reinterpret_cast<float *>(scores.cudaData),
        reinterpret_cast<int32_t *>(selectedBlocks.cudaData), indices,
        rows, capacity, selectedK, outputWidth,
        heads, headDim, compressRatio, queryStart,
        capacity * compressRatio);
}

static bool Qwen4AttentionCudaData(const fastllm::Data &data, int device,
                                  bool dense = true) {
    if (data.dataDevice != fastllm::DataDevice::CUDA || !data.cudaData ||
        data.multiDeviceData || (!data.dataDeviceIds.empty() &&
        data.dataDeviceIds[0] != device) ||
        (dense && data.strides.size() != data.dims.size())) {
        return false;
    }
    if (dense) {
        uint64_t stride = 1;
        for (int i = (int)data.dims.size() - 1; i >= 0; --i) {
            if (data.strides[i] != stride) return false;
            stride *= data.dims[i];
        }
    }
    return true;
}

static void Qwen4AttentionAllocate(fastllm::Data &data,
                                   const fastllm::Data &reference,
                                   const std::vector<int> &shape, bool initialize = true) {
    data.dataType = reference.dataType;
    data.UpdateUnitSize();
    data.Resize(shape);
    data.ToDevice(fastllm::DataDevice::CUDA, reference.dataDeviceIds, false);
    data.Allocate(initialize);
}

// Store only the unfinished group. Existing prefix slots survive an append
// that does not close a group; all reads by compression precede this launch.
__global__ static void Qwen4StoreIndexTail(const float *keys, const float *positions,
        float *tail, float *tailPositions, int previous, int rows, int axes, int axisStride) {
    const int remaining = (previous + rows) % 4;
    for (int i = threadIdx.x; i < remaining * 128; i += blockDim.x) {
        const int row = i / 128;
        const int source = rows - remaining + row;
        if (source < 0) continue;
        tail[i] = keys[uint64_t(source) * 128 + i % 128];
        if (i % 128 < axes)
            tailPositions[row * axes + i % 128] = positions[(i % 128) * axisStride + source];
    }
}

void FastllmCudaQwen4AppendPagedIndex(const fastllm::Data &keys, const fastllm::Data &positions,
        const fastllm::Data &norm, int previous, int axes, int sectionH, int sectionW, float eps,
        float theta, fastllm::Data &tail, fastllm::Data &tailPositions, fastllm::Data &blocks) {
    const int rows = keys.dims[0], completed = (previous % 4 + rows) / 4;
    const int stride = positions.Count(0) == uint64_t(rows) * 3 ? rows : 0;
    if (completed) {
        Qwen4QSAAppendCompress4ExactKernel<true><<<completed, 64, 0, cudaStreamPerThread>>>(
            (const float*)keys.cudaData, (const float*)positions.cudaData, (const float*)norm.cudaData, theta,
            nullptr, previous, (float*)tail.cudaData, (float*)tailPositions.cudaData, Qwen4IndexPayload(blocks),
            blocks.expansionDims[0], rows, eps, nullptr, Qwen4IndexMapping(blocks), stride, axes, sectionH, sectionW);
        fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess, "QSA paged compression failed.");
    }
    if ((previous + rows) % 4) {
        Qwen4StoreIndexTail<<<1, 128, 0, cudaStreamPerThread>>>((const float*)keys.cudaData,
            (const float*)positions.cudaData, (float*)tail.cudaData, (float*)tailPositions.cudaData,
            previous, rows, axes, stride);
        fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess, "QSA tail append failed.");
    }
}

bool FastllmCudaQwen4CompressPrefillGroups(const fastllm::Data &keys, const fastllm::Data &positions,
        const fastllm::Data &norm, int ratio, int rotary, float eps, float theta, fastllm::Data &output) {
    const int device = FastllmCudaGetDevice();
    if (ratio != 4 || rotary != 64 || keys.dims.size() != 2 || keys.dims[1] != 128 ||
        keys.dims[0] < 4 || positions.dims != std::vector<int>{keys.dims[0]} ||
        norm.dims != std::vector<int>{128} || keys.dataType != fastllm::FLOAT32 ||
        positions.dataType != keys.dataType || norm.dataType != keys.dataType ||
        !Qwen4AttentionCudaData(keys, device) || !Qwen4AttentionCudaData(positions, device) ||
        !Qwen4AttentionCudaData(norm, device) || (uintptr_t(norm.cudaData) & 15)) return false;
    const int blocks = keys.dims[0] / ratio;
    Qwen4AttentionAllocate(output, keys, {blocks, 128}, false);
    Qwen4QSAAppendCompress4ExactKernel<true><<<blocks, 64, 0, cudaStreamPerThread>>>(
        (const float *)keys.cudaData, (const float *)positions.cudaData, (const float *)norm.cudaData, theta,
        nullptr, 0, nullptr, nullptr, (float *)output.cudaData, blocks, 4, eps, nullptr);
    fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess, "QSA prefill group compression failed.");
    return true;
}

bool FastllmCudaQwen4AttentionPrepare(
        const fastllm::Data &qGate, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &qNorm,
        const fastllm::Data &kNorm, const fastllm::Data &positions,
        fastllm::Data &query, fastllm::Data &gate,
        fastllm::Data &keyCache, fastllm::Data &valueCache,
        int headDim, int rotaryDim, int sectionH, int sectionW,
        float eps, float ropeTheta, int previousLength) {
    const int device = FastllmCudaGetDevice();
    const bool kvOnly = qGate.dims.empty();
    if (headDim <= 0 || headDim >= 512 || headDim % 4 ||
        rotaryDim <= 0 || rotaryDim > headDim || rotaryDim % 2 ||
        !std::isfinite(eps) || eps <= 0 || !std::isfinite(ropeTheta) || ropeTheta <= 0 ||
        !Qwen4CudaActivationType(key.dataType) ||
        key.dims.size() != 3 || value.dataType != key.dataType ||
        value.dims != key.dims || key.dims[0] <= 0 || key.dims[1] <= 0 ||
        key.dims[2] <= 0 || key.dims[2] % headDim ||
        kNorm.dataType != fastllm::DataType::FLOAT32 ||
        kNorm.dims != std::vector<int>({headDim}) ||
        positions.dataType != fastllm::DataType::FLOAT32 || positions.dims.size() != 2) {
        return false;
    }
    if (!kvOnly &&
        (qGate.dataType != key.dataType || qGate.dims.size() != 3 ||
         qGate.dims[0] != key.dims[0] || qGate.dims[1] != key.dims[1] ||
         qGate.dims[2] <= 0 || qGate.dims[2] % (headDim * 2) ||
         qNorm.dataType != fastllm::DataType::FLOAT32 || qNorm.dims != kNorm.dims)) {
        return false;
    }
    const int batch = key.dims[0], sequence = key.dims[1];
    const int qHeads = kvOnly ? 0 : qGate.dims[2] / (headDim * 2);
    const int kvHeads = key.dims[2] / headDim;
    const bool interleaved = positions.dims[0] == 3;
    if (positions.dims[1] < sequence || (!kvOnly && (qHeads % kvHeads)) ||
        (interleaved ? (batch != 1 || sectionH < 0 || sectionW < 0 ||
                        sectionH + sectionW > rotaryDim / 2)
                     : positions.dims[0] != batch)) return false;
    if (!kvOnly && (!Qwen4AttentionCudaData(qGate, device) || !Qwen4AttentionCudaData(qNorm, device))) {
        return false;
    }
    for (const auto *data : {&key, &value, &kNorm, &positions}) {
        if (!Qwen4AttentionCudaData(*data, device)) return false;
    }
    if (keyCache.dataType != valueCache.dataType) return false;
    for (const auto *cache : {&keyCache, &valueCache}) {
        const auto &capacity = cache->expansionDims.empty() ? cache->dims : cache->expansionDims;
        if (!Qwen4AttentionCudaData(*cache, device, false) ||
            (cache->dataType != key.dataType && cache->dataType != fastllm::FP8_E4M3) || capacity.size() != 3 ||
            capacity[0] != batch * kvHeads || capacity[2] != headDim ||
            cache->strides.size() != 3 || cache->strides[2] != 1 ||
            cache->strides[1] != (uint64_t)headDim ||
            cache->strides[0] < (uint64_t)capacity[1] * headDim ||
            previousLength < 0 || (int64_t)previousLength + sequence > capacity[1]) return false;
    }
    if (!kvOnly) {
        Qwen4AttentionAllocate(query, qGate, {batch * qHeads, sequence, headDim});
        Qwen4AttentionAllocate(gate, qGate, {batch, sequence, qHeads * headDim});
    }
    auto launch = [&](auto scalar) {
        using T = decltype(scalar);
        Qwen4AttentionPrepareKernel<T><<<batch * sequence * (qHeads + kvHeads), 64, 0, cudaStreamPerThread>>>(
            kvOnly ? nullptr : (const T*)qGate.cudaData, (const T*)key.cudaData, (const T*)value.cudaData,
            kvOnly ? nullptr : (const float*)qNorm.cudaData, (const float*)kNorm.cudaData,
            (const float*)positions.cudaData, kvOnly ? nullptr : (T*)query.cudaData, kvOnly ? nullptr : (T*)gate.cudaData,
            (T*)Qwen4CachePayload(keyCache), (T*)Qwen4CachePayload(valueCache), sequence, qHeads, kvHeads,
            headDim, rotaryDim, positions.dims[1], interleaved, sectionH, sectionW,
            eps, ropeTheta, previousLength, keyCache.strides[0], valueCache.strides[0], Qwen4GetCacheAddress(keyCache, valueCache));
    };
    if (!kvOnly && (keyCache.dataType == fastllm::FLOAT16 || keyCache.dataType == fastllm::FP8_E4M3) &&
        qGate.dataType == fastllm::FLOAT16 && sequence >= 32 && headDim == 256 && rotaryDim == 64 &&
        !keyCache.kvMemCache && !valueCache.kvMemCache && !(keyCache.strides[0] % 2) && !(valueCache.strides[0] % 2) &&
        !((uintptr_t(qGate.cudaData) | uintptr_t(key.cudaData) | uintptr_t(value.cudaData) |
           uintptr_t(Qwen4CachePayload(keyCache)) | uintptr_t(Qwen4CachePayload(valueCache))) & 3) &&
        !((uintptr_t(qNorm.cudaData) | uintptr_t(kNorm.cudaData)) & 7)) {
        if (keyCache.dataType == fastllm::FP8_E4M3) {
            Qwen4PreparePrefillHeads<true><<<batch * sequence, 256, 0, cudaStreamPerThread>>>(
                (const half *)qGate.cudaData, (const half *)key.cudaData, (const half *)value.cudaData,
                (const float *)qNorm.cudaData, (const float *)kNorm.cudaData, (const float *)positions.cudaData,
                (half *)query.cudaData, (half *)gate.cudaData, (half *)Qwen4CachePayload(keyCache),
                (half *)Qwen4CachePayload(valueCache), sequence, qHeads, kvHeads, positions.dims[1],
                interleaved, sectionH, sectionW, eps, ropeTheta, previousLength, keyCache.strides[0],
                valueCache.strides[0], Qwen4GetCacheAddress(keyCache, valueCache));
        } else {
            Qwen4PreparePrefillHeads<false><<<batch * sequence, 256, 0, cudaStreamPerThread>>>(
                (const half *)qGate.cudaData, (const half *)key.cudaData, (const half *)value.cudaData,
                (const float *)qNorm.cudaData, (const float *)kNorm.cudaData, (const float *)positions.cudaData,
                (half *)query.cudaData, (half *)gate.cudaData, (half *)Qwen4CachePayload(keyCache),
                (half *)Qwen4CachePayload(valueCache), sequence, qHeads, kvHeads, positions.dims[1],
                interleaved, sectionH, sectionW, eps, ropeTheta, previousLength, keyCache.strides[0],
                valueCache.strides[0], Qwen4GetCacheAddress(keyCache, valueCache));
        }
    } else if (key.dataType == fastllm::DataType::FLOAT32) launch(float{});
    else if (key.dataType == fastllm::DataType::FLOAT16) launch(half{});
    else launch(__nv_bfloat16{});
    DeviceSync();
    fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess,
                            "Qwen4 fused attention preparation failed.");
    return true;
}

bool FastllmCudaQwen4AttentionOutput(
        const fastllm::Data &context, const fastllm::Data &gate,
        fastllm::Data &output) {
    const int device = FastllmCudaGetDevice();
    if (context.dims.size() != 3 || gate.dims.size() != 3 ||
        !Qwen4CudaActivationType(context.dataType) || gate.dataType != context.dataType ||
        !Qwen4AttentionCudaData(context, device, false) ||
        !Qwen4AttentionCudaData(gate, device) || gate.dims[0] <= 0 ||
        context.dims[0] <= 0 || context.dims[0] % gate.dims[0] ||
        context.dims[1] <= 0 || context.dims[2] <= 0 ||
        context.dims[1] != gate.dims[1] ||
        gate.dims[2] != context.dims[0] / gate.dims[0] * context.dims[2] ||
        context.strides[2] != 1 || context.strides[1] != (uint64_t)context.dims[2] ||
        context.strides[0] < (uint64_t)context.dims[1] * context.dims[2] ||
        &output == &context || &output == &gate) return false;
    // The gate kernel writes every element, including every row on replay.
    Qwen4AttentionAllocate(output, gate, gate.dims, false);
    const uint64_t count = gate.Count(0);
    const int blocks = std::min<uint64_t>(65535, (count + 255) / 256);
    auto launch = [&](auto scalar) {
        using T = decltype(scalar);
        Qwen4AttentionOutputKernel<T><<<blocks, 256, 0, cudaStreamPerThread>>>(
            (const T*)context.cudaData, (const T*)gate.cudaData, (T*)output.cudaData,
            count, context.dims[0] / gate.dims[0], context.dims[1], context.dims[2],
            context.strides[0]);
    };
    if (context.dataType == fastllm::DataType::FLOAT32) launch(float{});
    else if (context.dataType == fastllm::DataType::FLOAT16) launch(half{});
    else launch(__nv_bfloat16{});
    DeviceSync();
    fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess,
                            "Qwen4 fused attention output failed.");
    return true;
}

static bool FastllmCudaQwen4KVAppendImpl(
        const fastllm::Data &key, const fastllm::Data &value,
        const int32_t *decodeMeta, int previousLength,
        fastllm::Data &keyCache, fastllm::Data &valueCache) {
    const int heads = key.dims.size() == 3 ? key.dims[0] : 0;
    const int sequence = key.dims.size() == 3 ? key.dims[1] : 0;
    const int headDim = key.dims.size() == 3 ? key.dims[2] : 0;
    const int keyCacheHeads = keyCache.dims.size() == 3
        ? keyCache.dims[0]
        : (keyCache.expansionDims.size() == 3
            ? keyCache.expansionDims[0] : 0);
    const int valueCacheHeads = valueCache.dims.size() == 3
        ? valueCache.dims[0]
        : (valueCache.expansionDims.size() == 3
            ? valueCache.expansionDims[0] : 0);
    const int keyCacheDim = keyCache.dims.size() == 3
        ? keyCache.dims[2]
        : (keyCache.expansionDims.size() == 3
            ? keyCache.expansionDims[2] : 0);
    const int valueCacheDim = valueCache.dims.size() == 3
        ? valueCache.dims[2]
        : (valueCache.expansionDims.size() == 3
            ? valueCache.expansionDims[2] : 0);
    const int keyCapacity = keyCache.expansionDims.size() == 3
        ? keyCache.expansionDims[1]
        : (keyCache.dims.size() == 3 ? keyCache.dims[1] : 0);
    const int valueCapacity = valueCache.expansionDims.size() == 3
        ? valueCache.expansionDims[1]
        : (valueCache.dims.size() == 3 ? valueCache.dims[1] : 0);
    if (key.dataDevice != fastllm::DataDevice::CUDA ||
        value.dataDevice != fastllm::DataDevice::CUDA ||
        keyCache.dataDevice != fastllm::DataDevice::CUDA ||
        valueCache.dataDevice != fastllm::DataDevice::CUDA ||
        key.cudaData == nullptr || value.cudaData == nullptr ||
        keyCache.cudaData == nullptr || valueCache.cudaData == nullptr ||
        !Qwen4CudaActivationType(key.dataType) ||
        value.dataType != key.dataType || valueCache.dataType != keyCache.dataType ||
        (keyCache.dataType != key.dataType && keyCache.dataType != fastllm::FP8_E4M3) || key.dims.size() != 3 ||
        value.dims != key.dims || heads <= 0 || sequence <= 0 ||
        headDim <= 0 || keyCacheHeads != heads ||
        valueCacheHeads != heads || keyCacheDim != headDim ||
        valueCacheDim != headDim || keyCapacity <= 0 ||
        valueCapacity <= 0 || key.strides.size() != 3 ||
        value.strides.size() != 3 || keyCache.strides.size() != 3 ||
        valueCache.strides.size() != 3 ||
        key.strides[1] != (uint64_t)headDim ||
        value.strides[1] != (uint64_t)headDim ||
        keyCache.strides[1] != (uint64_t)headDim ||
        valueCache.strides[1] != (uint64_t)headDim ||
        (decodeMeta == nullptr &&
         (previousLength < 0 || previousLength + sequence > keyCapacity ||
          previousLength + sequence > valueCapacity)) ||
        (decodeMeta != nullptr &&
         (sequence > keyCapacity || sequence > valueCapacity))) {
        return false;
    }
    constexpr int threads = 256;
    const int blocks = std::min(
        1024, (heads * sequence * headDim + threads - 1) / threads);
    const auto address = Qwen4GetCacheAddress(keyCache, valueCache);
    auto launch = [&](auto tag) {
        using T = decltype(tag);
        Qwen4KVAppendKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const T*)key.cudaData, (const T*)value.cudaData,
            decodeMeta, (T*)Qwen4CachePayload(keyCache),
            (T*)Qwen4CachePayload(valueCache), heads, headDim,
            sequence, previousLength,
            (int)key.strides[0], (int)value.strides[0],
            (int)keyCache.strides[0], (int)valueCache.strides[0],
            std::min(keyCapacity, valueCapacity), address);
    };
    if (key.dataType == fastllm::DataType::FLOAT32) launch(float{});
    else if (key.dataType == fastllm::DataType::FLOAT16) launch(half{});
    else launch(__nv_bfloat16{});
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4KVAppend(
        const fastllm::Data &key, const fastllm::Data &value,
        int previousLength,
        fastllm::Data &keyCache, fastllm::Data &valueCache) {
    return FastllmCudaQwen4KVAppendImpl(
        key, value, nullptr, previousLength, keyCache, valueCache);
}

bool FastllmCudaQwen4KVAppendGraph(
        const fastllm::Data &key, const fastllm::Data &value,
        const int32_t *decodeMeta,
        fastllm::Data &keyCache, fastllm::Data &valueCache) {
    if (decodeMeta == nullptr) {
        return false;
    }
    return FastllmCudaQwen4KVAppendImpl(
        key, value, decodeMeta, 0, keyCache, valueCache);
}

static bool FastllmCudaQwen4GatherKVImpl(
        const fastllm::Data &key, const fastllm::Data &value,
        const fastllm::Data &indices, const int32_t *decodeMeta,
        fastllm::Data &compactKey, fastllm::Data &compactValue) {
    const int keyHeads = key.dims.size() == 3 ? key.dims[0] : 0;
    const int keyLength = key.dims.size() == 3 ? key.dims[1] : 0;
    const int headDim = key.dims.size() == 3 ? key.dims[2] : 0;
    const int width = indices.dims.size() == 2 ? indices.dims[1] : 0;
    const std::vector<int> compactDims = {keyHeads, width, headDim};
    const bool graphMode = decodeMeta != nullptr;
    const int capacity = graphMode && key.expansionDims.size() == 3
        ? key.expansionDims[1] : keyLength;
    const int valueCapacity = value.expansionDims.size() == 3
        ? value.expansionDims[1]
        : (value.dims.size() == 3 ? value.dims[1] : 0);
    if (key.dataDevice != fastllm::DataDevice::CUDA ||
        value.dataDevice != fastllm::DataDevice::CUDA ||
        indices.dataDevice != fastllm::DataDevice::CUDA ||
        compactKey.dataDevice != fastllm::DataDevice::CUDA ||
        compactValue.dataDevice != fastllm::DataDevice::CUDA ||
        key.cudaData == nullptr || value.cudaData == nullptr ||
        indices.cudaData == nullptr || compactKey.cudaData == nullptr ||
        compactValue.cudaData == nullptr ||
        !Qwen4CudaActivationType(compactKey.dataType) || value.dataType != key.dataType ||
        (key.dataType != compactKey.dataType && key.dataType != fastllm::FP8_E4M3) ||
        compactValue.dataType != compactKey.dataType ||
        indices.dataType != fastllm::DataType::INT32 ||
        key.dims.size() != 3 || value.dims != key.dims ||
        indices.dims.size() != 2 || indices.dims[0] != 1 ||
        keyHeads <= 0 || keyLength <= 0 || headDim <= 0 || width <= 0 ||
        capacity <= 0 ||
        compactKey.dims != compactDims || compactValue.dims != compactDims ||
        key.strides.size() != 3 || value.strides.size() != 3 ||
        indices.strides.size() != 2 ||
        key.strides[1] != (uint64_t)headDim ||
        value.strides[1] != (uint64_t)headDim ||
        indices.strides[0] != (uint64_t)width ||
        (graphMode &&
         (valueCapacity != capacity || compactKey.strides.size() != 3 ||
          compactValue.strides.size() != 3 ||
          compactKey.strides[0] != (uint64_t)width * headDim ||
          compactValue.strides[0] != (uint64_t)width * headDim))) {
        return false;
    }
    constexpr int threads = 256;
    const uint64_t count = (uint64_t)keyHeads * width * headDim;
    const int blocks = std::min<uint64_t>(
        1024, (count + threads - 1) / threads);
    if (auto *cache = fastllm::Qwen4GetKvMem(key))
        cache->Prepare(indices, 0, 1, keyLength, decodeMeta);
    const auto address = Qwen4GetCacheAddress(key, value);
    auto launch = [&](auto tag) {
        using T = decltype(tag);
        Qwen4GatherKVKernel<<<blocks, threads, 0, cudaStreamPerThread>>>(
            (const T*)Qwen4CachePayload(key), (const T*)Qwen4CachePayload(value),
            (const int32_t*)indices.cudaData, (T*)compactKey.cudaData,
            (T*)compactValue.cudaData, keyHeads, capacity,
            (int)key.strides[0], (int)value.strides[0],
            headDim, width, decodeMeta, address);
    };
    if (compactKey.dataType == fastllm::DataType::FLOAT32) launch(float{});
    else if (compactKey.dataType == fastllm::DataType::FLOAT16) launch(half{});
    else launch(__nv_bfloat16{});
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4GatherKVGraph(
        const fastllm::Data &key, const fastllm::Data &value,
        const fastllm::Data &indices, const int32_t *decodeMeta,
        fastllm::Data &compactKey, fastllm::Data &compactValue) {
    if (decodeMeta == nullptr) {
        return false;
    }
    return FastllmCudaQwen4GatherKVImpl(
        key, value, indices, decodeMeta, compactKey, compactValue);
}

bool FastllmCudaQwen4QSABuildMask(
        const fastllm::Data &indices,
        const fastllm::Data &reference,
        fastllm::Data &mask, int keyLength) {
    const int rows = indices.dims.size() == 2 ? indices.dims[0] : 0;
    const int width = indices.dims.size() == 2 ? indices.dims[1] : 0;
    if (indices.dataDevice != fastllm::DataDevice::CUDA ||
        reference.dataDevice != fastllm::DataDevice::CUDA ||
        mask.dataDevice != fastllm::DataDevice::CUDA ||
        indices.cudaData == nullptr || reference.cudaData == nullptr ||
        mask.cudaData == nullptr ||
        indices.dataType != fastllm::DataType::INT32 ||
        !Qwen4CudaActivationType(reference.dataType) ||
        mask.dataType != reference.dataType ||
        indices.dims.size() != 2 || rows <= 0 || width <= 0 ||
        keyLength <= 0 ||
        mask.dims != std::vector<int>({1, rows, keyLength})) {
        return false;
    }
    constexpr int threads = 256;
    const uint64_t maskCount = (uint64_t)rows * keyLength;
    const int fillBlocks = std::min<uint64_t>(
        1024, (maskCount + threads - 1) / threads);
    const int scatterBlocks = std::min(
        1024, (rows * width + threads - 1) / threads);
    if (reference.dataType == fastllm::DataType::FLOAT32) {
        Qwen4QSAFillMaskKernel<<<
            fillBlocks, threads, 0, cudaStreamPerThread>>>(
            (float*)mask.cudaData, maskCount);
        Qwen4QSAScatterMaskKernel<<<
            scatterBlocks, threads, 0, cudaStreamPerThread>>>(
            (const int32_t*)indices.cudaData, (float*)mask.cudaData,
            rows, width, keyLength);
    } else if (reference.dataType == fastllm::DataType::FLOAT16) {
        Qwen4QSAFillMaskKernel<<<
            fillBlocks, threads, 0, cudaStreamPerThread>>>(
            (half*)mask.cudaData, maskCount);
        Qwen4QSAScatterMaskKernel<<<
            scatterBlocks, threads, 0, cudaStreamPerThread>>>(
            (const int32_t*)indices.cudaData, (half*)mask.cudaData,
            rows, width, keyLength);
    } else {
        Qwen4QSAFillMaskKernel<<<
            fillBlocks, threads, 0, cudaStreamPerThread>>>(
            (__nv_bfloat16*)mask.cudaData, maskCount);
        Qwen4QSAScatterMaskKernel<<<
            scatterBlocks, threads, 0, cudaStreamPerThread>>>(
            (const int32_t*)indices.cudaData,
            (__nv_bfloat16*)mask.cudaData,
            rows, width, keyLength);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4GatherKV(
        const fastllm::Data &key, const fastllm::Data &value,
        const fastllm::Data &indices, fastllm::Data &compactKey,
        fastllm::Data &compactValue) {
    return FastllmCudaQwen4GatherKVImpl(
        key, value, indices, nullptr, compactKey, compactValue);
}

static bool FastllmCudaQwen4PrepareSparseBatchImpl(
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        fastllm::Data &packedQuery, fastllm::Data &compactKey,
        fastllm::Data &compactValue, fastllm::Data &paddingMask,
        int rowStart, int rows, const int32_t *decodeMeta,
        int appendedSequence) {
    const int queryHeads = query.dims.size() == 3 ? query.dims[0] : 0;
    const int sequence = query.dims.size() == 3 ? query.dims[1] : 0;
    const int headDim = query.dims.size() == 3 ? query.dims[2] : 0;
    const int keyHeads = key.dims.size() == 3 ? key.dims[0] : 0;
    const int keyLength = key.dims.size() == 3 ? key.dims[1] : 0;
    const bool graphMode = decodeMeta != nullptr;
    const int keyCapacity = graphMode && key.expansionDims.size() == 3
        ? key.expansionDims[1] : keyLength;
    const int valueCapacity = graphMode && value.expansionDims.size() == 3
        ? value.expansionDims[1]
        : (value.dims.size() == 3 ? value.dims[1] : 0);
    const int width = indices.dims.size() == 2 ? indices.dims[1] : 0;
    const std::vector<int> packedQueryDims = {
        rows * queryHeads, 1, headDim};
    const std::vector<int> compactDims = {
        rows * keyHeads, width, headDim};
    const std::vector<int> maskDims = {rows, 1, width};
    if (query.dataDevice != fastllm::DataDevice::CUDA ||
        key.dataDevice != fastllm::DataDevice::CUDA ||
        value.dataDevice != fastllm::DataDevice::CUDA ||
        indices.dataDevice != fastllm::DataDevice::CUDA ||
        packedQuery.dataDevice != fastllm::DataDevice::CUDA ||
        compactKey.dataDevice != fastllm::DataDevice::CUDA ||
        compactValue.dataDevice != fastllm::DataDevice::CUDA ||
        paddingMask.dataDevice != fastllm::DataDevice::CUDA ||
        query.cudaData == nullptr || key.cudaData == nullptr ||
        value.cudaData == nullptr || indices.cudaData == nullptr ||
        packedQuery.cudaData == nullptr || compactKey.cudaData == nullptr ||
        compactValue.cudaData == nullptr || paddingMask.cudaData == nullptr ||
        !Qwen4CudaActivationType(query.dataType) ||
        (key.dataType != query.dataType && key.dataType != fastllm::FP8_E4M3) || value.dataType != key.dataType ||
        packedQuery.dataType != query.dataType ||
        compactKey.dataType != query.dataType ||
        compactValue.dataType != query.dataType ||
        paddingMask.dataType != query.dataType ||
        indices.dataType != fastllm::DataType::INT32 ||
        query.dims.size() != 3 || key.dims.size() != 3 ||
        value.dims != key.dims || indices.dims.size() != 2 ||
        indices.dims[0] != sequence || queryHeads <= 0 || keyHeads <= 0 ||
        keyLength <= 0 || keyCapacity <= 0 || headDim <= 0 ||
        key.dims[2] != headDim ||
        width <= 0 || rowStart < 0 || rows <= 0 ||
        rowStart + rows > sequence ||
        (graphMode &&
         (appendedSequence <= 0 || appendedSequence != sequence ||
          valueCapacity != keyCapacity)) ||
        packedQuery.dims != packedQueryDims ||
        compactKey.dims != compactDims || compactValue.dims != compactDims ||
        paddingMask.dims != maskDims ||
        key.strides.size() != 3 || value.strides.size() != 3 ||
        key.strides[1] != (uint64_t)headDim ||
        value.strides[1] != (uint64_t)headDim) {
        return false;
    }

    constexpr int threads = 256;
    const uint64_t queryCount =
        (uint64_t)rows * queryHeads * headDim;
    const uint64_t kvCount =
        (uint64_t)rows * keyHeads * width * headDim;
    const int queryBlocks = std::min<uint64_t>(
        1024, (queryCount + threads - 1) / threads);
    const int kvBlocks = std::min<uint64_t>(
        1024, (kvCount + threads - 1) / threads);
    const int32_t *indexData = (const int32_t*)indices.cudaData;
    if (auto *cache = fastllm::Qwen4GetKvMem(key))
        cache->Prepare(indices, rowStart, rows, keyLength, decodeMeta, appendedSequence);
    const auto address = Qwen4GetCacheAddress(key, value);
    auto launch = [&](auto tag) {
        using T = decltype(tag);
        Qwen4PackSparseQueryKernel<<<queryBlocks, threads, 0, cudaStreamPerThread>>>(
            (const T*)query.cudaData, (T*)packedQuery.cudaData,
            queryHeads, sequence, headDim, rowStart, rows);
        Qwen4GatherSparseBatchKVKernel<<<kvBlocks, threads, 0, cudaStreamPerThread>>>(
            (const T*)Qwen4CachePayload(key), (const T*)Qwen4CachePayload(value),
            indexData, (T*)compactKey.cudaData,
            (T*)compactValue.cudaData, (T*)paddingMask.cudaData,
            keyHeads, keyCapacity,
            (int)key.strides[0], (int)value.strides[0], headDim,
            width, rowStart, rows, decodeMeta, appendedSequence, address);
    };
    if (query.dataType == fastllm::DataType::FLOAT32) {
        launch(float{});
    } else if (key.dataType == fastllm::FLOAT16 && query.dataType == fastllm::DataType::FLOAT16 &&
               headDim % (int)(sizeof(uint4) / sizeof(half)) == 0 &&
               ((uintptr_t)Qwen4CachePayload(key) % alignof(uint4)) == 0 &&
               ((uintptr_t)Qwen4CachePayload(value) % alignof(uint4)) == 0 &&
               ((uintptr_t)compactKey.cudaData % alignof(uint4)) == 0 &&
               ((uintptr_t)compactValue.cudaData % alignof(uint4)) == 0) {
        Qwen4PackSparseQueryKernel<<<queryBlocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)query.cudaData, (half*)packedQuery.cudaData,
            queryHeads, sequence, headDim, rowStart, rows);
        constexpr int valuesPerVector = sizeof(uint4) / sizeof(half);
        const uint64_t vectorCount = kvCount / valuesPerVector;
        const int vectorBlocks = std::min<uint64_t>(
            1024, (vectorCount + threads - 1) / threads);
        Qwen4GatherSparseBatchKVHalf8Kernel<<<
            vectorBlocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)Qwen4CachePayload(key), (const half*)Qwen4CachePayload(value),
            indexData, (half*)compactKey.cudaData,
            (half*)compactValue.cudaData, (half*)paddingMask.cudaData,
            keyHeads, keyCapacity,
            (int)key.strides[0], (int)value.strides[0], headDim,
            width, rowStart, rows, decodeMeta, appendedSequence, address);
    } else if (query.dataType == fastllm::DataType::FLOAT16) {
        launch(half{});
    } else {
        launch(__nv_bfloat16{});
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4PrepareSparseBatch(
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        fastllm::Data &packedQuery, fastllm::Data &compactKey,
        fastllm::Data &compactValue, fastllm::Data &paddingMask,
        int rowStart, int rows) {
    return FastllmCudaQwen4PrepareSparseBatchImpl(
        query, key, value, indices, packedQuery, compactKey,
        compactValue, paddingMask, rowStart, rows, nullptr, 0);
}

bool FastllmCudaQwen4PrepareSparseBatchGraph(
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        const int32_t *decodeMeta, int appendedSequence,
        fastllm::Data &packedQuery, fastllm::Data &compactKey,
        fastllm::Data &compactValue, fastllm::Data &paddingMask,
        int rowStart, int rows) {
    if (decodeMeta == nullptr) {
        return false;
    }
    return FastllmCudaQwen4PrepareSparseBatchImpl(
        query, key, value, indices, packedQuery, compactKey,
        compactValue, paddingMask, rowStart, rows,
        decodeMeta, appendedSequence);
}

bool FastllmCudaQwen4UnpackSparseBatch(
        const fastllm::Data &packedOutput, fastllm::Data &output,
        int rowStart, int rows) {
    const int queryHeads = output.dims.size() == 3 ? output.dims[0] : 0;
    const int sequence = output.dims.size() == 3 ? output.dims[1] : 0;
    const int headDim = output.dims.size() == 3 ? output.dims[2] : 0;
    const std::vector<int> packedDims = {
        rows * queryHeads, 1, headDim};
    if (packedOutput.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        packedOutput.cudaData == nullptr || output.cudaData == nullptr ||
        !Qwen4CudaActivationType(output.dataType) ||
        packedOutput.dataType != output.dataType ||
        output.dims.size() != 3 || packedOutput.dims != packedDims ||
        queryHeads <= 0 || sequence <= 0 || headDim <= 0 ||
        rowStart < 0 || rows <= 0 || rowStart + rows > sequence) {
        return false;
    }
    constexpr int threads = 256;
    const uint64_t count = (uint64_t)rows * queryHeads * headDim;
    const int blocks = std::min<uint64_t>(
        1024, (count + threads - 1) / threads);
    if (output.dataType == fastllm::DataType::FLOAT32) {
        Qwen4UnpackSparseOutputKernel<<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const float*)packedOutput.cudaData, (float*)output.cudaData,
            queryHeads, sequence, headDim, rowStart, rows);
    } else if (output.dataType == fastllm::DataType::FLOAT16) {
        Qwen4UnpackSparseOutputKernel<<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const half*)packedOutput.cudaData, (half*)output.cudaData,
            queryHeads, sequence, headDim, rowStart, rows);
    } else {
        Qwen4UnpackSparseOutputKernel<<<
            blocks, threads, 0, cudaStreamPerThread>>>(
            (const __nv_bfloat16*)packedOutput.cudaData,
            (__nv_bfloat16*)output.cudaData,
            queryHeads, sequence, headDim, rowStart, rows);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

namespace {
bool Qwen4DenseCudaTensor(const fastllm::Data &data, int device) {
    if (data.dataDevice != fastllm::CUDA || !data.cudaData || data.multiDeviceData ||
        (!data.dataDeviceIds.empty() && data.dataDeviceIds != std::vector<int>{device}) ||
        data.dims.empty() || data.strides.size() != data.dims.size()) return false;
    uint64_t stride = 1;
    for (int i = int(data.dims.size()) - 1; i >= 0; --i) {
        if (data.dims[i] <= 0 || (data.dims[i] > 1 && data.strides[i] != stride)) return false;
        stride *= data.dims[i];
    }
    return true;
}
struct CausalConvDecodeCase {
    const void *input;
    const float *weight;
    float *state, *nextState, *output;
    int inputType,total,channels,kernel;
    bool silu;
};
const fastllm::kernels::Family causalConvDecodeFamily{13,"conv.causal_depthwise.decode","1",{
    {"cuda.conv.decode.reference",json11::Json::object{{"backend","cuda"},{"kernel_size","arbitrary"},{"state","FP32"}}},
    {"cuda.conv.decode.vec4.block64",json11::Json::object{{"backend","cuda"},{"kernel_size",4},{"inputs","FP32/FP16/BF16"},{"state","FP32, 16-byte aligned"},{"threads",64},{"rows","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}},
    {"cuda.conv.decode.vec4.block128",json11::Json::object{{"backend","cuda"},{"kernel_size",4},{"inputs","FP32/FP16/BF16"},{"state","FP32, 16-byte aligned"},{"threads",128},{"rows","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}},
    {"cuda.conv.decode.vec4.block256",json11::Json::object{{"backend","cuda"},{"kernel_size",4},{"inputs","FP32/FP16/BF16"},{"state","FP32, 16-byte aligned"},{"threads",256},{"rows","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}}
}};
const bool causalConvDecodeRegistered=[] {fastllm::kernels::Register(&causalConvDecodeFamily);return true;}();
std::string CausalConvDecodeSupport(void *opaque,int implementation) {
    const auto &c=*static_cast<CausalConvDecodeCase*>(opaque);
    if(!implementation)return {};
    if(c.kernel!=4)return "requires four convolution taps";
    if((reinterpret_cast<uintptr_t>(c.weight)|reinterpret_cast<uintptr_t>(c.state)|
        reinterpret_cast<uintptr_t>(c.nextState))&15)return "requires 16-byte-aligned weights and state";
    return {};
}
bool RunCausalConvDecode(void *opaque,int implementation) {
    const auto &c=*static_cast<CausalConvDecodeCase*>(opaque);
    if(!implementation) {
        auto launch=[&](auto separateState) {
            CausalDepthwiseConv1DDecodeKernel<decltype(separateState)::value><<<
                (c.total+255)/256,256,0,cudaStreamPerThread>>>(c.input,c.inputType,c.weight,
                c.state,c.output,c.total,c.channels,c.kernel,c.silu,c.nextState);
        };
        if(c.state==c.nextState)launch(std::false_type{});else launch(std::true_type{});
    } else {
        auto launch=[&](auto scalar,auto threads) {
            using T=decltype(scalar);constexpr int block=decltype(threads)::value;
            fastllm_causal_conv::Decode4<T,block><<<
                (c.total+block-1)/block,block,0,cudaStreamPerThread>>>(
                (const T*)c.input,(const float4*)c.weight,(const float4*)c.state,
                (float4*)c.nextState,c.output,c.total,c.channels,c.silu);
        };
        auto dispatch=[&](auto scalar) {
            if(implementation==1)launch(scalar,std::integral_constant<int,64>{});
            else if(implementation==2)launch(scalar,std::integral_constant<int,128>{});
            else launch(scalar,std::integral_constant<int,256>{});
        };
        if(c.inputType==fastllm::FLOAT32)dispatch(float{});
        else if(c.inputType==fastllm::FLOAT16)dispatch(half{});
        else dispatch(__nv_bfloat16{});
    }
    return cudaPeekAtLastError()==cudaSuccess;
}
double MeasureCausalConvDecode(void *opaque,int implementation,int repeats) {
    auto &benchmark=*static_cast<fastllm::kernels::CudaOutputsCase*>(opaque);
    auto &trial=*static_cast<CausalConvDecodeCase*>(benchmark.operation.context);
    float *checkpoint=trial.state;
    try {
        fastllm::kernels::CudaCheck(cudaMemcpyAsync(trial.nextState,checkpoint,
            size_t(trial.total)*trial.kernel*sizeof(float),cudaMemcpyDeviceToDevice,cudaStreamPerThread));
        trial.state=trial.nextState;
        const double ms=fastllm::kernels::CudaOutputsMeasure(opaque,implementation,repeats);
        trial.state=checkpoint;return ms;
    }catch(...){trial.state=checkpoint;throw;}
}
void SelectAndRunCausalConvDecode(CausalConvDecodeCase &operation) {
    using namespace fastllm;
    int selected=0;
    if(kernels::Enabled()) {
        const int aligned=CausalConvDecodeSupport(&operation,1).empty();
        kernels::Signature signature{{13,FastllmCudaRuntimeArch(),FastllmCudaGetDevice(),
            operation.total/operation.channels,operation.channels,operation.kernel,
            operation.inputType,operation.silu,aligned}};
        CausalConvDecodeCase trial=operation;
        Data stateScratch(FLOAT32),outputScratch(FLOAT32);
        kernels::CudaOutputsCase benchmark{{&trial,RunCausalConvDecode,
            CausalConvDecodeSupport,nullptr,0,false},{}};
        if(!FastllmCudaGraphIsCapturing() && !FastllmCudaGraphMemoryPoolActive() &&
                kernels::NeedsPreparation(signature)) {
            stateScratch.Resize({operation.total,operation.kernel});
            outputScratch.Resize({operation.total});
            for(Data *d:{&stateScratch,&outputScratch}) {
                d->ToDevice(CUDA,{FastllmCudaGetDevice()},false);d->Allocate(false);
            }
            trial.nextState=(float*)stateScratch.cudaData;trial.output=(float*)outputScratch.cudaData;
            benchmark.outputs={{trial.nextState,stateScratch.Count(0),FLOAT32},
                               {trial.output,outputScratch.Count(0),FLOAT32}};
        }
        selected=kernels::Select({&causalConvDecodeFamily,signature,&benchmark,
            FastllmCudaGraphIsCapturing() || FastllmCudaGraphMemoryPoolActive(),
            kernels::CudaOutputsUnsupported,MeasureCausalConvDecode,
            kernels::CudaOutputsValidate,kernels::CudaHardware,0});
    }
    // A submitted history update cannot be retried through another kernel.
    AssertInFastLLM(RunCausalConvDecode(&operation,selected<0?0:selected),
                   "Causal depthwise decode launch failed.");
}
} // namespace

bool FastllmCudaCausalDepthwiseConv1DDecodeBatch(const fastllm::Data &input, const fastllm::Data &weight,
        const std::vector<fastllm::Data *> &histories, fastllm::Data &output, int taps, bool silu) {
    using namespace fastllm;
    using namespace fastllm_causal_conv;
    const int device = FastllmCudaGetDevice();
    if (!Qwen4DenseCudaTensor(input, device) || !Qwen4DenseCudaTensor(weight, device) ||
        !Qwen4DenseCudaTensor(output, device) || !Qwen4CudaActivationType(input.dataType) ||
        weight.dataType != FLOAT32 || output.dataType != FLOAT32 || input.dims.size() != 3 ||
        input.dims[0] != 1 || size_t(input.dims[1]) != histories.size() ||
        output.dims != input.dims || taps <= 0) return false;
    const int channels = input.dims.back();
    if (weight.Count(0) != uint64_t(channels) * taps) return false;
    // Validate all write ranges before the first launch. A late rejection
    // must leave every request eligible for the caller's scalar fallback.
    using Range = std::pair<uintptr_t, uintptr_t>;
    auto range = [](const Data &d) -> Range {
        const uintptr_t begin = reinterpret_cast<uintptr_t>(d.cudaData);
        return {begin, begin + d.GetBytes()};
    };
    auto overlaps = [](Range a, Range b) { return a.first < b.second && b.first < a.second; };
    std::vector<Range> writes{range(output)};
    bool vectorFour = taps == 4 && range(weight).first % alignof(float4) == 0;
    const std::vector<int> shape{1, channels, taps};
    for (const auto *state : histories) {
        if (!state || !Qwen4DenseCudaTensor(*state, device) || state->dataType != FLOAT32 ||
            state->dims != shape) return false;
        writes.push_back(range(*state));
        vectorFour &= writes.back().first % alignof(float4) == 0;
    }
    std::sort(writes.begin(), writes.end());
    for (size_t i = 0; i < writes.size(); ++i)
        if (overlaps(writes[i], range(input)) || overlaps(writes[i], range(weight)) ||
            (i && overlaps(writes[i - 1], writes[i]))) return false;

    constexpr int threads = 128;
    for (size_t first = 0; first < histories.size(); first += HistoryRows::capacity) {
        const int count = int(std::min<size_t>(HistoryRows::capacity, histories.size() - first));
        HistoryRows rows{};
        for (int r = 0; r < count; ++r) rows.state[r] = static_cast<float *>(histories[first + r]->cudaData);
        const dim3 grid((unsigned(channels) - 1) / threads + 1, count);
        const size_t offset = first * channels;
        auto launch = [&](auto *typedInput) {
            const float *w = static_cast<const float *>(weight.cudaData);
            float *dst = static_cast<float *>(output.cudaData) + offset;
            using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedInput)>>;
            if (vectorFour) {
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
                if (count == 1 && FastllmCudaRuntimeArch() >= 90) {
                    cudaLaunchAttribute attr{};
                    attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                    attr.val.programmaticStreamSerializationAllowed = 1;
                    cudaLaunchConfig_t cfg{};
                    cfg.gridDim = grid; cfg.blockDim = dim3(threads); cfg.dynamicSmemBytes = 0;
                    cfg.stream = cudaStreamPerThread; cfg.attrs = &attr; cfg.numAttrs = 1;
                    if (cudaLaunchKernelEx(&cfg, CausalDepthwiseConv1DDecodeRowsKernel<T, true, true>,
                            typedInput + offset, w, rows, dst, channels, taps, silu) == cudaSuccess) return;
                }
#endif
                CausalDepthwiseConv1DDecodeRowsKernel<T, true, false><<<grid, threads, 0, cudaStreamPerThread>>>(
                    typedInput + offset, w, rows, dst, channels, taps, silu);
            } else CausalDepthwiseConv1DDecodeRowsKernel<T, false, false><<<grid, threads, 0, cudaStreamPerThread>>>(
                typedInput + offset, w, rows, dst, channels, taps, silu);
        };
        if (input.dataType == FLOAT16) launch(static_cast<const half *>(input.cudaData));
        else if (input.dataType == BFLOAT16) launch(static_cast<const __nv_bfloat16 *>(input.cudaData));
        else launch(static_cast<const float *>(input.cudaData));
        AssertInFastLLM(cudaPeekAtLastError() == cudaSuccess, "Batched causal depthwise decode launch failed");
    }
    DeviceSync();
    return true;
}

bool FastllmCudaCausalDepthwiseConv1DDecode(
        const fastllm::Data &input, const fastllm::Data &weight,
        fastllm::Data &state, fastllm::Data &output,
        int kernel, bool silu, bool initializeState) {
    const int batch = input.dims.empty() ? 0 : input.dims[0];
    const int channels = input.dims.size() == 3 ? input.dims[1] : 0;
    if (input.dataDevice != fastllm::DataDevice::CUDA ||
        weight.dataDevice != fastllm::DataDevice::CUDA ||
        state.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        input.cudaData == nullptr || weight.cudaData == nullptr ||
        state.cudaData == nullptr || output.cudaData == nullptr ||
        !Qwen4CudaActivationType(input.dataType) ||
        weight.dataType != fastllm::DataType::FLOAT32 ||
        state.dataType != fastllm::DataType::FLOAT32 ||
        output.dataType != fastllm::DataType::FLOAT32 ||
        batch <= 0 || channels <= 0 || kernel <= 0 ||
        input.dims.size() != 3 || input.dims[2] != 1 ||
        weight.Count(0) != (uint64_t)channels * kernel ||
        state.dims != std::vector<int>({batch, channels, kernel}) ||
        output.dims != std::vector<int>({batch, 1, channels})) {
        return false;
    }
    if (initializeState) {
        FastllmCudaMemset0(state.cudaData, state.GetBytes());
    }
    CausalConvDecodeCase operation{input.cudaData,(const float*)weight.cudaData,
        (float*)state.cudaData,(float*)state.cudaData,(float*)output.cudaData,
        int(input.dataType),batch*channels,channels,kernel,silu};
    SelectAndRunCausalConvDecode(operation);
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaCausalDepthwiseConv1DPrefill(
        const fastllm::Data &input, const fastllm::Data &weight,
        fastllm::Data &state, fastllm::Data &output,
        int kernel, bool silu, bool initializeState) {
    const int batch = input.dims.empty() ? 0 : input.dims[0];
    const int sequence = input.dims.size() == 3 ? input.dims[1] : 0;
    const int channels = input.dims.size() == 3 ? input.dims[2] : 0;
    if (input.dataDevice != fastllm::DataDevice::CUDA ||
        weight.dataDevice != fastllm::DataDevice::CUDA ||
        state.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        input.cudaData == nullptr || weight.cudaData == nullptr ||
        state.cudaData == nullptr || output.cudaData == nullptr ||
        !Qwen4CudaActivationType(input.dataType) ||
        weight.dataType != fastllm::DataType::FLOAT32 ||
        state.dataType != fastllm::DataType::FLOAT32 ||
        !Qwen4CudaActivationType(output.dataType) ||
        batch <= 0 || sequence <= 0 || channels <= 0 || kernel <= 0 ||
        input.dims.size() != 3 ||
        weight.Count(0) != (uint64_t)channels * kernel ||
        state.dims != std::vector<int>({batch, channels, kernel}) ||
        output.dims != input.dims) {
        return false;
    }
    if (initializeState) {
        FastllmCudaMemset0(state.cudaData, state.GetBytes());
    }
    constexpr int threads = 256;
    const uint64_t outputCount = (uint64_t)batch * sequence * channels;
    const int outputBlocks = std::min<uint64_t>(
        65535, (outputCount + threads - 1) / threads);
    const int stateItems = batch * channels;
    const int stateBlocks = (stateItems + threads - 1) / threads;
    if (input.dataType == fastllm::DataType::FLOAT32) {
        Qwen4DispatchCausalDepthwiseConv1DPrefillOutput<float>(
            input, weight, state, output, outputCount, outputBlocks,
            stateItems, stateBlocks, sequence, channels, kernel, silu);
    } else if (input.dataType == fastllm::DataType::FLOAT16) {
        Qwen4DispatchCausalDepthwiseConv1DPrefillOutput<half>(
            input, weight, state, output, outputCount, outputBlocks,
            stateItems, stateBlocks, sequence, channels, kernel, silu);
    } else {
        Qwen4DispatchCausalDepthwiseConv1DPrefillOutput<__nv_bfloat16>(
            input, weight, state, output, outputCount, outputBlocks,
            stateItems, stateBlocks, sequence, channels, kernel, silu);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4GatedDeltaRuleDecode(
        const fastllm::Data &qkv, const fastllm::Data &alpha,
        const fastllm::Data &beta,
        const fastllm::Data &aLog, const fastllm::Data &dtBias,
        fastllm::Data &state, fastllm::Data &output,
        int keyHeads, int valueHeads, int keyDim, int valueDim,
        float recurrentEps, fastllm::Data *stateOutput) {
    return FastllmCudaGatedDeltaRuleSequence(qkv, alpha, beta, aLog, dtBias, state, output,
        keyHeads, valueHeads, keyDim, valueDim, recurrentEps, stateOutput, false);
}

// One token per request, with the same FP32 accumulator and reduction order
// as BF16 single-token decode. The scheduler owns each request's state.
void FastllmCudaGdnBf16DecodeRows(const fastllm::Data &qkv, const fastllm::Data &alpha,
        const fastllm::Data &beta, const fastllm::Data &aLog, const fastllm::Data &dtBias,
        const std::vector<fastllm::Data*> &states, int keyHeads, int valueHeads, fastllm::Data &core) {
    const int width = 128 * valueHeads, channels = 128 * (2 * keyHeads + valueHeads);
    const int rows = states.size();
    for (int first = 0; first < rows; first += GdnStateRows::capacity) {
        GdnStateRows table{};
        table.requestStride = 1;
        table.gatePitch = valueHeads;
        const int count = std::min(rows - first, GdnStateRows::capacity);
        for (int row = 0; row < count; ++row) table.state[row] = (float*)states[first + row]->cudaData;
        Qwen4GatedDeltaRuleDecodeKernel<__nv_bfloat16, false, false, false, true>
            <<<count * valueHeads, 128, 0, cudaStreamPerThread>>>(
                (const float*)qkv.cudaData + size_t(first) * channels,
                (const __nv_bfloat16*)alpha.cudaData + size_t(first) * valueHeads,
                (const __nv_bfloat16*)beta.cudaData + size_t(first) * valueHeads,
                (const float*)aLog.cudaData, (const float*)dtBias.cudaData, nullptr, nullptr,
                (float*)core.cudaData + size_t(first) * width, keyHeads, valueHeads, 1,
                1e-6f / 128, 1.0f / std::sqrt(128.f), true, nullptr, nullptr, 0.f, false, {}, table);
    }
}

// Advance each request in place, saving the intermediate states needed for rollback.
void FastllmCudaGdnBf16VerifyRows(const fastllm::Data &qkv, const fastllm::Data &alpha, const fastllm::Data &beta,
                                  const fastllm::Data &aLog, const fastllm::Data &dtBias,
                                  const std::vector<fastllm::Data *> &states,
                                  std::vector<std::pair<fastllm::Data, fastllm::Data>> &prefixes, int steps,
                                  int keyHeads, int valueHeads, bool mergedBA, fastllm::Data &core) {
    const int width = 128 * valueHeads, channels = 128 * (2 * keyHeads + valueHeads);
    const int batch = states.size(), gatePitch = beta.dims.back();
    GdnStateRows table{};
    table.requestStride = steps;
    table.gatePitch = gatePitch;
    for (int b = 0; b < batch; ++b)
        table.state[b] = (float *)states[b]->cudaData;
    for (int t = 0; t < steps; ++t) {
        Qwen4GatedDeltaRuleDecodeKernel<__nv_bfloat16, false, false, false, true>
            <<<batch * valueHeads, 128, 0, cudaStreamPerThread>>>(
                (const float *)qkv.cudaData + t * channels,
                (const __nv_bfloat16 *)alpha.cudaData + t * gatePitch + (mergedBA ? valueHeads : 0),
                (const __nv_bfloat16 *)beta.cudaData + t * gatePitch, (const float *)aLog.cudaData,
                (const float *)dtBias.cudaData, nullptr, nullptr, (float *)core.cudaData + t * width, keyHeads,
                valueHeads, 1, 1e-6f / 128, 1.0f / std::sqrt(128.f), true, nullptr, nullptr, 0.f, false, {}, table);
        // In-place GDN and out-of-place GDN contract different FP32 products.
        // Snapshot after the update to retain the single-request reduction.
        if (t + 1 < steps) {
            for (int b = 0; b < batch; ++b) {
                auto status = cudaMemcpyAsync(prefixes[b * (steps - 1) + t].second.cudaData, states[b]->cudaData,
                                              states[b]->GetBytes(), cudaMemcpyDeviceToDevice, cudaStreamPerThread);
                if (status != cudaSuccess)
                    throw std::runtime_error(cudaGetErrorString(status));
            }
        }
    }
}

bool FastllmCudaGatedDeltaRuleSequence(
        const fastllm::Data &qkv, const fastllm::Data &alpha,
        const fastllm::Data &beta,
        const fastllm::Data &aLog, const fastllm::Data &dtBias,
        fastllm::Data &state, fastllm::Data &output,
        int keyHeads, int valueHeads, int keyDim, int valueDim,
        float recurrentEps, fastllm::Data *stateOutput, bool betaIsProbability) {
    const bool halfQkvInput = (qkv.dataType == fastllm::DataType::FLOAT16 &&
        qkv.dims.size() == 3 && qkv.dims[0] == 1 && qkv.dims[1] >= 128 &&
        keyDim == 128 && valueDim == 128 &&
        FastllmCudaRuntimeArch() >= 70);
    auto canRun = [&]() -> bool {
        if (!halfQkvInput) {
            return Qwen4CanRunGatedDeltaRule(qkv, alpha, beta, aLog, dtBias, state,
                output, keyHeads, valueHeads, keyDim, valueDim, fastllm::DataType::FLOAT32);
        }
        const fastllm::Data *ptrs[] = {&qkv, &alpha, &beta, &aLog, &dtBias, &state, &output};
        for (const fastllm::Data *data : ptrs) {
            if (data->dataDevice != fastllm::DataDevice::CUDA || data->cudaData == nullptr) return false;
        }
        const int batch = qkv.dims[0], sequence = qkv.dims[1];
        const int qkvChannels = 2 * keyHeads * keyDim + valueHeads * valueDim;
        return state.dataType == fastllm::DataType::FLOAT32 &&
            aLog.dataType == fastllm::DataType::FLOAT32 &&
            dtBias.dataType == fastllm::DataType::FLOAT32 &&
            Qwen4CudaActivationType(alpha.dataType) &&
            beta.dataType == alpha.dataType &&
            (output.dataType == fastllm::DataType::FLOAT32 ||
             output.dataType == fastllm::DataType::FLOAT16) &&
            keyHeads > 0 && valueHeads > 0 && (valueHeads % keyHeads == 0) &&
            qkv.dims[2] == qkvChannels &&
            alpha.Count(0) == (uint64_t)batch * sequence * valueHeads &&
            beta.Count(0) == (uint64_t)batch * sequence * valueHeads &&
            aLog.Count(0) == (uint64_t)valueHeads &&
            dtBias.Count(0) == (uint64_t)valueHeads &&
            state.dims == std::vector<int>({batch, valueHeads, keyDim, valueDim}) &&
            output.dims == std::vector<int>({batch, sequence, valueHeads * valueDim});
    };
    if (!canRun() ||
        (stateOutput != nullptr &&
         (stateOutput->dataDevice != fastllm::DataDevice::CUDA ||
          stateOutput->cudaData == nullptr ||
          stateOutput->dataType != fastllm::DataType::FLOAT32 ||
          stateOutput->dims != state.dims))) {
        return false;
    }
    const int batch = qkv.dims[0];
    const int sequence = qkv.dims[1];
    const int blocks = batch * valueHeads;
    // RunLinearAttention constructs this value on the host and then uses it
    // as both the RMSNorm weight and the subsequent query scale.  Passing the
    // same host result avoids the one-ULP difference of device rsqrtf().
    const float inverseHead = 1.0f / std::sqrt((float)keyDim);
    // Keep a state tile on chip across recurrent steps. The benefit comes
    // from state reuse and additional independent blocks, not an ISA or a
    // particular speculative width. Single-token decode keeps its mapping.
    const bool useValueTile = sequence > 1;
    if (sequence >= 64) {
        cudaStreamCaptureStatus capture;
        const auto status = cudaStreamIsCapturing(cudaStreamPerThread, &capture);
        if (status != cudaSuccess) return false;
        const size_t rows = size_t(batch) * sequence;
        const size_t normBytes = rows * keyHeads * 256 * sizeof(float);
        const size_t gateCount = rows * valueHeads;
        // The WY tensor-core path stores intermediate matrices in FP16.
        // Keep the FP32 recurrence for callers supplying FP32 QKV.
        if (halfQkvInput && capture == cudaStreamCaptureStatusNone) {
            static thread_local int gdnCarveoutDev = -1;
            const int curDev = FastllmCudaGetDevice();
            if (gdnCarveoutDev != curDev) {
                cudaFuncSetAttribute(Qwen4GdnChunkPrepareWU_8W<float>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkPrepareWU_8W<half>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkPrepareWU_8W<__nv_bfloat16>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkRecurrentWU_4W, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkRecurrentWU_4W_V16<float>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkRecurrentWU_4W_V16<half>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkRecurrentWU_4W_V16_Sm75Ptx<float>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaFuncSetAttribute(Qwen4GdnChunkRecurrentWU_4W_V16_Sm75Ptx<half>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
                cudaGetLastError();
                gdnCarveoutDev = curDev;
            }
            const int numChunks = (sequence + 63) / 64;
            const size_t valueTile = size_t(valueHeads) * 64 * 128 * sizeof(half);
            const size_t keyTile = size_t(keyHeads) * 64 * 128 * sizeof(half);
            const size_t matrixTile = size_t(valueHeads) * 64 * 64 * sizeof(half);
            const size_t gateTile = size_t(valueHeads) * 64 * sizeof(float);
            const size_t chunkBytes = 2 * (valueTile + keyTile) + matrixTile + gateTile;
            static const int gdnMaxStepChunks = []() {
                const char *e = std::getenv("FASTLLM_QWEN4_GDN_STEP_CHUNKS");
                if (e && e[0]) { int v = atoi(e); return (v >= 1 && v <= 64) ? v : 64; }
                return 64;
            }();
            const int stepChunks = std::min<size_t>(std::min(numChunks, gdnMaxStepChunks), (size_t(64) << 20) / chunkBytes);
            if (stepChunks > 0) {
                const size_t wyNeed = stepChunks * chunkBytes;
                size_t available = 0;
                bool own = false;
                void *scratch = FastllmBorrowCudaTempBuffer(wyNeed, &available, &own);
                if (scratch && available >= wyNeed) {
                    auto *base = static_cast<uint8_t *>(scratch);
                    auto *bufW = reinterpret_cast<half *>(base); base += stepChunks * valueTile;
                    auto *bufU = reinterpret_cast<half *>(base); base += stepChunks * valueTile;
                    auto *bufM = reinterpret_cast<half *>(base); base += stepChunks * matrixTile;
                    auto *bufQ = reinterpret_cast<half *>(base); base += stepChunks * keyTile;
                    auto *bufK = reinterpret_cast<half *>(base); base += stepChunks * keyTile;
                    auto *bufG = reinterpret_cast<float *>(base);
                    const size_t qkvChannels = size_t(2 * keyHeads + valueHeads) * 128;
                    auto *stateDst = (float *)(stateOutput ? stateOutput->cudaData : state.cudaData);
                    for (int chunkStart = 0; chunkStart < numChunks; chunkStart += stepChunks) {
                        const int curChunks = std::min(stepChunks, numChunks - chunkStart);
                        const size_t tokOff = size_t(chunkStart) * 64;
                        const int curSeq = std::min<int>(curChunks * 64, sequence - int(tokOff));
                        auto launchPrep = [&](auto *typedAlpha, auto *typedBeta) {
                            using GateT = std::remove_cv_t<std::remove_pointer_t<decltype(typedAlpha)>>;
                            const half *qkvPtr = (const half *)qkv.cudaData + tokOff * qkvChannels;
                            Qwen4GdnChunkPrepareWU_8W<GateT><<<dim3(curChunks, valueHeads), 256, 0, cudaStreamPerThread>>>(
                                qkvPtr, typedAlpha + tokOff * valueHeads, typedBeta + tokOff * valueHeads,
                                (const float *)aLog.cudaData, (const float *)dtBias.cudaData,
                                bufW, bufU, bufM, bufQ, bufK, bufG,
                                keyHeads, valueHeads, curSeq, curChunks,
                                recurrentEps, inverseHead, betaIsProbability);
                        };
                        if (alpha.dataType == fastllm::FLOAT32)
                            launchPrep((const float *)alpha.cudaData, (const float *)beta.cudaData);
                        else if (alpha.dataType == fastllm::FLOAT16)
                            launchPrep((const half *)alpha.cudaData, (const half *)beta.cudaData);
                        else
                            launchPrep((const __nv_bfloat16 *)alpha.cudaData, (const __nv_bfloat16 *)beta.cudaData);
                        static const bool useGdnSm75Ptx = []() {
                            const char *e = std::getenv("FASTLLM_QWEN4_GDN_SM75_PTX");
                            return !(e && e[0] == '0');
                        }();
                        if (output.dataType == fastllm::DataType::FLOAT16) {
                            if (useGdnSm75Ptx && FastllmCudaRuntimeArch() >= 75) {
                                Qwen4GdnChunkRecurrentWU_4W_V16_Sm75Ptx<half><<<dim3(8, valueHeads), 128, 0, cudaStreamPerThread>>>(
                                    bufW, bufU, bufM, bufQ, bufK, bufG,
                                    chunkStart == 0 ? (const float *)state.cudaData : stateDst,
                                    stateDst,
                                    (half *)output.cudaData + tokOff * valueHeads * 128,
                                    keyHeads, valueHeads, curSeq, curChunks);
                            } else {
                                Qwen4GdnChunkRecurrentWU_4W_V16<half><<<dim3(8, valueHeads), 128, 0, cudaStreamPerThread>>>(
                                    bufW, bufU, bufM, bufQ, bufK, bufG,
                                    chunkStart == 0 ? (const float *)state.cudaData : stateDst,
                                    stateDst,
                                    (half *)output.cudaData + tokOff * valueHeads * 128,
                                    keyHeads, valueHeads, curSeq, curChunks);
                            }
                        } else if (FastllmCudaRuntimeArch() == 75) {
                            if (useGdnSm75Ptx) {
                                Qwen4GdnChunkRecurrentWU_4W_V16_Sm75Ptx<float><<<dim3(8, valueHeads), 128, 0, cudaStreamPerThread>>>(
                                    bufW, bufU, bufM, bufQ, bufK, bufG,
                                    chunkStart == 0 ? (const float *)state.cudaData : stateDst,
                                    stateDst,
                                    (float *)output.cudaData + tokOff * valueHeads * 128,
                                    keyHeads, valueHeads, curSeq, curChunks);
                            } else {
                                Qwen4GdnChunkRecurrentWU_4W_V16<float><<<dim3(8, valueHeads), 128, 0, cudaStreamPerThread>>>(
                                    bufW, bufU, bufM, bufQ, bufK, bufG,
                                    chunkStart == 0 ? (const float *)state.cudaData : stateDst,
                                    stateDst,
                                    (float *)output.cudaData + tokOff * valueHeads * 128,
                                    keyHeads, valueHeads, curSeq, curChunks);
                            }
                        } else {
                            Qwen4GdnChunkRecurrentWU_4W<<<dim3(valueHeads, 4), 128, 0, cudaStreamPerThread>>>(
                                bufW, bufU, bufM, bufQ, bufK, bufG,
                                chunkStart == 0 ? (const float *)state.cudaData : stateDst,
                                stateDst,
                                (float *)output.cudaData + tokOff * valueHeads * 128,
                                keyHeads, valueHeads, curSeq, curChunks);
                        }
                    }
                    const auto launch = cudaGetLastError();
                    if (own) DeviceSync();
                    FastllmReleaseCudaTempBuffer(scratch, own);
                    return launch == cudaSuccess;
                }
                if (own) DeviceSync();
                FastllmReleaseCudaTempBuffer(scratch, own);
            }
        }
        if (halfQkvInput) return false;
        const size_t need = normBytes + gateCount * sizeof(float2);
        if (capture == cudaStreamCaptureStatusNone && need <= (size_t(256) << 20)) {
            size_t available = 0;
            bool own = false;
            void *scratch = FastllmBorrowCudaTempBuffer(need, &available, &own);
            if (scratch && available >= need) {
                auto *normalized = static_cast<float *>(scratch);
                auto *gates = reinterpret_cast<float2 *>(static_cast<uint8_t *>(scratch) + normBytes);
                Qwen4PrefillNormalizeKernel<<<rows * keyHeads, 32, 0, cudaStreamPerThread>>>(
                    (const float *)qkv.cudaData, normalized, keyHeads, valueHeads, recurrentEps, inverseHead);
                const int gateBlocks = int(std::min(size_t(1024), (gateCount + 255) / 256));
                auto prepareGates = [&](auto *typedAlpha) {
                    using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedAlpha)>>;
                    Qwen4PrefillGatesKernel<T><<<gateBlocks, 256, 0, cudaStreamPerThread>>>(
                        typedAlpha, (const T *)beta.cudaData, (const float *)aLog.cudaData,
                        (const float *)dtBias.cudaData, gates, valueHeads, gateCount, betaIsProbability);
                };
                if (alpha.dataType == fastllm::FLOAT32) prepareGates((const float *)alpha.cudaData);
                else if (alpha.dataType == fastllm::FLOAT16) prepareGates((const half *)alpha.cudaData);
                else prepareGates((const __nv_bfloat16 *)alpha.cudaData);
                Qwen4PrefillRecurrentKernel<<<blocks * 8, 128, 0, cudaStreamPerThread>>>(
                    (const float *)qkv.cudaData, normalized, gates, (const float *)state.cudaData,
                    (float *)(stateOutput ? stateOutput->cudaData : state.cudaData),
                    (float *)output.cudaData, keyHeads, valueHeads, sequence);
                const auto launch = cudaGetLastError();
                FastllmReleaseCudaTempBuffer(scratch, own);
                DeviceSync();
                return launch == cudaSuccess;
            }
            FastllmReleaseCudaTempBuffer(scratch, own);
        }
    }
    if (alpha.dataType == fastllm::DataType::FLOAT32) {
        if (stateOutput == nullptr) {
            Qwen4LaunchGatedDeltaRule<float, false>(
                qkv, alpha, beta, aLog, dtBias, state, nullptr, output,
                blocks, keyHeads, valueHeads, sequence, recurrentEps,
                inverseHead, useValueTile, betaIsProbability);
        } else {
            Qwen4LaunchGatedDeltaRule<float, true>(
                qkv, alpha, beta, aLog, dtBias, state, stateOutput, output,
                blocks, keyHeads, valueHeads, sequence, recurrentEps,
                inverseHead, useValueTile, betaIsProbability);
        }
    } else if (alpha.dataType == fastllm::DataType::FLOAT16) {
        if (stateOutput == nullptr) {
            Qwen4LaunchGatedDeltaRule<half, false>(
                qkv, alpha, beta, aLog, dtBias, state, nullptr, output,
                blocks, keyHeads, valueHeads, sequence, recurrentEps,
                inverseHead, useValueTile, betaIsProbability);
        } else {
            Qwen4LaunchGatedDeltaRule<half, true>(
                qkv, alpha, beta, aLog, dtBias, state, stateOutput, output,
                blocks, keyHeads, valueHeads, sequence, recurrentEps,
                inverseHead, useValueTile, betaIsProbability);
        }
    } else if (stateOutput == nullptr) {
        Qwen4LaunchGatedDeltaRule<__nv_bfloat16, false>(
            qkv, alpha, beta, aLog, dtBias, state, nullptr, output,
            blocks, keyHeads, valueHeads, sequence, recurrentEps,
            inverseHead, useValueTile, betaIsProbability);
    } else {
        Qwen4LaunchGatedDeltaRule<__nv_bfloat16, true>(
            qkv, alpha, beta, aLog, dtBias, state, stateOutput, output,
            blocks, keyHeads, valueHeads, sequence, recurrentEps,
            inverseHead, useValueTile, betaIsProbability);
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

namespace {
// Each graph branch owns its partials and completion counters.
template<class Requests>
bool TryTiledGdn(const Requests &requests, int count, const float *aLog, const float *dtBias,
                 const float *norm, int keyHeads, int valueHeads, float recurrentEps,
                 float normEps, float invHead, bool tiledOutput) {
    if (count < 1 || count > 8 || valueHeads < 1 || valueHeads > 64 ||
        FastllmCudaRuntimeArch() < 75) return false;
    const size_t heads = size_t(count) * valueHeads;
    int *counters = FastllmCudaSplitKGraphCounters::Scope::Take(heads);
    struct Workspace {
        void *ptr = nullptr;
        ~Workspace() { if (ptr) FastllmCudaFree(ptr); }
    } scratch;
    if (FastllmCudaTryMalloc(&scratch.ptr, heads * 128 * sizeof(float) + (counters ? 0 : heads * sizeof(int))) !=
        FASTLLM_CUDA_TRY_MALLOC_SUCCESS) return false;
    auto *core = static_cast<float *>(scratch.ptr);
    if (!counters) {
        counters = reinterpret_cast<int *>(core + heads * 128);
        fastllm::kernels::CudaCheck(cudaMemsetAsync(counters, 0, heads * sizeof(int), cudaStreamPerThread));
    }
    const dim3 grid(valueHeads * 8, count);
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
    if (FastllmCudaRuntimeArch() >= 90) {
        cudaLaunchAttribute attr{};
        attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
        attr.val.programmaticStreamSerializationAllowed = 1;
        cudaLaunchConfig_t cfg{};
        cfg.gridDim = grid;
        cfg.blockDim = dim3(128);
        cfg.stream = cudaStreamPerThread;
        cfg.attrs = &attr;
        cfg.numAttrs = 1;
        fastllm::kernels::CudaCheck(cudaLaunchKernelEx(&cfg,
            fastllm_strata_gdn::step_norm_tiled_kernel<16, 8, true, Requests>,
            requests, aLog, dtBias, norm, core, counters, keyHeads, valueHeads,
            recurrentEps, normEps, invHead, tiledOutput));
    } else
#endif
    {
        fastllm_strata_gdn::step_norm_tiled_kernel<16, 8, false, Requests><<<grid, 128, 0, cudaStreamPerThread>>>(
            requests, aLog, dtBias, norm, core, counters, keyHeads, valueHeads,
            recurrentEps, normEps, invHead, tiledOutput);
        fastllm::kernels::CudaCheck(cudaPeekAtLastError());
    }
    return true;
}

struct GdnDecodeCase {
    std::vector<fastllm_strata_gdn::Request> requests;
    const float *aLog, *dtBias, *normWeight;
    int keyHeads, valueHeads;
    float recurrentEps, normEps;
    bool tiledOutput;
};
const fastllm::kernels::Family gdnDecodeFamily{12,"gdn.decode.fp16","2",{
    {"cuda.gdn.reference",json11::Json::object{{"backend","cuda"},{"arithmetic","original serial FP32 recurrence"}}},
    {"cuda.gdn.register.rg1",json11::Json::object{{"backend","cuda"},{"source","Strata MIT, 9f7d977d"},{"state","FP32, head x 128 x 128"},{"activation","FP16"},{"row_groups",1},{"requests","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}},
    {"cuda.gdn.register.rg2",json11::Json::object{{"backend","cuda"},{"source","Strata MIT, 9f7d977d"},{"state","FP32, head x 128 x 128"},{"activation","FP16"},{"row_groups",2},{"requests","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}},
    {"cuda.gdn.register.rg4",json11::Json::object{{"backend","cuda"},{"source","Strata MIT, 9f7d977d"},{"state","FP32, head x 128 x 128"},{"activation","FP16"},{"row_groups",4},{"requests","arbitrary"},{"architecture","portable CUDA, no tensor cores"}}}
}};
const bool gdnDecodeRegistered=[] {fastllm::kernels::Register(&gdnDecodeFamily);return true;}();
bool RunGdnDecode(void *opaque,int implementation) {
    const auto &c=*static_cast<GdnDecodeCase*>(opaque);
    constexpr int capacity=fastllm_strata_gdn::Requests::CAPACITY;
    static_assert(capacity == Qwen4GdnDecodeBatch::CAPACITY);
    for(size_t first=0;first<c.requests.size();first+=capacity) {
        const int count=std::min<size_t>(capacity,c.requests.size()-first);
        if(!implementation) {
            Qwen4GdnDecodeBatch tile{};
            for(int i=0;i<count;++i) {
                const auto &r=c.requests[first+i];
                tile.requests[i]={r.qkv,r.alpha,r.beta,r.gate,
                    const_cast<float*>(r.state),r.nextState,r.output};
            }
            auto launch=[&](auto separateState) {
                constexpr bool separate=decltype(separateState)::value;
                Qwen4GatedDeltaRuleDecodeKernel<half,separate,true,true><<<
                    dim3(c.valueHeads,count),128,0,cudaStreamPerThread>>>(
                    nullptr,nullptr,nullptr,c.aLog,c.dtBias,nullptr,nullptr,nullptr,
                    c.keyHeads,c.valueHeads,1,c.recurrentEps,1.f/std::sqrt(128.f),
                    false,c.normWeight,nullptr,c.normEps,c.tiledOutput,tile);
            };
            if(c.requests[first].state==c.requests[first].nextState)
                launch(std::false_type{});
            else launch(std::true_type{});
        } else {
            fastllm_strata_gdn::Requests tile{};
            for (int i = 0; i < count; ++i) tile.items[i] = c.requests[first + i];
            if (fastllm::kernels::Enabled() || (implementation != 1 && implementation != 2) ||
                !TryTiledGdn(tile, count, c.aLog, c.dtBias, c.normWeight, c.keyHeads, c.valueHeads,
                             c.recurrentEps, c.normEps, 1.f / std::sqrt(128.f), c.tiledOutput)) {
                auto launch=[&](auto groups) {
                    constexpr int rg=decltype(groups)::value;
                    fastllm_strata_gdn::step_norm_kernel<rg, false><<<
                        dim3(c.valueHeads,count),dim3(128,rg),0,cudaStreamPerThread>>>(
                        tile,c.aLog,c.dtBias,c.normWeight,c.keyHeads,c.valueHeads,
                        c.recurrentEps,c.normEps,1.f/std::sqrt(128.f),c.tiledOutput);
                };
                if(implementation==1)launch(std::integral_constant<int,1>{});
                else if(implementation==2)launch(std::integral_constant<int,2>{});
                else launch(std::integral_constant<int,4>{});
            }
        }
        if(cudaPeekAtLastError()!=cudaSuccess)return false;
    }
    return true;
}
double MeasureGdnDecode(void *opaque,int implementation,int repeats) {
    auto &benchmark=*static_cast<fastllm::kernels::CudaOutputsCase*>(opaque);
    auto &trial=*static_cast<GdnDecodeCase*>(benchmark.operation.context);
    const auto original=trial.requests;
    // Numeric validation reads an immutable checkpoint. Timing instead uses
    // private in-place states, matching inference for every candidate. Copy
    // the checkpoint once, outside the measured graph, never per iteration.
    try {
        for(auto &r:trial.requests) {
            fastllm::kernels::CudaCheck(cudaMemcpyAsync(r.nextState,r.state,
                size_t(trial.valueHeads)*128*128*sizeof(float),
                cudaMemcpyDeviceToDevice,cudaStreamPerThread));
            r.state=r.nextState;
        }
        const double ms=fastllm::kernels::CudaOutputsMeasure(opaque,implementation,repeats);
        trial.requests=original;
        return ms;
    } catch(...) {trial.requests=original;throw;}
}
void SelectAndRunGdnDecode(GdnDecodeCase &operation) {
    using namespace fastllm;
    int selected = FastllmCudaRuntimeArch() >= 75 ? 2 : 0;
    if(kernels::Enabled()) {
        uint32_t re,ne;
        std::memcpy(&re,&operation.recurrentEps,4);
        std::memcpy(&ne,&operation.normEps,4);
        kernels::Signature signature{{12,FastllmCudaRuntimeArch(),FastllmCudaGetDevice(),
            int64_t(operation.requests.size()),operation.keyHeads,operation.valueHeads,
            128,re,ne,operation.tiledOutput}};
        // Validation clears its outputs and timing replays the operation.
        // Trial writes must never touch live recurrent states. Read the current
        // state as an immutable checkpoint and direct every trial to scratch.
        GdnDecodeCase trial=operation;
        Data stateScratch(FLOAT32),outputScratch(FLOAT16);
        kernels::CudaOutputsCase benchmark{{&trial,RunGdnDecode,
            [](void*,int){return std::string{};},nullptr,0,false},{}};
        if(!FastllmCudaGraphIsCapturing() && !FastllmCudaGraphMemoryPoolActive() &&
                kernels::NeedsPreparation(signature)) {
            const int count=int(operation.requests.size());
            stateScratch.Resize({count,operation.valueHeads,128,128});
            outputScratch.Resize({count,operation.valueHeads,128});
            for(Data *d:{&stateScratch,&outputScratch}) {
                d->ToDevice(CUDA,{FastllmCudaGetDevice()},false);d->Allocate(false);
            }
            for(int i=0;i<count;++i) {
                trial.requests[i].nextState=(float*)stateScratch.cudaData+
                    size_t(i)*operation.valueHeads*128*128;
                trial.requests[i].output=(half*)outputScratch.cudaData+
                    size_t(i)*operation.valueHeads*128;
                benchmark.outputs.push_back({trial.requests[i].nextState,
                    size_t(operation.valueHeads)*128*128,FLOAT32});
                benchmark.outputs.push_back({trial.requests[i].output,
                    size_t(operation.valueHeads)*128,FLOAT16});
            }
        }
        selected=kernels::Select({&gdnDecodeFamily,signature,&benchmark,
            FastllmCudaGraphIsCapturing() || FastllmCudaGraphMemoryPoolActive(),
            kernels::CudaOutputsUnsupported,MeasureGdnDecode,
            kernels::CudaOutputsValidate,kernels::CudaHardware,0});
    }
    // A failed launch may already have updated some state tiles. Never retry
    // the recurrence; report the error just as for the original fused path.
    AssertInFastLLM(RunGdnDecode(&operation,selected<0?0:selected),
                   "GDN decode launch failed.");
}
} // namespace

static bool Qwen4CanRunGdnDecodeOutput(
        const fastllm::Data &qkv, const fastllm::Data &alpha,
        const fastllm::Data &beta, const fastllm::Data &aLog,
        const fastllm::Data &dtBias, const fastllm::Data &normWeight,
        const fastllm::Data &gate, fastllm::Data &state,
        fastllm::Data &output, int keyHeads, int valueHeads,
        float recurrentEps, float normEps, bool tiledOutput) {
    if (!Qwen4CanRunGatedDeltaRule(qkv, alpha, beta, aLog, dtBias, state,
            output, keyHeads, valueHeads, 128, 128, fastllm::DataType::FLOAT16) ||
        qkv.dims[0] <= 0 || qkv.dims[1] != 1 ||
        alpha.dataType != fastllm::DataType::FLOAT16 ||
        normWeight.dataDevice != fastllm::DataDevice::CUDA ||
        gate.dataDevice != fastllm::DataDevice::CUDA ||
        normWeight.cudaData == nullptr || gate.cudaData == nullptr ||
        normWeight.dataType != fastllm::DataType::FLOAT32 ||
        gate.dataType != fastllm::DataType::FLOAT16 ||
        normWeight.Count(0) != 128 || !(normEps > 0.0f) ||
        gate.Count(0) != (uint64_t)qkv.dims[0] * valueHeads * 128 ||
        output.Count(0) != gate.Count(0)) {
        return false;
    }
    const int device = FastllmCudaGetDevice();
    if (output.multiDeviceData ||
        (!output.dataDeviceIds.empty() && output.dataDeviceIds[0] != device)) {
        return false;
    }
    const fastllm::Data *inputs[] = {
        &qkv, &alpha, &beta, &aLog, &dtBias, &normWeight, &gate, &state};
    for (const fastllm::Data *data : inputs) {
        if (data->multiDeviceData ||
            (!data->dataDeviceIds.empty() && data->dataDeviceIds[0] != device) ||
            data->cudaData == output.cudaData) {
            return false;
        }
    }
    return true;
}

bool FastllmCudaQwen4GatedDeltaRuleDecodeOutput(
        const fastllm::Data &qkv, const fastllm::Data &alpha,
        const fastllm::Data &beta, const fastllm::Data &aLog,
        const fastllm::Data &dtBias, const fastllm::Data &normWeight,
        const fastllm::Data &gate, fastllm::Data &state,
        fastllm::Data &output, int keyHeads, int valueHeads,
        float recurrentEps, float normEps, bool tiledOutput) {
    if (!Qwen4CanRunGdnDecodeOutput(qkv,alpha,beta,aLog,dtBias,normWeight,gate,state,
            output,keyHeads,valueHeads,recurrentEps,normEps,tiledOutput)) return false;
    GdnDecodeCase operation{{}, (const float*)aLog.cudaData,
        (const float*)dtBias.cudaData, (const float*)normWeight.cudaData,
        keyHeads, valueHeads, recurrentEps, normEps, tiledOutput};
    for (int i=0; i<qkv.dims[0]; ++i) {
        float *current=(float*)state.cudaData+size_t(i)*valueHeads*128*128;
        operation.requests.push_back({(const float*)qkv.cudaData+size_t(i)*(2*keyHeads+valueHeads)*128,
            (const half*)alpha.cudaData+size_t(i)*valueHeads,
            (const half*)beta.cudaData+size_t(i)*valueHeads,
            (const half*)gate.cudaData+size_t(i)*valueHeads*128,
            current,current,(half*)output.cudaData+size_t(i)*valueHeads*128});
    }
    SelectAndRunGdnDecode(operation);
    // A submitted state update must never be retried through the fallback.
    fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess,
                           "Qwen4 fused GDN decode launch failed.");
    DeviceSync();
    return true;
}

bool FastllmCudaQwen4GatedDeltaRuleDecodeOutputBatch(
        const std::vector<FastllmCudaQwen4GdnDecodeRequest> &requests,
        const fastllm::Data &aLog, const fastllm::Data &dtBias,
        const fastllm::Data &normWeight, int keyHeads, int valueHeads,
        float recurrentEps, float normEps, bool tiledOutput) {
    using namespace fastllm;
    if (requests.empty()) return false;
    // Validate the entire batch before any recurrent state is updated.
    // Dense independent request states retain the original arithmetic and
    // are selected with blockIdx.y, so graph replay needs no pointer upload.
    std::vector<const Data *> reads{&aLog,&dtBias,&normWeight}, writes;
    auto dense = [](const Data &d) {
        if (d.dims.empty() || d.strides.size() != d.dims.size()) return false;
        uint64_t stride=1;
        for (int i=int(d.dims.size())-1;i>=0;--i) {
            if (d.dims[i]<=0 || (d.dims[i]>1 && uint64_t(d.strides[i])!=stride)) return false;
            stride*=d.dims[i];
        }
        return true;
    };
    for (const auto &r:requests) {
        if (!r.qkv || !r.alpha || !r.beta || !r.gate || !r.state || !r.output ||
            r.qkv->dims.empty() || r.qkv->dims[0]!=1 ||
            !Qwen4CanRunGdnDecodeOutput(*r.qkv,*r.alpha,*r.beta,aLog,dtBias,normWeight,
                *r.gate,*r.state,*r.output,keyHeads,valueHeads,recurrentEps,normEps,false)) return false;
        for (const Data *d:{r.qkv,r.alpha,r.beta,r.gate}) reads.push_back(d);
        writes.push_back(r.state); writes.push_back(r.output);
    }
    for (const Data *d:reads) if (!dense(*d)) return false;
    auto overlap=[](const Data &a,const Data &b) {
        uintptr_t x=reinterpret_cast<uintptr_t>(a.cudaData),y=reinterpret_cast<uintptr_t>(b.cudaData);
        return x<y+b.GetBytes() && y<x+a.GetBytes();
    };
    for (size_t i=0;i<writes.size();++i) {
        if (!dense(*writes[i])) return false;
        for (const Data *d:reads) if (overlap(*writes[i],*d)) return false;
        for (size_t j=0;j<i;++j) if (overlap(*writes[i],*writes[j])) return false;
    }
    GdnDecodeCase operation{{}, (const float*)aLog.cudaData,
        (const float*)dtBias.cudaData, (const float*)normWeight.cudaData,
        keyHeads, valueHeads, recurrentEps, normEps, tiledOutput};
    for (const auto &r:requests) {
        operation.requests.push_back({(const float*)r.qkv->cudaData,
            (const half*)r.alpha->cudaData,(const half*)r.beta->cudaData,
            (const half*)r.gate->cudaData,(const float*)r.state->cudaData,
            (float*)r.state->cudaData,(half*)r.output->cudaData});
    }
    SelectAndRunGdnDecode(operation);
    DeviceSync();
    return true;
}

bool FastllmCudaQwen4TryGdnChunkOutput(const fastllm::Data &core, const fastllm::Data &gate,
        const fastllm::Data &weight, fastllm::Data &output, float eps) {
    using namespace fastllm;
    const int device = FastllmCudaGetDevice();
    if (core.dims.size() != 4 || gate.dims.size() != 4 || core.dataType != FLOAT16 ||
        gate.dataType != FLOAT16 || weight.dataType != FLOAT32 || core.dims[3] != 128 ||
        gate.dims[3] != 128 || weight.Count(0) != 128 || gate.dims[0] != core.dims[0] ||
        gate.dims[1] > core.dims[2] || gate.dims[2] != core.dims[1] ||
        !Qwen4DenseCudaTensor(core, device) || !Qwen4DenseCudaTensor(gate, device) ||
        !Qwen4DenseCudaTensor(weight, device) || !(eps > 0.f)) return false;
    const uint64_t rows = gate.Count(0) / 128;
    if (rows > INT_MAX) return false;
    output.dataType = FLOAT16;
    output.UpdateUnitSize();
    output.ToDevice(CUDA, {device}, false);
    output.Resize(gate.dims);
    output.Allocate(false);
    Qwen4GdnChunkOutputGate<<<(rows + 3) / 4, 128, 0, cudaStreamPerThread>>>(
        (const half *)core.cudaData, (const half *)gate.cudaData, (const float *)weight.cudaData,
        (half *)output.cudaData, gate.dims[1], core.dims[2], gate.dims[2], rows, eps);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4GdnOutputGateExact(
        const fastllm::Data &input,
        const fastllm::Data &normWeight,
        const fastllm::Data &gate,
        fastllm::Data &output, float eps) {
    constexpr int CHANNELS = 128;
    if (input.dataDevice != fastllm::DataDevice::CUDA ||
        normWeight.dataDevice != fastllm::DataDevice::CUDA ||
        gate.dataDevice != fastllm::DataDevice::CUDA ||
        output.dataDevice != fastllm::DataDevice::CUDA ||
        (input.dataType != fastllm::DataType::FLOAT32 &&
         input.dataType != fastllm::DataType::FLOAT16) ||
        normWeight.dataType != fastllm::DataType::FLOAT32 ||
        gate.dataType != fastllm::DataType::FLOAT16 ||
        output.dataType != fastllm::DataType::FLOAT16 ||
        input.cudaData == nullptr || normWeight.cudaData == nullptr ||
        gate.cudaData == nullptr || output.cudaData == nullptr ||
        input.multiDeviceData || normWeight.multiDeviceData ||
        gate.multiDeviceData || output.multiDeviceData ||
        input.dims.empty() || input.dims.back() != CHANNELS ||
        input.dims != gate.dims || input.dims != output.dims ||
        normWeight.Count(0) != CHANNELS || !(eps > 0.0f)) {
        return false;
    }
    const uint64_t count = input.Count(0);
    if (count == 0 || count % CHANNELS != 0 ||
        count / CHANNELS > (uint64_t)std::numeric_limits<int>::max()) {
        return false;
    }
    const int device = input.dataDeviceIds.empty()
        ? FastllmCudaGetDevice() : input.dataDeviceIds[0];
    const auto onDevice = [&](const fastllm::Data &data) {
        return data.dataDeviceIds.empty() ||
               data.dataDeviceIds[0] == device;
    };
    if (!onDevice(normWeight) || !onDevice(gate) || !onDevice(output)) {
        return false;
    }

    if (input.dataType == fastllm::DataType::FLOAT16) {
        const int totalRows = (int)(count / CHANNELS);
        if (((uintptr_t(input.cudaData) | uintptr_t(gate.cudaData) | uintptr_t(output.cudaData)) & 7u) != 0u ||
            (uintptr_t(normWeight.cudaData) & 15u) != 0u) {
            return false;
        }
        Qwen4GdnOutputGateExact4WKernel<half><<<
            (totalRows + 3) / 4, 128, 0, cudaStreamPerThread>>>(
            (const half*)input.cudaData,
            (const float*)normWeight.cudaData,
            (const half*)gate.cudaData,
            (half*)output.cudaData, totalRows, eps);
        DeviceSync();
        return cudaGetLastError() == cudaSuccess;
    }
    bool launchedPdl = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
    if (FastllmCudaRuntimeArch() >= 90) {
        static thread_local int prevDev = -1;
        static thread_local bool pdlOk = false;
        const int dev = FastllmCudaGetDevice();
        if (dev != prevDev) {
            cudaFuncAttributes attr{};
            auto rc = cudaFuncGetAttributes(&attr, Qwen4GdnOutputGateExactKernel<true>);
            pdlOk = (rc == cudaSuccess && attr.binaryVersion >= 90 && attr.ptxVersion >= 90);
            if (rc != cudaSuccess) cudaGetLastError();
            prevDev = dev;
        }
        if (pdlOk) {
            cudaLaunchAttribute attr{};
            attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
            attr.val.programmaticStreamSerializationAllowed = 1;
            cudaLaunchConfig_t cfg{};
            cfg.gridDim = dim3((int)(count / CHANNELS));
            cfg.blockDim = dim3(32);
            cfg.dynamicSmemBytes = 0;
            cfg.stream = cudaStreamPerThread;
            cfg.attrs = &attr;
            cfg.numAttrs = 1;
            launchedPdl = (cudaLaunchKernelEx(&cfg, Qwen4GdnOutputGateExactKernel<true>,
                (const float*)input.cudaData,
                (const float*)normWeight.cudaData,
                (const half*)gate.cudaData,
                (half*)output.cudaData, eps) == cudaSuccess);
        }
    }
#endif
    if (!launchedPdl) {
        const int totalRows = (int)(count / CHANNELS);
        if (totalRows >= 64 &&
            ((uintptr_t(input.cudaData) | uintptr_t(normWeight.cudaData)) & 15u) == 0u &&
            ((uintptr_t(gate.cudaData) | uintptr_t(output.cudaData)) & 7u) == 0u) {
            Qwen4GdnOutputGateExact4WKernel<float><<<
                (totalRows + 3) / 4, 128, 0, cudaStreamPerThread>>>(
                (const float*)input.cudaData,
                (const float*)normWeight.cudaData,
                (const half*)gate.cudaData,
                (half*)output.cudaData, totalRows, eps);
        } else {
            Qwen4GdnOutputGateExactKernel<false><<<
                totalRows, 32, 0, cudaStreamPerThread>>>(
                (const float*)input.cudaData,
                (const float*)normWeight.cudaData,
                (const half*)gate.cudaData,
                (half*)output.cudaData, eps);
        }
    }
    DeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

namespace {
struct Qwen4LinearCommitBatch {
    // A launch-argument tile, not a limit on layer or request count.
    static constexpr int CAPACITY = 32;
    FastllmCudaQwen4LinearUpdate layers[CAPACITY];
};
__global__ void Qwen4CommitLinearUpdatesKernel(Qwen4LinearCommitBatch batch, int committed, int mode) {
    const auto &p = batch.layers[blockIdx.y];
    const uint64_t begin = uint64_t(blockIdx.x) * blockDim.x + threadIdx.x;
    const uint64_t stride = uint64_t(gridDim.x) * blockDim.x;
    if (mode != 1) {
        if (p.batch == 1 && p.heads == int(gridDim.x) && committed > 0 && committed <= 8) {
            const int valueHead = blockIdx.x;
            __shared__ float shU[8][260];
            for (int token = 0; token < committed; ++token) {
                const float *u = p.updates + (uint64_t(token) * p.heads + valueHead) * 257;
                for (int t = threadIdx.x; t < 257; t += blockDim.x) {
                    shU[token][t] = u[t];
                }
            }
            __syncthreads();
            const uint64_t headBase = uint64_t(valueHead) * (128 * 32);
            const float4 * __restrict__ src = reinterpret_cast<const float4 *>(p.recurrentCheckpoint) + headBase;
            float4 * __restrict__ dst = reinterpret_cast<float4 *>(p.recurrentState) + headBase;
            const int valVec = threadIdx.x & 31;
            const int keyStart = threadIdx.x >> 5;
            const int valOff = 128 + valVec * 4;
#pragma unroll 4
            for (int key = keyStart; key < 128; key += 8) {
                const int idx = key * 32 + valVec;
                float4 state = src[idx];
                for (int token = 0; token < committed; ++token) {
                    const float k = shU[token][key];
                    const float decay = shU[token][256];
                    const float4 uv = *reinterpret_cast<const float4 *>(&shU[token][valOff]);
                    // Preserve the verifier's rounded decay then rank-one update.
                    state.x = __fmul_rn(state.x, decay); state.x = fmaf(k, uv.x, state.x);
                    state.y = __fmul_rn(state.y, decay); state.y = fmaf(k, uv.y, state.y);
                    state.z = __fmul_rn(state.z, decay); state.z = fmaf(k, uv.z, state.z);
                    state.w = __fmul_rn(state.w, decay); state.w = fmaf(k, uv.w, state.w);
                }
                dst[idx] = state;
            }
        } else {
            const uint64_t vectors = uint64_t(p.batch) * p.heads * 128 * 32;
            for (uint64_t i = begin; i < vectors; i += stride) {
                const int head = i / (128 * 32);
                const int request = head / p.heads, valueHead = head % p.heads;
                const int key = (i / 32) % 128, value = (i % 32) * 4;
                float4 state = reinterpret_cast<const float4 *>(p.recurrentCheckpoint)[i];
                for (int token = 0; token < committed; ++token) {
                    const float *u = p.updates + ((uint64_t(request) * p.rows + token) * p.heads + valueHead) * 257;
                    const float k = u[key], decay = u[256];
                    // Preserve rounded decay then rank-one update.
                    state.x = __fmul_rn(state.x, decay); state.x = fmaf(k, u[128 + value], state.x);
                    state.y = __fmul_rn(state.y, decay); state.y = fmaf(k, u[129 + value], state.y);
                    state.z = __fmul_rn(state.z, decay); state.z = fmaf(k, u[130 + value], state.z);
                    state.w = __fmul_rn(state.w, decay); state.w = fmaf(k, u[131 + value], state.w);
                }
                reinterpret_cast<float4 *>(p.recurrentState)[i] = state;
            }
        }
    }
    if (mode != 2) {
        const uint64_t conv = uint64_t(p.batch) * p.channels * p.kernel;
        for (uint64_t i = begin; i < conv; i += stride) {
            const int tap = i % p.kernel, channel = (i / p.kernel) % p.channels;
            const int request = i / (uint64_t(p.kernel) * p.channels);
            const int token = committed + tap - p.kernel;
            float value;
            if (token < 0) value = p.convCheckpoint[i + committed];
            else {
                const uint64_t source = (uint64_t(request) * p.rows + token) * p.channels + channel;
                if (p.inputType == int(fastllm::FLOAT32)) value = static_cast<const float *>(p.input)[source];
                else if (p.inputType == int(fastllm::FLOAT16)) value = Qwen4CudaToFloat(static_cast<const half *>(p.input)[source]);
                else value = Qwen4CudaToFloat(static_cast<const __nv_bfloat16 *>(p.input)[source]);
            }
            p.convState[i] = value;
        }
    }
}
}

bool FastllmCudaQwen4GatedDeltaRuleCaptureUpdates(
        const fastllm::Data &qkv, const fastllm::Data &alpha, const fastllm::Data &beta,
        const fastllm::Data &aLog, const fastllm::Data &dtBias, fastllm::Data &state,
        fastllm::Data &nextState, fastllm::Data &output, fastllm::Data &updates,
        int keyHeads, int valueHeads, float recurrentEps) {
    using namespace fastllm;
    if (!Qwen4CanRunGatedDeltaRule(qkv, alpha, beta, aLog, dtBias, state, output,
            keyHeads, valueHeads, 128, 128, FLOAT32) || !(recurrentEps > 0)) return false;
    const int device = FastllmCudaGetDevice(), rows = qkv.dims[1], batch = qkv.dims[0];
    for (const Data *d : {&qkv, &alpha, &beta, &aLog, &dtBias,
                         static_cast<const Data *>(&state), static_cast<const Data *>(&nextState),
                         static_cast<const Data *>(&output), static_cast<const Data *>(&updates)})
        if (!Qwen4DenseCudaTensor(*d, device)) return false;
    if (nextState.dataType != FLOAT32 || nextState.dims != state.dims ||
        nextState.cudaData == state.cudaData || updates.dataType != FLOAT32 ||
        updates.dims != std::vector<int>({batch, rows, valueHeads, 257}) ||
        output.dims != std::vector<int>({batch, rows, valueHeads * 128})) return false;
    const float inverseHead = 1.0f / std::sqrt(128.0f);
    auto launch = [&](auto *typedAlpha) {
        using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedAlpha)>>;
        if (FastllmCudaRuntimeArch() >= 75) {
            bool pdlOk = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
            if (FastllmCudaRuntimeArch() >= 90) {
                cudaLaunchAttribute attr{};
                attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                attr.val.programmaticStreamSerializationAllowed = 1;
                cudaLaunchConfig_t cfg{};
                cfg.gridDim = dim3(batch * valueHeads * 8);
                cfg.blockDim = dim3(16, 8);
                cfg.dynamicSmemBytes = 0;
                cfg.stream = cudaStreamPerThread;
                cfg.attrs = &attr;
                cfg.numAttrs = 1;
                pdlOk = (cudaLaunchKernelEx(&cfg, Qwen4GatedDeltaRuleSequenceRegKernel<T, true, true, 16, 8, true>,
                    static_cast<const float *>(qkv.cudaData), typedAlpha,
                    static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), static_cast<float *>(state.cudaData),
                    static_cast<float *>(nextState.cudaData), static_cast<float *>(output.cudaData),
                    keyHeads, valueHeads, rows, recurrentEps, inverseHead, false, static_cast<float *>(updates.cudaData)) == cudaSuccess);
            }
#endif
            if (!pdlOk) {
                Qwen4GatedDeltaRuleSequenceRegKernel<T, true, true, 16, 8, false><<<
                    batch * valueHeads * 8, dim3(16, 8), 0, cudaStreamPerThread>>>(
                    static_cast<const float *>(qkv.cudaData), typedAlpha,
                    static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), static_cast<float *>(state.cudaData),
                    static_cast<float *>(nextState.cudaData), static_cast<float *>(output.cudaData),
                    keyHeads, valueHeads, rows, recurrentEps, inverseHead, false, static_cast<float *>(updates.cudaData));
            }
        } else {
            Qwen4GatedDeltaRuleSequenceValueTileKernel<T, true, false, true><<<
                batch * valueHeads * 4, 32, 0, cudaStreamPerThread>>>(
                static_cast<const float *>(qkv.cudaData), typedAlpha,
                static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                static_cast<const float *>(dtBias.cudaData), static_cast<float *>(state.cudaData),
                static_cast<float *>(nextState.cudaData), static_cast<float *>(output.cudaData),
                keyHeads, valueHeads, rows, recurrentEps, inverseHead, false, {}, static_cast<float *>(updates.cudaData));
        }
    };
    if (alpha.dataType == FLOAT32) launch(static_cast<const float *>(alpha.cudaData));
    else if (alpha.dataType == FLOAT16) launch(static_cast<const half *>(alpha.cudaData));
    else launch(static_cast<const __nv_bfloat16 *>(alpha.cudaData));
    AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen4 recurrent update capture failed.");
    DeviceSync();
    return true;
}

bool FastllmCudaQwen4BatchGdnConv1DSequence(
        const fastllm::Data &qkv, const fastllm::Data &weight,
        const std::vector<FastllmCudaQwen4BatchGdnConvItem> &items,
        fastllm::Data &output, int kernel) {
    using namespace fastllm;
    const int count = int(items.size());
    if (count <= 0 || count > kQwen4BatchGdnMaxReqs || kernel != 4) return false;
    const int device = FastllmCudaGetDevice();
    if (!Qwen4DenseCudaTensor(qkv, device) || !Qwen4DenseCudaTensor(weight, device) ||
        !Qwen4DenseCudaTensor(output, device)) return false;
    if (qkv.dataType != FLOAT16 || weight.dataType != FLOAT32 || output.dataType != FLOAT32 ||
        qkv.dims.size() != 3 || qkv.dims[0] != 1 || output.dims != qkv.dims) return false;
    const int totalRows = qkv.dims[1];
    const int channels = qkv.dims[2];
    if (channels <= 0 || weight.Count(0) != uint64_t(channels) * 4) return false;

    Qwen4BatchConv1DSpec spec{};
    spec.count = count;
    int maxSeq = 0;
    for (int i = 0; i < count; ++i) {
        const auto &it = items[i];
        if (!it.convState || !Qwen4DenseCudaTensor(*it.convState, device) ||
            it.convState->dataType != FLOAT32 || it.convState->Count(0) != uint64_t(channels) * 4 ||
            it.seqLen <= 0 || it.startRow < 0 || it.startRow + it.seqLen > totalRows) return false;
        spec.states[i] = static_cast<float *>(it.convState->cudaData);
        if (it.convCapture) {
            if (!Qwen4DenseCudaTensor(*it.convCapture, device) || it.convCapture->dataType != FLOAT16 ||
                it.convCapture->dims != std::vector<int>({1, it.seqLen, channels})) return false;
            spec.captureOut[i] = static_cast<half *>(it.convCapture->cudaData);
        } else {
            spec.captureOut[i] = nullptr;
        }
        spec.startRow[i] = it.startRow;
        spec.seqLen[i] = it.seqLen;
        if (it.seqLen > maxSeq) maxSeq = it.seqLen;
    }
    if (maxSeq <= 8 && count <= 65535 && ((uintptr_t(weight.cudaData) & 15) == 0)) {
        bool allAligned = true;
        for (int i = 0; i < count; ++i) {
            if ((uintptr_t(spec.states[i]) & 15) != 0) { allAligned = false; break; }
        }
        if (allAligned) {
            const dim3 grid1((channels + 63) / 64, count);
            bool launchedPdl1 = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
            if (FastllmCudaRuntimeArch() >= 90) {
                cudaLaunchAttribute attr{};
                attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                attr.val.programmaticStreamSerializationAllowed = 1;
                cudaLaunchConfig_t cfg{};
                cfg.gridDim = grid1;
                cfg.blockDim = dim3(64);
                cfg.dynamicSmemBytes = 0;
                cfg.stream = cudaStreamPerThread;
                cfg.attrs = &attr;
                cfg.numAttrs = 1;
                launchedPdl1 = (cudaLaunchKernelEx(&cfg, CausalDepthwiseConv1DPrefillBatchSingleTileKernel<true, Qwen4BatchConv1DSpecVal>,
                    static_cast<const half *>(qkv.cudaData), static_cast<const float *>(weight.cudaData),
                    Qwen4BatchConv1DSpecVal{spec}, static_cast<float *>(output.cudaData), channels) == cudaSuccess);
            }
#endif
            if (!launchedPdl1) {
                CausalDepthwiseConv1DPrefillBatchSingleTileKernel<false, Qwen4BatchConv1DSpecVal><<<grid1, 64, 0, cudaStreamPerThread>>>(
                    static_cast<const half *>(qkv.cudaData), static_cast<const float *>(weight.cudaData),
                    Qwen4BatchConv1DSpecVal{spec}, static_cast<float *>(output.cudaData), channels);
            }
            return cudaGetLastError() == cudaSuccess;
        }
    }
    const int tiles = (maxSeq + 3) / 4;
    if (uint64_t(count) * tiles > 65535) return false;
    const dim3 grid((channels + 31) / 32, count * tiles);
    bool launchedPdl = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
    if (FastllmCudaRuntimeArch() >= 90) {
        cudaLaunchAttribute attr{};
        attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
        attr.val.programmaticStreamSerializationAllowed = 1;
        cudaLaunchConfig_t cfg{};
        cfg.gridDim = grid;
        cfg.blockDim = dim3(32);
        cfg.dynamicSmemBytes = 0;
        cfg.stream = cudaStreamPerThread;
        cfg.attrs = &attr;
        cfg.numAttrs = 1;
        launchedPdl = (cudaLaunchKernelEx(&cfg, CausalDepthwiseConv1DPrefillBatchKernel<4, true, Qwen4BatchConv1DSpecVal>,
            static_cast<const half *>(qkv.cudaData), static_cast<const float *>(weight.cudaData),
            Qwen4BatchConv1DSpecVal{spec}, static_cast<float *>(output.cudaData), channels, tiles) == cudaSuccess);
    }
#endif
    if (!launchedPdl) {
        CausalDepthwiseConv1DPrefillBatchKernel<4, false, Qwen4BatchConv1DSpecVal><<<grid, 32, 0, cudaStreamPerThread>>>(
            static_cast<const half *>(qkv.cudaData), static_cast<const float *>(weight.cudaData),
            Qwen4BatchConv1DSpecVal{spec}, static_cast<float *>(output.cudaData), channels, tiles);
    }
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4BatchGdnCaptureUpdates(
        const fastllm::Data &qkv, const fastllm::Data &alpha, const fastllm::Data &beta,
        const fastllm::Data &aLog, const fastllm::Data &dtBias,
        const std::vector<FastllmCudaQwen4BatchGdnSeqItem> &items,
        fastllm::Data &output, int keyHeads, int valueHeads, float recurrentEps) {
    using namespace fastllm;
    const int count = int(items.size());
    if (count <= 0 || count > kQwen4BatchGdnMaxReqs || FastllmCudaRuntimeArch() < 80) return false;
    const int device = FastllmCudaGetDevice();
    for (const Data *d : {&qkv, &alpha, &beta, &aLog, &dtBias, static_cast<const Data *>(&output)})
        if (!Qwen4DenseCudaTensor(*d, device)) return false;
    if (keyHeads <= 0 || valueHeads <= 0 || (valueHeads % keyHeads) != 0 ||
        qkv.dataType != FLOAT32 || aLog.dataType != FLOAT32 || dtBias.dataType != FLOAT32 ||
        output.dataType != FLOAT32 || alpha.dataType != beta.dataType ||
        (alpha.dataType != FLOAT32 && alpha.dataType != FLOAT16 && alpha.dataType != BFLOAT16)) return false;
    if (qkv.dims.size() != 3 || qkv.dims[0] != 1 || alpha.dims.size() != 3 || alpha.dims[0] != 1 ||
        beta.dims != alpha.dims || output.dims.size() != 3 || output.dims[0] != 1) return false;
    const int totalRows = qkv.dims[1];
    if (qkv.dims[2] != (2 * keyHeads + valueHeads) * 128 ||
        alpha.dims[1] != totalRows || alpha.dims[2] != valueHeads ||
        output.dims[1] != totalRows || output.dims[2] != valueHeads * 128 ||
        aLog.Count(0) != uint64_t(valueHeads) || dtBias.Count(0) != uint64_t(valueHeads)) return false;

    Qwen4BatchGdnSeqSpec spec{};
    spec.count = count;
    for (int i = 0; i < count; ++i) {
        const auto &it = items[i];
        if (!it.state || !it.updates ||
            !Qwen4DenseCudaTensor(*it.state, device) ||
            !Qwen4DenseCudaTensor(*it.updates, device) ||
            it.state->dataType != FLOAT32 || it.updates->dataType != FLOAT32 ||
            it.state->dims != std::vector<int>({1, valueHeads, 128, 128}) ||
            it.updates->dims != std::vector<int>({1, it.seqLen, valueHeads, 257}) ||
            it.seqLen <= 0 || it.startRow < 0 || it.startRow + it.seqLen > totalRows) return false;
        float *nextPtr = nullptr;
        if (it.nextState) {
            if (!Qwen4DenseCudaTensor(*it.nextState, device) || it.nextState->dataType != FLOAT32 ||
                it.nextState->dims != std::vector<int>({1, valueHeads, 128, 128})) return false;
            nextPtr = static_cast<float *>(it.nextState->cudaData);
        }
        const float *pendPtr = nullptr;
        int pendCount = 0;
        if (it.pendingCommitted > 0) {
            if (!it.pendingUpdates || !Qwen4DenseCudaTensor(*it.pendingUpdates, device) ||
                it.pendingUpdates->dataType != FLOAT32 || it.pendingUpdates->dims.size() != 4 ||
                it.pendingUpdates->dims[0] != 1 || it.pendingUpdates->dims[1] < it.pendingCommitted ||
                it.pendingUpdates->dims[2] != valueHeads || it.pendingUpdates->dims[3] != 257 ||
                it.pendingUpdates->cudaData == it.updates->cudaData) return false;
            pendPtr = static_cast<const float *>(it.pendingUpdates->cudaData);
            pendCount = it.pendingCommitted;
        }
        spec.states[i] = static_cast<float *>(it.state->cudaData);
        spec.nextStates[i] = nextPtr;
        spec.updates[i] = static_cast<float *>(it.updates->cudaData);
        spec.pendingUpdates[i] = pendPtr;
        spec.pendingCommitted[i] = pendCount;
        if (it.alphaCapture) {
            if (!Qwen4DenseCudaTensor(*it.alphaCapture, device) ||
                it.alphaCapture->dataType != alpha.dataType ||
                it.alphaCapture->dims != std::vector<int>({1, it.seqLen, valueHeads})) return false;
            spec.alphaCap[i] = it.alphaCapture->cudaData;
        }
        if (it.betaCapture) {
            if (!Qwen4DenseCudaTensor(*it.betaCapture, device) ||
                it.betaCapture->dataType != beta.dataType ||
                it.betaCapture->dims != std::vector<int>({1, it.seqLen, valueHeads})) return false;
            spec.betaCap[i] = it.betaCapture->cudaData;
        }
        spec.startRow[i] = it.startRow;
        spec.seqLen[i] = it.seqLen;
    }

    const float inverseHead = 1.0f / std::sqrt(128.0f);
    auto launch = [&](auto *typedAlpha) {
        using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedAlpha)>>;
        auto runV = [&](auto vtTag) {
            constexpr int VT = decltype(vtTag)::value;
            constexpr int KG = 128 / VT;
            const dim3 grid(valueHeads * (128 / VT), count);
            bool pdlOk = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
            if (FastllmCudaRuntimeArch() >= 90) {
                cudaLaunchAttribute attr{};
                attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                attr.val.programmaticStreamSerializationAllowed = 1;
                cudaLaunchConfig_t cfg{};
                cfg.gridDim = grid;
                cfg.blockDim = dim3(VT, KG);
                cfg.dynamicSmemBytes = 0;
                cfg.stream = cudaStreamPerThread;
                cfg.attrs = &attr;
                cfg.numAttrs = 1;
                pdlOk = (cudaLaunchKernelEx(&cfg, Qwen4GatedDeltaRuleSequenceRegBatchKernel<T, VT, KG, true, Qwen4BatchGdnSeqSpecVal>,
                    static_cast<const float *>(qkv.cudaData), typedAlpha,
                    static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), Qwen4BatchGdnSeqSpecVal{spec}, static_cast<float *>(output.cudaData),
                    keyHeads, valueHeads, recurrentEps, inverseHead) == cudaSuccess);
            }
#endif
            if (!pdlOk) {
                Qwen4GatedDeltaRuleSequenceRegBatchKernel<T, VT, KG, false, Qwen4BatchGdnSeqSpecVal><<<grid, dim3(VT, KG), 0, cudaStreamPerThread>>>(
                    static_cast<const float *>(qkv.cudaData), typedAlpha,
                    static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), Qwen4BatchGdnSeqSpecVal{spec}, static_cast<float *>(output.cudaData),
                    keyHeads, valueHeads, recurrentEps, inverseHead);
            }
        };
        runV(std::integral_constant<int, 32>{});
    };
    if (alpha.dataType == FLOAT32) launch(static_cast<const float *>(alpha.cudaData));
    else if (alpha.dataType == FLOAT16) launch(static_cast<const half *>(alpha.cudaData));
    else launch(static_cast<const __nv_bfloat16 *>(alpha.cudaData));
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4PrepareLinearUpdates(
        const std::vector<FastllmCudaQwen4LinearCommitItem> &items, int committedInputs,
        std::vector<FastllmCudaQwen4LinearUpdate> &prepared) {
    using namespace fastllm;
    if (items.empty() || committedInputs <= 0) return false;
    const int device = FastllmCudaGetDevice();
    // Validate all sources before submitting any state mutation.
    for (const auto &p : items) {
        for (const Data *d : {p.convInput, p.convCheckpoint, p.recurrentCheckpoint, p.updates,
                static_cast<const Data *>(p.convState), static_cast<const Data *>(p.recurrentState)})
            if (!d || !Qwen4DenseCudaTensor(*d, device)) return false;
        const auto &s = *p.recurrentState, &c = *p.convState, &u = *p.updates, &input = *p.convInput;
        if (s.dataType != FLOAT32 || s.dims.size() != 4 || s.dims[2] != 128 || s.dims[3] != 128 ||
            p.recurrentCheckpoint->dataType != FLOAT32 || p.recurrentCheckpoint->dims != s.dims ||
            c.dataType != FLOAT32 || c.dims.size() != 3 || c.dims[0] != s.dims[0] ||
            p.convCheckpoint->dataType != FLOAT32 || p.convCheckpoint->dims != c.dims ||
            p.convCheckpoint->cudaData == c.cudaData || u.dataType != FLOAT32 ||
            u.dims.size() != 4 || u.dims[0] != s.dims[0] || u.dims[1] < committedInputs ||
            u.dims[2] != s.dims[1] || u.dims[3] != 257 ||
            !Qwen4CudaActivationType(input.dataType) ||
            input.dims != std::vector<int>({s.dims[0], u.dims[1], c.dims[1]}) ||
            ((uintptr_t(s.cudaData) | uintptr_t(p.recurrentCheckpoint->cudaData)) & 15)) return false;
    }
    prepared.clear(); prepared.reserve(items.size());
    for (const auto &p : items) {
        const auto &c = *p.convState, &s = *p.recurrentState;
        prepared.push_back({p.convInput->cudaData,
            static_cast<const float *>(p.convCheckpoint->cudaData),
            static_cast<const float *>(p.recurrentCheckpoint->cudaData),
            static_cast<const float *>(p.updates->cudaData), static_cast<float *>(c.cudaData),
            static_cast<float *>(s.cudaData), s.dims[0], s.dims[1], c.dims[1],
            p.updates->dims[1], c.dims[2], int(p.convInput->dataType)});
    }
    return true;
}

void FastllmCudaQwen4LaunchLinearUpdates(
        const std::vector<FastllmCudaQwen4LinearUpdate> &prepared, int committedInputs, void *stream, int mode) {
    const int blocksX = (mode == 1) ? 4 : 32;
    for (size_t begin = 0; begin < prepared.size(); begin += Qwen4LinearCommitBatch::CAPACITY) {
        Qwen4LinearCommitBatch batch{};
        const int count = int(std::min(size_t(Qwen4LinearCommitBatch::CAPACITY), prepared.size() - begin));
        std::copy_n(prepared.data() + begin, count, batch.layers);
        Qwen4CommitLinearUpdatesKernel<<<dim3(blocksX, count), 256, 0,
            stream ? static_cast<cudaStream_t>(stream) : cudaStreamPerThread>>>(batch, committedInputs, mode);
        fastllm::AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen4 recurrent update commit failed.");
    }
}

bool FastllmCudaQwen4CommitLinearUpdates(
        const std::vector<FastllmCudaQwen4LinearCommitItem> &items, int committedInputs) {
    std::vector<FastllmCudaQwen4LinearUpdate> prepared;
    if (!FastllmCudaQwen4PrepareLinearUpdates(items, committedInputs, prepared)) return false;
    FastllmCudaQwen4LaunchLinearUpdates(prepared, committedInputs, nullptr);
    return true;
}

bool FastllmCudaQwen4ReplayLinearAttentionBatch(
        const std::vector<FastllmCudaQwen4LinearReplayItem> &items,
        fastllm::Data &pointerWorkspace,
        std::vector<uint8_t> &pointerCache,
        int sequence, int convKernel, bool silu,
        int keyHeads, int valueHeads, int keyDim, int valueDim,
        float recurrentEps, bool batchRecurrent, bool synchronize) {
    if (items.empty() || sequence <= 0 || convKernel <= 0 ||
        keyHeads <= 0 || valueHeads <= 0 ||
        valueHeads % keyHeads != 0 ||
        keyDim != 128 || valueDim != 128) {
        return false;
    }
    const int qkvChannels =
        2 * keyHeads * keyDim + valueHeads * valueDim;
    const fastllm::Data *firstInput = items.front().convInput;
    if (firstInput == nullptr ||
        firstInput->dataDevice != fastllm::DataDevice::CUDA ||
        firstInput->cudaData == nullptr ||
        !Qwen4CudaActivationType(firstInput->dataType)) {
        return false;
    }
    const int device = firstInput->dataDeviceIds.empty()
        ? FastllmCudaGetDevice() : firstInput->dataDeviceIds[0];
    const fastllm::DataType inputType = firstInput->dataType;
    fastllm::DataType gateType = fastllm::DataType::FLOAT32;
    bool gateTypeReady = false;
    auto onDevice = [&](const fastllm::Data *data) {
        return data != nullptr &&
            data->dataDevice == fastllm::DataDevice::CUDA &&
            data->cudaData != nullptr &&
            (data->dataDeviceIds.empty() ||
             data->dataDeviceIds[0] == device);
    };

    const size_t pointerBytes =
        items.size() * sizeof(Qwen4LinearReplayPointers);
    bool pointerCacheMatches = pointerCache.size() == pointerBytes;
    auto makeReplayPointers = [](
            const FastllmCudaQwen4LinearReplayItem &item) {
        return Qwen4LinearReplayPointers {
            item.convInput->cudaData,
            (const float*)item.convWeight->cudaData,
            (const float*)item.convCheckpoint->cudaData,
            (float*)item.convState->cudaData,
            (float*)item.convolved->cudaData,
            item.alpha->cudaData,
            item.beta->cudaData,
            (const float*)item.aLog->cudaData,
            (const float*)item.dtBias->cudaData,
            (const float*)item.recurrentCheckpoint->cudaData,
            (float*)item.recurrentState->cudaData,
            (float*)item.coreOutput->cudaData
        };
    };
    auto hasExactDims3 = [](const fastllm::Data *data,
                            int dim0, int dim1, int dim2) {
        return data->dims.size() == 3 &&
            data->dims[0] == dim0 && data->dims[1] == dim1 &&
            data->dims[2] == dim2;
    };
    auto hasExactDims4 = [](const fastllm::Data *data,
                            int dim0, int dim1, int dim2, int dim3) {
        return data->dims.size() == 4 &&
            data->dims[0] == dim0 && data->dims[1] == dim1 &&
            data->dims[2] == dim2 && data->dims[3] == dim3;
    };
    size_t pointerOffset = 0;
    for (const auto &item : items) {
        if (!onDevice(item.convInput) || !onDevice(item.convWeight) ||
            !onDevice(item.convCheckpoint) ||
            !onDevice(item.convState) || !onDevice(item.convolved) ||
            !onDevice(item.alpha) || !onDevice(item.beta) ||
            !onDevice(item.aLog) || !onDevice(item.dtBias) ||
            !onDevice(item.recurrentCheckpoint) ||
            !onDevice(item.recurrentState) ||
            !onDevice(item.coreOutput) ||
            item.convInput->dataType != inputType ||
            item.convInput->dims.size() != 3 ||
            item.convInput->dims[0] != 1 ||
            item.convInput->dims[1] < sequence ||
            item.convInput->dims[2] != qkvChannels ||
            item.convWeight->dataType != fastllm::DataType::FLOAT32 ||
            item.convWeight->Count(0) !=
                (uint64_t)qkvChannels * convKernel ||
            item.convCheckpoint->dataType !=
                fastllm::DataType::FLOAT32 ||
            !hasExactDims3(
                item.convCheckpoint, 1, qkvChannels, convKernel) ||
            item.convState->dataType != fastllm::DataType::FLOAT32 ||
            !hasExactDims3(
                item.convState, 1, qkvChannels, convKernel) ||
            item.convolved->dataType != fastllm::DataType::FLOAT32 ||
            !hasExactDims3(
                item.convolved, 1, sequence, qkvChannels) ||
            !Qwen4CudaActivationType(item.alpha->dataType) ||
            item.beta->dataType != item.alpha->dataType ||
            item.alpha->Count(0) <
                (uint64_t)sequence * valueHeads ||
            item.beta->Count(0) <
                (uint64_t)sequence * valueHeads ||
            item.aLog->dataType != fastllm::DataType::FLOAT32 ||
            item.dtBias->dataType != fastllm::DataType::FLOAT32 ||
            item.aLog->Count(0) != (uint64_t)valueHeads ||
            item.dtBias->Count(0) != (uint64_t)valueHeads ||
            item.recurrentState->dataType !=
                fastllm::DataType::FLOAT32 ||
            item.recurrentCheckpoint->dataType !=
                fastllm::DataType::FLOAT32 ||
            !hasExactDims4(
                item.recurrentCheckpoint, 1, valueHeads,
                keyDim, valueDim) ||
            !hasExactDims4(
                item.recurrentState, 1, valueHeads,
                keyDim, valueDim) ||
            item.coreOutput->dataType !=
                fastllm::DataType::FLOAT32 ||
            !hasExactDims3(
                item.coreOutput, 1, sequence,
                valueHeads * valueDim)) {
            return false;
        }
        if (!gateTypeReady) {
            gateType = item.alpha->dataType;
            gateTypeReady = true;
        } else if (gateType != item.alpha->dataType) {
            return false;
        }
        if (pointerCacheMatches) {
            const Qwen4LinearReplayPointers current =
                makeReplayPointers(item);
            pointerCacheMatches = std::memcmp(
                pointerCache.data() + pointerOffset, &current,
                sizeof(current)) == 0;
        }
        pointerOffset += sizeof(Qwen4LinearReplayPointers);
    }

    FastllmCudaSetDevice(device);
    const bool workspaceCompatible =
        pointerWorkspace.dataType == fastllm::DataType::INT8 &&
        pointerWorkspace.dataDevice == fastllm::DataDevice::CUDA &&
        pointerWorkspace.cudaData != nullptr &&
        pointerWorkspace.Count(0) == pointerBytes &&
        !pointerWorkspace.dataDeviceIds.empty() &&
        pointerWorkspace.dataDeviceIds[0] == device;
    if (!workspaceCompatible) {
        pointerWorkspace.dataType = fastllm::DataType::INT8;
        pointerWorkspace.UpdateUnitSize();
        pointerWorkspace.Resize({(int)pointerBytes});
        pointerWorkspace.ToDevice(
            fastllm::DataDevice::CUDA, std::vector<int>({device}));
        pointerWorkspace.Allocate(false);
    }
    if (pointerWorkspace.cudaData == nullptr) {
        return false;
    }
    const bool pointersChanged =
        !workspaceCompatible || !pointerCacheMatches;
    if (pointersChanged) {
        pointerCache.resize(pointerBytes);
        for (size_t i = 0; i < items.size(); i++) {
            const Qwen4LinearReplayPointers current =
                makeReplayPointers(items[i]);
            std::memcpy(
                pointerCache.data() +
                    i * sizeof(Qwen4LinearReplayPointers),
                &current, sizeof(current));
        }
        if (cudaMemcpy(
                pointerWorkspace.cudaData, pointerCache.data(), pointerBytes,
                cudaMemcpyHostToDevice) != cudaSuccess) {
            pointerCache.clear();
            return false;
        }
    }
    const Qwen4LinearReplayPointers *devicePointers =
        (const Qwen4LinearReplayPointers*)pointerWorkspace.cudaData;
    constexpr int threads = 256;
    const int convVectors = qkvChannels * convKernel / 4;
    const int recurrentVectors = valueHeads * keyDim * valueDim / 4;
    bool restoreRecurrent = false;
    for (const auto &item : items) {
        restoreRecurrent = restoreRecurrent ||
            item.recurrentCheckpoint->cudaData !=
                item.recurrentState->cudaData;
    }
    const int vectorsPerLayer = convVectors +
        (restoreRecurrent ? recurrentVectors : 0);
    const uint64_t restoreVectors =
        (uint64_t)items.size() * vectorsPerLayer;
    const int restoreBlocks = std::min<uint64_t>(
        65535, (restoreVectors + threads - 1) / threads);
    Qwen4LinearReplayRestoreKernel<<<
        restoreBlocks, threads, 0, cudaStreamPerThread>>>(
        devicePointers, restoreVectors, vectorsPerLayer, convVectors);
    const uint64_t convCount =
        (uint64_t)items.size() * sequence * qkvChannels;
    const int convBlocks = std::min<uint64_t>(
        65535, (convCount + threads - 1) / threads);
    const int stateCount = (int)items.size() * qkvChannels;
    const int stateBlocks = (stateCount + threads - 1) / threads;
    if (inputType == fastllm::DataType::FLOAT32) {
        Qwen4LinearReplayConvOutputKernel<float><<<
            convBlocks, threads, 0, cudaStreamPerThread>>>(
            devicePointers, convCount, sequence, qkvChannels,
            convKernel, silu);
        Qwen4LinearReplayConvStateKernel<float><<<
            stateBlocks, threads, 0, cudaStreamPerThread>>>(
            devicePointers, stateCount, sequence, qkvChannels,
            convKernel);
    } else if (inputType == fastllm::DataType::FLOAT16) {
        Qwen4LinearReplayConvOutputKernel<half><<<
            convBlocks, threads, 0, cudaStreamPerThread>>>(
            devicePointers, convCount, sequence, qkvChannels,
            convKernel, silu);
        Qwen4LinearReplayConvStateKernel<half><<<
            stateBlocks, threads, 0, cudaStreamPerThread>>>(
            devicePointers, stateCount, sequence, qkvChannels,
            convKernel);
    } else {
        Qwen4LinearReplayConvOutputKernel<__nv_bfloat16><<<
            convBlocks, threads, 0, cudaStreamPerThread>>>(
            devicePointers, convCount, sequence, qkvChannels,
            convKernel, silu);
        Qwen4LinearReplayConvStateKernel<__nv_bfloat16><<<
            stateBlocks, threads, 0, cudaStreamPerThread>>>(
            devicePointers, stateCount, sequence, qkvChannels,
            convKernel);
    }

    if (!batchRecurrent) {
        // Preserve the sequence kernel's reduction order on pipeline stages.
        if (sequence > 1 && sequence <= 4 &&
            items.size() <= Qwen4LinearReplaySequenceBatch::MAX_LAYERS) {
            if (gateType == fastllm::DataType::FLOAT32) {
                Qwen4LaunchLinearReplaySequence<float>(items,
                    keyHeads, valueHeads, sequence, recurrentEps);
            } else if (gateType == fastllm::DataType::FLOAT16) {
                Qwen4LaunchLinearReplaySequence<half>(items,
                    keyHeads, valueHeads, sequence, recurrentEps);
            } else {
                Qwen4LaunchLinearReplaySequence<__nv_bfloat16>(items,
                    keyHeads, valueHeads, sequence, recurrentEps);
            }
        } else {
            // Keep the established per-layer recurrence arithmetic for placement
            // paths that previously replayed through GatedDeltaRuleSequence.
            // Batched restore/convolution still remove their copies and slicing.
            for (const auto &item : items) {
                fastllm::Data alpha, beta;
                alpha.FakeFrom(*item.alpha, 0);
                beta.FakeFrom(*item.beta, 0);
                alpha.Resize({1, sequence, valueHeads});
                beta.Resize({1, sequence, valueHeads});
                if (!FastllmCudaQwen4GatedDeltaRuleDecode(
                        *item.convolved, alpha, beta, *item.aLog, *item.dtBias,
                        *item.recurrentState, *item.coreOutput, keyHeads, valueHeads,
                        keyDim, valueDim, recurrentEps, nullptr)) return false;
            }
        }
        if (synchronize) ForceDeviceSync();
        return cudaGetLastError() == cudaSuccess;
    }
    const int recurrentBlocks = (int)items.size() * valueHeads;
    const float inverseHead = 1.0f / std::sqrt((float)keyDim);
    if (gateType == fastllm::DataType::FLOAT32) {
        Qwen4LinearReplayGatedDeltaStateKernel<float><<<
            recurrentBlocks, 128, 0, cudaStreamPerThread>>>(
            devicePointers, valueHeads, keyHeads, sequence,
            recurrentEps, inverseHead);
    } else if (gateType == fastllm::DataType::FLOAT16) {
        Qwen4LinearReplayGatedDeltaStateKernel<half><<<
            recurrentBlocks, 128, 0, cudaStreamPerThread>>>(
            devicePointers, valueHeads, keyHeads, sequence,
            recurrentEps, inverseHead);
    } else {
        Qwen4LinearReplayGatedDeltaStateKernel<__nv_bfloat16><<<
            recurrentBlocks, 128, 0, cudaStreamPerThread>>>(
            devicePointers, valueHeads, keyHeads, sequence,
            recurrentEps, inverseHead);
    }
    // The model executor may dispatch the following layer on another host
    // thread (and therefore another per-thread CUDA stream).  Complete this
    // rejected-prefix transition before publishing the restored caches.
    if (synchronize) ForceDeviceSync();
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4CausalPrefill(const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        fastllm::Data &output, int groups, float scale, int previousLength,
        int denseContextLimit) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if (query.dataType != FLOAT16 || (key.dataType != FLOAT16 && key.dataType != FP8_E4M3) || value.dataType != key.dataType ||
        indices.dataType != INT32 || query.dims.size() != 3 || key.dims.size() != 3 ||
        value.dims != key.dims || indices.dims.size() != 2 || groups <= 0 ||
        query.dims[0] != key.dims[0] * groups || query.dims[2] != key.dims[2] ||
        query.dims[1] != indices.dims[0] || query.dims[2] <= 0 || query.dims[2] > 256 ||
        query.dims[2] % 16 || indices.dims[1] <= 0 || indices.dims[1] > 3072 ||
        query.dataDevice != CUDA || key.dataDevice != CUDA || value.dataDevice != CUDA ||
        indices.dataDevice != CUDA || !query.cudaData || !key.cudaData || !value.cudaData ||
        !indices.cudaData || previousLength < 0 || denseContextLimit <= previousLength ||
        denseContextLimit > 4096 || key.dims[1] != previousLength + query.dims[1] ||
        query.strides != std::vector<uint64_t>({uint64_t(query.dims[1]) * query.dims[2],
            uint64_t(query.dims[2]), 1}) ||
        indices.strides != std::vector<uint64_t>({uint64_t(indices.dims[1]), 1}) ||
        FastllmCudaGraphIsCapturingFast()) return false;
    const int prefix = denseContextLimit - previousLength, rows = query.dims[1];
    if (prefix < 32 || rows - prefix < 32) return false;
    const int heads = query.dims[0], dim = query.dims[2], width = indices.dims[1];
    const int device = FastllmCudaGetDevice();
    const auto stream = cudaStreamPerThread;
    auto allocate = [&](Data &data) {
        data.cudaWorkspace = query.cudaWorkspace;
        data.dataDevice = CUDA;
        data.dataDeviceIds = {device};
        data.Allocate(false);
    };
    output.dataType = FLOAT16;
    output.UpdateUnitSize();
    output.Resize(query.dims);
    output.dataDevice = CUDA;
    output.dataDeviceIds = {device};
    output.Allocate(false);
    for (int part = 0; part < 2; ++part) {
        const int start = part ? prefix : 0, n = part ? rows - prefix : prefix;
        Data q(FLOAT16, {heads, n, dim}), result(FLOAT16, {heads, n, dim});
        allocate(q); allocate(result);
        AssertInFastLLM(cudaMemcpy2DAsync(q.cudaData, size_t(n) * dim * 2,
            static_cast<const half *>(query.cudaData) + size_t(start) * dim,
            size_t(rows) * dim * 2, size_t(n) * dim * 2, heads,
            cudaMemcpyDeviceToDevice, stream) == cudaSuccess, "QSA query slice failed");
        Data selected(INT32, {n, width}, CUDA,
            static_cast<int32_t *>(indices.cudaData) + size_t(start) * width);
        selected.cudaDataBorrowed = true;
        selected.dataDeviceIds = {device};
        if (part == 0) {
            Data prefixIds(INT32, {1, denseContextLimit});
            allocate(prefixIds);
            Qwen4FillArangeKernel<<<(denseContextLimit + 255) / 256, 256, 0, stream>>>(
                static_cast<int32_t *>(prefixIds.cudaData), denseContextLimit);
            Data k(FLOAT16, {key.dims[0], denseContextLimit, dim}), v(FLOAT16, k.dims);
            Data mask(FLOAT16, {1, n, denseContextLimit});
            allocate(k); allocate(v); allocate(mask);
            // Gather logical KV rows: this also handles paged and host-tiered caches.
            if (!FastllmCudaQwen4GatherKV(key, value, prefixIds, k, v)) return false;
            AssertInFastLLM(FastllmCudaQwen4QSABuildMask(selected, q, mask, denseContextLimit),
                           "QSA prefix mask failed");
            if (!FastllmCudaHalfAttention(q, k, v, mask, result, groups, scale, 1)) return false;
        } else if (!FastllmCudaQwen4SparsePrefill(q, key, value, selected, result, groups, scale)) {
            return false;
        }
        AssertInFastLLM(cudaMemcpy2DAsync(static_cast<half *>(output.cudaData) + size_t(start) * dim,
            size_t(rows) * dim * 2, result.cudaData, size_t(n) * dim * 2,
            size_t(n) * dim * 2, heads, cudaMemcpyDeviceToDevice, stream) == cudaSuccess,
            "QSA output slice failed");

    }
    return true;
#endif
}

#if !defined(USE_ROCM) && !defined(CUDA_NO_TENSOR_CORE)
static bool FastllmCudaQwen4SparsePrefillSm75Impl(
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        const fastllm::Data *gate, fastllm::Data &output,
        int groups, float scale, int device) {
    using namespace fastllm;
    const int heads = query.dims[0], rows = query.dims[1], dim = query.dims[2], width = indices.dims[1];
    const auto address = Qwen4GetCacheAddress(key, value);
    const auto *keyData = static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData = static_cast<const half *>(Qwen4CachePayload(value));
    const auto *tiered = Qwen4GetKvMem(key);
    if (!keyData || !valueData || (reinterpret_cast<uintptr_t>(keyData) & 15) ||
        (reinterpret_cast<uintptr_t>(valueData) & 15) || tiered || dim != 256 ||
        rows < 16 || width <= 0 || (groups != 4 && groups != 8)) {
        return false;
    }
    const half *gatePtr = gate ? static_cast<const half *>(gate->cudaData) : nullptr;
    if (gatePtr && (reinterpret_cast<uintptr_t>(gatePtr) & 15)) return false;

    const int numPages = (key.dims[1] + 3) / 4;
    if (numPages <= 0) return false;

    // M12B-Clean: Default Bq=4 (3 CTAs/SM, ~2x fewer active pages per CTA at long context); opt-in Bq=8 via FASTLLM_QWEN4_SPARSE_BQ8=1.
    static const int bq8Pref = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_SPARSE_BQ8");
        return (e && e[0] == '1') ? 1 : 0;
    }();
    const bool tryBq8 = (bq8Pref != 0) && (groups == 4) && (numPages <= 15360 || width <= 2052);
    if (tryBq8) {
        static thread_local int sp75Dev = -1;
        if (sp75Dev != device) {
            cudaFuncSetAttribute(Qwen4SparsePage4PlanSm70, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparsePage4PlanSm70, cudaFuncAttributeMaxDynamicSharedMemorySize, 63488);
            cudaFuncSetAttribute(Qwen4SparsePage4PlanHashBq8, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G4<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G4<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaGetLastError();
            sp75Dev = device;
        }
        const int numGroups = (rows + 7) / 8;
        const int maxPlanPages = std::min(numPages, 4096);
        const size_t pagesBytes = (size_t(numGroups) * maxPlanPages * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t masksBytes = (size_t(numGroups) * maxPlanPages * sizeof(uint32_t) + 255) & ~size_t(255);
        const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t planNeed = pagesBytes + masksBytes + countsBytes;
        size_t planAvail = 0;
        bool ownPlan = false;
        void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);
        if (planScratch && planAvail >= planNeed) {
            if (gate) {
                Qwen4AttentionAllocate(output, *gate, gate->dims, false);
            } else {
                output.Resize(query.dims);
                output.Allocate(false);
            }
            const float roundedScale = __half2float(__float2half_rn(scale));
            auto *base = static_cast<uint8_t *>(planScratch);
            auto *planPages = reinterpret_cast<int32_t *>(base);
            auto *planMasks = reinterpret_cast<uint32_t *>(base + pagesBytes);
            auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);
            if (numPages <= 15360) {
                Qwen4SparsePage4PlanSm70<<<numGroups, 256, size_t(numPages) * sizeof(uint32_t), cudaStreamPerThread>>>(
                    static_cast<const int32_t *>(indices.cudaData),
                    planPages, planMasks, planCounts,
                    rows, width, key.dims[1], numPages, maxPlanPages);
            } else {
                Qwen4SparsePage4PlanHashBq8<<<numGroups, 256, 0, cudaStreamPerThread>>>(
                    static_cast<const int32_t *>(indices.cudaData),
                    planPages, planMasks, planCounts,
                    rows, width, key.dims[1], maxPlanPages);
            }
            if (address.fp8) {
                Qwen4SparseFlashPage4Sm75G4<true><<<dim3(numGroups, int(key.dims[0])), 128, 0, cudaStreamPerThread>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(output.cudaData),
                    rows, heads, key.dims[1], maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, gatePtr);
            } else {
                Qwen4SparseFlashPage4Sm75G4<false><<<dim3(numGroups, int(key.dims[0])), 128, 0, cudaStreamPerThread>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(output.cudaData),
                    rows, heads, key.dims[1], maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, gatePtr);
            }
            const auto err = cudaGetLastError();
            if (ownPlan) DeviceSync();
            FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
            AssertInFastLLM(err == cudaSuccess, "Qwen4 SM75 G4 Bq8 page4 sparse prefill launch failed.");
            return true;
        }
    }

    // M13-B: SPLIT=1 (groups==8) Bq2 + Bn32 fast path: halves 4-query union bloat at 64K..1M & 2.67x fewer barriers!
    static const bool useG8Bq2 = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_SPARSE_G8_BQ2");
        return !(e && e[0] == '0');
    }();
    if (useG8Bq2 && groups == 8 && width <= 2052) {
        static thread_local int sp75G8Bq2Dev = -1;
        if (sp75G8Bq2Dev != device) {
            cudaFuncSetAttribute(Qwen4SparsePage4PlanHashBq2, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaGetLastError();
            sp75G8Bq2Dev = device;
        }
        const int numGroups = (rows + 1) / 2;
        const int maxPlanPages = std::min(numPages, 2 * ((width + 3) / 4 + 1));
        const size_t pagesBytes = (size_t(numGroups) * maxPlanPages * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t masksBytes = (size_t(numGroups) * maxPlanPages * sizeof(uint32_t) + 255) & ~size_t(255);
        const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t planNeed = pagesBytes + masksBytes + countsBytes;
        size_t planAvail = 0;
        bool ownPlan = false;
        void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);
        if (planScratch && planAvail >= planNeed) {
            if (gate) {
                Qwen4AttentionAllocate(output, *gate, gate->dims, false);
            } else {
                output.Resize(query.dims);
                output.Allocate(false);
            }
            const float roundedScale = __half2float(__float2half_rn(scale));
            auto *base = static_cast<uint8_t *>(planScratch);
            auto *planPages = reinterpret_cast<int32_t *>(base);
            auto *planMasks = reinterpret_cast<uint32_t *>(base + pagesBytes);
            auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);
            Qwen4SparsePage4PlanHashBq2<<<numGroups, 64, 0, cudaStreamPerThread>>>(
                static_cast<const int32_t *>(indices.cudaData),
                planPages, planMasks, planCounts,
                rows, width, key.dims[1], maxPlanPages);
            const int gridY = int(key.dims[0]);
            if (address.fp8) {
                Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true><<<dim3(numGroups, gridY), 256, 0, cudaStreamPerThread>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(output.cudaData),
                    rows, heads, key.dims[1], maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, gatePtr);
            } else {
                Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false><<<dim3(numGroups, gridY), 256, 0, cudaStreamPerThread>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(output.cudaData),
                    rows, heads, key.dims[1], maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, gatePtr);
            }
            const auto err = cudaGetLastError();
            if (ownPlan) DeviceSync();
            FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
            AssertInFastLLM(err == cudaSuccess, "Qwen4 SM75 G8 Bq2 Bn32 page4 sparse prefill launch failed.");
            return true;
        }
    }

    if (numPages <= 7680 || width <= 2052) {
        static thread_local int sp75Bq4Dev = -1;
        if (sp75Bq4Dev != device) {
            cudaFuncSetAttribute(Qwen4SparsePage4PlanBitmapBq4, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparsePage4PlanBitmapBq4, cudaFuncAttributeMaxDynamicSharedMemorySize, 63488);
            cudaFuncSetAttribute(Qwen4SparsePage4PlanHashBq4, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G4Bq4<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G4Bq4<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G4Bq4Bn32<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G4Bq4Bn32<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaGetLastError();
            sp75Bq4Dev = device;
        }
        const int numGroups = (rows + 3) / 4;
        const int maxPlanPages = std::min(numPages, 4 * ((width + 3) / 4 + 1));
        const size_t pagesBytes = (size_t(numGroups) * maxPlanPages * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t masksBytes = (size_t(numGroups) * maxPlanPages * sizeof(uint32_t) + 255) & ~size_t(255);
        const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t planNeed = pagesBytes + masksBytes + countsBytes;
        size_t planAvail = 0;
        bool ownPlan = false;
        void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);
        if (planScratch && planAvail >= planNeed) {
            if (gate) {
                Qwen4AttentionAllocate(output, *gate, gate->dims, false);
            } else {
                output.Resize(query.dims);
                output.Allocate(false);
            }
            const float roundedScale = __half2float(__float2half_rn(scale));
            auto *base = static_cast<uint8_t *>(planScratch);
            auto *planPages = reinterpret_cast<int32_t *>(base);
            auto *planMasks = reinterpret_cast<uint32_t *>(base + pagesBytes);
            auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);
            if (numPages <= 7680) {
                Qwen4SparsePage4PlanBitmapBq4<<<numGroups, 128, size_t(numPages) * sizeof(uint32_t), cudaStreamPerThread>>>(
                    static_cast<const int32_t *>(indices.cudaData),
                    planPages, planMasks, planCounts,
                    rows, width, key.dims[1], numPages, maxPlanPages);
            } else {
                Qwen4SparsePage4PlanHashBq4<<<numGroups, 128, 0, cudaStreamPerThread>>>(
                    static_cast<const int32_t *>(indices.cudaData),
                    planPages, planMasks, planCounts,
                    rows, width, key.dims[1], maxPlanPages);
            }
            if (groups == 8) {
                const int gridY = int(key.dims[0]);
                if (address.fp8) {
                    Qwen4SparseFlashPage4Sm75G8Bq4<true><<<dim3(numGroups, gridY), 256, 0, cudaStreamPerThread>>>(
                        static_cast<const half *>(query.cudaData), keyData, valueData,
                        planPages, planMasks, planCounts,
                        static_cast<half *>(output.cudaData),
                        rows, heads, key.dims[1], maxPlanPages,
                        key.strides[0], value.strides[0], roundedScale, address, gatePtr);
                } else {
                    Qwen4SparseFlashPage4Sm75G8Bq4<false><<<dim3(numGroups, gridY), 256, 0, cudaStreamPerThread>>>(
                        static_cast<const half *>(query.cudaData), keyData, valueData,
                        planPages, planMasks, planCounts,
                        static_cast<half *>(output.cudaData),
                        rows, heads, key.dims[1], maxPlanPages,
                        key.strides[0], value.strides[0], roundedScale, address, gatePtr);
                }
            } else {
                const int gridY = int(key.dims[0]) * (groups / 4);
                static const bool useBn32 = []() {
                    const char *e = std::getenv("FASTLLM_QWEN4_SPARSE_BN32");
                    return !(e && e[0] == '0');
                }();
                if (useBn32) {
                    if (address.fp8) {
                        Qwen4SparseFlashPage4Sm75G4Bq4Bn32<true><<<dim3(numGroups, gridY), 256, 0, cudaStreamPerThread>>>(
                            static_cast<const half *>(query.cudaData), keyData, valueData,
                            planPages, planMasks, planCounts,
                            static_cast<half *>(output.cudaData),
                            rows, heads, key.dims[1], maxPlanPages,
                            key.strides[0], value.strides[0], roundedScale, address, gatePtr);
                    } else {
                        Qwen4SparseFlashPage4Sm75G4Bq4Bn32<false><<<dim3(numGroups, gridY), 256, 0, cudaStreamPerThread>>>(
                            static_cast<const half *>(query.cudaData), keyData, valueData,
                            planPages, planMasks, planCounts,
                            static_cast<half *>(output.cudaData),
                            rows, heads, key.dims[1], maxPlanPages,
                            key.strides[0], value.strides[0], roundedScale, address, gatePtr);
                    }
                } else if (address.fp8) {
                    Qwen4SparseFlashPage4Sm75G4Bq4<true><<<dim3(numGroups, gridY), 128, 0, cudaStreamPerThread>>>(
                        static_cast<const half *>(query.cudaData), keyData, valueData,
                        planPages, planMasks, planCounts,
                        static_cast<half *>(output.cudaData),
                        rows, heads, key.dims[1], maxPlanPages,
                        key.strides[0], value.strides[0], roundedScale, address, gatePtr);
                } else {
                    Qwen4SparseFlashPage4Sm75G4Bq4<false><<<dim3(numGroups, gridY), 128, 0, cudaStreamPerThread>>>(
                        static_cast<const half *>(query.cudaData), keyData, valueData,
                        planPages, planMasks, planCounts,
                        static_cast<half *>(output.cudaData),
                        rows, heads, key.dims[1], maxPlanPages,
                        key.strides[0], value.strides[0], roundedScale, address, gatePtr);
                }
            }
            const auto err = cudaGetLastError();
            if (ownPlan) DeviceSync();
            FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
            AssertInFastLLM(err == cudaSuccess, "Qwen4 SM75 Bq4 page4 sparse prefill launch failed.");
            return true;
        }
    }
    return false;
}
#endif

bool FastllmCudaQwen4GatedSparsePrefill(const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices, const fastllm::Data &gate,
        fastllm::Data &output, float scale) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    using namespace qwen4_prefill;
    const int device = FastllmCudaGetDevice();
    const int rtArch = FastllmCudaRuntimeArch();
    if (rtArch == 75 && !FastllmCudaGraphIsCapturingFast() &&
        query.dims.size() == 3 && key.dims.size() == 3 && value.dims == key.dims &&
        indices.dims.size() == 2 && query.dataType == FLOAT16 && gate.dataType == FLOAT16 &&
        (key.dataType == FLOAT16 || key.dataType == FP8_E4M3) && value.dataType == key.dataType &&
        indices.dataType == INT32 && !key.kvMemCache && !value.kvMemCache &&
        Qwen4AttentionCudaData(query, device) && Qwen4AttentionCudaData(gate, device) &&
        Qwen4AttentionCudaData(indices, device) && Qwen4AttentionCudaData(key, device, false) &&
        Qwen4AttentionCudaData(value, device, false)) {
        const int heads = query.dims[0], rows = query.dims[1], kvHeads = key.dims[0], width = indices.dims[1];
        if (query.dims[2] == 256 && key.dims[2] == 256 && rows >= 16 && indices.dims[0] == rows &&
            width > 0 && width <= 3072 && kvHeads > 0 && heads % kvHeads == 0 &&
            (heads / kvHeads == 4 || heads / kvHeads == 8) && key.dims[1] > 0 &&
            gate.dims == std::vector<int>({1, rows, heads * 256}) &&
            ((reinterpret_cast<uintptr_t>(query.cudaData) | reinterpret_cast<uintptr_t>(gate.cudaData)) & 15) == 0 &&
            key.strides.size() == 3 && value.strides.size() == 3 &&
            key.strides[2] == 1 && value.strides[2] == 1 &&
            key.strides[1] == 256 && value.strides[1] == 256 &&
            (key.strides[0] % 8) == 0 && (value.strides[0] % 8) == 0) {
            if (FastllmCudaQwen4SparsePrefillSm75Impl(query, key, value, indices, &gate, output,
                                                      heads / kvHeads, scale, device)) {
                return true;
            }
        }
    }
    if (rtArch != 120 || FastllmCudaGraphIsCapturingFast() ||
        query.dims.size() != 3 || key.dims.size() != 3 || value.dims != key.dims ||
        indices.dims.size() != 2 || query.dataType != FLOAT16 || gate.dataType != FLOAT16 ||
        key.dataType != FLOAT16 || value.dataType != FLOAT16 || indices.dataType != INT32 ||
        !key.isPagedKVCache || !value.isPagedKVCache || key.kvMemCache || value.kvMemCache ||
        !key.pagedKVCacheData || !value.pagedKVCacheData || key.pageLen <= 0 || key.pageLen != value.pageLen ||
        !Qwen4AttentionCudaData(query, device) || !Qwen4AttentionCudaData(gate, device) ||
        !Qwen4AttentionCudaData(indices, device) || !Qwen4AttentionCudaData(key, device, false) ||
        !Qwen4AttentionCudaData(value, device, false)) return false;
    const int heads = query.dims[0], rows = query.dims[1], kvHeads = key.dims[0], width = indices.dims[1];
    if (query.dims[2] != Dim || key.dims[2] != Dim || rows < 128 || indices.dims[0] != rows ||
        width < 512 || width > 3072 || kvHeads <= 0 || kvHeads > 65535 || heads % kvHeads ||
        heads / kvHeads < 8 || heads / kvHeads > 16 || key.dims[1] <= 0 || heads > INT_MAX / Dim ||
        gate.dims != std::vector<int>({1, rows, heads * Dim})) return false;
    for (auto *pool : {key.pagedKVCacheData, value.pagedKVCacheData})
        if (pool->dataType != FLOAT16 || !pool->cudaData || (uintptr_t(pool->cudaData) & 15) ||
            pool->dims.size() != 4 || pool->dims[0] <= 0 || pool->dims[0] > INT_MAX / key.pageLen ||
            pool->dims[1] != key.pageLen || pool->dims[2] != kvHeads || pool->dims[3] != Dim) return false;
    if ((uintptr_t(query.cudaData) | uintptr_t(gate.cudaData)) & 3) return false;
    static thread_local int lastDevice = -1, sms = 0, sharedLimit = 0;
    if (lastDevice != device) {
        cudaFuncAttributes attributes{};
        if (cudaFuncGetAttributes(&attributes, PagedGated) != cudaSuccess || attributes.ptxVersion < 80 ||
            attributes.maxThreadsPerBlock < Warps * 32 ||
            cudaDeviceGetAttribute(&sms, cudaDevAttrMultiProcessorCount, device) != cudaSuccess ||
            cudaDeviceGetAttribute(&sharedLimit, cudaDevAttrMaxSharedMemoryPerBlockOptin, device) != cudaSuccess)
            return false;
        sharedLimit -= int(attributes.sharedSizeBytes);
        if (sharedLimit <= 0 ||
            cudaFuncSetAttribute(PagedGated, cudaFuncAttributeMaxDynamicSharedMemorySize, sharedLimit) != cudaSuccess)
            return false;
        lastDevice = device;
    }
    const int groups = heads / kvHeads, pitch = (width + 15) / 16 * 16;
    const int shared = pitch * (groups * int(sizeof(half)) + int(sizeof(int)));
    // With few independent query rows, the staged path can also parallelize over keys.
    if (int64_t(rows) * kvHeads < 2 * sms || shared > sharedLimit) return false;
    const auto address = Qwen4GetCacheAddress(key, value);
    Qwen4AttentionAllocate(output, gate, gate.dims, false);
    PagedGated<<<dim3(rows, kvHeads), Warps * 32, shared, cudaStreamPerThread>>>(
        static_cast<const half *>(query.cudaData), static_cast<const half *>(Qwen4CachePayload(key)),
        static_cast<const half *>(Qwen4CachePayload(value)), static_cast<const int *>(indices.cudaData),
        static_cast<const half *>(gate.cudaData), static_cast<half *>(output.cudaData), rows, heads, groups,
        key.dims[1], width, float(__float2half_rn(scale)), address);
    AssertInFastLLM(cudaGetLastError() == cudaSuccess, "QSA gated prefill launch failed.");
    FastllmCudaSyncCurrentThreadStream();
    return true;
#endif
}

bool FastllmCudaQwen4SparsePrefill(const fastllm::Data &query, const fastllm::Data &key,
                                   const fastllm::Data &value, const fastllm::Data &indices,
                                   fastllm::Data &output, int groups, float scale) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if (query.dataType != FLOAT16 || (key.dataType != FLOAT16 && key.dataType != FP8_E4M3) || value.dataType != key.dataType ||
        output.dataType != FLOAT16 || indices.dataType != INT32 || query.dims.size() != 3 ||
        key.dims.size() != 3 || value.dims != key.dims || indices.dims.size() != 2 || groups <= 0 ||
        int64_t(query.dims[0]) != int64_t(key.dims[0]) * groups || query.dims[1] != indices.dims[0] ||
        query.dims[2] != key.dims[2] || query.dims[2] % 16 || query.dims[2] <= 0 ||
        query.dims[2] > 256 || key.dims[0] <= 0 || key.dims[1] <= 0 || query.dims[1] < 32 ||
        query.dims[1] > 65535 || indices.dims[1] <= 0 || indices.dims[1] > 3072 ||
        query.dataDevice != CUDA || key.dataDevice != CUDA || value.dataDevice != CUDA ||
        indices.dataDevice != CUDA || output.dataDevice != CUDA || !query.cudaData ||
        !key.cudaData || !value.cudaData || !indices.cudaData || FastllmCudaGraphIsCapturingFast())
        return false;
    if (query.strides.size() != 3 || key.strides.size() != 3 || value.strides.size() != 3 ||
        indices.strides.size() != 2 || query.strides[2] != 1 || key.strides[2] != 1 ||
        value.strides[2] != 1 || indices.strides[0] != indices.dims[1] || indices.strides[1] != 1 ||
        query.strides[0] != uint64_t(query.dims[1]) * query.dims[2] ||
        query.strides[1] != query.dims[2] || key.strides[1] != key.dims[2] ||
        value.strides[1] != value.dims[2] || key.strides[0] % 8 || value.strides[0] % 8 ||
        (reinterpret_cast<uintptr_t>(query.cudaData) & 15))
        return false;
    const int device = FastllmCudaGetDevice();
    int major = 0, minor = 0;
    if (cudaDeviceGetAttribute(&major, cudaDevAttrComputeCapabilityMajor, device) != cudaSuccess ||
        cudaDeviceGetAttribute(&minor, cudaDevAttrComputeCapabilityMinor, device) != cudaSuccess)
        return false;
    const int arch = major * 10 + minor;
    if (arch < 75) {
        // Volta uses one WMMA head tile per KV head. Wider groups keep the
        // cuBLAS reference path. Pascal-targeted PTX lacks the WMMA body.
        cudaFuncAttributes image{};
        if (arch != 70 || groups > 16 ||
            cudaFuncGetAttributes(&image, Qwen4SparseQK<false, false>) != cudaSuccess ||
            image.ptxVersion < 70)
            return false;
    }
    const int rows = query.dims[1], heads = query.dims[0], dim = query.dims[2],
              width = indices.dims[1];
    const uint64_t headTiles = uint64_t(key.dims[0]) * ((uint64_t(groups) + 15) / 16);
    if (headTiles > 65535)
        return false;
    const auto address = Qwen4GetCacheAddress(key, value);
    const auto *keyData = static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData = static_cast<const half *>(Qwen4CachePayload(value));
    if (!keyData || !valueData || (reinterpret_cast<uintptr_t>(keyData) & 15) ||
        (reinterpret_cast<uintptr_t>(valueData) & 15))
        return false;
    const auto *tiered = Qwen4GetKvMem(key);
    if (arch == 75 && (groups == 4 || groups == 8) && !tiered && dim == 256 && rows >= 16 && width > 0) {
        if (FastllmCudaQwen4SparsePrefillSm75Impl(query, key, value, indices, nullptr, output, groups, scale, device)) {
            return true;
        }
    }
    if (arch == 70 && !address.fp8 && !tiered && dim == 256 && groups <= 16 && width > 0) {
        static thread_local int spCarveoutDev = -1;
        if (spCarveoutDev != device) {
            cudaFuncSetAttribute(Qwen4SparseFlashSm70, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparsePage4PlanSm70, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaFuncSetAttribute(Qwen4SparsePage4PlanSm70, cudaFuncAttributeMaxDynamicSharedMemorySize, 65536);
            cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm70, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
            cudaGetLastError();
            spCarveoutDev = device;
        }
        output.Resize(query.dims);
        output.Allocate(false);
        const float roundedScale = __half2float(__float2half_rn(scale));
        auto launchRows = [&](const int32_t *pagePlanCounts) {
            Qwen4SparseFlashSm70<<<dim3(rows, int(headTiles)), 256, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(query.cudaData), keyData, valueData,
                static_cast<const int32_t *>(indices.cudaData), static_cast<half *>(output.cudaData),
                rows, heads, groups, key.dims[1], width, key.strides[0], value.strides[0],
                roundedScale, address, pagePlanCounts);
        };
        const int numPages = (key.dims[1] + 3) / 4;
        if (groups == 8 && rows >= 16 && numPages > 0 && numPages <= 16384) {
            const int numGroups = (rows + 7) / 8;
            const size_t pagesBytes = (size_t(numGroups) * numPages * sizeof(int32_t) + 255) & ~size_t(255);
            const size_t masksBytes = (size_t(numGroups) * numPages * sizeof(uint32_t) + 255) & ~size_t(255);
            const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
            const size_t planNeed = pagesBytes + masksBytes + countsBytes;
            size_t planAvail = 0;
            bool ownPlan = false;
            void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);
            if (planScratch && planAvail >= planNeed) {
                auto *base = static_cast<uint8_t *>(planScratch);
                auto *planPages = reinterpret_cast<int32_t *>(base);
                auto *planMasks = reinterpret_cast<uint32_t *>(base + pagesBytes);
                auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);
                Qwen4SparsePage4PlanSm70<<<numGroups, 256, size_t(numPages) * sizeof(uint32_t), cudaStreamPerThread>>>(
                    static_cast<const int32_t *>(indices.cudaData),
                    planPages, planMasks, planCounts,
                    rows, width, key.dims[1], numPages, numPages);
                Qwen4SparseFlashPage4Sm70<<<dim3(numGroups, int(key.dims[0])), 256, 0, cudaStreamPerThread>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(output.cudaData),
                    rows, heads, key.dims[1], numPages,
                    key.strides[0], value.strides[0], roundedScale, address);
                launchRows(planCounts);
                const auto err = cudaGetLastError();
                if (ownPlan) DeviceSync();
                FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
                AssertInFastLLM(err == cudaSuccess, "Qwen4 SM70 page4 sparse prefill launch failed.");
                return true;
            }
        }
        launchRows(nullptr);
        AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen4 SM70 fused sparse prefill launch failed.");
        return true;
    }
    const bool stage = tiered && !tiered->HasResidentPrefix(key.dims[1]);
    constexpr int sparseTileRowsCfg = 512;
    const int tileRows = std::min(rows, sparseTileRowsCfg);
    const bool resolvePages = !tiered && arch >= 75 && dim == 256 && rows >= 128 && width >= 512 &&
        address.pageLen > 0 && address.keyPages && address.valuePages && width <= (INT_MAX / tileRows / 16) * 16 &&
        !key.pagedKVCacheData->dims.empty() && !value.pagedKVCacheData->dims.empty() &&
        std::max(key.pagedKVCacheData->dims[0], value.pagedKVCacheData->dims[0]) <= INT_MAX / address.pageLen;
    // PTX compiled for an older virtual architecture can run on a newer GPU.
    // Check the compiled target before issuing the register-MMA implementation.
    static thread_local int pvDevice = -1;
    static thread_local bool registerPV = false;
    if (resolvePages && pvDevice != device) {
        cudaFuncAttributes attributes{};
        registerPV = cudaFuncGetAttributes(&attributes, Qwen4PagedPrefillPVCoalesced<false>) == cudaSuccess &&
                     attributes.ptxVersion >= 75;
        if (registerPV && arch == 75) {
            if (cudaFuncSetAttribute(Qwen4BulkQKAsync<false>, cudaFuncAttributePreferredSharedMemoryCarveout,
                                     cudaSharedmemCarveoutMaxShared) != cudaSuccess) cudaGetLastError();
            if (cudaFuncSetAttribute(Qwen4BulkQKAsync<true>, cudaFuncAttributePreferredSharedMemoryCarveout,
                                     cudaSharedmemCarveoutMaxShared) != cudaSuccess) cudaGetLastError();
            if (cudaFuncSetAttribute(Qwen4PagedPrefillPVCoalesced<false>, cudaFuncAttributePreferredSharedMemoryCarveout,
                                     cudaSharedmemCarveoutMaxShared) != cudaSuccess) cudaGetLastError();
            if (cudaFuncSetAttribute(Qwen4PagedPrefillPVCoalesced<true>, cudaFuncAttributePreferredSharedMemoryCarveout,
                                     cudaSharedmemCarveoutMaxShared) != cudaSuccess) cudaGetLastError();
        }
        pvDevice = device;
    }
    // Round only the temporary score/page rows. Padded logits are -infinity
    // and padded values are zero, so they contribute nothing to softmax or PV.
    const int pitch = resolvePages && registerPV ? (width + 15) / 16 * 16 : width;
    Data resolved(INT32);
    if (resolvePages) {
        resolved.Resize({2, tileRows, pitch});
        resolved.dataDevice = CUDA;
        resolved.dataDeviceIds = {device};
        resolved.Allocate(false);
    }
    Data scores(FLOAT16, {tileRows, heads, pitch});
    scores.dataDevice = CUDA;
    scores.dataDeviceIds = {device};
    scores.Allocate(false);
    Data stagedKey(key.dataType), stagedValue(value.dataType);
    if (stage) {
        // Prefill reuses one layer's staging area across all attention layers.
        // Stable capacity avoids accumulating differently sized free buffers
        // as prompt chunks grow. Only the active prefix is copied from host.
        for (Data *tensor : {&stagedKey, &stagedValue}) {
            tensor->Resize({key.dims[0], tiered->capacity, dim});
            tensor->dataDevice = CUDA;
            tensor->dataDeviceIds = {device};
            tensor->Allocate(false);
        }
        AssertInFastLLM(tiered->StagePrefix(stagedKey.cudaData, stagedValue.cudaData, key.dims[1]),
            "Qwen4 KVMem prefill staging failed.");
    }
    output.Resize(query.dims);
    output.Allocate(false);
    const float roundedScale = __half2float(__float2half_rn(scale));
    for (int start = 0; start < rows; start += tileRows) {
        const int n = std::min(tileRows, rows - start);
        scores.Resize({n, heads, pitch});
        const dim3 qkGrid((width + 63) / 64, n, static_cast<unsigned int>(headTiles));
        auto attend = [&](auto staged, auto physical) {
            constexpr bool resolvedPages = decltype(physical)::value;
            const auto *keyIds = static_cast<const int*>(indices.cudaData);
            const auto *valueIds = keyIds;
            if constexpr (resolvedPages) {
                auto *k = static_cast<int*>(resolved.cudaData);
                auto *v = k + size_t(tileRows) * pitch;
                const int count = n * pitch;
                Qwen4ResolvePages<<<(count - 1) / 256 + 1, 256, 0, cudaStreamPerThread>>>(
                    keyIds + size_t(start) * width, k, v, count, key.dims[1], width, pitch, address);
                keyIds = k;
                valueIds = v;
            }
            constexpr bool stagedKv = decltype(staged)::value;
            if (arch >= 75 && dim == 256 && !tiered && rows >= 128 && width >= 512) {
                if constexpr (resolvedPages) {
                    if (registerPV) {
                        if (address.fp8) {
                            Qwen4BulkQKAsync<true><<<dim3((pitch + 255) / 256, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                                static_cast<const half *>(query.cudaData), keyData, keyIds,
                                static_cast<half *>(scores.cudaData), rows, heads, groups, pitch,
                                start, roundedScale, address, width);
                        } else {
                            Qwen4BulkQKAsync<false><<<dim3((pitch + 255) / 256, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                                static_cast<const half *>(query.cudaData), keyData, keyIds,
                                static_cast<half *>(scores.cudaData), rows, heads, groups, pitch,
                                start, roundedScale, address, width);
                        }
                    } else if (address.fp8) {
                        Qwen4BulkQK<resolvedPages, true><<<dim3((pitch + 255) / 256, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                            static_cast<const half *>(query.cudaData), keyData, keyIds,
                            static_cast<half *>(scores.cudaData), rows, heads, groups, key.dims[1], pitch,
                            start, key.strides[0], roundedScale, address, width);
                    } else {
                        Qwen4BulkQK<resolvedPages, false><<<dim3((pitch + 255) / 256, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                            static_cast<const half *>(query.cudaData), keyData, keyIds,
                            static_cast<half *>(scores.cudaData), rows, heads, groups, key.dims[1], pitch,
                            start, key.strides[0], roundedScale, address, width);
                    }
                } else if (address.fp8) {
                    Qwen4BulkQK<resolvedPages, true><<<dim3((pitch + 255) / 256, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                        static_cast<const half *>(query.cudaData), keyData, keyIds,
                        static_cast<half *>(scores.cudaData), rows, heads, groups, key.dims[1], pitch,
                        start, key.strides[0], roundedScale, address, width);
                } else {
                    Qwen4BulkQK<resolvedPages, false><<<dim3((pitch + 255) / 256, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                        static_cast<const half *>(query.cudaData), keyData, keyIds,
                        static_cast<half *>(scores.cudaData), rows, heads, groups, key.dims[1], pitch,
                        start, key.strides[0], roundedScale, address, width);
                }
            } else {
                Qwen4SparseQK<false, stagedKv><<<qkGrid, 128,
                    (16 + 64) * (dim + 8) * sizeof(half) + 1024 * sizeof(float), cudaStreamPerThread>>>(
                    (const half *)query.cudaData, keyData,
                    (const int32_t *)indices.cudaData, (half *)scores.cudaData, rows, heads, groups,
                    key.dims[1], dim, width, start, key.strides[0], roundedScale, address,
                    nullptr, (const half *)stagedKey.cudaData);
            }
            FastllmCudaSoftmax(scores, scores, -1);
            if constexpr (resolvedPages) {
                if (registerPV) {
                    if (dim == 256) {
                        if (address.fp8) {
                            Qwen4PagedPrefillPVCoalesced<true><<<dim3(1, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                                static_cast<const half *>(scores.cudaData), valueData, valueIds,
                                static_cast<half *>(output.cudaData), rows, heads, groups, address.heads, pitch, start);
                        } else {
                            Qwen4PagedPrefillPVCoalesced<false><<<dim3(1, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                                static_cast<const half *>(scores.cudaData), valueData, valueIds,
                                static_cast<half *>(output.cudaData), rows, heads, groups, address.heads, pitch, start);
                        }
                        return;
                    }
                    if (!address.fp8) {
                        Qwen4PagedPrefillPV<<<dim3(dim / 64, n, qkGrid.z), 128, 0, cudaStreamPerThread>>>(
                            static_cast<const half *>(scores.cudaData), valueData, valueIds,
                            static_cast<half *>(output.cudaData), rows, heads, groups, address.heads, pitch, start);
                        return;
                    }
                }
            }
            Qwen4SparsePV<false, half, stagedKv, false, resolvedPages><<<dim3((dim + 63) / 64, n, qkGrid.z), 128,
                0, cudaStreamPerThread>>>(
                (const half *)scores.cudaData, valueData,
                valueIds, (half *)output.cudaData, rows, heads, groups,
                key.dims[1], dim, width, start, value.strides[0], address,
                nullptr, (const half *)stagedValue.cudaData);
        };
        if (resolvePages) attend(std::false_type{}, std::true_type{});
        else if (stage) attend(std::true_type{}, std::false_type{});
        else attend(std::false_type{}, std::false_type{});
    }
    AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen4 sparse prefill launch failed.");

    return true;
#endif
}

// Single-query QSA keeps the same FP16 score/probability boundaries as the
// gather + attention path, including zero K/V for invalid selected positions.
// decodeMeta makes cache length dynamic during CUDA graph replay.
bool FastllmCudaQwen4SparseDecode(const fastllm::Data &query, const fastllm::Data &key,
                                 const fastllm::Data &value, const fastllm::Data &indices,
                                 fastllm::Data &output, int groups, float scale,
                                 const int32_t *decodeMeta) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if (query.dataType != FLOAT16 || (key.dataType != FLOAT16 && key.dataType != FP8_E4M3) || value.dataType != key.dataType ||
        indices.dataType != INT32 || query.dims.size() != 3 || key.dims.size() != 3 ||
        value.dims != key.dims || indices.dims.size() != 2 || groups <= 0 || groups > 32 ||
        int64_t(query.dims[0]) != int64_t(key.dims[0]) * groups || query.dims[1] != 1 ||
        indices.dims[0] != 1 || query.dims[2] != key.dims[2] || query.dims[2] <= 0 ||
        query.dims[2] > 256 || query.dims[2] % 16 || key.dims[0] <= 0 || key.dims[1] <= 0 ||
        indices.dims[1] < 128 || indices.dims[1] > 3072 ||
        query.dataDevice != CUDA || key.dataDevice != CUDA || value.dataDevice != CUDA ||
        indices.dataDevice != CUDA || !query.cudaData || !key.cudaData || !value.cudaData ||
        !indices.cudaData || query.strides.size() != 3 || key.strides.size() != 3 ||
        value.strides.size() != 3 || indices.strides.size() != 2 || query.strides[2] != 1 ||
        query.strides[0] != uint64_t(query.dims[2]) || query.strides[1] != query.strides[0] ||
        key.strides[2] != 1 || value.strides[2] != 1 || key.strides[1] != key.dims[2] ||
        value.strides[1] != value.dims[2] || key.strides[0] % 8 || value.strides[0] % 8 ||
        indices.strides[0] != indices.dims[1] || indices.strides[1] != 1 ||
        (reinterpret_cast<uintptr_t>(query.cudaData) & 15))
        return false;
    const int device = FastllmCudaGetDevice();
    int major = 0, minor = 0;
    if (cudaDeviceGetAttribute(&major, cudaDevAttrComputeCapabilityMajor, device) != cudaSuccess ||
        cudaDeviceGetAttribute(&minor, cudaDevAttrComputeCapabilityMinor, device) != cudaSuccess ||
        major * 10 + minor < 75)
        return false;
    const int heads = query.dims[0], dim = query.dims[2], width = indices.dims[1];
    const uint64_t headTiles = uint64_t(key.dims[0]) * ((uint64_t(groups) + 15) / 16);
    if (headTiles > 65535 || uint64_t(heads) * dim > INT_MAX)
        return false;
    const auto address = Qwen4GetCacheAddress(key, value);
    const auto *keyData = static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData = static_cast<const half *>(Qwen4CachePayload(value));
    if (!keyData || !valueData || (reinterpret_cast<uintptr_t>(keyData) & 15) ||
        (reinterpret_cast<uintptr_t>(valueData) & 15))
        return false;
    const int splits = (width + 127) / 128;
    Data scores(FLOAT16, {heads, width}), partials(FLOAT32, {splits, heads, dim});
    for (Data *tensor : {&scores, &partials}) {
        tensor->dataDevice = CUDA;
        tensor->dataDeviceIds = {device};
        tensor->Allocate(false);
    }
    output.dataType = FLOAT16;
    output.UpdateUnitSize();
    output.Resize(query.dims);
    output.ToDevice(CUDA, std::vector<int>{device}, false);
    output.Allocate(false);
    if (auto *cache = Qwen4GetKvMem(key)) cache->Prepare(indices, 0, 1, key.dims[1], decodeMeta);
    Qwen4SparseQK<true><<<dim3((width + 63) / 64, 1, headTiles), 128,
                         (16 + 64) * (dim + 8) * sizeof(half) + 1024 * sizeof(float),
                         cudaStreamPerThread>>>(
        (const half *)query.cudaData, keyData, (const int32_t *)indices.cudaData,
        (half *)scores.cudaData, 1, heads, groups, key.dims[1], dim, width, 0,
        key.strides[0], __half2float(__float2half_rn(scale)), address, decodeMeta);
    FastllmCudaSoftmax(scores, scores, -1);
    Qwen4SparsePV<true><<<dim3((dim + 63) / 64, splits, headTiles), 128, 0,
                         cudaStreamPerThread>>>(
        (const half *)scores.cudaData, valueData, (const int32_t *)indices.cudaData,
        (float *)partials.cudaData, 1, heads, groups, key.dims[1], dim, width, 0,
        value.strides[0], address, decodeMeta);
    Qwen4SparseDecodeReduce<<<(heads * dim + 255) / 256, 256, 0, cudaStreamPerThread>>>(
        (const float *)partials.cudaData, (half *)output.cudaData, heads * dim, splits);
    AssertInFastLLM(cudaGetLastError() == cudaSuccess, "Qwen4 sparse decode launch failed.");
    DeviceSync();
    return true;
#endif
}

static bool Qwen4SparseBatchSupported(const fastllm::Data &query,const fastllm::Data &key,
        const fastllm::Data &value,const fastllm::Data &indices,int groups,const int32_t *decodeMeta) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if(query.dataType!=FLOAT16 || (key.dataType!=FLOAT16 && key.dataType!=FP8_E4M3) || value.dataType!=key.dataType ||
       indices.dataType!=INT32 || query.dims.size()!=3 || key.dims.size()!=3 ||
       value.dims!=key.dims || indices.dims.size()!=2 || groups<=0 || groups>32 ||
       int64_t(query.dims[0])!=int64_t(key.dims[0])*groups || query.dims[1]<=0 ||
       indices.dims[0]!=query.dims[1] || query.dims[2]!=key.dims[2] ||
       query.dims[2]<=0 || query.dims[2]>256 || query.dims[2]%16 ||
       key.dims[0]<=0 || key.dims[1]<=0 || indices.dims[1]<128 || indices.dims[1]>3072 ||
       query.dataDevice!=CUDA || key.dataDevice!=CUDA || value.dataDevice!=CUDA || indices.dataDevice!=CUDA ||
       !query.cudaData || !key.cudaData || !value.cudaData || !indices.cudaData || !decodeMeta ||
       query.strides!=std::vector<uint64_t>({uint64_t(query.dims[1])*query.dims[2],uint64_t(query.dims[2]),1}) ||
       key.strides.size()!=3 || value.strides.size()!=3 || key.strides[2]!=1 || value.strides[2]!=1 ||
       key.strides[1]!=key.dims[2] || value.strides[1]!=value.dims[2] || key.strides[0]%8 || value.strides[0]%8 ||
       indices.strides!=std::vector<uint64_t>({uint64_t(indices.dims[1]),1}) ||
       (reinterpret_cast<uintptr_t>(query.cudaData)&15) || FastllmCudaRuntimeArch()<75)return false;
    const uint64_t headTiles=uint64_t(key.dims[0])*((groups+15)/16);
    if(headTiles>65535 || uint64_t(query.dims[0])*query.dims[2]>INT_MAX)return false;
    const auto *keyData=static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData=static_cast<const half *>(Qwen4CachePayload(value));
    return keyData && valueData && !(reinterpret_cast<uintptr_t>(keyData)&15) && !(reinterpret_cast<uintptr_t>(valueData)&15);
#endif
}

// Multi-row verification uses indexed KV directly. FP16 score and probability
// boundaries are retained; split PV shares the established decode reduction.
static bool Qwen4SparseBatchDirect(const fastllm::Data &query,const fastllm::Data &key,
        const fastllm::Data &value,const fastllm::Data &indices,fastllm::Data &output,
        int groups,float scale,const int32_t *decodeMeta,bool cublasQK) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if(!Qwen4SparseBatchSupported(query,key,value,indices,groups,decodeMeta))return false;
    const int rows=query.dims[1],heads=query.dims[0],dim=query.dims[2],width=indices.dims[1];
    const uint64_t headTiles=uint64_t(key.dims[0])*((groups+15)/16);
    const auto address=Qwen4GetCacheAddress(key,value);
    const auto *keyData=static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData=static_cast<const half *>(Qwen4CachePayload(value));
    const int splits=(width+127)/128,tileRows=std::min(rows,65535/splits),device=FastllmCudaGetDevice();
    Data scores(FLOAT16,{tileRows,heads,width}),partials(FLOAT32,{tileRows,splits,heads,dim});
    for(Data *v:{&scores,&partials}) {v->dataDevice=CUDA;v->dataDeviceIds={device};v->Allocate(false);}
    Data packedQuery(FLOAT16),compactKey(FLOAT16),mask(FLOAT16);
    if(cublasQK) {
        packedQuery.Resize({tileRows,heads,dim});compactKey.Resize({tileRows,key.dims[0],width,dim});mask.Resize({tileRows,1,width});
        for(Data *v:{&packedQuery,&compactKey,&mask}){v->dataDevice=CUDA;v->dataDeviceIds={device};v->Allocate(false);}
    }
    output.dataType=FLOAT16;output.UpdateUnitSize();output.Resize(query.dims);
    output.ToDevice(CUDA,std::vector<int>{device},false);output.Allocate(false);
    if(auto *cache=Qwen4GetKvMem(key))cache->Prepare(indices,0,rows,key.dims[1],decodeMeta,rows);
    const float roundedScale=__half2float(__float2half_rn(scale));
    for(int first=0;first<rows;first+=tileRows) {
        const int count=std::min(tileRows,rows-first);scores.Resize({count,heads,width});
        if(cublasQK) {
            // Preserve cuBLAS QK rounding for sharper real-model logits, but
            // gather only K. PV reads V directly from the indexed cache.
            Qwen4PackSparseQueryKernel<<<std::min<uint64_t>(1024,(uint64_t(count)*heads*dim+255)/256),256,0,cudaStreamPerThread>>>(
                (const half*)query.cudaData,(half*)packedQuery.cudaData,heads,rows,dim,first,count);
            Qwen4GatherSparseBatchKVHalf8Kernel<false><<<std::min<uint64_t>(1024,(uint64_t(count)*key.dims[0]*width*(dim/8)+255)/256),256,0,cudaStreamPerThread>>>(
                keyData,valueData,(const int32_t*)indices.cudaData,(half*)compactKey.cudaData,nullptr,(half*)mask.cudaData,
                key.dims[0],key.dims[1],key.strides[0],value.strides[0],dim,width,first,count,decodeMeta,rows,address);
            const half alpha=__float2half_rn(scale),beta=__float2half_rn(0);
            if(cublasHgemmStridedBatched(getFastllmCublasHandle(),CUBLAS_OP_T,CUBLAS_OP_N,width,groups,dim,&alpha,
                    (half*)compactKey.cudaData,dim,uint64_t(width)*dim,(half*)packedQuery.cudaData,dim,uint64_t(groups)*dim,
                    &beta,(half*)scores.cudaData,width,uint64_t(width)*groups,count*key.dims[0])!=CUBLAS_STATUS_SUCCESS)return false;
            mask.Resize({count,1,width});
            FastllmCudaAttentionMask(scores,mask,-10000.0f);
        } else {
        Qwen4SparseQK<false><<<dim3((width+63)/64,count,headTiles),128,
            (16+64)*(dim+8)*sizeof(half)+1024*sizeof(float),cudaStreamPerThread>>>(
            (const half*)query.cudaData,keyData,(const int32_t*)indices.cudaData,(half*)scores.cudaData,
            rows,heads,groups,key.dims[1],dim,width,first,key.strides[0],roundedScale,address,decodeMeta);
        }
        FastllmCudaSoftmax(scores,scores,-1);
        Qwen4SparsePV<false,float,false,true><<<dim3((dim+63)/64,count*splits,headTiles),128,0,cudaStreamPerThread>>>(
            (const half*)scores.cudaData,valueData,(const int32_t*)indices.cudaData,(float*)partials.cudaData,
            rows,heads,groups,key.dims[1],dim,width,first,value.strides[0],address,decodeMeta);
        const int blocks=std::min<uint64_t>(65535,(uint64_t(count)*heads*dim+255)/256);
        Qwen4SparseBatchReduce<<<blocks,256,0,cudaStreamPerThread>>>(
            (const float*)partials.cudaData,(half*)output.cudaData,heads*dim,splits,rows,count,first,dim);
    }
    AssertInFastLLM(cudaGetLastError()==cudaSuccess,"Qwen4 sparse batch graph launch failed.");
    DeviceSync();return true;
#endif
}

namespace {
const fastllm::kernels::Family sparseBatchFamily{8,"attention.indexed.fp16",__DATE__ " " __TIME__,{
    {"cuda.attention.indexed.gather",json11::Json::object{{"backend","cuda"},{"operation","masked gather + cuBLAS QK/PV"},{"rows","arbitrary"}}},
    {"cuda.attention.indexed.split_pv",json11::Json::object{{"backend","cuda"},{"sm_min",75},{"operation","direct indexed QK + softmax + split PV"},{"rows","arbitrary, physical launch chunking"},{"numeric","FP16 scores/probabilities; FP32 PV reduction"}}},
    {"cuda.attention.indexed.cublas_qk",json11::Json::object{{"backend","cuda"},{"sm_min",75},{"operation","gather K + cuBLAS QK + direct indexed split PV"},{"rows","arbitrary, physical launch chunking"},{"numeric","reference QK rounding; FP32 PV reduction"}}}
}};
const bool sparseBatchRegistered=[] {fastllm::kernels::Register(&sparseBatchFamily);return true;}();
struct SparseBatchCase {const fastllm::Data *q,*k,*v,*ids;fastllm::Data *out;int groups;float scale;const int32_t *meta;};
std::string SparseBatchUnsupported(void *,int){return "";}
bool RunSparseBatch(void *opaque,int impl) {
    auto &c=*static_cast<SparseBatchCase *>(opaque);
    if(impl)return Qwen4SparseBatchDirect(*c.q,*c.k,*c.v,*c.ids,*c.out,c.groups,c.scale,c.meta,impl==2);
    using namespace fastllm;
    const int rows=c.q->dims[1],heads=c.q->dims[0],kh=c.k->dims[0],dim=c.q->dims[2],width=c.ids->dims[1];
    Data q(FLOAT16,{rows*heads,1,dim}),k(FLOAT16,{rows*kh,width,dim}),v(FLOAT16,k.dims),
        mask(FLOAT16,{rows,1,width}),out(FLOAT16,q.dims);
    for(Data *x:{&q,&k,&v,&mask,&out}){x->dataDevice=CUDA;x->dataDeviceIds=c.q->dataDeviceIds;x->Allocate(false);}
    return FastllmCudaQwen4PrepareSparseBatchGraph(*c.q,*c.k,*c.v,*c.ids,c.meta,rows,q,k,v,mask,0,rows) &&
        FastllmCudaHalfAttention(q,k,v,mask,out,c.groups,c.scale,1) &&
        FastllmCudaQwen4UnpackSparseBatch(out,*c.out,0,rows);
}
}
bool FastllmCudaQwen4SparseBatchGraph(const fastllm::Data &query,const fastllm::Data &key,
        const fastllm::Data &value,const fastllm::Data &indices,fastllm::Data &output,
        int groups,float scale,const int32_t *decodeMeta) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if (!kernels::Enabled()) {
        return Qwen4SparseBatchDirect(query, key, value, indices, output, groups, scale, decodeMeta, false);
    }
    if(!Qwen4SparseBatchSupported(query,key,value,indices,groups,decodeMeta))return false;
    output.dataType=FLOAT16;output.UpdateUnitSize();output.Resize(query.dims);
    output.ToDevice(CUDA,query.dataDeviceIds,false);output.Allocate(false);
    SparseBatchCase operation{&query,&key,&value,&indices,&output,groups,scale,decodeMeta};
    uint32_t scaleBits;std::memcpy(&scaleBits,&scale,sizeof(scale));
    kernels::Signature sig{{8,FastllmCudaRuntimeArch(),FastllmCudaGetDevice(),query.dims[1],
        query.dims[2],indices.dims[1],groups,key.dims[0],(int64_t)key.strides[0],(int64_t)scaleBits,
        Qwen4GetKvMem(key)?1:key.isPagedKVCache?2:0,key.dataType==FP8_E4M3}};
    kernels::CudaOutputsCase c{{&operation,RunSparseBatch,SparseBatchUnsupported,nullptr,0,false},
        {{output.cudaData,output.Count(0),FLOAT16}}};
    const int selected = kernels::SelectCudaOutputs(sparseBatchFamily, sig, c, -1);
    return selected >= 0 && RunSparseBatch(&operation, selected);
#endif
}

bool FastllmCudaQwen4QSAAppendGraph(const fastllm::Data &key, const fastllm::Data &position,
        const int32_t *meta, int token, int ratio, fastllm::Data &tail, fastllm::Data &positions) {
    return FastllmCudaQwen4QSAAppendRaggedGraph(key, position, meta, token, ratio, tail, positions, nullptr);
}
bool FastllmCudaQwen4QSACommitGraph(const fastllm::Data &key, const int32_t *meta,
        int token, int ratio, fastllm::Data &blocks) {
    return FastllmCudaQwen4QSACommitRaggedGraph(key, meta, token, ratio, blocks, nullptr);
}
bool FastllmCudaQwen4QSAAppendCompress4Graph(const fastllm::Data &keys, const fastllm::Data &positions,
        const fastllm::Data &norm, float theta, const int32_t *meta, fastllm::Data &tail,
        fastllm::Data &tailPositions, fastllm::Data &blocks, float eps) {
    return FastllmCudaQwen4QSAAppendCompress4RaggedGraph(keys, positions, norm, theta, meta,
        tail, tailPositions, blocks, eps, nullptr);
}

namespace {
__global__ void Qwen4LastValidRowKernel(const uint8_t *input, uint8_t *output,
        const int32_t *validRows, size_t rowBytes) {
    const size_t offset = size_t(*validRows - 1) * rowBytes;
    for (size_t i = size_t(blockIdx.x) * blockDim.x + threadIdx.x; i < rowBytes;
         i += size_t(blockDim.x) * gridDim.x) output[i] = input[offset + i];
}
}
bool FastllmCudaQwen4LastValidRow(const fastllm::Data &input,
        const int32_t *validRows, fastllm::Data &output) {
    if (!validRows || input.dataDevice != fastllm::CUDA || !input.cudaData ||
        input.dims.size() != 3 || input.strides.size() != 3 || input.dims[0] != 1 ||
        input.dims[1] <= 0 || input.dims[2] <= 0 ||
        !Qwen4CudaActivationType(input.dataType) ||
        input.strides[1] != (uint64_t)input.dims[2]) return false;
    output.dataType = input.dataType; output.UpdateUnitSize();
    output.Resize({1, 1, input.dims[2]});
    output.ToDevice(fastllm::CUDA, input.dataDeviceIds, false); output.Allocate(false);
    const size_t bytes = size_t(input.dims[2]) * input.unitSize;
    Qwen4LastValidRowKernel<<<std::min<size_t>(1024, (bytes + 255) / 256), 256, 0, cudaStreamPerThread>>>(
        (const uint8_t*)input.cudaData, (uint8_t*)output.cudaData, validRows, bytes);
    return cudaGetLastError() == cudaSuccess;
}

#include "strata-hyper-read.cuh"
#include "qwen4-hyper-read.cuh"

#include "qwen4-qsa-batch.cuh"


#if !defined(USE_ROCM)
namespace {
struct FastllmQwen4PinnedPleContext {
    int device = -1;
    int shardCount = 0;
    int rowsPerShard = 0;
    int ngramHeads = 0;
    int headsPerNgram = 0;
    int ngramHeadDim = 0;
    int eosToken = 0;
    bool shardsAligned16 = true;
    bool isQ8_0 = false;
    std::vector<std::pair<int, void *>> peerAllocations;
    std::vector<void *> registeredHostPtrs;
    uint8_t **dShardPtrs = nullptr;
    uint64_t *dMultipliers = nullptr;
    int64_t *dHeadVocabSizes = nullptr;
    int64_t *dHeadOffsets = nullptr;
    float *dFp8Lut = nullptr;
};

__global__ __launch_bounds__(128)
void Qwen4GatherPinnedPleKernel(
        const int32_t * __restrict__ tokenIds,
        const int32_t * __restrict__ history,
        uint8_t *const * __restrict__ shardPtrs,
        const uint64_t * __restrict__ multipliers,
        const int64_t * __restrict__ headVocabSizes,
        const int64_t * __restrict__ headOffsets,
        const float * __restrict__ fp8Lut,
        float * __restrict__ output,
        int rows, int rowsPerShard, int shardCount,
        int ngramHeads, int headsPerNgram, int headDim, int eosToken) {
    const int head = blockIdx.x;
    const int row = blockIdx.y;
    const int tid = threadIdx.x;
    if (head >= ngramHeads || row >= rows) return;

    const int tok = tokenIds[row];
    const int p1 = (row >= 1) ? tokenIds[row - 1] : history[0];
    const int p2 = (row >= 1 && tokenIds[row - 1] == eosToken)
        ? eosToken
        : ((row >= 2) ? tokenIds[row - 2] : ((row == 1) ? history[0] : history[1]));
    const int shifted[3] = {tok, p1, p2};
    const int ngram = head / headsPerNgram + 2;
    uint64_t mixedBits = static_cast<uint64_t>(static_cast<int64_t>(shifted[0])) * multipliers[0];
    for (int pos = 1; pos < ngram; ++pos) {
        mixedBits ^= static_cast<uint64_t>(static_cast<int64_t>(shifted[pos])) * multipliers[pos];
    }
    const int64_t mixedSigned = static_cast<int64_t>(mixedBits);
    const int64_t vocab = headVocabSizes[head];
    int64_t rem = mixedSigned % vocab;
    if (rem < 0) rem += vocab;
    const int64_t hashRow = headOffsets[head] + rem;

    const int shardIdx = static_cast<int>(hashRow / rowsPerShard);
    const int localRow = static_cast<int>(hashRow % rowsPerShard);
    if (shardIdx < 0 || shardIdx >= shardCount || localRow < 0 || localRow >= rowsPerShard) return;

    float * __restrict__ dstRow = output + (static_cast<size_t>(row) * ngramHeads + head) * headDim;
    if (fp8Lut == nullptr) {
        const size_t rowBytes = (static_cast<size_t>(headDim) >> 5) * 34u;
        const uint8_t * __restrict__ srcRow = shardPtrs[shardIdx] + static_cast<size_t>(localRow) * rowBytes;
        if (headDim <= 256 && (reinterpret_cast<uintptr_t>(srcRow) & 1u) == 0u) {
            __shared__ uint16_t sRow[136]; // up to 272 bytes (headDim <= 256 -> 8 * 34 = 272B)
            const int nHalf = static_cast<int>(rowBytes >> 1);
            const uint16_t * __restrict__ src16 = reinterpret_cast<const uint16_t *>(srcRow);
            for (int i = tid; i < nHalf; i += blockDim.x) {
                sRow[i] = src16[i];
            }
            __syncthreads();
            const uint8_t *sBytes = reinterpret_cast<const uint8_t *>(sRow);
            for (int c = tid; c < headDim; c += blockDim.x) {
                const int blk = c >> 5;
                const int lane = c & 31;
                const uint16_t raw = sRow[blk * 17];
                const float scale = __half2float(__ushort_as_half(raw));
                const int8_t q = static_cast<int8_t>(sBytes[blk * 34 + 2 + lane]);
                dstRow[c] = scale * static_cast<float>(q);
            }
        } else {
            for (int c = tid; c < headDim; c += blockDim.x) {
                const int blk = c >> 5;
                const int lane = c & 31;
                const uint8_t *blkPtr = srcRow + static_cast<size_t>(blk) * 34u;
                float scale = 0.0f;
                if (lane == 0) {
                    const uint16_t raw = static_cast<uint16_t>(blkPtr[0]) | (static_cast<uint16_t>(blkPtr[1]) << 8);
                    scale = __half2float(__ushort_as_half(raw));
                }
                scale = __shfl_sync(0xffffffffu, scale, 0);
                const int8_t q = static_cast<int8_t>(blkPtr[2 + lane]);
                dstRow[c] = scale * static_cast<float>(q);
            }
        }
        return;
    }
    const uint8_t * __restrict__ srcRow = shardPtrs[shardIdx] + static_cast<size_t>(localRow) * headDim;
    if (headDim == 256 && blockDim.x == 128 &&
        ((reinterpret_cast<uintptr_t>(srcRow) & 1u) == 0u) &&
        ((reinterpret_cast<uintptr_t>(dstRow) & 7u) == 0u)) {
        const uint16_t pair = reinterpret_cast<const uint16_t *>(srcRow)[tid];
        reinterpret_cast<float2 *>(dstRow)[tid] = make_float2(fp8Lut[pair & 0xffu], fp8Lut[pair >> 8]);
    } else {
        for (int c = tid; c < headDim; c += blockDim.x) {
            dstRow[c] = fp8Lut[srcRow[c]];
        }
    }
}

// High-throughput coalesced PCIe pinned PLE gather for headDim==256, ngramHeads==8:
// 1 CTA (128 threads) handles all 8 heads of 1 token (8 subwarps x 16 lanes).
// Each 16-lane subwarp issues a single coalesced 256-byte (16 x uint4) PCIe read
// and decodes via __shared__ sLut[256] into 4 coalesced float4 HBM stores.
__global__ __launch_bounds__(128)
void Qwen4GatherPinnedPle256Kernel(
        const int32_t * __restrict__ tokenIds,
        const int32_t * __restrict__ history,
        uint8_t *const * __restrict__ shardPtrs,
        const uint64_t * __restrict__ multipliers,
        const int64_t * __restrict__ headVocabSizes,
        const int64_t * __restrict__ headOffsets,
        const float * __restrict__ fp8Lut,
        float * __restrict__ output,
        int rows, int rowsPerShard, int shardCount,
        int headsPerNgram, int eosToken) {
    __shared__ float sLut[256];
    const int tid = threadIdx.x;
    sLut[tid] = fp8Lut[tid];
    sLut[tid + 128] = fp8Lut[tid + 128];
    __syncthreads();

    const int row = blockIdx.x;
    if (row >= rows) return;
    const int head = tid >> 4;     // 0..7
    const int lane16 = tid & 15;   // 0..15 (16 bytes each = 256 bytes/head)
    const unsigned submask = 0xffffu << ((tid & 31) & ~15);
    const int leader = (tid & 31) & ~15;

    uintptr_t srcPtrInt = 0;
    if (lane16 == 0) {
        const int tok = tokenIds[row];
        const int p1 = (row >= 1) ? tokenIds[row - 1] : history[0];
        const int p2 = (row >= 1 && tokenIds[row - 1] == eosToken)
            ? eosToken
            : ((row >= 2) ? tokenIds[row - 2] : ((row == 1) ? history[0] : history[1]));
        const int shifted[3] = {tok, p1, p2};
        const int ngram = head / headsPerNgram + 2;
        uint64_t mixedBits = static_cast<uint64_t>(static_cast<int64_t>(shifted[0])) * multipliers[0];
        for (int pos = 1; pos < ngram; ++pos) {
            mixedBits ^= static_cast<uint64_t>(static_cast<int64_t>(shifted[pos])) * multipliers[pos];
        }
        const int64_t mixedSigned = static_cast<int64_t>(mixedBits);
        const int64_t vocab = headVocabSizes[head];
        int64_t rem = mixedSigned % vocab;
        if (rem < 0) rem += vocab;
        const int64_t hashRow = headOffsets[head] + rem;
        const int shardIdx = static_cast<int>(hashRow / rowsPerShard);
        const int localRow = static_cast<int>(hashRow % rowsPerShard);
        if (shardIdx >= 0 && shardIdx < shardCount && localRow >= 0 && localRow < rowsPerShard) {
            srcPtrInt = reinterpret_cast<uintptr_t>(shardPtrs[shardIdx] + static_cast<size_t>(localRow) * 256);
        }
    }
    const unsigned lo = __shfl_sync(submask, static_cast<unsigned>(srcPtrInt & 0xffffffffull), leader);
    const unsigned hi = __shfl_sync(submask, static_cast<unsigned>(srcPtrInt >> 32), leader);
    const uintptr_t ptr = (static_cast<uintptr_t>(hi) << 32) | static_cast<uintptr_t>(lo);
    if (!ptr) return;

    const uint4 packed = reinterpret_cast<const uint4 *>(ptr)[lane16];
    float4 *dst4 = reinterpret_cast<float4 *>(output + (static_cast<size_t>(row) * 8 + head) * 256) + lane16 * 4;
    auto decode4 = [&](unsigned w) -> float4 {
        return make_float4(sLut[w & 0xffu], sLut[(w >> 8) & 0xffu], sLut[(w >> 16) & 0xffu], sLut[w >> 24]);
    };
    dst4[0] = decode4(packed.x);
    dst4[1] = decode4(packed.y);
    dst4[2] = decode4(packed.z);
    dst4[3] = decode4(packed.w);
}

// High-throughput coalesced PCIe pinned PLE gather for headDim==128, ngramHeads==16:
// 1 CTA (128 threads) handles all 16 heads of 1 token (16 subwarps x 8 lanes).
// Each 8-lane subwarp issues a single coalesced 128-byte (8 x uint4) PCIe cacheline read
// and decodes via __shared__ sLut[256] into 4 float4 HBM stores.
__global__ __launch_bounds__(128)
void Qwen4GatherPinnedPle128Kernel(
        const int32_t * __restrict__ tokenIds,
        const int32_t * __restrict__ history,
        uint8_t *const * __restrict__ shardPtrs,
        const uint64_t * __restrict__ multipliers,
        const int64_t * __restrict__ headVocabSizes,
        const int64_t * __restrict__ headOffsets,
        const float * __restrict__ fp8Lut,
        float * __restrict__ output,
        int rows, int rowsPerShard, int shardCount,
        int headsPerNgram, int eosToken) {
    __shared__ float sLut[256];
    __shared__ int sTok[3];
    const int tid = threadIdx.x;
    const int row = blockIdx.x;
    sLut[tid] = fp8Lut[tid];
    sLut[tid + 128] = fp8Lut[tid + 128];
    if (tid == 0 && row < rows) {
        const int tok = tokenIds[row];
        const int p1 = (row >= 1) ? tokenIds[row - 1] : history[0];
        const int p2 = (row >= 1 && tokenIds[row - 1] == eosToken)
            ? eosToken
            : ((row >= 2) ? tokenIds[row - 2] : ((row == 1) ? history[0] : history[1]));
        sTok[0] = tok;
        sTok[1] = p1;
        sTok[2] = p2;
    }
    __syncthreads();
    if (row >= rows) return;

    const int head = tid >> 3;     // 0..15
    const int lane8 = tid & 7;     // 0..7 (16 bytes each = 128 bytes/head = 1 PCIe cacheline)
    const int leader = (tid & 31) & ~7;
    const unsigned submask = 0xffu << leader;

    uintptr_t srcPtrInt = 0;
    if (lane8 == 0) {
        const int ngram = head / headsPerNgram + 2;
        uint64_t mixedBits = static_cast<uint64_t>(static_cast<int64_t>(sTok[0])) * multipliers[0];
        for (int pos = 1; pos < ngram; ++pos) {
            mixedBits ^= static_cast<uint64_t>(static_cast<int64_t>(sTok[pos])) * multipliers[pos];
        }
        const int64_t mixedSigned = static_cast<int64_t>(mixedBits);
        const int64_t vocab = headVocabSizes[head];
        int64_t rem = mixedSigned % vocab;
        if (rem < 0) rem += vocab;
        const int64_t hashRow = headOffsets[head] + rem;
        const int shardIdx = static_cast<int>(hashRow / rowsPerShard);
        const int localRow = static_cast<int>(hashRow % rowsPerShard);
        if (shardIdx >= 0 && shardIdx < shardCount && localRow >= 0 && localRow < rowsPerShard) {
            srcPtrInt = reinterpret_cast<uintptr_t>(shardPtrs[shardIdx] + static_cast<size_t>(localRow) * 128);
        }
    }
    const unsigned lo = __shfl_sync(submask, static_cast<unsigned>(srcPtrInt & 0xffffffffull), leader);
    const unsigned hi = __shfl_sync(submask, static_cast<unsigned>(srcPtrInt >> 32), leader);
    const uintptr_t ptr = (static_cast<uintptr_t>(hi) << 32) | static_cast<uintptr_t>(lo);
    if (!ptr) return;

    const uint4 packed = reinterpret_cast<const uint4 *>(ptr)[lane8];
    float4 *dst4 = reinterpret_cast<float4 *>(output + (static_cast<size_t>(row) * 16 + head) * 128) + lane8 * 4;
    auto decode4 = [&](unsigned w) -> float4 {
        return make_float4(sLut[w & 0xffu], sLut[(w >> 8) & 0xffu], sLut[(w >> 16) & 0xffu], sLut[w >> 24]);
    };
    dst4[0] = decode4(packed.x);
    dst4[1] = decode4(packed.y);
    dst4[2] = decode4(packed.z);
    dst4[3] = decode4(packed.w);
}

static std::mutex g_fastllmPinnedPleRegMutex;
} // namespace

void FastllmCudaQwen4DestroyPinnedPle(void *opaque) {
    auto *ctx = static_cast<FastllmQwen4PinnedPleContext *>(opaque);
    if (!ctx) return;
    int prevDev = -1;
    cudaGetDevice(&prevDev);
    if (ctx->device >= 0) cudaSetDevice(ctx->device);
    if (ctx->dShardPtrs) cudaFree(ctx->dShardPtrs);
    if (ctx->dMultipliers) cudaFree(ctx->dMultipliers);
    if (ctx->dHeadVocabSizes) cudaFree(ctx->dHeadVocabSizes);
    if (ctx->dHeadOffsets) cudaFree(ctx->dHeadOffsets);
    if (ctx->dFp8Lut) cudaFree(ctx->dFp8Lut);
    if (!ctx->peerAllocations.empty()) {
        for (const auto &item : ctx->peerAllocations) {
            if (item.second) {
                cudaSetDevice(item.first);
                cudaFree(item.second);
            }
        }
        if (ctx->device >= 0) cudaSetDevice(ctx->device);
    }
    {
        std::lock_guard<std::mutex> regLock(g_fastllmPinnedPleRegMutex);
        for (void *p : ctx->registeredHostPtrs) {
            cudaHostUnregister(p);
        }
    }
    if (prevDev >= 0) cudaSetDevice(prevDev);
    delete ctx;
}

namespace {
struct SharedPeerPlePlacement {
    const void *key0 = nullptr;
    int shardCount = 0;
    int primaryPeer = -1;
    int preloadedCount = 0;
    size_t preloadedBytes = 0;
    bool ready = false;
    bool failed = false;
    bool shardsAligned16 = true;
    std::vector<uint8_t *> devPtrs;       // device ptrs (peer VRAM or host UVA)
    std::vector<int> shardOwnerDev;       // >=0 if on GPU VRAM, -1 if host pinned
    std::vector<std::pair<int, void *>> gpuAllocations;
    std::vector<void *> registeredHostPtrs;
};
static std::mutex g_sharedPeerPleMutex;
static SharedPeerPlePlacement g_sharedPeerPle;
}

bool FastllmCudaQwen4PreloadPeerPleShard(int peerDev, int shardCount, int shardIdx,
                                         const void *stagingBuf, size_t bytes, size_t reserveBytes) {
    if (peerDev < 0 || shardCount <= 0 || shardIdx < 0 || shardIdx >= shardCount || !stagingBuf || bytes == 0) {
        return false;
    }
    int devCount = 0;
    if (cudaGetDeviceCount(&devCount) != cudaSuccess || peerDev >= devCount) return false;
    int prevDev = -1;
    cudaGetDevice(&prevDev);
    std::lock_guard<std::mutex> lock(g_sharedPeerPleMutex);
    if (g_sharedPeerPle.shardCount != shardCount) {
        g_sharedPeerPle = SharedPeerPlePlacement{};
        g_sharedPeerPle.shardCount = shardCount;
        g_sharedPeerPle.primaryPeer = peerDev;
        g_sharedPeerPle.devPtrs.assign(shardCount, nullptr);
        g_sharedPeerPle.shardOwnerDev.assign(shardCount, -1);
    }
    bool ok = false;
    size_t freeB = 0, totalB = 0;
    if (cudaSetDevice(peerDev) == cudaSuccess && cudaMemGetInfo(&freeB, &totalB) == cudaSuccess &&
        freeB > reserveBytes + bytes) {
        void *p = nullptr;
        if (cudaMalloc(&p, bytes) == cudaSuccess && p) {
            if (cudaMemcpy(p, stagingBuf, bytes, cudaMemcpyHostToDevice) == cudaSuccess) {
                g_sharedPeerPle.gpuAllocations.push_back({peerDev, p});
                g_sharedPeerPle.devPtrs[shardIdx] = static_cast<uint8_t *>(p);
                g_sharedPeerPle.shardOwnerDev[shardIdx] = peerDev;
                if ((reinterpret_cast<uintptr_t>(p) & 15u) != 0u) g_sharedPeerPle.shardsAligned16 = false;
                g_sharedPeerPle.preloadedCount++;
                g_sharedPeerPle.preloadedBytes += bytes;
                ok = true;
            } else {
                cudaGetLastError();
                cudaFree(p);
            }
        } else {
            cudaGetLastError();
        }
    } else {
        cudaGetLastError();
    }
    if (prevDev >= 0) cudaSetDevice(prevDev);
    return ok;
}

bool FastllmCudaQwen4IsPeerPleShardPreloaded(int shardIdx) {
    std::lock_guard<std::mutex> lock(g_sharedPeerPleMutex);
    return shardIdx >= 0 && shardIdx < g_sharedPeerPle.shardCount &&
           g_sharedPeerPle.devPtrs[shardIdx] != nullptr &&
           g_sharedPeerPle.shardOwnerDev[shardIdx] >= 0;
}

void *FastllmCudaQwen4AllocSharedPeerBuffer(int peerDev, const int *tpDevs, int tpCount,
                                            const void *cpuPtr, size_t bytes, size_t reserveBytes) {
    if (peerDev < 0 || !tpDevs || tpCount <= 0 || !cpuPtr || bytes == 0) return nullptr;
    int devCount = 0;
    if (cudaGetDeviceCount(&devCount) != cudaSuccess || peerDev >= devCount) return nullptr;
    int prevDev = -1;
    cudaGetDevice(&prevDev);
    for (int i = 0; i < tpCount; ++i) {
        int d = tpDevs[i];
        if (d == peerDev) continue;
        int canPeer = 0;
        if (cudaDeviceCanAccessPeer(&canPeer, d, peerDev) != cudaSuccess || !canPeer) {
            cudaGetLastError();
            if (prevDev >= 0) cudaSetDevice(prevDev);
            return nullptr;
        }
        cudaSetDevice(d);
        cudaError_t prc = cudaDeviceEnablePeerAccess(peerDev, 0);
        if (prc == cudaErrorPeerAccessAlreadyEnabled) cudaGetLastError();
        else if (prc != cudaSuccess) {
            cudaGetLastError();
            if (prevDev >= 0) cudaSetDevice(prevDev);
            return nullptr;
        }
    }
    void *dPtr = nullptr;
    size_t freeB = 0, totalB = 0;
    if (cudaSetDevice(peerDev) == cudaSuccess && cudaMemGetInfo(&freeB, &totalB) == cudaSuccess &&
        freeB > reserveBytes + bytes) {
        if (cudaMalloc(&dPtr, bytes) == cudaSuccess && dPtr) {
            if (cudaMemcpy(dPtr, cpuPtr, bytes, cudaMemcpyHostToDevice) != cudaSuccess) {
                cudaGetLastError();
                cudaFree(dPtr);
                dPtr = nullptr;
            }
        } else {
            cudaGetLastError();
            dPtr = nullptr;
        }
    } else {
        cudaGetLastError();
    }
    if (prevDev >= 0) cudaSetDevice(prevDev);
    return dPtr;
}

void *FastllmCudaQwen4CreatePinnedPle(
        int device,
        const void *const *hostShards, const size_t *shardBytes, int shardCount,
        int rowsPerShard, int ngramHeads, int headsPerNgram, int ngramHeadDim, int eosToken,
        const uint64_t *multipliers, int multCount,
        const int64_t *headVocabSizes, const int64_t *headOffsets,
        const float *fp8Lut256) {
    const bool isQ8_0 = (fp8Lut256 == nullptr);
    if (!hostShards || !shardBytes || shardCount <= 0 || rowsPerShard <= 0 ||
        ngramHeads <= 0 || headsPerNgram <= 0 || ngramHeadDim <= 0 ||
        !multipliers || multCount < 3 || !headVocabSizes || !headOffsets ||
        (isQ8_0 && (ngramHeadDim % 32) != 0)) {
        return nullptr;
    }
    int prevDev = -1;
    cudaGetDevice(&prevDev);
    if (cudaSetDevice(device) != cudaSuccess) return nullptr;
    cudaDeviceProp prop{};
    if (cudaGetDeviceProperties(&prop, device) != cudaSuccess || !prop.canMapHostMemory) {
        if (prevDev >= 0) cudaSetDevice(prevDev);
        return nullptr;
    }
    auto *ctx = new FastllmQwen4PinnedPleContext();
    ctx->device = device;
    ctx->shardCount = shardCount;
    ctx->rowsPerShard = rowsPerShard;
    ctx->ngramHeads = ngramHeads;
    ctx->headsPerNgram = headsPerNgram;
    ctx->ngramHeadDim = ngramHeadDim;
    ctx->eosToken = eosToken;
    ctx->isQ8_0 = isQ8_0;

    std::vector<uint8_t *> devPtrs(shardCount, nullptr);
    bool ok = true;

    auto enablePeer = [&](int targetDev) -> bool {
        if (targetDev == device) return true;
        int devCount = 0, canPeer = 0;
        if (targetDev < 0 || cudaGetDeviceCount(&devCount) != cudaSuccess || targetDev >= devCount) return false;
        if (cudaDeviceCanAccessPeer(&canPeer, device, targetDev) != cudaSuccess || !canPeer) return false;
        cudaSetDevice(device);
        cudaError_t prc = cudaDeviceEnablePeerAccess(targetDev, 0);
        if (prc == cudaSuccess || prc == cudaErrorPeerAccessAlreadyEnabled) {
            if (prc == cudaErrorPeerAccessAlreadyEnabled) cudaGetLastError();
            return true;
        }
        cudaGetLastError();
        return false;
    };

    int requestedPeer = -1;
    if (const char *peerEnv = std::getenv("FASTLLM_QWEN4_NGRAM_PEER_DEVICE")) {
        if (peerEnv[0] != '\0') {
            requestedPeer = std::atoi(peerEnv);
        }
    }

    if (requestedPeer >= 0) {
        std::lock_guard<std::mutex> sharedLock(g_sharedPeerPleMutex);
        const bool isPreloadedInit = (g_sharedPeerPle.shardCount == shardCount &&
                                      !g_sharedPeerPle.ready && !g_sharedPeerPle.failed &&
                                      g_sharedPeerPle.preloadedCount > 0);
        const bool alreadyInitialized = g_sharedPeerPle.ready && g_sharedPeerPle.shardCount == shardCount &&
                                        (g_sharedPeerPle.preloadedCount > 0 || g_sharedPeerPle.key0 == hostShards[0]);
        if (!alreadyInitialized && !g_sharedPeerPle.failed) {
            // Initialize shared placement ONCE across all TP ranks.
            SharedPeerPlePlacement next;
            int nextShard = 0;
            int peerShardsLoaded = 0;
            size_t peerBytesLoaded = 0;
            if (isPreloadedInit) {
                next = std::move(g_sharedPeerPle);
                next.key0 = hostShards[0];
                nextShard = next.preloadedCount;
                peerShardsLoaded = next.preloadedCount;
                peerBytesLoaded = next.preloadedBytes;
            } else {
                next.key0 = hostShards[0];
                next.shardCount = shardCount;
                next.devPtrs.assign(shardCount, nullptr);
                next.shardOwnerDev.assign(shardCount, -1);
            }

            int devCount = 0;
            cudaGetDeviceCount(&devCount);
            if (requestedPeer < devCount) {
                next.primaryPeer = requestedPeer;
            }
            size_t hostBytesPinned = 0;
            int tpSpillShards = 0;
            size_t tpSpillBytes = 0;
            std::vector<int> offloadedIndices;

            auto allocSharedOnDev = [&](int targetDev, int shardIdx) -> bool {
                if (!hostShards[shardIdx]) return false;
                if (cudaSetDevice(targetDev) != cudaSuccess) return false;
                void *p = nullptr;
                if (cudaMalloc(&p, shardBytes[shardIdx]) != cudaSuccess || !p) {
                    cudaGetLastError();
                    return false;
                }
                if (cudaMemcpy(p, hostShards[shardIdx], shardBytes[shardIdx], cudaMemcpyHostToDevice) != cudaSuccess) {
                    cudaGetLastError();
                    cudaFree(p);
                    return false;
                }
                next.gpuAllocations.push_back({targetDev, p});
                next.devPtrs[shardIdx] = static_cast<uint8_t *>(p);
                next.shardOwnerDev[shardIdx] = targetDev;
                if ((reinterpret_cast<uintptr_t>(p) & 15u) != 0u) next.shardsAligned16 = false;
                offloadedIndices.push_back(shardIdx);
                return true;
            };

            if (!isPreloadedInit && next.primaryPeer >= 0) {
                size_t reserveMb = 2400;
                if (const char *resEnv = std::getenv("FASTLLM_QWEN4_NGRAM_PEER_RESERVE_MB")) {
                    if (resEnv[0] != '\0') reserveMb = static_cast<size_t>(std::max(256, std::atoi(resEnv)));
                }
                const size_t reserveBytes = reserveMb * 1024ull * 1024ull;
                size_t freeB = 0, totalB = 0;
                if (cudaSetDevice(next.primaryPeer) == cudaSuccess && cudaMemGetInfo(&freeB, &totalB) == cudaSuccess) {
                    while (nextShard < shardCount && freeB > reserveBytes + shardBytes[nextShard]) {
                        if (!allocSharedOnDev(next.primaryPeer, nextShard)) break;
                        freeB -= shardBytes[nextShard];
                        peerBytesLoaded += shardBytes[nextShard];
                        peerShardsLoaded++;
                        nextShard++;
                    }
                }
                cudaSetDevice(device);
            }

            size_t maxPinMb = 8000;
            if (const char *pinEnv = std::getenv("FASTLLM_QWEN4_NGRAM_MAX_PIN_MB")) {
                if (pinEnv[0] != '\0') maxPinMb = static_cast<size_t>(std::max(0, std::atoi(pinEnv)));
            }
            const size_t maxPinBytes = maxPinMb * 1024ull * 1024ull;
            cudaError_t firstPinErr = cudaSuccess;
            {
                std::lock_guard<std::mutex> regLock(g_fastllmPinnedPleRegMutex);
                while (nextShard < shardCount && hostBytesPinned + shardBytes[nextShard] <= maxPinBytes) {
                    void *hPtr = const_cast<void *>(hostShards[nextShard]);
                    cudaError_t rc = cudaHostRegister(hPtr, shardBytes[nextShard], cudaHostRegisterMapped | cudaHostRegisterPortable);
                    if (rc != cudaSuccess && rc != cudaErrorHostMemoryAlreadyRegistered) {
                        cudaGetLastError();
                        rc = cudaHostRegister(hPtr, shardBytes[nextShard], cudaHostRegisterMapped);
                    }
                    if (rc == cudaSuccess) {
                        next.registeredHostPtrs.push_back(hPtr);
                    } else if (rc == cudaErrorHostMemoryAlreadyRegistered) {
                        cudaGetLastError();
                    } else {
                        firstPinErr = rc;
                        cudaGetLastError();
                        break;
                    }
                    void *dPtr = nullptr;
                    if (cudaHostGetDevicePointer(&dPtr, hPtr, 0) != cudaSuccess || !dPtr) {
                        firstPinErr = cudaGetLastError();
                        break;
                    }
                    if ((reinterpret_cast<uintptr_t>(dPtr) & 15u) != 0u) next.shardsAligned16 = false;
                    next.devPtrs[nextShard] = static_cast<uint8_t *>(dPtr);
                    next.shardOwnerDev[nextShard] = -1;
                    hostBytesPinned += shardBytes[nextShard];
                    nextShard++;
                }
            }
            if (firstPinErr != cudaSuccess) {
                printf("[Qwen4-Exp PLE] Host pin stopped at shard %d (pinned %.2f GiB): %s\n",
                       nextShard, double(hostBytesPinned) / (1024.0 * 1024.0 * 1024.0),
                       cudaGetErrorString(firstPinErr));
                fflush(stdout);
            }

            if (nextShard < shardCount) {
                size_t spillReserveMb = 1200;
                if (const char *spEnv = std::getenv("FASTLLM_QWEN4_NGRAM_SPILL_RESERVE_MB")) {
                    if (spEnv[0] != '\0') spillReserveMb = static_cast<size_t>(std::max(128, std::atoi(spEnv)));
                }
                const size_t spillReserveBytes = spillReserveMb * 1024ull * 1024ull;
                std::vector<int> spillDevs;
                for (int d = 0; d < devCount; ++d) {
                    if (d == next.primaryPeer) continue;
                    spillDevs.push_back(d);
                }
                size_t rr = 0;
                while (nextShard < shardCount && !spillDevs.empty()) {
                    bool placed = false;
                    for (size_t tries = 0; tries < spillDevs.size(); ++tries) {
                        int td = spillDevs[(rr + tries) % spillDevs.size()];
                        size_t fb = 0, tb = 0;
                        if (cudaSetDevice(td) == cudaSuccess && cudaMemGetInfo(&fb, &tb) == cudaSuccess &&
                            fb > spillReserveBytes + shardBytes[nextShard]) {
                            if (allocSharedOnDev(td, nextShard)) {
                                tpSpillShards++;
                                tpSpillBytes += shardBytes[nextShard];
                                rr = (rr + tries + 1) % spillDevs.size();
                                placed = true;
                                break;
                            }
                        }
                    }
                    if (!placed) break;
                    nextShard++;
                }
                cudaSetDevice(device);
            }

            if (nextShard == shardCount) {
#ifdef __linux__
                for (int idx : offloadedIndices) {
                    const uintptr_t rawAddr = reinterpret_cast<uintptr_t>(hostShards[idx]);
                    const uintptr_t alignedAddr = (rawAddr + 4095u) & ~uintptr_t(4095u);
                    const uintptr_t endAddr = (rawAddr + shardBytes[idx]) & ~uintptr_t(4095u);
                    if (endAddr > alignedAddr) {
                        madvise(reinterpret_cast<void *>(alignedAddr), endAddr - alignedAddr, MADV_DONTNEED);
                    }
                }
#endif
                next.ready = true;
                g_sharedPeerPle = std::move(next);
                printf("[Qwen4-Exp PLE] Shared GPU-direct N-gram ready: %d shards (%.2f GiB) on cuda:%d + %d shards (%.2f GiB) pinned RAM + %d shards (%.2f GiB) on TP GPUs!\n",
                       peerShardsLoaded, double(peerBytesLoaded) / (1024.0 * 1024.0 * 1024.0), g_sharedPeerPle.primaryPeer,
                       shardCount - peerShardsLoaded - tpSpillShards, double(hostBytesPinned) / (1024.0 * 1024.0 * 1024.0),
                       tpSpillShards, double(tpSpillBytes) / (1024.0 * 1024.0 * 1024.0));
                fflush(stdout);
            } else {
                printf("[Qwen4-Exp PLE] Shared GPU-direct N-gram FAILED (placed %d/%d: peer=%d pinned=%.2fGiB tpSpill=%d)\n",
                       nextShard, shardCount, peerShardsLoaded,
                       double(hostBytesPinned) / (1024.0 * 1024.0 * 1024.0), tpSpillShards);
                fflush(stdout);
                for (const auto &item : next.gpuAllocations) {
                    cudaSetDevice(item.first);
                    cudaFree(item.second);
                }
                {
                    std::lock_guard<std::mutex> regLock(g_fastllmPinnedPleRegMutex);
                    for (void *p : next.registeredHostPtrs) cudaHostUnregister(p);
                }
                cudaSetDevice(device);
                g_sharedPeerPle.key0 = hostShards[0];
                g_sharedPeerPle.shardCount = shardCount;
                g_sharedPeerPle.ready = false;
                g_sharedPeerPle.failed = true;
            }
        }

        if (g_sharedPeerPle.ready) {
            // Enable P2P from this device to every GPU holding any shared shard.
            std::vector<bool> enabledDev(16, false);
            for (int i = 0; i < shardCount; ++i) {
                int owner = g_sharedPeerPle.shardOwnerDev[i];
                if (owner >= 0 && owner != device) {
                    if (owner < 16 && !enabledDev[owner]) {
                        if (!enablePeer(owner)) { ok = false; break; }
                        enabledDev[owner] = true;
                    } else if (owner >= 16) {
                        if (!enablePeer(owner)) { ok = false; break; }
                    }
                    devPtrs[i] = g_sharedPeerPle.devPtrs[i];
                } else if (owner == device) {
                    devPtrs[i] = g_sharedPeerPle.devPtrs[i];
                } else {
                    void *dPtr = nullptr;
                    cudaSetDevice(device);
                    if (cudaHostGetDevicePointer(&dPtr, const_cast<void *>(hostShards[i]), 0) != cudaSuccess || !dPtr) {
                        cudaGetLastError();
                        ok = false;
                        break;
                    }
                    devPtrs[i] = static_cast<uint8_t *>(dPtr);
                }
            }
            ctx->shardsAligned16 = g_sharedPeerPle.shardsAligned16;
        } else {
            ok = false;
        }
    } else {
        std::lock_guard<std::mutex> regLock(g_fastllmPinnedPleRegMutex);
        for (int i = 0; i < shardCount; ++i) {
            void *hPtr = const_cast<void *>(hostShards[i]);
            cudaError_t rc = cudaHostRegister(hPtr, shardBytes[i], cudaHostRegisterMapped | cudaHostRegisterReadOnly);
            if (rc == cudaSuccess) {
                ctx->registeredHostPtrs.push_back(hPtr);
            } else if (rc == cudaErrorHostMemoryAlreadyRegistered) {
                cudaGetLastError();
            } else {
                cudaGetLastError();
                ok = false;
                break;
            }
            void *dPtr = nullptr;
            if (cudaHostGetDevicePointer(&dPtr, hPtr, 0) != cudaSuccess || !dPtr) {
                cudaGetLastError();
                ok = false;
                break;
            }
            if ((reinterpret_cast<uintptr_t>(dPtr) & 15u) != 0u) ctx->shardsAligned16 = false;
            devPtrs[i] = static_cast<uint8_t *>(dPtr);
        }
    }

    if (ok) {
        if (cudaMalloc(&ctx->dShardPtrs, size_t(shardCount) * sizeof(uint8_t *)) != cudaSuccess ||
            cudaMalloc(&ctx->dMultipliers, size_t(multCount) * sizeof(uint64_t)) != cudaSuccess ||
            cudaMalloc(&ctx->dHeadVocabSizes, size_t(ngramHeads) * sizeof(int64_t)) != cudaSuccess ||
            cudaMalloc(&ctx->dHeadOffsets, size_t(ngramHeads) * sizeof(int64_t)) != cudaSuccess ||
            (!isQ8_0 && cudaMalloc(&ctx->dFp8Lut, 256 * sizeof(float)) != cudaSuccess) ||
            cudaMemcpy(ctx->dShardPtrs, devPtrs.data(), size_t(shardCount) * sizeof(uint8_t *), cudaMemcpyHostToDevice) != cudaSuccess ||
            cudaMemcpy(ctx->dMultipliers, multipliers, size_t(multCount) * sizeof(uint64_t), cudaMemcpyHostToDevice) != cudaSuccess ||
            cudaMemcpy(ctx->dHeadVocabSizes, headVocabSizes, size_t(ngramHeads) * sizeof(int64_t), cudaMemcpyHostToDevice) != cudaSuccess ||
            cudaMemcpy(ctx->dHeadOffsets, headOffsets, size_t(ngramHeads) * sizeof(int64_t), cudaMemcpyHostToDevice) != cudaSuccess ||
            (!isQ8_0 && cudaMemcpy(ctx->dFp8Lut, fp8Lut256, 256 * sizeof(float), cudaMemcpyHostToDevice) != cudaSuccess)) {
            cudaGetLastError();
            ok = false;
        }
    }
    if (prevDev >= 0) cudaSetDevice(prevDev);
    if (!ok) {
        FastllmCudaQwen4DestroyPinnedPle(ctx);
        return nullptr;
    }
    return ctx;
}

bool FastllmCudaQwen4GatherPinnedPle(void *opaque, const void *tokenIdsDevice, const void *historyDevice,
                                     void *outputDevice, int rows) {
    auto *ctx = static_cast<FastllmQwen4PinnedPleContext *>(opaque);
    if (!ctx || !tokenIdsDevice || !historyDevice || !outputDevice || rows <= 0 || rows > 65535) return false;
    if (!ctx->isQ8_0 && ctx->shardsAligned16 && rows >= 32 &&
        (reinterpret_cast<uintptr_t>(outputDevice) & 15u) == 0u) {
        if (ctx->ngramHeadDim == 128 && ctx->ngramHeads == 16) {
            Qwen4GatherPinnedPle128Kernel<<<rows, 128, 0, cudaStreamPerThread>>>(
                static_cast<const int32_t *>(tokenIdsDevice),
                static_cast<const int32_t *>(historyDevice),
                ctx->dShardPtrs, ctx->dMultipliers, ctx->dHeadVocabSizes, ctx->dHeadOffsets, ctx->dFp8Lut,
                static_cast<float *>(outputDevice),
                rows, ctx->rowsPerShard, ctx->shardCount,
                ctx->headsPerNgram, ctx->eosToken);
            return cudaGetLastError() == cudaSuccess;
        }
        if (ctx->ngramHeadDim == 256 && ctx->ngramHeads == 8) {
            Qwen4GatherPinnedPle256Kernel<<<rows, 128, 0, cudaStreamPerThread>>>(
                static_cast<const int32_t *>(tokenIdsDevice),
                static_cast<const int32_t *>(historyDevice),
                ctx->dShardPtrs, ctx->dMultipliers, ctx->dHeadVocabSizes, ctx->dHeadOffsets, ctx->dFp8Lut,
                static_cast<float *>(outputDevice),
                rows, ctx->rowsPerShard, ctx->shardCount,
                ctx->headsPerNgram, ctx->eosToken);
            return cudaGetLastError() == cudaSuccess;
        }
    }
    Qwen4GatherPinnedPleKernel<<<dim3(ctx->ngramHeads, rows), 128, 0, cudaStreamPerThread>>>(
        static_cast<const int32_t *>(tokenIdsDevice),
        static_cast<const int32_t *>(historyDevice),
        ctx->dShardPtrs, ctx->dMultipliers, ctx->dHeadVocabSizes, ctx->dHeadOffsets, ctx->dFp8Lut,
        static_cast<float *>(outputDevice),
        rows, ctx->rowsPerShard, ctx->shardCount,
        ctx->ngramHeads, ctx->headsPerNgram, ctx->ngramHeadDim, ctx->eosToken);
    return cudaGetLastError() == cudaSuccess;
}

namespace {
__global__ __launch_bounds__(128)
void Qwen4GatherPinnedPleIndependentKernel(
        const int32_t * __restrict__ tokenIds,
        const int32_t * __restrict__ history,
        uint8_t *const * __restrict__ shardPtrs,
        const uint64_t * __restrict__ multipliers,
        const int64_t * __restrict__ headVocabSizes,
        const int64_t * __restrict__ headOffsets,
        const float * __restrict__ fp8Lut,
        float * __restrict__ output,
        int rows, int rowsPerShard, int shardCount,
        int ngramHeads, int headsPerNgram, int headDim) {
    const int head = blockIdx.x;
    const int row = blockIdx.y;
    const int tid = threadIdx.x;
    if (head >= ngramHeads || row >= rows) return;

    const int shifted[3] = {tokenIds[row], history[2 * row], history[2 * row + 1]};
    const int ngram = head / headsPerNgram + 2;
    uint64_t mixedBits = static_cast<uint64_t>(static_cast<int64_t>(shifted[0])) * multipliers[0];
    for (int pos = 1; pos < ngram; ++pos) {
        mixedBits ^= static_cast<uint64_t>(static_cast<int64_t>(shifted[pos])) * multipliers[pos];
    }
    const int64_t mixedSigned = static_cast<int64_t>(mixedBits);
    const int64_t vocab = headVocabSizes[head];
    int64_t rem = mixedSigned % vocab;
    if (rem < 0) rem += vocab;
    const int64_t hashRow = headOffsets[head] + rem;

    const int shardIdx = static_cast<int>(hashRow / rowsPerShard);
    const int localRow = static_cast<int>(hashRow % rowsPerShard);
    if (shardIdx < 0 || shardIdx >= shardCount || localRow < 0 || localRow >= rowsPerShard) return;

    float * __restrict__ dstRow = output + (static_cast<size_t>(row) * ngramHeads + head) * headDim;
    if (fp8Lut == nullptr) {
        const size_t rowBytes = (static_cast<size_t>(headDim) >> 5) * 34u;
        const uint8_t * __restrict__ srcRow = shardPtrs[shardIdx] + static_cast<size_t>(localRow) * rowBytes;
        if (headDim <= 256 && (reinterpret_cast<uintptr_t>(srcRow) & 1u) == 0u) {
            __shared__ uint16_t sRow[136]; // up to 272 bytes (headDim <= 256 -> 8 * 34 = 272B)
            const int nHalf = static_cast<int>(rowBytes >> 1);
            const uint16_t * __restrict__ src16 = reinterpret_cast<const uint16_t *>(srcRow);
            for (int i = tid; i < nHalf; i += blockDim.x) {
                sRow[i] = src16[i];
            }
            __syncthreads();
            const uint8_t *sBytes = reinterpret_cast<const uint8_t *>(sRow);
            for (int c = tid; c < headDim; c += blockDim.x) {
                const int blk = c >> 5;
                const int lane = c & 31;
                const uint16_t raw = sRow[blk * 17];
                const float scale = __half2float(__ushort_as_half(raw));
                const int8_t q = static_cast<int8_t>(sBytes[blk * 34 + 2 + lane]);
                dstRow[c] = scale * static_cast<float>(q);
            }
        } else {
            for (int c = tid; c < headDim; c += blockDim.x) {
                const int blk = c >> 5;
                const int lane = c & 31;
                const uint8_t *blkPtr = srcRow + static_cast<size_t>(blk) * 34u;
                float scale = 0.0f;
                if (lane == 0) {
                    const uint16_t raw = static_cast<uint16_t>(blkPtr[0]) | (static_cast<uint16_t>(blkPtr[1]) << 8);
                    scale = __half2float(__ushort_as_half(raw));
                }
                scale = __shfl_sync(0xffffffffu, scale, 0);
                const int8_t q = static_cast<int8_t>(blkPtr[2 + lane]);
                dstRow[c] = scale * static_cast<float>(q);
            }
        }
        return;
    }
    const uint8_t * __restrict__ srcRow = shardPtrs[shardIdx] + static_cast<size_t>(localRow) * headDim;
    if (headDim == 256 && blockDim.x == 128 &&
        ((reinterpret_cast<uintptr_t>(srcRow) & 1u) == 0u) &&
        ((reinterpret_cast<uintptr_t>(dstRow) & 7u) == 0u)) {
        const uint16_t pair = reinterpret_cast<const uint16_t *>(srcRow)[tid];
        reinterpret_cast<float2 *>(dstRow)[tid] = make_float2(fp8Lut[pair & 0xffu], fp8Lut[pair >> 8]);
    } else {
        for (int c = tid; c < headDim; c += blockDim.x) {
            dstRow[c] = fp8Lut[srcRow[c]];
        }
    }
}
}

bool FastllmCudaQwen4GatherPinnedPleIndependent(void *opaque, const void *tokenIdsDevice, const void *historyDevice,
                                                void *outputDevice, int rows) {
    auto *ctx = static_cast<FastllmQwen4PinnedPleContext *>(opaque);
    if (!ctx || !tokenIdsDevice || !historyDevice || !outputDevice || rows <= 0 || rows > 65535) return false;
    Qwen4GatherPinnedPleIndependentKernel<<<dim3(ctx->ngramHeads, rows), 128, 0, cudaStreamPerThread>>>(
        static_cast<const int32_t *>(tokenIdsDevice),
        static_cast<const int32_t *>(historyDevice),
        ctx->dShardPtrs, ctx->dMultipliers, ctx->dHeadVocabSizes, ctx->dHeadOffsets, ctx->dFp8Lut,
        static_cast<float *>(outputDevice),
        rows, ctx->rowsPerShard, ctx->shardCount,
        ctx->ngramHeads, ctx->headsPerNgram, ctx->ngramHeadDim);
    return cudaGetLastError() == cudaSuccess;
}
#endif

namespace {

// Fused CausalDepthwiseConv1D(kernel=4, silu=true) + GdnPostConvExactHalf128.
// Preserves exact FP16 SiluHalfRZ + FP32 RMSNorm + FP16 half2 rounding boundaries
// while eliminating the 67 MB intermediate convolved QKV buffer write + read per layer.
// Grid: dim3(keyHeads, batch * chunks), Block: 128 threads (4 warps x 16 tokens = 64 tokens/CTA).
template <bool WRITE_DEAD_OUTPUTS, bool INITIALIZE_STATE>
__global__ __launch_bounds__(128)
void FastllmQwen35GdnConvPostConvExactHalf128Kernel(
        const half * __restrict__ qkvInput,
        const float * __restrict__ convWeight,
        float * __restrict__ convState,
        const float * __restrict__ normWeight,
        const half * __restrict__ gInput,
        const half * __restrict__ betaInput,
        half * __restrict__ qOutput,
        half * __restrict__ kOutput,
        half * __restrict__ vOutput,
        half * __restrict__ gOutput,
        half * __restrict__ betaOutput,
        half * __restrict__ kBetaOutput,
        half * __restrict__ vBetaOutput,
        int seqLen, int paddedSeqLen, int chunks,
        int keyHeads, int valueHeads, float eps, half qScale) {
    constexpr int CHANNELS = 128;
    constexpr int WARP_TOKENS = 16;

    const int head = blockIdx.x;
    const int batchIndex = blockIdx.y / chunks;
    const int chunkIdx = blockIdx.y - batchIndex * chunks;
    const int warp = threadIdx.x >> 5;
    const int lane = threadIdx.x & 31;
    const int begin = chunkIdx * 64 + warp * WARP_TOKENS;
    const int headGroup = valueHeads / keyHeads;

    const int totalChannels = (keyHeads * 2 + valueHeads) * CHANNELS;
    const size_t inputStride = static_cast<size_t>(totalChannels);
    const half *qkvBatch = qkvInput + static_cast<size_t>(batchIndex) * seqLen * inputStride;
    float *stateBatch = convState + static_cast<size_t>(batchIndex) * totalChannels * 4;
    const float4 *convW4 = reinterpret_cast<const float4 *>(convWeight);

    const int validEnd = max(0, min(WARP_TOKENS, seqLen - begin));

    auto loadTok4 = [&](int tok, int chHead) -> float4 {
        const half2 *row2 = reinterpret_cast<const half2 *>(
            qkvBatch + static_cast<size_t>(tok) * inputStride + chHead);
        const float2 lo = __half22float2(row2[lane]);
        const float2 hi = __half22float2(row2[lane + 32]);
        return make_float4(lo.x, lo.y, hi.x, hi.y);
    };
    auto loadHist4 = [&](int tap, int c0, int c1, int c2, int c3) -> float4 {
        if constexpr (INITIALIZE_STATE) {
            return make_float4(0.0f, 0.0f, 0.0f, 0.0f);
        } else {
            return make_float4(
                stateBatch[static_cast<size_t>(c0) * 4 + tap],
                stateBatch[static_cast<size_t>(c1) * 4 + tap],
                stateBatch[static_cast<size_t>(c2) * 4 + tap],
                stateBatch[static_cast<size_t>(c3) * 4 + tap]);
        }
    };
    auto updateState4 = [&](int chHead, int c0, int c1, int c2, int c3) {
        const int take = min(seqLen, 4);
        float4 nh[4];
        #pragma unroll
        for (int i = 0; i < 4; ++i) nh[i] = make_float4(0.0f, 0.0f, 0.0f, 0.0f);
        for (int i = 0; i < take; ++i) {
            nh[4 - take + i] = loadTok4(seqLen - take + i, chHead);
        }
        if (take < 4) {
            for (int i = 0; i < 4 - take; ++i) {
                nh[i] = loadHist4(i + take, c0, c1, c2, c3);
            }
        }
        float *h0 = stateBatch + static_cast<size_t>(c0) * 4;
        float *h1 = stateBatch + static_cast<size_t>(c1) * 4;
        float *h2 = stateBatch + static_cast<size_t>(c2) * 4;
        float *h3 = stateBatch + static_cast<size_t>(c3) * 4;
        #pragma unroll
        for (int i = 0; i < 4; ++i) {
            h0[i] = nh[i].x;
            h1[i] = nh[i].y;
            h2[i] = nh[i].z;
            h3[i] = nh[i].w;
        }
    };

    // ==================== LOOP 1: Q & K Conv + RMSNorm + q/k/kBeta/g ====================
    if (validEnd > 0) {
        const int qChHead = head * CHANNELS;
        const int kChHead = (keyHeads + head) * CHANNELS;
        const int qc0 = qChHead + lane * 2, qc1 = qc0 + 1;
        const int qc2 = qChHead + (lane + 32) * 2, qc3 = qc2 + 1;
        const int kc0 = kChHead + lane * 2, kc1 = kc0 + 1;
        const int kc2 = kChHead + (lane + 32) * 2, kc3 = kc2 + 1;

        const float4 qw0 = convW4[qc0], qw1 = convW4[qc1], qw2 = convW4[qc2], qw3 = convW4[qc3];
        const float4 kw0 = convW4[kc0], kw1 = convW4[kc1], kw2 = convW4[kc2], kw3 = convW4[kc3];

        float4 qA = (begin < 3) ? loadHist4(begin + 1, qc0, qc1, qc2, qc3) : loadTok4(begin - 3, qChHead);
        float4 qB = (begin < 2) ? loadHist4(begin + 2, qc0, qc1, qc2, qc3) : loadTok4(begin - 2, qChHead);
        float4 qC = (begin < 1) ? loadHist4(begin + 3, qc0, qc1, qc2, qc3) : loadTok4(begin - 1, qChHead);
        float4 kA = (begin < 3) ? loadHist4(begin + 1, kc0, kc1, kc2, kc3) : loadTok4(begin - 3, kChHead);
        float4 kB = (begin < 2) ? loadHist4(begin + 2, kc0, kc1, kc2, kc3) : loadTok4(begin - 2, kChHead);
        float4 kC = (begin < 1) ? loadHist4(begin + 3, kc0, kc1, kc2, kc3) : loadTok4(begin - 1, kChHead);

        if (begin == 0) {
            updateState4(qChHead, qc0, qc1, qc2, qc3);
            updateState4(kChHead, kc0, kc1, kc2, kc3);
        }

        const float w0 = __ldg(normWeight + lane * 2);
        const float w1 = __ldg(normWeight + lane * 2 + 1);
        const float w2 = __ldg(normWeight + (lane + 32) * 2);
        const float w3 = __ldg(normWeight + (lane + 32) * 2 + 1);
        const half2 qScale2 = __halves2half2(qScale, qScale);

        for (int offset = 0; offset < validEnd; ++offset) {
            const int token = begin + offset;
            const int row = batchIndex * seqLen + token;

            const float4 qD = loadTok4(token, qChHead);
            const float qv0 = fmaf(qD.x, qw0.w, fmaf(qC.x, qw0.z, fmaf(qB.x, qw0.y, qA.x * qw0.x)));
            const float qv1 = fmaf(qD.y, qw1.w, fmaf(qC.y, qw1.z, fmaf(qB.y, qw1.y, qA.y * qw1.x)));
            const float qv2 = fmaf(qD.z, qw2.w, fmaf(qC.z, qw2.z, fmaf(qB.z, qw2.y, qA.z * qw2.x)));
            const float qv3 = fmaf(qD.w, qw3.w, fmaf(qC.w, qw3.z, fmaf(qB.w, qw3.y, qA.w * qw3.x)));
            qA = qB; qB = qC; qC = qD;

            const float4 kD = loadTok4(token, kChHead);
            const float kv0 = fmaf(kD.x, kw0.w, fmaf(kC.x, kw0.z, fmaf(kB.x, kw0.y, kA.x * kw0.x)));
            const float kv1 = fmaf(kD.y, kw1.w, fmaf(kC.y, kw1.z, fmaf(kB.y, kw1.y, kA.y * kw1.x)));
            const float kv2 = fmaf(kD.z, kw2.w, fmaf(kC.z, kw2.z, fmaf(kB.z, kw2.y, kA.z * kw2.x)));
            const float kv3 = fmaf(kD.w, kw3.w, fmaf(kC.w, kw3.z, fmaf(kB.w, kw3.y, kA.w * kw3.x)));
            kA = kB; kB = kC; kC = kD;

            // Preserve exact FP16 SiluHalfRZ rounding boundary before RMSNorm.
            const float2 qValue0 = make_float2(
                __half2float(fastllm::cuda_conv::SiluHalfRZ(qv0)),
                __half2float(fastllm::cuda_conv::SiluHalfRZ(qv1)));
            const float2 qValue1 = make_float2(
                __half2float(fastllm::cuda_conv::SiluHalfRZ(qv2)),
                __half2float(fastllm::cuda_conv::SiluHalfRZ(qv3)));
            const float2 kValue0 = make_float2(
                __half2float(fastllm::cuda_conv::SiluHalfRZ(kv0)),
                __half2float(fastllm::cuda_conv::SiluHalfRZ(kv1)));
            const float2 kValue1 = make_float2(
                __half2float(fastllm::cuda_conv::SiluHalfRZ(kv2)),
                __half2float(fastllm::cuda_conv::SiluHalfRZ(kv3)));

            float qSum0 = qValue0.x * qValue0.x + qValue0.y * qValue0.y;
            float qSum1 = qValue1.x * qValue1.x + qValue1.y * qValue1.y;
            float kSum0 = kValue0.x * kValue0.x + kValue0.y * kValue0.y;
            float kSum1 = kValue1.x * kValue1.x + kValue1.y * kValue1.y;
            #pragma unroll
            for (int sh = 16; sh > 0; sh >>= 1) {
                qSum0 += __shfl_down_sync(0xffffffffu, qSum0, sh);
                qSum1 += __shfl_down_sync(0xffffffffu, qSum1, sh);
                kSum0 += __shfl_down_sync(0xffffffffu, kSum0, sh);
                kSum1 += __shfl_down_sync(0xffffffffu, kSum1, sh);
            }
            float qNormScale = 0.0f;
            float kNormScale = 0.0f;
            if (lane == 0) {
                qNormScale = rsqrtf((qSum0 + qSum1) / CHANNELS + eps);
                kNormScale = rsqrtf((kSum0 + kSum1) / CHANNELS + eps);
            }
            qNormScale = __shfl_sync(0xffffffffu, qNormScale, 0);
            kNormScale = __shfl_sync(0xffffffffu, kNormScale, 0);

            const half2 qNormHalf0 = __float22half2_rn(make_float2(
                qValue0.x * qNormScale * w0, qValue0.y * qNormScale * w1));
            const half2 qNormHalf1 = __float22half2_rn(make_float2(
                qValue1.x * qNormScale * w2, qValue1.y * qNormScale * w3));
            const half2 kNormHalf0 = __float22half2_rn(make_float2(
                kValue0.x * kNormScale * w0, kValue0.y * kNormScale * w1));
            const half2 kNormHalf1 = __float22half2_rn(make_float2(
                kValue1.x * kNormScale * w2, kValue1.y * kNormScale * w3));
            const half2 qScaled0 = __hmul2(qNormHalf0, qScale2);
            const half2 qScaled1 = __hmul2(qNormHalf1, qScale2);

            for (int group = 0; group < headGroup; ++group) {
                const int valueHead = head * headGroup + group;
                const size_t scalarIdx = static_cast<size_t>(row) * valueHeads + valueHead;
                const half betaVal = betaInput[scalarIdx];
                const half2 beta2 = __halves2half2(betaVal, betaVal);
                const size_t outputRow =
                    (static_cast<size_t>(batchIndex) * valueHeads + valueHead) * paddedSeqLen + token;
                const size_t outputBase = outputRow * CHANNELS;
                half2 *qOut2 = reinterpret_cast<half2 *>(qOutput + outputBase);
                half2 *kOut2 = reinterpret_cast<half2 *>(kOutput + outputBase);
                half2 *kBetaOut2 = reinterpret_cast<half2 *>(kBetaOutput + outputBase);
                qOut2[lane] = qScaled0;
                qOut2[lane + 32] = qScaled1;
                kOut2[lane] = kNormHalf0;
                kOut2[lane + 32] = kNormHalf1;
                kBetaOut2[lane] = __hmul2(kNormHalf0, beta2);
                kBetaOut2[lane + 32] = __hmul2(kNormHalf1, beta2);
                if (lane == 0) {
                    gOutput[outputRow] = gInput[scalarIdx];
                    if constexpr (WRITE_DEAD_OUTPUTS) {
                        betaOutput[outputRow] = betaVal;
                    }
                }
            }
        }
    }

    // ==================== LOOP 2: Per-Group V Conv + vBeta ====================
    for (int group = 0; group < headGroup; ++group) {
        const int valueHead = head * headGroup + group;
        if (validEnd > 0) {
            const int vChHead = (keyHeads * 2 + valueHead) * CHANNELS;
            const int vc0 = vChHead + lane * 2, vc1 = vc0 + 1;
            const int vc2 = vChHead + (lane + 32) * 2, vc3 = vc2 + 1;
            const float4 vw0 = convW4[vc0], vw1 = convW4[vc1], vw2 = convW4[vc2], vw3 = convW4[vc3];

            float4 vA = (begin < 3) ? loadHist4(begin + 1, vc0, vc1, vc2, vc3) : loadTok4(begin - 3, vChHead);
            float4 vB = (begin < 2) ? loadHist4(begin + 2, vc0, vc1, vc2, vc3) : loadTok4(begin - 2, vChHead);
            float4 vC = (begin < 1) ? loadHist4(begin + 3, vc0, vc1, vc2, vc3) : loadTok4(begin - 1, vChHead);

            if (begin == 0) {
                updateState4(vChHead, vc0, vc1, vc2, vc3);
            }

            for (int offset = 0; offset < validEnd; ++offset) {
                const int token = begin + offset;
                const int row = batchIndex * seqLen + token;

                const float4 vD = loadTok4(token, vChHead);
                const float vv0 = fmaf(vD.x, vw0.w, fmaf(vC.x, vw0.z, fmaf(vB.x, vw0.y, vA.x * vw0.x)));
                const float vv1 = fmaf(vD.y, vw1.w, fmaf(vC.y, vw1.z, fmaf(vB.y, vw1.y, vA.y * vw1.x)));
                const float vv2 = fmaf(vD.z, vw2.w, fmaf(vC.z, vw2.z, fmaf(vB.z, vw2.y, vA.z * vw2.x)));
                const float vv3 = fmaf(vD.w, vw3.w, fmaf(vC.w, vw3.z, fmaf(vB.w, vw3.y, vA.w * vw3.x)));
                vA = vB; vB = vC; vC = vD;

                const half2 vVal0 = __halves2half2(
                    fastllm::cuda_conv::SiluHalfRZ(vv0),
                    fastllm::cuda_conv::SiluHalfRZ(vv1));
                const half2 vVal1 = __halves2half2(
                    fastllm::cuda_conv::SiluHalfRZ(vv2),
                    fastllm::cuda_conv::SiluHalfRZ(vv3));

                const size_t scalarIdx = static_cast<size_t>(row) * valueHeads + valueHead;
                const half betaVal = betaInput[scalarIdx];
                const half2 beta2 = __halves2half2(betaVal, betaVal);
                const size_t outputRow =
                    (static_cast<size_t>(batchIndex) * valueHeads + valueHead) * paddedSeqLen + token;
                const size_t outputBase = outputRow * CHANNELS;
                half2 *vBetaOut2 = reinterpret_cast<half2 *>(vBetaOutput + outputBase);
                if constexpr (WRITE_DEAD_OUTPUTS) {
                    half2 *vOut2 = reinterpret_cast<half2 *>(vOutput + outputBase);
                    vOut2[lane] = vVal0;
                    vOut2[lane + 32] = vVal1;
                }
                vBetaOut2[lane] = __hmul2(vVal0, beta2);
                vBetaOut2[lane + 32] = __hmul2(vVal1, beta2);
            }
        }
    }

    // ==================== PADDING ZERO-FILL (token >= seqLen) ====================
    if (validEnd < WARP_TOKENS) {
        const half2 zero2 = __float2half2_rn(0.0f);
        const half zero1 = __float2half(0.0f);
        for (int offset = validEnd; offset < WARP_TOKENS; ++offset) {
            const int token = begin + offset;
            if (token >= paddedSeqLen) break;
            for (int group = 0; group < headGroup; ++group) {
                const int valueHead = head * headGroup + group;
                const size_t outputRow =
                    (static_cast<size_t>(batchIndex) * valueHeads + valueHead) * paddedSeqLen + token;
                const size_t outputBase = outputRow * CHANNELS;
                half2 *qOut2 = reinterpret_cast<half2 *>(qOutput + outputBase);
                half2 *kOut2 = reinterpret_cast<half2 *>(kOutput + outputBase);
                half2 *kBetaOut2 = reinterpret_cast<half2 *>(kBetaOutput + outputBase);
                half2 *vBetaOut2 = reinterpret_cast<half2 *>(vBetaOutput + outputBase);
                qOut2[lane] = zero2;
                qOut2[lane + 32] = zero2;
                kOut2[lane] = zero2;
                kOut2[lane + 32] = zero2;
                kBetaOut2[lane] = zero2;
                kBetaOut2[lane + 32] = zero2;
                vBetaOut2[lane] = zero2;
                vBetaOut2[lane + 32] = zero2;
                if constexpr (WRITE_DEAD_OUTPUTS) {
                    half2 *vOut2 = reinterpret_cast<half2 *>(vOutput + outputBase);
                    vOut2[lane] = zero2;
                    vOut2[lane + 32] = zero2;
                }
                if (lane == 0) {
                    gOutput[outputRow] = zero1;
                    if constexpr (WRITE_DEAD_OUTPUTS) {
                        betaOutput[outputRow] = zero1;
                    }
                }
            }
        }
    }
}

} // namespace

bool FastllmCudaQwen35GdnConvPostConvExactFloat16(
        const fastllm::Data &qkvInput, const fastllm::Data &convWeight,
        fastllm::Data &convState, const fastllm::Data &normWeight,
        const fastllm::Data &gInput, const fastllm::Data &betaInput,
        int batch, int seqLen, int keyHeads, int valueHeads,
        int kDim, int vDim, float normEps, float qScale,
        fastllm::Data &q, fastllm::Data &k, fastllm::Data &v,
        fastllm::Data &g, fastllm::Data &beta,
        fastllm::Data &kBeta, fastllm::Data &vBeta) {
    auto isDenseCuda = [](const fastllm::Data &data) {
        if (data.dataDevice != fastllm::DataDevice::CUDA ||
            data.cudaData == nullptr || data.dims.empty() ||
            data.strides.size() != data.dims.size()) {
            return false;
        }
        uint64_t expected = 1;
        for (int i = (int)data.dims.size() - 1; i >= 0; i--) {
            if (data.strides[i] != expected) return false;
            expected *= (uint64_t)data.dims[i];
        }
        return true;
    };
    const int totalChannels = (keyHeads * 2 + valueHeads) * kDim;
    if (batch <= 0 || seqLen <= 0 ||
        keyHeads <= 0 || valueHeads < keyHeads ||
        valueHeads % keyHeads != 0 ||
        kDim != 128 || vDim != 128 ||
        !std::isfinite(normEps) || normEps < 0.0f ||
        !std::isfinite(qScale) ||
        qkvInput.dataType != fastllm::DataType::FLOAT16 ||
        convWeight.dataType != fastllm::DataType::FLOAT32 ||
        gInput.dataType != fastllm::DataType::FLOAT16 ||
        betaInput.dataType != fastllm::DataType::FLOAT16 ||
        normWeight.dataType != fastllm::DataType::FLOAT32 ||
        !isDenseCuda(qkvInput) || !isDenseCuda(convWeight) ||
        !isDenseCuda(gInput) || !isDenseCuda(betaInput) || !isDenseCuda(normWeight) ||
        qkvInput.Count(0) != static_cast<uint64_t>(batch) * seqLen * totalChannels ||
        convWeight.Count(0) != static_cast<uint64_t>(totalChannels) * 4 ||
        gInput.Count(0) != static_cast<uint64_t>(batch) * seqLen * valueHeads ||
        betaInput.Count(0) != static_cast<uint64_t>(batch) * seqLen * valueHeads ||
        normWeight.Count(0) != static_cast<uint64_t>(kDim)) {
        return false;
    }

    if (!convState.dims.empty() &&
        (convState.dims != std::vector<int>({batch, totalChannels, 4}) ||
         convState.dataType != fastllm::DataType::FLOAT32 ||
         convState.dataDevice != fastllm::DataDevice::CUDA)) {
        return false;
    }

    int prevDev = -1;
    const int targetDev = qkvInput.dataDeviceIds.empty() ? FastllmCudaGetDevice() : qkvInput.dataDeviceIds[0];
    cudaGetDevice(&prevDev);
    if (targetDev >= 0 && targetDev != prevDev) cudaSetDevice(targetDev);

    bool initializeState = false;
    if (convState.dims.empty()) {
        convState.dataType = fastllm::DataType::FLOAT32;
        convState.UpdateUnitSize();
        convState.Resize({batch, totalChannels, 4});
        convState.dataDevice = qkvInput.dataDevice;
        convState.dataDeviceIds = qkvInput.dataDeviceIds;
        convState.Allocate(false);
        initializeState = true;
    } else if (convState.cudaData == nullptr) {
        convState.Allocate(false);
        initializeState = true;
    }
    if (convState.cudaData == nullptr) {
        if (prevDev >= 0 && prevDev != targetDev) cudaSetDevice(prevDev);
        return false;
    }

    const int chunks = (seqLen + 63) / 64;
    const int paddedSeqLen = chunks * 64;
    const char *skipDeadOutputsEnv = std::getenv(
        "FASTLLM_CUDA_QWEN35_GDN_SKIP_DEAD_POSTCONV_OUTPUTS");
    const bool skipDeadOutputs =
        skipDeadOutputsEnv == nullptr || skipDeadOutputsEnv[0] == 0 ||
        std::strcmp(skipDeadOutputsEnv, "0") != 0;

    auto prepareOutput = [&](fastllm::Data &output, const std::vector<int> &dims) {
        output.dataType = fastllm::DataType::FLOAT16;
        output.dataDevice = qkvInput.dataDevice;
        output.dataDeviceIds = qkvInput.dataDeviceIds;
        output.Resize(dims);
        output.Allocate(false);
        return output.cudaData != nullptr;
    };
    bool ok =
        prepareOutput(q, {batch, valueHeads, paddedSeqLen, kDim}) &&
        prepareOutput(k, {batch, valueHeads, paddedSeqLen, kDim}) &&
        prepareOutput(g, {batch, valueHeads, paddedSeqLen}) &&
        prepareOutput(kBeta, {batch, valueHeads, paddedSeqLen, kDim}) &&
        prepareOutput(vBeta, {batch, valueHeads, paddedSeqLen, vDim});
    if (ok && !skipDeadOutputs) {
        ok = prepareOutput(v, {batch, valueHeads, paddedSeqLen, vDim}) &&
             prepareOutput(beta, {batch, valueHeads, paddedSeqLen});
    }
    if (!ok) {
        if (prevDev >= 0 && prevDev != targetDev) cudaSetDevice(prevDev);
        return false;
    }

    const dim3 grid(keyHeads, batch * chunks);
    const half qScaleH = __float2half(qScale);
    if (skipDeadOutputs) {
        if (initializeState) {
            FastllmQwen35GdnConvPostConvExactHalf128Kernel<false, true>
                <<<grid, 128, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(qkvInput.cudaData),
                static_cast<const float *>(convWeight.cudaData),
                static_cast<float *>(convState.cudaData),
                static_cast<const float *>(normWeight.cudaData),
                static_cast<const half *>(gInput.cudaData),
                static_cast<const half *>(betaInput.cudaData),
                static_cast<half *>(q.cudaData), static_cast<half *>(k.cudaData),
                nullptr, static_cast<half *>(g.cudaData), nullptr,
                static_cast<half *>(kBeta.cudaData), static_cast<half *>(vBeta.cudaData),
                seqLen, paddedSeqLen, chunks, keyHeads, valueHeads, normEps, qScaleH);
        } else {
            FastllmQwen35GdnConvPostConvExactHalf128Kernel<false, false>
                <<<grid, 128, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(qkvInput.cudaData),
                static_cast<const float *>(convWeight.cudaData),
                static_cast<float *>(convState.cudaData),
                static_cast<const float *>(normWeight.cudaData),
                static_cast<const half *>(gInput.cudaData),
                static_cast<const half *>(betaInput.cudaData),
                static_cast<half *>(q.cudaData), static_cast<half *>(k.cudaData),
                nullptr, static_cast<half *>(g.cudaData), nullptr,
                static_cast<half *>(kBeta.cudaData), static_cast<half *>(vBeta.cudaData),
                seqLen, paddedSeqLen, chunks, keyHeads, valueHeads, normEps, qScaleH);
        }
    } else {
        if (initializeState) {
            FastllmQwen35GdnConvPostConvExactHalf128Kernel<true, true>
                <<<grid, 128, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(qkvInput.cudaData),
                static_cast<const float *>(convWeight.cudaData),
                static_cast<float *>(convState.cudaData),
                static_cast<const float *>(normWeight.cudaData),
                static_cast<const half *>(gInput.cudaData),
                static_cast<const half *>(betaInput.cudaData),
                static_cast<half *>(q.cudaData), static_cast<half *>(k.cudaData),
                static_cast<half *>(v.cudaData), static_cast<half *>(g.cudaData),
                static_cast<half *>(beta.cudaData),
                static_cast<half *>(kBeta.cudaData), static_cast<half *>(vBeta.cudaData),
                seqLen, paddedSeqLen, chunks, keyHeads, valueHeads, normEps, qScaleH);
        } else {
            FastllmQwen35GdnConvPostConvExactHalf128Kernel<true, false>
                <<<grid, 128, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(qkvInput.cudaData),
                static_cast<const float *>(convWeight.cudaData),
                static_cast<float *>(convState.cudaData),
                static_cast<const float *>(normWeight.cudaData),
                static_cast<const half *>(gInput.cudaData),
                static_cast<const half *>(betaInput.cudaData),
                static_cast<half *>(q.cudaData), static_cast<half *>(k.cudaData),
                static_cast<half *>(v.cudaData), static_cast<half *>(g.cudaData),
                static_cast<half *>(beta.cudaData),
                static_cast<half *>(kBeta.cudaData), static_cast<half *>(vBeta.cudaData),
                seqLen, paddedSeqLen, chunks, keyHeads, valueHeads, normEps, qScaleH);
        }
    }
    const cudaError_t err = cudaGetLastError();
    if (prevDev >= 0 && prevDev != targetDev) cudaSetDevice(prevDev);
    return err == cudaSuccess;
}

namespace fastllm::qwen4 {

size_t BatchConv1DSpecBytes(int count) {
    const size_t raw = size_t(std::max(1, count)) * sizeof(Qwen4BatchConv1DItem);
    return (raw + 255u) & ~size_t(255u);
}

size_t BatchGdnSeqSpecBytes(int count) {
    const size_t raw = size_t(std::max(1, count)) * sizeof(Qwen4BatchGdnSeqItem);
    return (raw + 255u) & ~size_t(255u);
}

size_t BatchDecodePtrTableBytes(int count) {
    const size_t raw = size_t(std::max(1, count)) * sizeof(float *);
    return (raw + 255u) & ~size_t(255u);
}

bool FillBatchDecodeConv1DSpec(void *hostOut, const std::vector<Data*> &histories,
                               int channels, int taps, int device) {
    using namespace fastllm;
    const int count = int(histories.size());
    if (!hostOut || count <= 0 || count > 65535 || channels <= 0 || taps != 4) return false;
    auto **dst = static_cast<float **>(hostOut);
    const std::vector<int> shape{1, channels, taps};
    for (int i = 0; i < count; ++i) {
        const auto *st = histories[i];
        if (!st || !Qwen4DenseCudaTensor(*st, device) || st->dataType != FLOAT32 ||
            st->dims != shape || (reinterpret_cast<uintptr_t>(st->cudaData) & 15u) != 0u)
            return false;
        dst[i] = static_cast<float *>(st->cudaData);
    }
    return true;
}

bool FillBatchDecodeGdnSpec(void *hostOut, const std::vector<Data*> &states,
                            int valueHeads, int device) {
    using namespace fastllm;
    const int count = int(states.size());
    if (!hostOut || count <= 0 || count > 65535 || valueHeads <= 0) return false;
    auto **dst = static_cast<float **>(hostOut);
    const std::vector<int> shape{1, valueHeads, 128, 128};
    for (int i = 0; i < count; ++i) {
        const auto *st = states[i];
        if (!st || !Qwen4DenseCudaTensor(*st, device) || st->dataType != FLOAT32 || st->dims != shape)
            return false;
        dst[i] = static_cast<float *>(st->cudaData);
    }
    return true;
}

bool LaunchBatchGdnDecodeConv1DIndirect(const Data &qkv, const Data &weight,
                                        const void *deviceSpec, int count, int taps, Data &output) {
    using namespace fastllm;
    using namespace fastllm_causal_conv;
    if (!deviceSpec || count <= 0 || count > 65535 || taps != 4) return false;
    const int device = FastllmCudaGetDevice();
    if (!Qwen4DenseCudaTensor(qkv, device) || !Qwen4DenseCudaTensor(weight, device) ||
        !Qwen4DenseCudaTensor(output, device) || !Qwen4CudaActivationType(qkv.dataType) ||
        weight.dataType != FLOAT32 || output.dataType != FLOAT32 || qkv.dims.size() != 3 ||
        qkv.dims[0] != 1 || qkv.dims[1] != count || output.dims != qkv.dims) return false;
    const int channels = qkv.dims[2];
    if (channels <= 0 || weight.Count(0) != uint64_t(channels) * 4 ||
        (reinterpret_cast<uintptr_t>(weight.cudaData) & 15u) != 0u) return false;
    constexpr int threads = 128;
    const dim3 grid((unsigned(channels) - 1) / threads + 1, count);
    const HistoryRowsPtr hptr{static_cast<float *const *>(deviceSpec)};
    auto launch = [&](auto *typedInput) {
        using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedInput)>>;
        const float *w = static_cast<const float *>(weight.cudaData);
        float *dst = static_cast<float *>(output.cudaData);
        bool launchedPdl = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
        if (FastllmCudaRuntimeArch() >= 90) {
            cudaLaunchAttribute attr{};
            attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
            attr.val.programmaticStreamSerializationAllowed = 1;
            cudaLaunchConfig_t cfg{};
            cfg.gridDim = grid;
            cfg.blockDim = dim3(threads);
            cfg.dynamicSmemBytes = 0;
            cfg.stream = cudaStreamPerThread;
            cfg.attrs = &attr;
            cfg.numAttrs = 1;
            launchedPdl = (cudaLaunchKernelEx(&cfg,
                CausalDepthwiseConv1DDecodeRowsKernel<T, true, true, HistoryRowsPtr>,
                typedInput, w, hptr, dst, channels, 4, true) == cudaSuccess);
        }
#endif
        if (!launchedPdl) {
            CausalDepthwiseConv1DDecodeRowsKernel<T, true, false, HistoryRowsPtr>
                <<<grid, threads, 0, cudaStreamPerThread>>>(
                typedInput, w, hptr, dst, channels, 4, true);
        }
    };
    if (qkv.dataType == FLOAT16) launch(static_cast<const half *>(qkv.cudaData));
    else if (qkv.dataType == BFLOAT16) launch(static_cast<const __nv_bfloat16 *>(qkv.cudaData));
    else launch(static_cast<const float *>(qkv.cudaData));
    return cudaGetLastError() == cudaSuccess;
}

bool LaunchBatchGdnDecodeOutputIndirect(const Data &qkv, const Data &alpha, const Data &beta,
                                        const Data &z, const Data &aLog, const Data &dtBias,
                                        const Data &norm, const void *deviceSpec, int count,
                                        int keyHeads, int valueHeads, float recurrentEps,
                                        float normEps, Data &output, bool tiledOutput) {
    using namespace fastllm;
    if (!deviceSpec || count <= 0 || count > 65535 || keyHeads <= 0 || valueHeads <= 0 ||
        (valueHeads % keyHeads) != 0) return false;
    const int device = FastllmCudaGetDevice();
    for (const Data *d : {&qkv, &alpha, &beta, &z, &aLog, &dtBias, &norm, static_cast<const Data *>(&output)})
        if (!Qwen4DenseCudaTensor(*d, device)) return false;
    const int qkvChannels = (2 * keyHeads + valueHeads) * 128;
    const int gateChannels = valueHeads * 128;
    if (qkv.dataType != FLOAT32 || alpha.dataType != FLOAT16 || beta.dataType != FLOAT16 ||
        z.dataType != FLOAT16 || aLog.dataType != FLOAT32 || dtBias.dataType != FLOAT32 ||
        norm.dataType != FLOAT32 || output.dataType != FLOAT16 ||
        qkv.dims != std::vector<int>({1, count, qkvChannels}) ||
        alpha.dims != std::vector<int>({1, count, valueHeads}) ||
        beta.dims != std::vector<int>({1, count, valueHeads}) ||
        z.dims != std::vector<int>({1, count, gateChannels}) ||
        output.dims != std::vector<int>({1, count, gateChannels})) return false;
    const float invHead = 1.f / std::sqrt(128.f);
    auto *const *statePtrs = static_cast<float *const *>(deviceSpec);
    fastllm_strata_gdn::IndirectRequests batch{
        static_cast<const float *>(qkv.cudaData),
        static_cast<const half *>(alpha.cudaData),
        static_cast<const half *>(beta.cudaData),
        static_cast<const half *>(z.cudaData),
        statePtrs,
        static_cast<half *>(output.cudaData),
        size_t(qkvChannels), size_t(gateChannels), size_t(gateChannels),
        valueHeads
    };
    if (TryTiledGdn(batch, count, static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), static_cast<const float *>(norm.cudaData),
                    keyHeads, valueHeads, recurrentEps, normEps, invHead, tiledOutput)) return true;
    fastllm_strata_gdn::step_norm_kernel<2, false, fastllm_strata_gdn::IndirectRequests><<<
        dim3(valueHeads, count), dim3(128, 2), 0, cudaStreamPerThread>>>(
        batch, static_cast<const float *>(aLog.cudaData),
        static_cast<const float *>(dtBias.cudaData),
        static_cast<const float *>(norm.cudaData),
        keyHeads, valueHeads, recurrentEps, normEps, invHead, tiledOutput);
    return cudaGetLastError() == cudaSuccess;
}

bool FillBatchConv1DSpec(void *hostOut, const std::vector<GdnSeqConvRow> &rows,
                         int totalRows, int channels, int device) {
    using namespace fastllm;
    const int count = int(rows.size());
    if (!hostOut || count <= 0 || count > 65535 || channels <= 0) return false;
    auto *dst = static_cast<Qwen4BatchConv1DItem *>(hostOut);
    for (int i = 0; i < count; ++i) {
        const auto &it = rows[i];
        if (!it.convState || !Qwen4DenseCudaTensor(*it.convState, device) ||
            it.convState->dataType != FLOAT32 || it.convState->Count(0) != uint64_t(channels) * 4 ||
            (reinterpret_cast<uintptr_t>(it.convState->cudaData) & 15u) != 0u ||
            it.seqLen <= 0 || it.seqLen > 8 || it.startRow < 0 || it.startRow + it.seqLen > totalRows)
            return false;
        half *capPtr = nullptr;
        if (it.convCapture) {
            if (!Qwen4DenseCudaTensor(*it.convCapture, device) || it.convCapture->dataType != FLOAT16 ||
                it.convCapture->dims != std::vector<int>({1, it.seqLen, channels})) return false;
            capPtr = static_cast<half *>(it.convCapture->cudaData);
        }
        dst[i] = {static_cast<float *>(it.convState->cudaData), capPtr, it.startRow, it.seqLen};
    }
    return true;
}

// A shape-keyed verification graph can only capture a kernel that reloads request pointers.
static bool SupportsIndirectGdnSequence(int count) {
    return count > 0 && count <= 65535 && FastllmCudaRuntimeArch() >= 70;
}

bool FillBatchGdnSeqSpec(void *hostOut, const std::vector<GdnSeqCaptureRow> &rows,
                         int totalRows, GdnHeads heads, DataType alphaType, int device) {
    using namespace fastllm;
    const int count = int(rows.size());
    if (!hostOut || !SupportsIndirectGdnSequence(count) ||
        heads.keyDim != 128 || heads.valueDim != 128) return false;
    auto *dst = static_cast<Qwen4BatchGdnSeqItem *>(hostOut);
    for (int i = 0; i < count; ++i) {
        const auto &it = rows[i];
        if (!it.state || !it.updates ||
            !Qwen4DenseCudaTensor(*it.state, device) ||
            !Qwen4DenseCudaTensor(*it.updates, device) ||
            it.state->dataType != FLOAT32 || it.updates->dataType != FLOAT32 ||
            it.state->dims != std::vector<int>({1, heads.values, 128, 128}) ||
            it.updates->dims != std::vector<int>({1, it.seqLen, heads.values, 257}) ||
            it.seqLen <= 0 || it.startRow < 0 || it.startRow + it.seqLen > totalRows) return false;
        float *nextPtr = nullptr;
        if (it.nextState) {
            if (!Qwen4DenseCudaTensor(*it.nextState, device) || it.nextState->dataType != FLOAT32 ||
                it.nextState->dims != std::vector<int>({1, heads.values, 128, 128})) return false;
            nextPtr = static_cast<float *>(it.nextState->cudaData);
        }
        const float *pendPtr = nullptr;
        int pendCount = 0;
        if (it.pendingCommitted > 0) {
            if (!it.pendingUpdates || !Qwen4DenseCudaTensor(*it.pendingUpdates, device) ||
                it.pendingUpdates->dataType != FLOAT32 || it.pendingUpdates->dims.size() != 4 ||
                it.pendingUpdates->dims[0] != 1 || it.pendingUpdates->dims[1] < it.pendingCommitted ||
                it.pendingUpdates->dims[2] != heads.values || it.pendingUpdates->dims[3] != 257 ||
                it.pendingUpdates->cudaData == it.updates->cudaData) return false;
            pendPtr = static_cast<const float *>(it.pendingUpdates->cudaData);
            pendCount = it.pendingCommitted;
        }
        void *aCap = nullptr, *bCap = nullptr;
        if (it.alphaCapture) {
            if (!Qwen4DenseCudaTensor(*it.alphaCapture, device) ||
                it.alphaCapture->dataType != alphaType ||
                it.alphaCapture->dims != std::vector<int>({1, it.seqLen, heads.values})) return false;
            aCap = it.alphaCapture->cudaData;
        }
        if (it.betaCapture) {
            if (!Qwen4DenseCudaTensor(*it.betaCapture, device) ||
                it.betaCapture->dataType != alphaType ||
                it.betaCapture->dims != std::vector<int>({1, it.seqLen, heads.values})) return false;
            bCap = it.betaCapture->cudaData;
        }
        dst[i] = {
            static_cast<float *>(it.state->cudaData),
            nextPtr,
            static_cast<float *>(it.updates->cudaData),
            aCap, bCap, pendPtr, it.startRow, it.seqLen, pendCount
        };
    }
    return true;
}

bool LaunchBatchGdnConv1DIndirect(const Data &qkv, const Data &weight,
                                  const void *deviceSpec, int count, int maxSeq,
                                  Data &output) {
    using namespace fastllm;
    if (!deviceSpec || count <= 0 || count > 65535 || maxSeq <= 0 || maxSeq > 8)
        return false;
    const int device = FastllmCudaGetDevice();
    if (!Qwen4DenseCudaTensor(qkv, device) || !Qwen4DenseCudaTensor(weight, device) ||
        !Qwen4DenseCudaTensor(output, device)) return false;
    if (qkv.dataType != FLOAT16 || weight.dataType != FLOAT32 || output.dataType != FLOAT32 ||
        qkv.dims.size() != 3 || qkv.dims[0] != 1 || output.dims != qkv.dims) return false;
    const int channels = qkv.dims[2];
    if (channels <= 0 || weight.Count(0) != uint64_t(channels) * 4 ||
        (reinterpret_cast<uintptr_t>(weight.cudaData) & 15u) != 0u) return false;

    const Qwen4BatchConv1DSpecPtr specPtr{static_cast<const Qwen4BatchConv1DItem *>(deviceSpec), count};
    const dim3 grid1((channels + 63) / 64, count);
    bool launchedPdl1 = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
    if (FastllmCudaRuntimeArch() >= 90) {
        cudaLaunchAttribute attr{};
        attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
        attr.val.programmaticStreamSerializationAllowed = 1;
        cudaLaunchConfig_t cfg{};
        cfg.gridDim = grid1;
        cfg.blockDim = dim3(64);
        cfg.dynamicSmemBytes = 0;
        cfg.stream = cudaStreamPerThread;
        cfg.attrs = &attr;
        cfg.numAttrs = 1;
        launchedPdl1 = (cudaLaunchKernelEx(&cfg,
            CausalDepthwiseConv1DPrefillBatchSingleTileKernel<true, Qwen4BatchConv1DSpecPtr>,
            static_cast<const half *>(qkv.cudaData), static_cast<const float *>(weight.cudaData),
            specPtr, static_cast<float *>(output.cudaData), channels) == cudaSuccess);
    }
#endif
    if (!launchedPdl1) {
        CausalDepthwiseConv1DPrefillBatchSingleTileKernel<false, Qwen4BatchConv1DSpecPtr>
            <<<grid1, 64, 0, cudaStreamPerThread>>>(
            static_cast<const half *>(qkv.cudaData), static_cast<const float *>(weight.cudaData),
            specPtr, static_cast<float *>(output.cudaData), channels);
    }
    return cudaGetLastError() == cudaSuccess;
}

bool LaunchBatchGdnCaptureUpdatesIndirect(const Data &qkv, const Data &alpha, const Data &beta,
                                          const Data &aLog, const Data &dtBias,
                                          const void *deviceSpec, int count,
                                          Data &output, int keyHeads, int valueHeads, float recurrentEps) {
    using namespace fastllm;
    if (!deviceSpec || !SupportsIndirectGdnSequence(count))
        return false;
    const int device = FastllmCudaGetDevice();
    for (const Data *d : {&qkv, &alpha, &beta, &aLog, &dtBias, static_cast<const Data *>(&output)})
        if (!Qwen4DenseCudaTensor(*d, device)) return false;
    if (keyHeads <= 0 || valueHeads <= 0 || (valueHeads % keyHeads) != 0 ||
        qkv.dataType != FLOAT32 || aLog.dataType != FLOAT32 || dtBias.dataType != FLOAT32 ||
        output.dataType != FLOAT32 || alpha.dataType != beta.dataType ||
        (alpha.dataType != FLOAT32 && alpha.dataType != FLOAT16 && alpha.dataType != BFLOAT16))
        return false;
    const Qwen4BatchGdnSeqSpecPtr specPtr{static_cast<const Qwen4BatchGdnSeqItem *>(deviceSpec), count};
    const float inverseHead = 1.0f / std::sqrt(128.0f);
    auto launch = [&](auto *typedAlpha) {
        using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedAlpha)>>;
        auto runV = [&](auto vtTag) {
            constexpr int VT = decltype(vtTag)::value;
            constexpr int KG = 128 / VT;
            const dim3 grid(valueHeads * (128 / VT), count);
            bool pdlOk = false;
#if !defined(USE_ROCM) && CUDART_VERSION >= 12000
            if (FastllmCudaRuntimeArch() >= 90) {
                cudaLaunchAttribute attr{};
                attr.id = cudaLaunchAttributeProgrammaticStreamSerialization;
                attr.val.programmaticStreamSerializationAllowed = 1;
                cudaLaunchConfig_t cfg{};
                cfg.gridDim = grid;
                cfg.blockDim = dim3(VT, KG);
                cfg.dynamicSmemBytes = 0;
                cfg.stream = cudaStreamPerThread;
                cfg.attrs = &attr;
                cfg.numAttrs = 1;
                pdlOk = (cudaLaunchKernelEx(&cfg,
                    Qwen4GatedDeltaRuleSequenceRegBatchKernel<T, VT, KG, true, Qwen4BatchGdnSeqSpecPtr>,
                    static_cast<const float *>(qkv.cudaData), typedAlpha,
                    static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), specPtr, static_cast<float *>(output.cudaData),
                    keyHeads, valueHeads, recurrentEps, inverseHead) == cudaSuccess);
            }
#endif
            if (!pdlOk) {
                Qwen4GatedDeltaRuleSequenceRegBatchKernel<T, VT, KG, false, Qwen4BatchGdnSeqSpecPtr>
                    <<<grid, dim3(VT, KG), 0, cudaStreamPerThread>>>(
                    static_cast<const float *>(qkv.cudaData), typedAlpha,
                    static_cast<const T *>(beta.cudaData), static_cast<const float *>(aLog.cudaData),
                    static_cast<const float *>(dtBias.cudaData), specPtr, static_cast<float *>(output.cudaData),
                    keyHeads, valueHeads, recurrentEps, inverseHead);
            }
        };
        runV(std::integral_constant<int, 32>{});
    };
    if (alpha.dataType == FLOAT32) launch(static_cast<const float *>(alpha.cudaData));
    else if (alpha.dataType == FLOAT16) launch(static_cast<const half *>(alpha.cudaData));
    else launch(static_cast<const __nv_bfloat16 *>(alpha.cudaData));
    return cudaGetLastError() == cudaSuccess;
}

} // namespace fastllm::qwen4

namespace {
__global__ void Qwen4MoeJoinFloat16VecKernel(const float4 *__restrict__ routed,
                                             const float4 *__restrict__ shared,
                                             uint2 *__restrict__ output, int vectors) {
    const int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < vectors) {
        const float4 a = routed[i];
        const float4 b = shared[i];
        const half2 lo = __floats2half2_rn(a.x + b.x, a.y + b.y);
        const half2 hi = __floats2half2_rn(a.z + b.z, a.w + b.w);
        uint2 packed;
        packed.x = *reinterpret_cast<const unsigned int *>(&lo);
        packed.y = *reinterpret_cast<const unsigned int *>(&hi);
        output[i] = packed;
    }
}

__global__ void Qwen4MoeJoinFloat16Kernel(const float *__restrict__ routed,
                                          const float *__restrict__ shared,
                                          half *__restrict__ output, int count) {
    const int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < count) {
        output[i] = __float2half_rn(routed[i] + shared[i]);
    }
}
} // namespace

bool FastllmCudaQwen4MoeJoinFloat16(const float *routed, const float *shared,
                                    void *output, int count) {
    if (!routed || !shared || !output || count <= 0 ||
        output == routed || output == shared) return false;
    if ((count & 3) == 0 &&
        (reinterpret_cast<uintptr_t>(routed) & 15) == 0 &&
        (reinterpret_cast<uintptr_t>(shared) & 15) == 0 &&
        (reinterpret_cast<uintptr_t>(output) & 7) == 0) {
        const int vectors = count >> 2;
        Qwen4MoeJoinFloat16VecKernel<<<(vectors + 255) / 256, 256, 0, cudaStreamPerThread>>>(
            reinterpret_cast<const float4 *>(routed),
            reinterpret_cast<const float4 *>(shared),
            reinterpret_cast<uint2 *>(output), vectors);
    } else {
        Qwen4MoeJoinFloat16Kernel<<<(count + 255) / 256, 256, 0, cudaStreamPerThread>>>(
            routed, shared, static_cast<half *>(output), count);
    }
    return cudaPeekAtLastError() == cudaSuccess;
}

// =========================================================================
// TP4 Fast P2P AllReduce (Small Exact FP16 Decode + Large DMA-Push INT8 Prefill)
// + 4-Way TP Row-Sharded Qwen4QSASelect
// =========================================================================
namespace {
__global__ void Qwen4Tp4P2PSmallFp16ReduceKernel(
    const half2 * __restrict__ p0, const half2 * __restrict__ p1,
    const half2 * __restrict__ p2, const half2 * __restrict__ p3,
    half2 * __restrict__ dst, int nHalf2) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < nHalf2) {
        float2 a = __half22float2(p0[i]);
        float2 b = __half22float2(p1[i]);
        float2 c = __half22float2(p2[i]);
        float2 d = __half22float2(p3[i]);
        dst[i] = __floats2half2_rn(a.x + b.x + c.x + d.x, a.y + b.y + c.y + d.y);
    }
}

__global__ void Qwen4Tp4QuantGroup128Kernel(const half * __restrict__ src, int8_t * __restrict__ q, half * __restrict__ scales, int nGroups) {
    int g = blockIdx.x * 4 + (threadIdx.x >> 5);
    if (g >= nGroups) return;
    int lane = threadIdx.x & 31;
    uint2 raw = __ldg(reinterpret_cast<const uint2 *>(src + size_t(g) * 128) + lane);
    half2 a = *reinterpret_cast<const half2 *>(&raw.x);
    half2 b = *reinterpret_cast<const half2 *>(&raw.y);
    float f0 = __half2float(a.x), f1 = __half2float(a.y), f2 = __half2float(b.x), f3 = __half2float(b.y);
    float mx = fmaxf(fmaxf(fabsf(f0), fabsf(f1)), fmaxf(fabsf(f2), fabsf(f3)));
#pragma unroll
    for (int off = 16; off > 0; off >>= 1) mx = fmaxf(mx, __shfl_xor_sync(0xffffffffu, mx, off));
    float sc = mx > 1e-7f ? (mx / 127.0f) : 1.0f;
    float inv = mx > 1e-7f ? (127.0f / mx) : 0.0f;
    if (lane == 0) scales[g] = __float2half(sc);
    uint32_t packed = ((uint32_t)(uint8_t)(int8_t)__float2int_rn(f0 * inv)) |
                      (((uint32_t)(uint8_t)(int8_t)__float2int_rn(f1 * inv)) << 8) |
                      (((uint32_t)(uint8_t)(int8_t)__float2int_rn(f2 * inv)) << 16) |
                      (((uint32_t)(uint8_t)(int8_t)__float2int_rn(f3 * inv)) << 24);
    reinterpret_cast<uint32_t *>(q + size_t(g) * 128)[lane] = packed;
}

__global__ void Qwen4Tp4LocalInt8Reduce4Fp16LocalKernel(
    const half * __restrict__ localSrc,
    const uint8_t * __restrict__ r0,
    const uint8_t * __restrict__ r1,
    const uint8_t * __restrict__ r2,
    uint8_t * __restrict__ outRed,
    half * __restrict__ outFp16Slice,
    size_t sliceQBytes, int nGroups) {
    int g = blockIdx.x * 4 + (threadIdx.x >> 5);
    if (g >= nGroups) return;
    int lane = threadIdx.x & 31;
    uint2 raw = __ldg(reinterpret_cast<const uint2 *>(localSrc + size_t(g) * 128) + lane);
    half2 a = *reinterpret_cast<const half2 *>(&raw.x);
    half2 b = *reinterpret_cast<const half2 *>(&raw.y);
    float sc0 = __half2float(__ldg(reinterpret_cast<const half *>(r0 + sliceQBytes) + g));
    float sc1 = __half2float(__ldg(reinterpret_cast<const half *>(r1 + sliceQBytes) + g));
    float sc2 = __half2float(__ldg(reinterpret_cast<const half *>(r2 + sliceQBytes) + g));
    uint32_t p0 = __ldg(reinterpret_cast<const uint32_t *>(r0 + size_t(g) * 128) + lane);
    uint32_t p1 = __ldg(reinterpret_cast<const uint32_t *>(r1 + size_t(g) * 128) + lane);
    uint32_t p2 = __ldg(reinterpret_cast<const uint32_t *>(r2 + size_t(g) * 128) + lane);
    float f[4] = { __half2float(a.x), __half2float(a.y), __half2float(b.x), __half2float(b.y) };
#pragma unroll
    for (int k = 0; k < 4; ++k) {
        f[k] += (int8_t)((p0 >> (k * 8)) & 0xFF) * sc0 +
                (int8_t)((p1 >> (k * 8)) & 0xFF) * sc1 +
                (int8_t)((p2 >> (k * 8)) & 0xFF) * sc2;
    }
    half2 h0 = __floats2half2_rn(f[0], f[1]);
    half2 h1 = __floats2half2_rn(f[2], f[3]);
    reinterpret_cast<uint2 *>(outFp16Slice + size_t(g) * 128)[lane] = make_uint2(
        *reinterpret_cast<uint32_t *>(&h0), *reinterpret_cast<uint32_t *>(&h1));
    if (!outRed) return;
    float mx = fmaxf(fmaxf(fabsf(f[0]), fabsf(f[1])), fmaxf(fabsf(f[2]), fabsf(f[3])));
#pragma unroll
    for (int off = 16; off > 0; off >>= 1) mx = fmaxf(mx, __shfl_xor_sync(0xffffffffu, mx, off));
    float sc = mx > 1e-7f ? (mx / 127.0f) : 1.0f;
    float inv = mx > 1e-7f ? (127.0f / mx) : 0.0f;
    if (lane == 0) reinterpret_cast<half *>(outRed + sliceQBytes)[g] = __float2half(sc);
    uint32_t outP = ((uint32_t)(uint8_t)(int8_t)__float2int_rn(f[0] * inv)) |
                    (((uint32_t)(uint8_t)(int8_t)__float2int_rn(f[1] * inv)) << 8) |
                    (((uint32_t)(uint8_t)(int8_t)__float2int_rn(f[2] * inv)) << 16) |
                    (((uint32_t)(uint8_t)(int8_t)__float2int_rn(f[3] * inv)) << 24);
    reinterpret_cast<uint32_t *>(outRed + size_t(g) * 128)[lane] = outP;
}

__global__ void Qwen4Tp4LocalInt8Dequant1Kernel(
    const uint8_t * __restrict__ buf, half * __restrict__ dst,
    size_t sliceQBytes, int nGroups) {
    int g = blockIdx.x * 4 + (threadIdx.x >> 5);
    if (g >= nGroups) return;
    int lane = threadIdx.x & 31;
    float sc = __half2float(__ldg(reinterpret_cast<const half *>(buf + sliceQBytes) + g));
    uint32_t p = __ldg(reinterpret_cast<const uint32_t *>(buf + size_t(g) * 128) + lane);
    half2 h0 = __floats2half2_rn((int8_t)(p & 0xFF) * sc, (int8_t)((p >> 8) & 0xFF) * sc);
    half2 h1 = __floats2half2_rn((int8_t)((p >> 16) & 0xFF) * sc, (int8_t)((p >> 24) & 0xFF) * sc);
    reinterpret_cast<uint2 *>(dst + size_t(g) * 128)[lane] = make_uint2(
        *reinterpret_cast<uint32_t *>(&h0), *reinterpret_cast<uint32_t *>(&h1));
}

// M11A: Fused 3-peer INT8->FP16 dequant for SP-HC AllGatherFinish (eliminates 2x kernel launches & inter-peer gaps!)
__global__ void Qwen4Tp4LocalInt8Dequant3Kernel(
    const uint8_t * __restrict__ b0, half * __restrict__ d0,
    const uint8_t * __restrict__ b1, half * __restrict__ d1,
    const uint8_t * __restrict__ b2, half * __restrict__ d2,
    size_t sliceQBytes, int nGroups) {
    int g = blockIdx.x * 4 + (threadIdx.x >> 5);
    if (g >= nGroups) return;
    int lane = threadIdx.x & 31;
    auto deq = [&](const uint8_t *buf, half *dst) {
        float sc = __half2float(__ldg(reinterpret_cast<const half *>(buf + sliceQBytes) + g));
        uint32_t p = __ldg(reinterpret_cast<const uint32_t *>(buf + size_t(g) * 128) + lane);
        half2 h0 = __floats2half2_rn((int8_t)(p & 0xFF) * sc, (int8_t)((p >> 8) & 0xFF) * sc);
        half2 h1 = __floats2half2_rn((int8_t)((p >> 16) & 0xFF) * sc, (int8_t)((p >> 24) & 0xFF) * sc);
        reinterpret_cast<uint2 *>(dst + size_t(g) * 128)[lane] = make_uint2(
            *reinterpret_cast<uint32_t *>(&h0), *reinterpret_cast<uint32_t *>(&h1));
    };
    deq(b0, d0);
    deq(b1, d1);
    deq(b2, d2);
}

struct Qwen4Tp4P2PState {
    std::mutex mu;
    bool inited = false;
    bool available = false;
    int devs[4] = {-1, -1, -1, -1};
    // Small FP16 decode ping-pong buffers (2 slots so consecutive calls never race!)
    half *smallBuf[2][4] = {};
    cudaEvent_t evSmallReady[2][4] = {};
    cudaEvent_t evSmallDone[2][4] = {};
    int smallGen[4] = {0, 0, 0, 0};
    // M12C-2: 3-slot INT8 DMA-push prefill buffers (enables 4/8-sub SP-HC with zero slot collision!)
    static constexpr int kLargeSlots = 3;
    size_t largeSliceCap = 0;
    uint8_t *dSend[kLargeSlots][4][4] = {};
    uint8_t *dRecv[kLargeSlots][4][4] = {};
    uint8_t *dRed[kLargeSlots][4] = {};
    cudaStream_t dmaStream[4] = {};
    cudaStream_t dmaAgStream[4] = {};
    cudaStream_t arCompStream[4] = {};
    cudaStream_t agCompStream[4] = {};
    cudaEvent_t evArBlockReady[4] = {};
    cudaEvent_t evArTileDone[kLargeSlots][4] = {};
    cudaEvent_t evQuantReady[4][3] = {};
    cudaEvent_t evRedReady[4] = {};
    cudaEvent_t evAgQuantReady[kLargeSlots][4] = {};
    cudaEvent_t evPush1[4] = {};
    cudaEvent_t evPush2Peer[4][4] = {};
    cudaEvent_t evDequantDone[kLargeSlots][4] = {};
    int largeGen[4] = {0, 0, 0, 0};
    std::atomic<bool> largeSlotUsed[kLargeSlots][4] = {};
    // M10B-4 / M12B Sequence-Parallel HC (SP-HC) 3-slot events & peer pointers
    cudaEvent_t evSpHcReady[kLargeSlots][4] = {};
    cudaEvent_t evSpPush1[kLargeSlots][4] = {};
    cudaEvent_t evSpPush2Peer[kLargeSlots][4][4] = {};
    cudaEvent_t evLogitsPush[4] = {};
    void *spPeerDst[kLargeSlots][4] = {};
    // TP4 QSA Select shared buffers
    size_t qsaSelCap = 0;
    int32_t *dQsaSel[4] = {};
    cudaEvent_t evQsaLocalReady[4] = {};
    cudaEvent_t evQsaPush[4] = {};
    cudaEvent_t evQsaDone[4] = {};
    bool qsaUsedOnce[4] = {false, false, false, false};
    // M13-E Pair-Split-KV P2P exchange state (+ Wave 2b-1b 4-quarter pipelined events)
    void *pairPeerDst0[4] = {};
    void *pairPeerDst1[4] = {};
    void *pairPeerDst2[4] = {};
    cudaEvent_t evPairReady[4] = {};
    cudaEvent_t evPairPush[4] = {};
    cudaEvent_t evPairQPush[4][4] = {};
    cudaEvent_t evPairOReady[4][4] = {};
    cudaEvent_t evPairOPush[4][4] = {};
};
static Qwen4Tp4P2PState g_qwen4Tp4P2P;

static bool EnsureQwen4Tp4P2PInit(const int *devices4) {
    std::lock_guard<std::mutex> lock(g_qwen4Tp4P2P.mu);
    if (g_qwen4Tp4P2P.inited) {
        return g_qwen4Tp4P2P.available &&
               g_qwen4Tp4P2P.devs[0] == devices4[0] && g_qwen4Tp4P2P.devs[1] == devices4[1] &&
               g_qwen4Tp4P2P.devs[2] == devices4[2] && g_qwen4Tp4P2P.devs[3] == devices4[3];
    }
    g_qwen4Tp4P2P.inited = true;
    int prevDev = -1;
    cudaGetDevice(&prevDev);
    bool ok = true;
    for (int i = 0; i < 4; ++i) g_qwen4Tp4P2P.devs[i] = devices4[i];
    for (int i = 0; i < 4 && ok; ++i) {
        if (cudaSetDevice(devices4[i]) != cudaSuccess) { ok = false; break; }
        for (int j = 0; j < 4; ++j) {
            if (i == j) continue;
            int can = 0;
            if (cudaDeviceCanAccessPeer(&can, devices4[i], devices4[j]) != cudaSuccess || !can) {
                ok = false; break;
            }
            cudaError_t rc = cudaDeviceEnablePeerAccess(devices4[j], 0);
            if (rc != cudaSuccess && rc != cudaErrorPeerAccessAlreadyEnabled) {
                cudaGetLastError(); ok = false; break;
            }
            if (rc == cudaErrorPeerAccessAlreadyEnabled) cudaGetLastError();
        }
        if (!ok) break;
        for (int s = 0; s < 2; ++s) {
            if (cudaMalloc(&g_qwen4Tp4P2P.smallBuf[s][i], 65536 * sizeof(half)) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evSmallReady[s][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evSmallDone[s][i], cudaEventDisableTiming) != cudaSuccess) {
                ok = false; break;
            }
        }
        int leastPrio = 0, highPrio = 0;
        cudaDeviceGetStreamPriorityRange(&leastPrio, &highPrio);
        if (ok && (cudaStreamCreateWithFlags(&g_qwen4Tp4P2P.dmaStream[i], cudaStreamNonBlocking) != cudaSuccess ||
                   cudaStreamCreateWithFlags(&g_qwen4Tp4P2P.dmaAgStream[i], cudaStreamNonBlocking) != cudaSuccess ||
                   cudaStreamCreateWithPriority(&g_qwen4Tp4P2P.arCompStream[i], cudaStreamNonBlocking, highPrio) != cudaSuccess ||
                   cudaStreamCreateWithPriority(&g_qwen4Tp4P2P.agCompStream[i], cudaStreamNonBlocking, highPrio) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evArBlockReady[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evQuantReady[i][0], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evQuantReady[i][1], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evQuantReady[i][2], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evRedReady[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPush1[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evQsaLocalReady[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evQsaPush[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evQsaDone[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPairReady[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPairPush[i], cudaEventDisableTiming) != cudaSuccess ||
                   cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evLogitsPush[i], cudaEventDisableTiming) != cudaSuccess)) {
            ok = false;
        }
        for (int j = 0; j < 4 && ok; ++j) {
            if (cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPush2Peer[i][j], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPairQPush[j][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPairOReady[j][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evPairOPush[j][i], cudaEventDisableTiming) != cudaSuccess) {
                ok = false;
            }
            for (int s = 0; s < Qwen4Tp4P2PState::kLargeSlots && ok; ++s) {
                if (cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evSpPush2Peer[s][i][j], cudaEventDisableTiming) != cudaSuccess) {
                    ok = false;
                }
            }
        }
        for (int s = 0; s < Qwen4Tp4P2PState::kLargeSlots && ok; ++s) {
            if (cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evArTileDone[s][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evDequantDone[s][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evSpHcReady[s][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evSpPush1[s][i], cudaEventDisableTiming) != cudaSuccess ||
                cudaEventCreateWithFlags(&g_qwen4Tp4P2P.evAgQuantReady[s][i], cudaEventDisableTiming) != cudaSuccess) {
                ok = false;
            }
        }
    }
    if (prevDev >= 0) cudaSetDevice(prevDev);
    g_qwen4Tp4P2P.available = ok;
    if (ok) {
        printf("[Qwen4 TP4] Fast PIX P2P AllReduce (FP16 decode + INT8 DMA-push prefill) & TP4 QSA Select enabled!\n");
        fflush(stdout);
    }
    return ok;
}

static bool EnsureQwen4Tp4LargeBuffers(size_t needSliceBytes,
                                       void (*barrierFn)(void *) = nullptr, void *barrierCtx = nullptr) {
    if (g_qwen4Tp4P2P.largeSliceCap >= needSliceBytes) return true;
    if (barrierFn) barrierFn(barrierCtx);
    bool ok = true;
    {
        std::lock_guard<std::mutex> lock(g_qwen4Tp4P2P.mu);
        if (g_qwen4Tp4P2P.largeSliceCap < needSliceBytes) {
            int prevDev = -1;
            cudaGetDevice(&prevDev);
            // Sync all 4 GPUs first so no peer dmaStream still accesses old buffers.
            for (int r = 0; r < 4; ++r) {
                cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
                cudaDeviceSynchronize();
            }
            auto freeAllLarge = [&]() {
                for (int r = 0; r < 4; ++r) {
                    cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
                    for (int sl = 0; sl < Qwen4Tp4P2PState::kLargeSlots; ++sl) {
                        if (g_qwen4Tp4P2P.dRed[sl][r]) cudaFree(g_qwen4Tp4P2P.dRed[sl][r]);
                        g_qwen4Tp4P2P.dRed[sl][r] = nullptr;
                        for (int s = 0; s < 4; ++s) {
                            if (g_qwen4Tp4P2P.dSend[sl][r][s]) cudaFree(g_qwen4Tp4P2P.dSend[sl][r][s]);
                            if (g_qwen4Tp4P2P.dRecv[sl][r][s]) cudaFree(g_qwen4Tp4P2P.dRecv[sl][r][s]);
                            g_qwen4Tp4P2P.dSend[sl][r][s] = nullptr;
                            g_qwen4Tp4P2P.dRecv[sl][r][s] = nullptr;
                        }
                        g_qwen4Tp4P2P.largeSlotUsed[sl][r].store(false, std::memory_order_release);
                    }
                    g_qwen4Tp4P2P.largeGen[r] = 0;
                }
                g_qwen4Tp4P2P.largeSliceCap = 0;
            };
            freeAllLarge();
            for (int r = 0; r < 4 && ok; ++r) {
                cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
                for (int sl = 0; sl < Qwen4Tp4P2PState::kLargeSlots && ok; ++sl) {
                    if (cudaMalloc(&g_qwen4Tp4P2P.dRed[sl][r], needSliceBytes) != cudaSuccess) {
                        cudaGetLastError();
                        ok = false;
                        break;
                    }
                    for (int s = 0; s < 4 && ok; ++s) {
                        if (s == r) continue;
                        if (cudaMalloc(&g_qwen4Tp4P2P.dSend[sl][r][s], needSliceBytes) != cudaSuccess ||
                            cudaMalloc(&g_qwen4Tp4P2P.dRecv[sl][r][s], needSliceBytes) != cudaSuccess) {
                            cudaGetLastError();
                            ok = false;
                        }
                    }
                }
            }
            if (ok) {
                g_qwen4Tp4P2P.largeSliceCap = needSliceBytes;
            } else {
                freeAllLarge();
            }
            if (prevDev >= 0) cudaSetDevice(prevDev);
        }
        ok = (g_qwen4Tp4P2P.largeSliceCap >= needSliceBytes);
    }
    if (barrierFn) barrierFn(barrierCtx);
    return ok;
}

static bool EnsureQwen4Tp4QsaBuffers(size_t needElems) {
    std::lock_guard<std::mutex> lock(g_qwen4Tp4P2P.mu);
    if (g_qwen4Tp4P2P.qsaSelCap >= needElems) return true;
    int prevDev = -1;
    cudaGetDevice(&prevDev);
    for (int r = 0; r < 4; ++r) {
        cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
        cudaDeviceSynchronize();
    }
    auto freeAllQsa = [&]() {
        for (int r = 0; r < 4; ++r) {
            cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
            if (g_qwen4Tp4P2P.dQsaSel[r]) cudaFree(g_qwen4Tp4P2P.dQsaSel[r]);
            g_qwen4Tp4P2P.dQsaSel[r] = nullptr;
            g_qwen4Tp4P2P.qsaUsedOnce[r] = false;
        }
        g_qwen4Tp4P2P.qsaSelCap = 0;
    };
    freeAllQsa();
    bool ok = true;
    for (int r = 0; r < 4 && ok; ++r) {
        cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
        if (cudaMalloc(&g_qwen4Tp4P2P.dQsaSel[r], needElems * sizeof(int32_t)) != cudaSuccess) {
            cudaGetLastError();
            ok = false;
        }
    }
    if (ok) {
        g_qwen4Tp4P2P.qsaSelCap = needElems;
    } else {
        freeAllQsa();
    }
    if (prevDev >= 0) cudaSetDevice(prevDev);
    return ok;
}
} // namespace

bool FastllmCudaQwen4Tp4P2PAllReduce(int rank, const int *devices4, void *data, int count, int dataType,
                                     void (*barrierFn)(void *), void *barrierCtx) {
    static const bool enabled = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_P2P_AR");
        return !(e && e[0] == '0');
    }();
    static const bool int8Prefill = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_INT8_AR");
        return !(e && e[0] == '0');
    }();
    if (!enabled || !devices4 || !data || !barrierFn || rank < 0 || rank >= 4 ||
        dataType != int(fastllm::DataType::FLOAT16)) {
        return false;
    }
    const bool isSmall = (count > 0 && count <= 65536 && (count & 1) == 0);
    const bool isLarge = (int8Prefill && count >= 1048576 && (count % 512) == 0);
    if (!isSmall && !isLarge) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;

    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;

    if (isSmall) {
        const int gen = g_qwen4Tp4P2P.smallGen[rank]++;
        const int slot = gen & 1;
        const bool hadPrev = (gen >= 2);
        if (hadPrev) {
            for (int o = 0; o < 4; ++o) {
                if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSmallDone[slot][o], 0);
            }
        }
        cudaMemcpyAsync(g_qwen4Tp4P2P.smallBuf[slot][rank], data, size_t(count) * sizeof(half),
                        cudaMemcpyDeviceToDevice, stream);
        cudaEventRecord(g_qwen4Tp4P2P.evSmallReady[slot][rank], stream);
        barrierFn(barrierCtx);
        for (int o = 0; o < 4; ++o) {
            if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSmallReady[slot][o], 0);
        }
        const int nHalf2 = count >> 1;
        Qwen4Tp4P2PSmallFp16ReduceKernel<<<(nHalf2 + 255) / 256, 256, 0, stream>>>(
            reinterpret_cast<const half2 *>(g_qwen4Tp4P2P.smallBuf[slot][0]),
            reinterpret_cast<const half2 *>(g_qwen4Tp4P2P.smallBuf[slot][1]),
            reinterpret_cast<const half2 *>(g_qwen4Tp4P2P.smallBuf[slot][2]),
            reinterpret_cast<const half2 *>(g_qwen4Tp4P2P.smallBuf[slot][3]),
            reinterpret_cast<half2 *>(data), nHalf2);
        cudaEventRecord(g_qwen4Tp4P2P.evSmallDone[slot][rank], stream);
        barrierFn(barrierCtx);
        return cudaPeekAtLastError() == cudaSuccess;
    }

    // Large Ping-Pong DMA-Push INT8 AllReduce:
    // - 2 slots eliminate the 3rd CPU barrier & cross-GPU evDequantDone stall.
    // - Skips quantizing local slice (reads FP16 directly in Reduce4 -> -25% Quant & higher accuracy).
    // - Per-peer evPush2Peer overlaps Dequant1 with remaining Phase-2 DMAs.
    const int nGroups = count >> 7;
    const int sliceGroups = nGroups >> 2;
    const size_t sliceQBytes = size_t(sliceGroups) * 128;
    const size_t sliceSBytes = size_t(sliceGroups) * sizeof(half);
    const size_t slicePackBytes = sliceQBytes + sliceSBytes;
    if (!EnsureQwen4Tp4LargeBuffers(slicePackBytes, barrierFn, barrierCtx)) return false;

    const int gen = g_qwen4Tp4P2P.largeGen[rank]++;
    const int sl = gen & 1;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    for (int o = 0; o < 4; ++o) {
        if (g_qwen4Tp4P2P.largeSlotUsed[sl][o].load(std::memory_order_acquire)) {
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evDequantDone[sl][o], 0);
        }
    }
    const half *srcHalf = reinterpret_cast<const half *>(data);
    half *dstHalf = reinterpret_cast<half *>(data);
    const int quantBlocks = (sliceGroups + 3) / 4;
    for (int step = 1; step < 4; ++step) {
        int dst = (rank + step) & 3;
        uint8_t *buf = g_qwen4Tp4P2P.dSend[sl][rank][dst];
        Qwen4Tp4QuantGroup128Kernel<<<quantBlocks, 128, 0, stream>>>(
            srcHalf + size_t(dst) * sliceGroups * 128,
            reinterpret_cast<int8_t *>(buf), reinterpret_cast<half *>(buf + sliceQBytes), sliceGroups);
        cudaEventRecord(g_qwen4Tp4P2P.evQuantReady[rank][step - 1], stream);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQuantReady[rank][step - 1], 0);
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dRecv[sl][dst][rank], devices4[dst],
                            buf, myDev, slicePackBytes, dmaStream);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evPush1[rank], dmaStream);
    barrierFn(barrierCtx);

    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPush1[o], 0);
    }
    const int o0 = (rank + 1) & 3, o1 = (rank + 2) & 3, o2 = (rank + 3) & 3;
    Qwen4Tp4LocalInt8Reduce4Fp16LocalKernel<<<quantBlocks, 128, 0, stream>>>(
        srcHalf + size_t(rank) * sliceGroups * 128,
        g_qwen4Tp4P2P.dRecv[sl][rank][o0],
        g_qwen4Tp4P2P.dRecv[sl][rank][o1],
        g_qwen4Tp4P2P.dRecv[sl][rank][o2],
        g_qwen4Tp4P2P.dRed[sl][rank],
        dstHalf + size_t(rank) * sliceGroups * 128,
        sliceQBytes, sliceGroups);
    cudaEventRecord(g_qwen4Tp4P2P.evRedReady[rank], stream);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evRedReady[rank], 0);
    for (int step = 1; step < 4; ++step) {
        int dst = (rank + step) & 3;
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dSend[sl][dst][rank], devices4[dst],
                            g_qwen4Tp4P2P.dRed[sl][rank], myDev, slicePackBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evPush2Peer[rank][dst], dmaStream);
    }
    barrierFn(barrierCtx);

    // Arrival order: (rank+3)&3 pushes to rank at step=1 (first!), (rank+2)&3 at step=2, (rank+1)&3 at step=3.
    const int arr[3] = { o2, o1, o0 };
    for (int k = 0; k < 3; ++k) {
        const int src = arr[k];
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPush2Peer[src][rank], 0);
        Qwen4Tp4LocalInt8Dequant1Kernel<<<quantBlocks, 128, 0, stream>>>(
            g_qwen4Tp4P2P.dSend[sl][rank][src],
            dstHalf + size_t(src) * sliceGroups * 128,
            sliceQBytes, sliceGroups);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evDequantDone[sl][rank], stream);
    g_qwen4Tp4P2P.largeSlotUsed[sl][rank].store(true, std::memory_order_release);
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4P2PArBeginOverlap(int rank, const int *devices4) {
    if (!devices4 || rank < 0 || rank >= 4) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    cudaSetDevice(devices4[rank]);
    cudaEventRecord(g_qwen4Tp4P2P.evArBlockReady[rank], cudaStreamPerThread);
    cudaStreamWaitEvent(g_qwen4Tp4P2P.arCompStream[rank], g_qwen4Tp4P2P.evArBlockReady[rank], 0);
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4P2PAllReduceTileAux(int rank, const int *devices4, void *data, int count, int dataType,
                                             void (*barrierFn)(void *), void *barrierCtx, int *outSlot) {
    if (!devices4 || !data || !barrierFn || !outSlot || rank < 0 || rank >= 4 ||
        dataType != int(fastllm::DataType::FLOAT16) || count < 524288 || (count % 512) != 0) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int nGroups = count >> 7;
    const int sliceGroups = nGroups >> 2;
    const size_t sliceQBytes = size_t(sliceGroups) * 128;
    const size_t sliceSBytes = size_t(sliceGroups) * sizeof(half);
    const size_t slicePackBytes = sliceQBytes + sliceSBytes;
    if (!EnsureQwen4Tp4LargeBuffers(slicePackBytes, barrierFn, barrierCtx)) return false;

    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = g_qwen4Tp4P2P.arCompStream[rank];
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];

    const int gen = g_qwen4Tp4P2P.largeGen[rank]++;
    const int sl = gen & 1;
    for (int o = 0; o < 4; ++o) {
        if (g_qwen4Tp4P2P.largeSlotUsed[sl][o].load(std::memory_order_acquire)) {
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evDequantDone[sl][o], 0);
        }
    }
    const half *srcHalf = reinterpret_cast<const half *>(data);
    half *dstHalf = reinterpret_cast<half *>(data);
    const int quantBlocks = (sliceGroups + 3) / 4;
    for (int step = 1; step < 4; ++step) {
        int dst = (rank + step) & 3;
        uint8_t *buf = g_qwen4Tp4P2P.dSend[sl][rank][dst];
        Qwen4Tp4QuantGroup128Kernel<<<quantBlocks, 128, 0, stream>>>(
            srcHalf + size_t(dst) * sliceGroups * 128,
            reinterpret_cast<int8_t *>(buf), reinterpret_cast<half *>(buf + sliceQBytes), sliceGroups);
        cudaEventRecord(g_qwen4Tp4P2P.evQuantReady[rank][step - 1], stream);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQuantReady[rank][step - 1], 0);
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dRecv[sl][dst][rank], devices4[dst],
                            buf, myDev, slicePackBytes, dmaStream);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evPush1[rank], dmaStream);
    barrierFn(barrierCtx);

    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPush1[o], 0);
    }
    const int o0 = (rank + 1) & 3, o1 = (rank + 2) & 3, o2 = (rank + 3) & 3;
    Qwen4Tp4LocalInt8Reduce4Fp16LocalKernel<<<quantBlocks, 128, 0, stream>>>(
        srcHalf + size_t(rank) * sliceGroups * 128,
        g_qwen4Tp4P2P.dRecv[sl][rank][o0],
        g_qwen4Tp4P2P.dRecv[sl][rank][o1],
        g_qwen4Tp4P2P.dRecv[sl][rank][o2],
        g_qwen4Tp4P2P.dRed[sl][rank],
        dstHalf + size_t(rank) * sliceGroups * 128,
        sliceQBytes, sliceGroups);
    cudaEventRecord(g_qwen4Tp4P2P.evRedReady[rank], stream);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evRedReady[rank], 0);
    for (int step = 1; step < 4; ++step) {
        int dst = (rank + step) & 3;
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dSend[sl][dst][rank], devices4[dst],
                            g_qwen4Tp4P2P.dRed[sl][rank], myDev, slicePackBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evPush2Peer[rank][dst], dmaStream);
    }
    barrierFn(barrierCtx);

    const int arr[3] = { o2, o1, o0 };
    for (int k = 0; k < 3; ++k) {
        const int src = arr[k];
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPush2Peer[src][rank], 0);
        Qwen4Tp4LocalInt8Dequant1Kernel<<<quantBlocks, 128, 0, stream>>>(
            g_qwen4Tp4P2P.dSend[sl][rank][src],
            dstHalf + size_t(src) * sliceGroups * 128,
            sliceQBytes, sliceGroups);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evDequantDone[sl][rank], stream);
    g_qwen4Tp4P2P.largeSlotUsed[sl][rank].store(true, std::memory_order_release);
    cudaEventRecord(g_qwen4Tp4P2P.evArTileDone[sl][rank], stream);
    *outSlot = sl;
    return cudaPeekAtLastError() == cudaSuccess;
}

void FastllmCudaQwen4Tp4P2PArWaitTile(int rank, int slot) {
    if (rank >= 0 && rank < 4 && slot >= 0 && slot < Qwen4Tp4P2PState::kLargeSlots) {
        cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evArTileDone[slot][rank], 0);
    }
}

// M10B-4 Sequence-Parallel HC (SP-HC) P2P Primitives:
// Reduces 80x HC compute & HBM by 4x (each TP4 rank owns spRows = totalRows/4 rows of hiddenStates),
// replacing AllReduce(4096) + HC(4096) with overlapped ReduceScatter(512) || HC(512) || AllGather(512).
bool FastllmCudaQwen4Tp4P2PSpReduceScatterAsync(
        int rank, const int *devices4, void *blockBase,
        int spRows, int subRowOff, int subRows, int width, int slot,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !blockBase || !barrierFn || rank < 0 || rank >= 4 ||
        subRows <= 0 || width <= 0 || ((size_t(subRows) * width) & 127u) != 0u) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int sliceElems = subRows * width;
    const int sliceGroups = sliceElems >> 7;
    const size_t sliceQBytes = size_t(sliceGroups) * 128;
    const size_t sliceSBytes = size_t(sliceGroups) * sizeof(half);
    const size_t slicePackBytes = sliceQBytes + sliceSBytes;
    if (!EnsureQwen4Tp4LargeBuffers(slicePackBytes, barrierFn, barrierCtx)) return false;

    const int sl = ((slot % Qwen4Tp4P2PState::kLargeSlots) + Qwen4Tp4P2PState::kLargeSlots) % Qwen4Tp4P2PState::kLargeSlots;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = g_qwen4Tp4P2P.arCompStream[rank];
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    static const bool quantOnMain = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_SP_QUANT_ON_MAIN");
        return !(e && e[0] == '0');
    }();
    cudaStream_t qStream = quantOnMain ? cudaStreamPerThread : stream;

    for (int o = 0; o < 4; ++o) {
        if (g_qwen4Tp4P2P.largeSlotUsed[sl][o].load(std::memory_order_acquire)) {
            cudaStreamWaitEvent(qStream, g_qwen4Tp4P2P.evDequantDone[sl][o], 0);
        }
    }
    const half *srcBase = reinterpret_cast<const half *>(blockBase);
    half *dstBase = reinterpret_cast<half *>(blockBase);
    const int quantBlocks = (sliceGroups + 3) / 4;
    for (int step = 1; step < 4; ++step) {
        const int dst = (rank + step) & 3;
        uint8_t *buf = g_qwen4Tp4P2P.dSend[sl][rank][dst];
        const size_t rowOff = size_t(dst) * spRows + subRowOff;
        Qwen4Tp4QuantGroup128Kernel<<<quantBlocks, 128, 0, qStream>>>(
            srcBase + rowOff * width,
            reinterpret_cast<int8_t *>(buf), reinterpret_cast<half *>(buf + sliceQBytes), sliceGroups);
        cudaEventRecord(g_qwen4Tp4P2P.evQuantReady[rank][step - 1], qStream);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQuantReady[rank][step - 1], 0);
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dRecv[sl][dst][rank], devices4[dst],
                            buf, myDev, slicePackBytes, dmaStream);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evSpPush1[sl][rank], dmaStream);
    barrierFn(barrierCtx);

    if (quantOnMain) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evQuantReady[rank][0], 0);
    }

    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush1[sl][o], 0);
    }
    const int o0 = (rank + 1) & 3, o1 = (rank + 2) & 3, o2 = (rank + 3) & 3;
    const size_t myOff = (size_t(rank) * spRows + subRowOff) * width;
    Qwen4Tp4LocalInt8Reduce4Fp16LocalKernel<<<quantBlocks, 128, 0, stream>>>(
        srcBase + myOff,
        g_qwen4Tp4P2P.dRecv[sl][rank][o0],
        g_qwen4Tp4P2P.dRecv[sl][rank][o1],
        g_qwen4Tp4P2P.dRecv[sl][rank][o2],
        nullptr,
        dstBase + myOff,
        sliceQBytes, sliceGroups);
    cudaEventRecord(g_qwen4Tp4P2P.evDequantDone[sl][rank], stream);
    g_qwen4Tp4P2P.largeSlotUsed[sl][rank].store(true, std::memory_order_release);
    cudaEventRecord(g_qwen4Tp4P2P.evArTileDone[sl][rank], stream);
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4P2PSpAllGatherBegin(
        int rank, const int *devices4, void *mixedBase,
        int spRows, int subRowOff, int subRows, int width, int slot,
        bool hadRs, bool useInt8,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !mixedBase || !barrierFn || rank < 0 || rank >= 4 ||
        subRows <= 0 || width <= 0 || ((size_t(subRows) * width) & 127u) != 0u) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int sl = ((slot % Qwen4Tp4P2PState::kLargeSlots) + Qwen4Tp4P2PState::kLargeSlots) % Qwen4Tp4P2PState::kLargeSlots;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = g_qwen4Tp4P2P.agCompStream[rank];
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaAgStream[rank];

    cudaEventRecord(g_qwen4Tp4P2P.evSpHcReady[sl][rank], cudaStreamPerThread);

    const size_t sliceElems = size_t(subRows) * width;
    const size_t myOffElems = (size_t(rank) * spRows + subRowOff) * width;

    if (useInt8) {
        const int sliceGroups = int(sliceElems >> 7);
        const size_t sliceQBytes = size_t(sliceGroups) * 128;
        const size_t sliceSBytes = size_t(sliceGroups) * sizeof(half);
        const size_t slicePackBytes = sliceQBytes + sliceSBytes;
        if (!EnsureQwen4Tp4LargeBuffers(slicePackBytes, barrierFn, barrierCtx)) return false;

        static const bool quantOnMain = []() {
            const char *e = std::getenv("FASTLLM_QWEN4_SP_QUANT_ON_MAIN");
            return !(e && e[0] == '0');
        }();
        cudaStream_t qStream = quantOnMain ? cudaStreamPerThread : stream;
        if (!hadRs) {
            for (int o = 0; o < 4; ++o) {
                if (g_qwen4Tp4P2P.largeSlotUsed[sl][o].load(std::memory_order_acquire)) {
                    cudaStreamWaitEvent(qStream, g_qwen4Tp4P2P.evDequantDone[sl][o], 0);
                }
            }
        }
        if (!quantOnMain) {
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpHcReady[sl][rank], 0);
        }
        uint8_t *qBuf = g_qwen4Tp4P2P.dRed[sl][rank];
        const int quantBlocks = (sliceGroups + 3) / 4;
        Qwen4Tp4QuantGroup128Kernel<<<quantBlocks, 128, 0, qStream>>>(
            reinterpret_cast<const half *>(mixedBase) + myOffElems,
            reinterpret_cast<int8_t *>(qBuf), reinterpret_cast<half *>(qBuf + sliceQBytes), sliceGroups);
        cudaEventRecord(g_qwen4Tp4P2P.evAgQuantReady[sl][rank], qStream);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evAgQuantReady[sl][rank], 0);
        for (int step = 1; step < 4; ++step) {
            const int dst = (rank + step) & 3;
            cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dSend[sl][dst][rank], devices4[dst],
                                qBuf, myDev, slicePackBytes, dmaStream);
            cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[sl][rank][dst], dmaStream);
        }
        barrierFn(barrierCtx);
    } else {
        g_qwen4Tp4P2P.spPeerDst[sl][rank] = mixedBase;
        barrierFn(barrierCtx);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[sl][rank], 0);
        const size_t sliceBytes = sliceElems * sizeof(half);
        const size_t myOffBytes = myOffElems * sizeof(half);
        for (int step = 1; step < 4; ++step) {
            const int dst = (rank + step) & 3;
            cudaMemcpyPeerAsync(static_cast<uint8_t *>(g_qwen4Tp4P2P.spPeerDst[sl][dst]) + myOffBytes, devices4[dst],
                                static_cast<const uint8_t *>(mixedBase) + myOffBytes, myDev,
                                sliceBytes, dmaStream);
            cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[sl][rank][dst], dmaStream);
        }
        barrierFn(barrierCtx);
    }
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4P2PSpAllGatherEnqueue(
        int rank, const int *devices4, void *mixedBase,
        int spRows, int subRowOff, int subRows, int width, int slot, bool useInt8) {
    if (!devices4 || !mixedBase || rank < 0 || rank >= 4) return false;
    const int sl = ((slot % Qwen4Tp4P2PState::kLargeSlots) + Qwen4Tp4P2PState::kLargeSlots) % Qwen4Tp4P2PState::kLargeSlots;
    cudaSetDevice(devices4[rank]);
    if (useInt8) {
        cudaStream_t stream = g_qwen4Tp4P2P.agCompStream[rank];
        // Wait for local cudaStreamPerThread (allocation + prior reuse of mixedBase's arena memory!)
        // before agCompStream writes peer dequant outputs into mixedBase!
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpHcReady[sl][rank], 0);
        const size_t sliceElems = size_t(subRows) * width;
        const int sliceGroups = int(sliceElems >> 7);
        const size_t sliceQBytes = size_t(sliceGroups) * 128;
        const int quantBlocks = (sliceGroups + 3) / 4;
        const int o0 = (rank + 1) & 3, o1 = (rank + 2) & 3, o2 = (rank + 3) & 3;
        half *dstBase = reinterpret_cast<half *>(mixedBase);
        // Arrival order: o2=(rank+3)&3 pushes at step=1 (first!), o1=(rank+2)&3 at step=2, o0=(rank+1)&3 at step=3.
        const int arr[3] = { o2, o1, o0 };
        for (int k = 0; k < 3; ++k) {
            const int src = arr[k];
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[sl][src][rank], 0);
            Qwen4Tp4LocalInt8Dequant1Kernel<<<quantBlocks, 128, 0, stream>>>(
                g_qwen4Tp4P2P.dSend[sl][rank][src],
                dstBase + (size_t(src) * spRows + subRowOff) * width,
                sliceQBytes, sliceGroups);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evDequantDone[sl][rank], stream);
        g_qwen4Tp4P2P.largeSlotUsed[sl][rank].store(true, std::memory_order_release);
    } else {
        for (int o = 0; o < 4; ++o) {
            if (o != rank) cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evSpPush2Peer[sl][o][rank], 0);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evDequantDone[sl][rank], cudaStreamPerThread);
        g_qwen4Tp4P2P.largeSlotUsed[sl][rank].store(true, std::memory_order_release);
    }
    return cudaPeekAtLastError() == cudaSuccess;
}

void FastllmCudaQwen4Tp4P2PSpAllGatherWait(int rank, int slot) {
    if (rank < 0 || rank >= 4) return;
    const int sl = ((slot % Qwen4Tp4P2PState::kLargeSlots) + Qwen4Tp4P2PState::kLargeSlots) % Qwen4Tp4P2PState::kLargeSlots;
    cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evDequantDone[sl][rank], 0);
}

bool FastllmCudaQwen4Tp4P2PSpAllGatherFinish(
        int rank, const int *devices4, void *mixedBase,
        int spRows, int subRowOff, int subRows, int width, int slot, bool useInt8) {
    if (!FastllmCudaQwen4Tp4P2PSpAllGatherEnqueue(rank, devices4, mixedBase, spRows, subRowOff, subRows, width, slot, useInt8)) {
        return false;
    }
    if (useInt8) FastllmCudaQwen4Tp4P2PSpAllGatherWait(rank, slot);
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4P2PAllGatherRaw(
        int rank, const int *devices4, const void *localSrc, void *fullDst, size_t sliceBytes,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !localSrc || !fullDst || sliceBytes == 0 || !barrierFn || rank < 0 || rank >= 4) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    g_qwen4Tp4P2P.spPeerDst[0][rank] = fullDst;
    cudaEventRecord(g_qwen4Tp4P2P.evSpHcReady[0][rank], cudaStreamPerThread);
    barrierFn(barrierCtx);

    cudaMemcpyAsync(static_cast<uint8_t *>(fullDst) + size_t(rank) * sliceBytes,
                    localSrc, sliceBytes, cudaMemcpyDeviceToDevice, cudaStreamPerThread);
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][rank], 0);
    for (int step = 1; step < 4; ++step) {
        const int dst = (rank + step) & 3;
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][dst], 0);
        cudaMemcpyPeerAsync(static_cast<uint8_t *>(g_qwen4Tp4P2P.spPeerDst[0][dst]) + size_t(rank) * sliceBytes,
                            devices4[dst], localSrc, myDev, sliceBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[0][rank][dst], dmaStream);
    }
    barrierFn(barrierCtx);
    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evSpPush2Peer[0][o][rank], 0);
    }
    cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evSpPush2Peer[0][rank][(rank + 3) & 3], 0);
    return cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4P2PBroadcastFromRank(
        int rank, int srcRank, const int *devices4, const void *srcPtr, void *dstPtr, size_t bytes,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !dstPtr || bytes == 0 || !barrierFn || rank < 0 || rank >= 4 || srcRank < 0 || srcRank >= 4) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    g_qwen4Tp4P2P.spPeerDst[1][rank] = dstPtr;
    cudaEventRecord(g_qwen4Tp4P2P.evSpHcReady[1][rank], cudaStreamPerThread);
    barrierFn(barrierCtx);
    if (rank == srcRank) {
        if (srcPtr != dstPtr) {
            cudaMemcpyAsync(dstPtr, srcPtr, bytes, cudaMemcpyDeviceToDevice, cudaStreamPerThread);
        }
        cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[1][rank], 0);
        for (int dst = 0; dst < 4; ++dst) {
            if (dst == srcRank) continue;
            cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[1][dst], 0);
            cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[1][dst], devices4[dst],
                                srcPtr, myDev, bytes, dmaStream);
            cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[1][srcRank][dst], dmaStream);
        }
    }
    barrierFn(barrierCtx);
    if (rank != srcRank) {
        cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evSpPush2Peer[1][srcRank][rank], 0);
    } else {
        const int lastDst = (srcRank == 3) ? 2 : 3;
        cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4P2P.evSpPush2Peer[1][srcRank][lastDst], 0);
    }
    return cudaPeekAtLastError() == cudaSuccess;
}

__global__ void Qwen4PushLogitsShardKernel(
        const float4 * __restrict__ src, float4 * __restrict__ dst,
        int rows, int fullVocab4, int offset4, int width4) {
    const int total = rows * width4;
    for (int idx = blockIdx.x * blockDim.x + threadIdx.x; idx < total; idx += gridDim.x * blockDim.x) {
        const int row = idx / width4;
        const int col = idx - row * width4;
        dst[size_t(row) * fullVocab4 + offset4 + col] = __ldg(src + idx);
    }
}

// M13-H: Async parallel P2P GatherLogits to rank 0 (replaces blocking sync + 16 serial copies -> -0.7ms/round!).
bool FastllmCudaQwen4Tp4GatherLogitsP2P(
        int rank, const int *devices4, const void *localSrc, void *rank0Dst,
        int rows, int fullVocab, int offset, int width,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !localSrc || !rank0Dst || !barrierFn || rank < 0 || rank >= 4 ||
        rows <= 0 || fullVocab <= 0 || offset < 0 || width <= 0 ||
        (fullVocab & 3) != 0 || (offset & 3) != 0 || (width & 3) != 0 ||
        ((uintptr_t(localSrc) | uintptr_t(rank0Dst)) & 15u) != 0u) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    const int width4 = width >> 2;
    const int total = rows * width4;
    const int blocks = std::min(256, (total + 255) / 256);
    Qwen4PushLogitsShardKernel<<<blocks, 256, 0, stream>>>(
        static_cast<const float4 *>(localSrc), static_cast<float4 *>(rank0Dst),
        rows, fullVocab >> 2, offset >> 2, width4);
    cudaEventRecord(g_qwen4Tp4P2P.evLogitsPush[rank], stream);
    barrierFn(barrierCtx);
    if (rank == 0) {
        for (int r = 1; r < 4; ++r) {
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evLogitsPush[r], 0);
        }
    }
    barrierFn(barrierCtx);
    return cudaPeekAtLastError() == cudaSuccess;
}

// M13-H: Shift SP4-TwoHalf [2*halfSpRows, fullW] tensor right by 1 global row across 4 ranks!
// Transfers only 7x 1-row boundary slices (224 KB total) instead of 131 MB AllGather + 1 GB Split/Cat!
bool FastllmCudaQwen4Tp4ShiftRight1RowTwoHalf(
        int rank, const int *devices4, const void *srcTwoHalf, const void *prevRow0,
        void *dstTwoHalf, int halfSpRows, size_t rowBytes,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !srcTwoHalf || !dstTwoHalf || !barrierFn ||
        rank < 0 || rank >= 4 || halfSpRows < 2 || rowBytes == 0) {
        return false;
    }
    if (rank == 0 && !prevRow0) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    const size_t halfBytes = size_t(halfSpRows) * rowBytes;
    const uint8_t *srcH0 = static_cast<const uint8_t *>(srcTwoHalf);
    const uint8_t *srcH1 = srcH0 + halfBytes;
    uint8_t *dstH0 = static_cast<uint8_t *>(dstTwoHalf);
    uint8_t *dstH1 = dstH0 + halfBytes;

    g_qwen4Tp4P2P.spPeerDst[0][rank] = dstH0;
    g_qwen4Tp4P2P.spPeerDst[1][rank] = dstH1;
    cudaEventRecord(g_qwen4Tp4P2P.evSpHcReady[0][rank], stream);
    barrierFn(barrierCtx);

    // Local shifts (overlap with peer boundary row P2P push!)
    cudaMemcpyAsync(dstH0 + rowBytes, srcH0, size_t(halfSpRows - 1) * rowBytes, cudaMemcpyDeviceToDevice, stream);
    cudaMemcpyAsync(dstH1 + rowBytes, srcH1, size_t(halfSpRows - 1) * rowBytes, cudaMemcpyDeviceToDevice, stream);
    if (rank == 0) {
        cudaMemcpyAsync(dstH0, prevRow0, rowBytes, cudaMemcpyDeviceToDevice, stream);
    }

    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][rank], 0);
    if (rank < 3) {
        const int nxt = rank + 1;
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[0][nxt], devices4[nxt],
                            srcH0 + size_t(halfSpRows - 1) * rowBytes, myDev, rowBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[0][rank][nxt], dmaStream);
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[1][nxt], devices4[nxt],
                            srcH1 + size_t(halfSpRows - 1) * rowBytes, myDev, rowBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[1][rank][nxt], dmaStream);
    } else {
        // Rank 3 pushes its last row of H0 -> Rank 0's first row of H1!
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[1][0], devices4[0],
                            srcH0 + size_t(halfSpRows - 1) * rowBytes, myDev, rowBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[1][3][0], dmaStream);
    }
    barrierFn(barrierCtx);

    if (rank > 0) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[0][rank - 1][rank], 0);
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][rank - 1][rank], 0);
    } else {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][3][0], 0);
    }
    // Wait on own dmaStream so caller can free srcTwoHalf immediately!
    if (rank < 3) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][rank][rank + 1], 0);
    } else {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][3][0], 0);
    }
    return cudaPeekAtLastError() == cudaSuccess;
}

// Wave 2b-2: Rank 0 P2P-scatters a full [8 * halfSpBytes] buffer (H0[0..3], H1[0..3])
// into each rank's local TwoHalf [2 * halfSpBytes] buffer (H0[r], H1[r]).
bool FastllmCudaQwen4Tp4P2PScatterTwoHalf(
        int rank, const int *devices4, const void *rank0FullSrc,
        void *localTwoHalfDst, size_t halfSpBytes,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !localTwoHalfDst || !barrierFn || rank < 0 || rank >= 4 || halfSpBytes == 0) {
        return false;
    }
    if (rank == 0 && !rank0FullSrc) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];

    g_qwen4Tp4P2P.spPeerDst[0][rank] = localTwoHalfDst;
    cudaEventRecord(g_qwen4Tp4P2P.evSpHcReady[0][rank], stream);
    barrierFn(barrierCtx);

    cudaError_t err = cudaSuccess;
    if (rank == 0) {
        const uint8_t *src = static_cast<const uint8_t *>(rank0FullSrc);
        uint8_t *dst0 = static_cast<uint8_t *>(localTwoHalfDst);
        cudaMemcpyAsync(dst0, src, halfSpBytes, cudaMemcpyDeviceToDevice, stream);
        cudaMemcpyAsync(dst0 + halfSpBytes, src + 4 * halfSpBytes, halfSpBytes, cudaMemcpyDeviceToDevice, stream);

        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][0], 0);
        for (int dst = 1; dst < 4 && err == cudaSuccess; ++dst) {
            cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][dst], 0);
            uint8_t *peerDst = static_cast<uint8_t *>(g_qwen4Tp4P2P.spPeerDst[0][dst]);
            err = cudaMemcpyPeerAsync(peerDst, devices4[dst],
                                      src + size_t(dst) * halfSpBytes, myDev, halfSpBytes, dmaStream);
            if (err == cudaSuccess) {
                err = cudaMemcpyPeerAsync(peerDst + halfSpBytes, devices4[dst],
                                          src + size_t(4 + dst) * halfSpBytes, myDev, halfSpBytes, dmaStream);
            }
            cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[0][0][dst], dmaStream);
        }
    }
    barrierFn(barrierCtx);

    if (rank > 0) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[0][0][rank], 0);
    } else {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[0][0][3], 0);
    }
    return err == cudaSuccess && cudaPeekAtLastError() == cudaSuccess;
}

// Wave 2b-2: Exchange historyLen (9) boundary rows of PLE normalized TwoHalf [2*halfSpRows, channels] across TP4
// AND broadcast Rank 3's final historyLen rows of H1 into histOutAll on all 4 GPUs (total 10 x 288 KiB < 0.05ms!).
bool FastllmCudaQwen4Tp4PushPleHaloTwoHalf(
        int rank, const int *devices4,
        const void *normTwoHalf, const void *initHistRank0,
        void *histInH0, void *histInH1, void *histOutAll,
        int halfSpRows, int historyLen, size_t rowBytes,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!devices4 || !normTwoHalf || !histInH0 || !histInH1 || !histOutAll || !barrierFn ||
        rank < 0 || rank >= 4 || historyLen <= 0 || halfSpRows < historyLen || rowBytes == 0) {
        return false;
    }
    if (rank == 0 && !initHistRank0) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];

    const size_t haloBytes = size_t(historyLen) * rowBytes;
    const uint8_t *base = static_cast<const uint8_t *>(normTwoHalf);
    const uint8_t *srcH0Tail = base + size_t(halfSpRows - historyLen) * rowBytes;
    const uint8_t *srcH1Tail = base + size_t(2 * halfSpRows - historyLen) * rowBytes;

    g_qwen4Tp4P2P.spPeerDst[0][rank] = histInH0;
    g_qwen4Tp4P2P.spPeerDst[1][rank] = histInH1;
    g_qwen4Tp4P2P.spPeerDst[2][rank] = histOutAll;
    cudaEventRecord(g_qwen4Tp4P2P.evSpHcReady[0][rank], stream);
    barrierFn(barrierCtx);

    if (rank == 0) {
        cudaMemcpyAsync(histInH0, initHistRank0, haloBytes, cudaMemcpyDeviceToDevice, stream);
    } else if (rank == 3) {
        cudaMemcpyAsync(histOutAll, srcH1Tail, haloBytes, cudaMemcpyDeviceToDevice, stream);
    }

    cudaError_t err = cudaSuccess;
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][rank], 0);
    if (rank < 3) {
        const int nxt = rank + 1;
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][nxt], 0);
        err = cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[0][nxt], devices4[nxt],
                                  srcH0Tail, myDev, haloBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[0][rank][nxt], dmaStream);
        if (err == cudaSuccess) {
            err = cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[1][nxt], devices4[nxt],
                                      srcH1Tail, myDev, haloBytes, dmaStream);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[1][rank][nxt], dmaStream);
    } else {
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][0], 0);
        err = cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[1][0], devices4[0],
                                  srcH0Tail, myDev, haloBytes, dmaStream);
        cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[1][3][0], dmaStream);
        for (int dst = 0; dst < 3 && err == cudaSuccess; ++dst) {
            if (dst > 0) cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evSpHcReady[0][dst], 0);
            err = cudaMemcpyPeerAsync(g_qwen4Tp4P2P.spPeerDst[2][dst], devices4[dst],
                                      srcH1Tail, myDev, haloBytes, dmaStream);
            cudaEventRecord(g_qwen4Tp4P2P.evSpPush2Peer[2][3][dst], dmaStream);
        }
    }
    barrierFn(barrierCtx);

    if (rank > 0) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[0][rank - 1][rank], 0);
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][rank - 1][rank], 0);
    } else {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][3][0], 0);
    }
    if (rank < 3) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[2][3][rank], 0);
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[1][rank][rank + 1], 0);
    } else {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evSpPush2Peer[2][3][2], 0);
    }
    return err == cudaSuccess && cudaPeekAtLastError() == cudaSuccess;
}

// M12C-2 Async QSA AllGather Overlap: Begin computes local slice + pushes dQsaSel on dmaStream;
// Finish runs barrier + wait evQsaPush + ExpandIndices after ProjectFullAttention + AttentionPrepare!
bool FastllmCudaQwen4QSASelectTp4Begin(
        int rank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &compressedKeys,
        fastllm::Data &indices, int keyLength,
        int heads, int headDim, int tokenBudget,
        int compressRatio, int queryStart) {
    const int completeBlocks = compressRatio > 0 ? keyLength / compressRatio : 0;
    const int selectedK = compressRatio > 0 ? tokenBudget / compressRatio : 0;
    const int rows = (heads > 0 && headDim > 0) ? int(query.Count(0) / (uint64_t(heads) * headDim)) : 0;
    const int outputWidth = compressRatio > 0
        ? (queryStart >= 0 ? tokenBudget + compressRatio - 1 : tokenBudget + keyLength % compressRatio) : 0;
    if (rank < 0 || rank >= 4 || !devices4 || rows < 64 || completeBlocks <= selectedK ||
        queryStart < 0 || query.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKeys.dataDevice != fastllm::DataDevice::CUDA ||
        indices.dataDevice != fastllm::DataDevice::CUDA ||
        !query.cudaData || !compressedKeys.cudaData || !indices.cudaData ||
        !Qwen4CudaActivationType(query.dataType) ||
        !Qwen4ValidIndexDataType(compressedKeys) ||
        indices.dataType != fastllm::DataType::INT32 ||
        compressedKeys.dims.size() != 2 || compressedKeys.dims[0] < completeBlocks ||
        compressedKeys.dims[1] != headDim || heads <= 0 || heads > 32 ||
        tokenBudget <= 0 || compressRatio <= 0 || (tokenBudget % compressRatio) != 0 ||
        queryStart + rows > keyLength || indices.dims != std::vector<int>({rows, outputWidth})) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    if (!EnsureQwen4Tp4QsaBuffers(size_t(rows) * selectedK)) return false;

    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    int rowStarts[4], rowCounts[4];
    if (queryStart >= 8 * rows && (rows % 4) == 0) {
        // At L >= 8*rows (e.g. L >= 64K), causal area difference across 4 quarters is < 1.5%,
        // whereas uneven splits like [2048, 2064, 2032, 2048] force Rank 1 into a straggler 2nd pass!
        const int per = rows / 4;
        for (int r = 0; r < 4; ++r) {
            rowStarts[r] = r * per;
            rowCounts[r] = per;
        }
    } else {
        const double p = double(queryStart);
        const double totalWork = double(rows) * (2.0 * p + double(rows));
        int prevCut = 0;
        for (int r = 0; r < 4; ++r) {
            int cut = rows;
            if (r + 1 < 4) {
                const double frac = double(r + 1) / 4.0;
                double m = std::sqrt(p * p + frac * totalWork) - p;
                cut = int(std::llround(m));
                if (rows >= 256) cut = ((cut + 8) / 16) * 16;
                cut = std::max(prevCut + 1, std::min(rows - (3 - r), cut));
            }
            rowStarts[r] = prevCut;
            rowCounts[r] = cut - prevCut;
            prevCut = cut;
        }
    }
    const int sliceStart = rowStarts[rank];
    const int myRows = rowCounts[rank];

    if (g_qwen4Tp4P2P.qsaUsedOnce[rank]) {
        for (int o = 0; o < 4; ++o) {
            if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evQsaDone[o], 0);
        }
    }

    bool ok = true;
    int32_t *mySelBase = g_qwen4Tp4P2P.dQsaSel[rank];
    if (!FastllmCudaQwen4QSASelectHalfSm75Slice(
            query, compressedKeys, mySelBase + size_t(sliceStart) * selectedK,
            sliceStart, myRows, completeBlocks, selectedK, heads, headDim,
            compressRatio, queryStart, stream)) {
    const int tileRows = fastllm::qwen4::QsaScoreTileRows(myRows, completeBlocks);
    float *scores = (float *)FastllmCudaMalloc(size_t(tileRows) * completeBlocks * sizeof(float));
    if (!scores) return false;

    for (int localFirst = 0; localFirst < myRows && ok; localFirst += tileRows) {
        const int curRows = std::min(tileRows, myRows - localFirst);
        const int globalFirst = sliceStart + localFirst;
        const int curQueryStart = queryStart + globalFirst;
        const float inverseSqrt = 1.0f / std::sqrt((float)headDim);
        const int activeBlocks = std::min(completeBlocks, (curQueryStart + curRows) / compressRatio);
        auto launchScore = [&](const auto *typedQuery) -> bool {
            typedQuery += size_t(globalFirst) * heads * headDim;
            using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedQuery)>>;
            if (curRows >= 16 && activeBlocks >= 64 && heads == 4 && headDim == 128) {
                if constexpr (std::is_same_v<T, half>) {
                    const int arch = FastllmCudaRuntimeArch();
                    if (arch == 75 && (uintptr_t(Qwen4IndexPayload(compressedKeys)) & 15u) == 0u) {
                        if ((uintptr_t(typedQuery) & 15u) == 0u) {
                            if (curRows >= 64) {
                                const dim3 grid((activeBlocks - 1) / 64 + 1, (curRows + 63) / 64);
                                Qwen4QSAScorePrefillSm75Bq64Kernel<<<grid, 256, 0, stream>>>(
                                    typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                                    curRows, completeBlocks, curQueryStart, compressRatio);
                                if (cudaGetLastError() == cudaSuccess) return true;
                            }
                            const dim3 grid((activeBlocks - 1) / 64 + 1, (curRows + 15) / 16);
                            Qwen4QSAScorePrefillSm75Kernel<<<grid, 128, 0, stream>>>(
                                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                                curRows, completeBlocks, curQueryStart, compressRatio);
                            if (cudaGetLastError() == cudaSuccess) return true;
                        }
                        if ((uintptr_t(typedQuery) & 7u) == 0u) {
                            const dim3 grid((activeBlocks - 1) / 128 + 1, (curRows + 15) / 16);
                            Qwen4QSAScorePrefillKernel<T, true><<<grid, 128, 0, stream>>>(
                                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                                curRows, completeBlocks, curQueryStart, compressRatio);
                            if (cudaGetLastError() == cudaSuccess) return true;
                        }
                    }
                }
                const dim3 grid((activeBlocks - 1) / 128 + 1, (curRows + 7) / 8);
                Qwen4QSAScorePrefillKernel<<<grid, 128, 0, stream>>>(
                    typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                    curRows, completeBlocks, curQueryStart, compressRatio);
                if (cudaGetLastError() == cudaSuccess) return true;
            }
            constexpr int threads = 256;
            const int scoreItems = heads == 4 ? threads / 4 : (heads < 4 ? threads : threads / 32);
            const int scoreBlocks = std::min<uint64_t>(1024, (uint64_t(curRows) * completeBlocks + scoreItems - 1) / scoreItems);
            auto kernel = heads == 4 ? Qwen4QSAScoreFourHeadKernel<T>
                                     : (heads < 4 ? Qwen4QSAScoreSerialKernel<T> : Qwen4QSAScoreKernel<T>);
            kernel<<<scoreBlocks, threads, 0, stream>>>(
                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                curRows, completeBlocks, heads, headDim, inverseSqrt, curQueryStart, compressRatio, nullptr);
            return cudaGetLastError() == cudaSuccess;
        };
        const bool scored = query.dataType == fastllm::DataType::FLOAT32
            ? launchScore((const float *)query.cudaData)
            : query.dataType == fastllm::DataType::FLOAT16
                ? launchScore((const half *)query.cudaData)
                : launchScore((const __nv_bfloat16 *)query.cudaData);
        if (!scored || !Qwen4SelectBlocksRaw(scores, mySelBase + size_t(globalFirst) * selectedK,
                curRows, completeBlocks, selectedK, curQueryStart, compressRatio, nullptr)) {
            ok = false;
        }
    }
    FastllmCudaFree(scores);
    }

    // Push my [sliceStart..sliceEnd) selected blocks to other 3 GPUs asynchronously on dmaStream!
    const size_t myBytes = size_t(myRows) * selectedK * sizeof(int32_t);
    const size_t myOffset = size_t(sliceStart) * selectedK;
    cudaEventRecord(g_qwen4Tp4P2P.evQsaLocalReady[rank], stream);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQsaLocalReady[rank], 0);
    if (ok) {
        if (g_qwen4Tp4P2P.qsaUsedOnce[rank]) {
            for (int o = 0; o < 4; ++o) {
                if (o != rank) cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQsaDone[o], 0);
            }
        }
        for (int step = 1; step < 4; ++step) {
            int dst = (rank + step) & 3;
            cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dQsaSel[dst] + myOffset, devices4[dst],
                                mySelBase + myOffset, myDev, myBytes, dmaStream);
        }
    }
    cudaEventRecord(g_qwen4Tp4P2P.evQsaPush[rank], dmaStream);
    return ok && (cudaPeekAtLastError() == cudaSuccess);
}

bool FastllmCudaQwen4QSASelectTp4Finish(
        int rank, const int *devices4, fastllm::Data &indices,
        int rows, int keyLength, int tokenBudget, int compressRatio, int queryStart,
        void (*barrierFn)(void *), void *barrierCtx) {
    const int completeBlocks = compressRatio > 0 ? keyLength / compressRatio : 0;
    const int selectedK = compressRatio > 0 ? tokenBudget / compressRatio : 0;
    const int outputWidth = compressRatio > 0
        ? (queryStart >= 0 ? tokenBudget + compressRatio - 1 : tokenBudget + keyLength % compressRatio) : 0;
    cudaSetDevice(devices4[rank]);
    cudaStream_t stream = cudaStreamPerThread;
    barrierFn(barrierCtx);
    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evQsaPush[o], 0);
    }
    const int expandBlocks = std::min<uint64_t>(1024, (uint64_t(rows) * outputWidth + 255) / 256);
    Qwen4QSAExpandIndicesKernel<<<expandBlocks, 256, 0, stream>>>(
        g_qwen4Tp4P2P.dQsaSel[rank], reinterpret_cast<int32_t *>(indices.cudaData),
        rows, selectedK, compressRatio, completeBlocks,
        keyLength, outputWidth, queryStart, nullptr);
    const bool ok = (cudaPeekAtLastError() == cudaSuccess);
    cudaEventRecord(g_qwen4Tp4P2P.evQsaDone[rank], stream);
    barrierFn(barrierCtx);
    g_qwen4Tp4P2P.qsaUsedOnce[rank] = true;
    return ok;
}

bool FastllmCudaQwen4QSASelectTp4(
        int rank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &compressedKeys,
        fastllm::Data &indices, int keyLength,
        int heads, int headDim, int tokenBudget,
        int compressRatio, int queryStart,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (!barrierFn) return false;
    const int rows = (heads > 0 && headDim > 0) ? int(query.Count(0) / (uint64_t(heads) * headDim)) : 0;
    if (!FastllmCudaQwen4QSASelectTp4Begin(
            rank, devices4, query, compressedKeys, indices, keyLength,
            heads, headDim, tokenBudget, compressRatio, queryStart)) {
        return false;
    }
    return FastllmCudaQwen4QSASelectTp4Finish(
        rank, devices4, indices, rows, keyLength, tokenBudget, compressRatio, queryStart,
        barrierFn, barrierCtx);
}

bool FastllmCudaQwen4QSASelectTp2Begin(
        int rank, int peerRank, int localRank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &compressedKeys,
        fastllm::Data &indices, int keyLength,
        int heads, int headDim, int tokenBudget,
        int compressRatio, int queryStart) {
    const int completeBlocks = compressRatio > 0 ? keyLength / compressRatio : 0;
    const int selectedK = compressRatio > 0 ? tokenBudget / compressRatio : 0;
    const int rows = (heads > 0 && headDim > 0) ? int(query.Count(0) / (uint64_t(heads) * headDim)) : 0;
    const int outputWidth = compressRatio > 0
        ? (queryStart >= 0 ? tokenBudget + compressRatio - 1 : tokenBudget + keyLength % compressRatio) : 0;
    if (rank < 0 || rank >= 4 || peerRank < 0 || peerRank >= 4 || (localRank != 0 && localRank != 1) ||
        !devices4 || rows < 64 || completeBlocks <= selectedK ||
        queryStart < 0 || query.dataDevice != fastllm::DataDevice::CUDA ||
        compressedKeys.dataDevice != fastllm::DataDevice::CUDA ||
        indices.dataDevice != fastllm::DataDevice::CUDA ||
        !query.cudaData || !compressedKeys.cudaData || !indices.cudaData ||
        !Qwen4CudaActivationType(query.dataType) ||
        !Qwen4ValidIndexDataType(compressedKeys) ||
        indices.dataType != fastllm::DataType::INT32 ||
        compressedKeys.dims.size() != 2 || compressedKeys.dims[0] < completeBlocks ||
        compressedKeys.dims[1] != headDim || heads <= 0 || heads > 32 ||
        tokenBudget <= 0 || compressRatio <= 0 || (tokenBudget % compressRatio) != 0 ||
        queryStart + rows > keyLength || indices.dims != std::vector<int>({rows, outputWidth})) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    if (!EnsureQwen4Tp4QsaBuffers(size_t(rows) * selectedK)) return false;

    const int myDev = devices4[rank];
    const int peerDev = devices4[peerRank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    int rowStarts2[2], rowCounts2[2];
    {
        const double p = double(queryStart);
        const double totalWork = double(rows) * (2.0 * p + double(rows));
        double m = std::sqrt(p * p + 0.5 * totalWork) - p;
        int cut = int(std::llround(m));
        if (rows >= 128) cut = ((cut + 8) / 16) * 16;
        cut = std::max(1, std::min(rows - 1, cut));
        rowStarts2[0] = 0; rowCounts2[0] = cut;
        rowStarts2[1] = cut; rowCounts2[1] = rows - cut;
    }
    const int sliceStart = rowStarts2[localRank];
    const int myRows = rowCounts2[localRank];

    if (g_qwen4Tp4P2P.qsaUsedOnce[rank]) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evQsaDone[peerRank], 0);
    }

    bool ok = true;
    int32_t *mySelBase = g_qwen4Tp4P2P.dQsaSel[rank];
    if (!FastllmCudaQwen4QSASelectHalfSm75Slice(
            query, compressedKeys, mySelBase + size_t(sliceStart) * selectedK,
            sliceStart, myRows, completeBlocks, selectedK, heads, headDim,
            compressRatio, queryStart, stream)) {
    const int tileRows = fastllm::qwen4::QsaScoreTileRows(myRows, completeBlocks);
    float *scores = (float *)FastllmCudaMalloc(size_t(tileRows) * completeBlocks * sizeof(float));
    if (!scores) return false;

    for (int localFirst = 0; localFirst < myRows && ok; localFirst += tileRows) {
        const int curRows = std::min(tileRows, myRows - localFirst);
        const int globalFirst = sliceStart + localFirst;
        const int curQueryStart = queryStart + globalFirst;
        const float inverseSqrt = 1.0f / std::sqrt((float)headDim);
        const int activeBlocks = std::min(completeBlocks, (curQueryStart + curRows) / compressRatio);
        auto launchScore = [&](const auto *typedQuery) -> bool {
            typedQuery += size_t(globalFirst) * heads * headDim;
            using T = std::remove_cv_t<std::remove_pointer_t<decltype(typedQuery)>>;
            if (curRows >= 16 && activeBlocks >= 64 && heads == 4 && headDim == 128) {
                if constexpr (std::is_same_v<T, half>) {
                    const int arch = FastllmCudaRuntimeArch();
                    if (arch == 75 && (uintptr_t(Qwen4IndexPayload(compressedKeys)) & 15u) == 0u) {
                        if ((uintptr_t(typedQuery) & 15u) == 0u) {
                            if (curRows >= 64) {
                                const dim3 grid((activeBlocks - 1) / 64 + 1, (curRows + 63) / 64);
                                Qwen4QSAScorePrefillSm75Bq64Kernel<<<grid, 256, 0, stream>>>(
                                    typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                                    curRows, completeBlocks, curQueryStart, compressRatio);
                                if (cudaGetLastError() == cudaSuccess) return true;
                            }
                            const dim3 grid((activeBlocks - 1) / 64 + 1, (curRows + 15) / 16);
                            Qwen4QSAScorePrefillSm75Kernel<<<grid, 128, 0, stream>>>(
                                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                                curRows, completeBlocks, curQueryStart, compressRatio);
                            if (cudaGetLastError() == cudaSuccess) return true;
                        }
                        if ((uintptr_t(typedQuery) & 7u) == 0u) {
                            const dim3 grid((activeBlocks - 1) / 128 + 1, (curRows + 15) / 16);
                            Qwen4QSAScorePrefillKernel<T, true><<<grid, 128, 0, stream>>>(
                                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                                curRows, completeBlocks, curQueryStart, compressRatio);
                            if (cudaGetLastError() == cudaSuccess) return true;
                        }
                    }
                }
                const dim3 grid((activeBlocks - 1) / 128 + 1, (curRows + 7) / 8);
                Qwen4QSAScorePrefillKernel<<<grid, 128, 0, stream>>>(
                    typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                    curRows, completeBlocks, curQueryStart, compressRatio);
                if (cudaGetLastError() == cudaSuccess) return true;
            }
            constexpr int threads = 256;
            const int scoreItems = heads == 4 ? threads / 4 : (heads < 4 ? threads : threads / 32);
            const int scoreBlocks = std::min<uint64_t>(1024, (uint64_t(curRows) * completeBlocks + scoreItems - 1) / scoreItems);
            auto kernel = heads == 4 ? Qwen4QSAScoreFourHeadKernel<T>
                                     : (heads < 4 ? Qwen4QSAScoreSerialKernel<T> : Qwen4QSAScoreKernel<T>);
            kernel<<<scoreBlocks, threads, 0, stream>>>(
                typedQuery, Qwen4IndexPayload(compressedKeys), Qwen4IndexMapping(compressedKeys), scores,
                curRows, completeBlocks, heads, headDim, inverseSqrt, curQueryStart, compressRatio, nullptr);
            return cudaGetLastError() == cudaSuccess;
        };
        const bool scored = query.dataType == fastllm::DataType::FLOAT32
            ? launchScore((const float *)query.cudaData)
            : query.dataType == fastllm::DataType::FLOAT16
                ? launchScore((const half *)query.cudaData)
                : launchScore((const __nv_bfloat16 *)query.cudaData);
        if (!scored || !Qwen4SelectBlocksRaw(scores, mySelBase + size_t(globalFirst) * selectedK,
                curRows, completeBlocks, selectedK, curQueryStart, compressRatio, nullptr)) {
            ok = false;
        }
    }
    FastllmCudaFree(scores);
    }

    const size_t myBytes = size_t(myRows) * selectedK * sizeof(int32_t);
    const size_t myOffset = size_t(sliceStart) * selectedK;
    cudaEventRecord(g_qwen4Tp4P2P.evQsaLocalReady[rank], stream);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQsaLocalReady[rank], 0);
    if (ok) {
        if (g_qwen4Tp4P2P.qsaUsedOnce[rank]) {
            cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evQsaDone[peerRank], 0);
        }
        cudaMemcpyPeerAsync(g_qwen4Tp4P2P.dQsaSel[peerRank] + myOffset, peerDev,
                            mySelBase + myOffset, myDev, myBytes, dmaStream);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evQsaPush[rank], dmaStream);
    return ok && (cudaPeekAtLastError() == cudaSuccess);
}

bool FastllmCudaQwen4QSASelectTp2Finish(
        int rank, int peerRank, const int *devices4, fastllm::Data &indices,
        int rows, int keyLength, int tokenBudget, int compressRatio, int queryStart,
        void (*pairBarrierFn)(void *), void *barrierCtx) {
    const int completeBlocks = compressRatio > 0 ? keyLength / compressRatio : 0;
    const int selectedK = compressRatio > 0 ? tokenBudget / compressRatio : 0;
    const int outputWidth = compressRatio > 0
        ? (queryStart >= 0 ? tokenBudget + compressRatio - 1 : tokenBudget + keyLength % compressRatio) : 0;
    cudaSetDevice(devices4[rank]);
    cudaStream_t stream = cudaStreamPerThread;
    pairBarrierFn(barrierCtx);
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evQsaPush[peerRank], 0);
    const int expandBlocks = std::min<uint64_t>(1024, (uint64_t(rows) * outputWidth + 255) / 256);
    Qwen4QSAExpandIndicesKernel<<<expandBlocks, 256, 0, stream>>>(
        g_qwen4Tp4P2P.dQsaSel[rank], reinterpret_cast<int32_t *>(indices.cudaData),
        rows, selectedK, compressRatio, completeBlocks,
        keyLength, outputWidth, queryStart, nullptr);
    const bool ok = (cudaPeekAtLastError() == cudaSuccess);
    cudaEventRecord(g_qwen4Tp4P2P.evQsaDone[rank], stream);
    pairBarrierFn(barrierCtx);
    g_qwen4Tp4P2P.qsaUsedOnce[rank] = true;
    return ok;
}

bool FastllmCudaQwen4QSASelectTp2(
        int rank, int peerRank, int localRank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &compressedKeys,
        fastllm::Data &indices, int keyLength,
        int heads, int headDim, int tokenBudget,
        int compressRatio, int queryStart,
        void (*pairBarrierFn)(void *), void *barrierCtx) {
    if (!pairBarrierFn) return false;
    const int rows = (heads > 0 && headDim > 0) ? int(query.Count(0) / (uint64_t(heads) * headDim)) : 0;
    if (!FastllmCudaQwen4QSASelectTp2Begin(
            rank, peerRank, localRank, devices4, query, compressedKeys, indices, keyLength,
            heads, headDim, tokenBudget, compressRatio, queryStart)) {
        return false;
    }
    return FastllmCudaQwen4QSASelectTp2Finish(
        rank, peerRank, devices4, indices, rows, keyLength, tokenBudget, compressRatio, queryStart,
        pairBarrierFn, barrierCtx);
}

// M13-E: Half-Page Pair-Split-KV P2P prefill helpers (peer pairs 0<->1 and 2<->3).
bool FastllmCudaQwen4PairExchangeBuffers(
        int rank, const int *devices4,
        const void *send0, void *recv0, size_t bytes0,
        const void *send1, void *recv1, size_t bytes1,
        void (*pairBarrierFn)(void *), void *pairBarrierCtx) {
    if (rank < 0 || rank >= 4 || !devices4 || !pairBarrierFn || !send0 || !recv0 || bytes0 == 0)
        return false;
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;
    const int peer = rank ^ 1;
    const int myDev = devices4[rank];
    const int peerDev = devices4[peer];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    cudaEventRecord(g_qwen4Tp4P2P.evPairReady[rank], stream);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[rank], 0);
    g_qwen4Tp4P2P.pairPeerDst0[rank] = recv0;
    g_qwen4Tp4P2P.pairPeerDst1[rank] = recv1;
    pairBarrierFn(pairBarrierCtx);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[peer], 0);
    cudaError_t err = cudaMemcpyPeerAsync(g_qwen4Tp4P2P.pairPeerDst0[peer], peerDev, send0, myDev, bytes0, dmaStream);
    if (err == cudaSuccess && bytes1 > 0 && send1 && g_qwen4Tp4P2P.pairPeerDst1[peer]) {
        err = cudaMemcpyPeerAsync(g_qwen4Tp4P2P.pairPeerDst1[peer], peerDev, send1, myDev, bytes1, dmaStream);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evPairPush[rank], dmaStream);
    pairBarrierFn(pairBarrierCtx);
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairPush[peer], 0);
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairPush[rank], 0);
    return err == cudaSuccess && cudaPeekAtLastError() == cudaSuccess;
}

bool FastllmCudaQwen4GatherKVPairSplit(
        int rank, const int *devices4,
        const fastllm::Data &key, const fastllm::Data &value,
        const fastllm::Data &indices, fastllm::Data &denseKey, fastllm::Data &denseValue,
        void (*pairBarrierFn)(void *), void *pairBarrierCtx) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    const auto address = Qwen4GetCacheAddress(key, value);
    if (address.kvShardHalf < 0 || address.pageLen <= 0 || address.headDim != 256 ||
        denseKey.dataType != FLOAT16 || denseValue.dataType != FLOAT16) {
        return FastllmCudaQwen4GatherKV(key, value, indices, denseKey, denseValue);
    }
    if (!FastllmCudaQwen4GatherKV(key, value, indices, denseKey, denseValue)) return false;
    const int dev = devices4[rank];
    cudaSetDevice(dev);
    const size_t kvBytes = denseKey.GetBytes();
    Data peerK(FLOAT16, denseKey.dims), peerV(FLOAT16, denseValue.dims);
    peerK.cudaWorkspace = denseKey.cudaWorkspace;
    peerV.cudaWorkspace = denseValue.cudaWorkspace;
    peerK.ToDevice(CUDA, {dev}, false); peerK.Allocate(false);
    peerV.ToDevice(CUDA, {dev}, false); peerV.Allocate(false);
    if (!FastllmCudaQwen4PairExchangeBuffers(
            rank, devices4, denseKey.cudaData, peerK.cudaData, kvBytes,
            denseValue.cudaData, peerV.cudaData, kvBytes, pairBarrierFn, pairBarrierCtx)) {
        return false;
    }
    const int kvHeads = denseKey.dims[0];
    const int len = denseKey.dims[1];
    const int totalVecs = kvHeads * len * 32;
    const int blocks = std::min(1024, (totalVecs + 255) / 256);
    Qwen4PairMergeDenseKVKernel<<<blocks, 256, 0, cudaStreamPerThread>>>(
        reinterpret_cast<uint4 *>(denseKey.cudaData),
        reinterpret_cast<uint4 *>(denseValue.cudaData),
        reinterpret_cast<const uint4 *>(peerK.cudaData),
        reinterpret_cast<const uint4 *>(peerV.cudaData),
        static_cast<const int32_t *>(indices.cudaData),
        kvHeads, len, address.kvShardHalf, address.pageLen);
    return cudaGetLastError() == cudaSuccess;
#endif
}

bool FastllmCudaQwen4PairSplitSparsePrefill(
        int rank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        const fastllm::Data *gate, fastllm::Data &output, float scale,
        void (*pairBarrierFn)(void *), void *pairBarrierCtx) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    const int dev = devices4[rank];
    cudaSetDevice(dev);
    const auto address = Qwen4GetCacheAddress(key, value);
    const auto *keyData = static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData = static_cast<const half *>(Qwen4CachePayload(value));
    if (FastllmCudaRuntimeArch() != 75 || FastllmCudaGraphIsCapturingFast() ||
        address.kvShardHalf < 0 || address.pageLen <= 0 || (address.pageLen % 8) != 0 ||
        !keyData || !valueData || (reinterpret_cast<uintptr_t>(keyData) & 15) ||
        (reinterpret_cast<uintptr_t>(valueData) & 15) || Qwen4GetKvMem(key) ||
        query.dataType != FLOAT16 || query.dims.size() != 3 ||
        query.dims[0] != 4 || query.dims[2] != 256 || key.dims[0] != 1 || key.dims[2] != 256 ||
        indices.dims.size() != 2 || indices.dims[0] != query.dims[1] || indices.dims[1] > 2052) {
        return false;
    }
    const int rows = query.dims[1], width = indices.dims[1];
    const int numPages = (key.dims[1] + 3) / 4;
    if (rows <= 0 || numPages <= 0) return false;
    const half *gatePtr = gate ? static_cast<const half *>(gate->cudaData) : nullptr;
    if (gatePtr && (reinterpret_cast<uintptr_t>(gatePtr) & 15)) return false;

    static const bool enablePairBq4 = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_PAIR_BQ4");
        return (e && e[0] == '1');
    }();
    const bool useBq4 = enablePairBq4 && rows >= 64;
    static thread_local int pairSpDev = -1;
    if (pairSpDev != dev) {
        cudaFuncSetAttribute(Qwen4SparsePage4PlanHashBq2, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparsePage4PlanHashBq4, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4Bn32<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4Bn32<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaGetLastError();
        pairSpDev = dev;
    }

    const int localHalf = rank & 1;
    const int peerHalf = localHalf ^ 1;
    const int peer = rank ^ 1;
    const int peerDev = devices4[peer];
    if (!EnsureQwen4Tp4P2PInit(devices4)) return false;

    static const bool enablePairQ4Pipe = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_PAIR_Q4_PIPE");
        return !(e && e[0] == '0');
    }();
    if (enablePairQ4Pipe && !useBq4 && rows >= 2048 && (rows % 8) == 0) {
        const int numGroups = (rows + 1) / 2;
        const int maxPlanPages = std::min(numPages, 2 * ((width + 3) / 4 + 1));
        const size_t pagesBytes = (size_t(numGroups) * maxPlanPages * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t masksBytes = (size_t(numGroups) * maxPlanPages * sizeof(uint32_t) + 255) & ~size_t(255);
        const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
        const size_t planNeed = pagesBytes + masksBytes + countsBytes;
        size_t planAvail = 0;
        bool ownPlan = false;
        void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);
        if (!planScratch || planAvail < planNeed) {
            if (planScratch) FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
            return false;
        }
        auto *base = static_cast<uint8_t *>(planScratch);
        auto *planPages = reinterpret_cast<int32_t *>(base);
        auto *planMasks = reinterpret_cast<uint32_t *>(base + pagesBytes);
        auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);

        Data peerQ(FLOAT16, {4, rows, 256});
        Data localO(FLOAT16, {8, rows, 256}), localLse(FLOAT32, {8, rows, 2});
        Data peerO(FLOAT16, {4, rows, 256}), peerLse(FLOAT32, {4, rows, 2});
        peerQ.cudaWorkspace = query.cudaWorkspace; peerQ.ToDevice(CUDA, {dev}, false); peerQ.Allocate(false);
        localO.cudaWorkspace = query.cudaWorkspace; localO.ToDevice(CUDA, {dev}, false); localO.Allocate(false);
        localLse.cudaWorkspace = query.cudaWorkspace; localLse.ToDevice(CUDA, {dev}, false); localLse.Allocate(false);
        peerO.cudaWorkspace = query.cudaWorkspace; peerO.ToDevice(CUDA, {dev}, false); peerO.Allocate(false);
        peerLse.cudaWorkspace = query.cudaWorkspace; peerLse.ToDevice(CUDA, {dev}, false); peerLse.Allocate(false);
        if (gate) {
            Qwen4AttentionAllocate(output, *gate, gate->dims, false);
        } else {
            output.dataType = FLOAT16;
            output.UpdateUnitSize();
            output.cudaWorkspace = query.cudaWorkspace;
            output.Resize(query.dims);
            output.ToDevice(CUDA, {dev}, false);
            output.Allocate(false);
        }

        cudaStream_t stream = cudaStreamPerThread;
        cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
        cudaStream_t dmaOStream = g_qwen4Tp4P2P.dmaAgStream[rank];
        cudaEventRecord(g_qwen4Tp4P2P.evPairReady[rank], stream);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[rank], 0);
        g_qwen4Tp4P2P.pairPeerDst0[rank] = peerQ.cudaData;
        g_qwen4Tp4P2P.pairPeerDst1[rank] = peerO.cudaData;
        g_qwen4Tp4P2P.pairPeerDst2[rank] = peerLse.cudaData;
        pairBarrierFn(pairBarrierCtx);
        cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[peer], 0);
        cudaStreamWaitEvent(dmaOStream, g_qwen4Tp4P2P.evPairReady[peer], 0);

        const int qRows = rows / 4;
        const int qGroups = qRows / 2;
        const size_t qRowBytes = size_t(qRows) * 256 * sizeof(half);
        const size_t qHeadStrideBytes = size_t(rows) * 256 * sizeof(half);
        const size_t lseRowBytes = size_t(qRows) * sizeof(float2);
        const size_t lseHeadStrideBytes = size_t(rows) * sizeof(float2);

        cudaError_t errP2p = cudaSuccess;
        for (int q = 0; q < 4; ++q) {
            const size_t qOff = size_t(q) * qRowBytes;
            for (int h = 0; h < 4 && errP2p == cudaSuccess; ++h) {
                const size_t off = size_t(h) * qHeadStrideBytes + qOff;
                errP2p = cudaMemcpyPeerAsync(
                    static_cast<uint8_t *>(g_qwen4Tp4P2P.pairPeerDst0[peer]) + off, peerDev,
                    static_cast<const uint8_t *>(query.cudaData) + off, dev, qRowBytes, dmaStream);
            }
            cudaEventRecord(g_qwen4Tp4P2P.evPairQPush[q][rank], dmaStream);
        }

        // Plan runs on compute stream overlapping peerQ(Q0) P2P push!
        Qwen4SparsePage4PlanHashBq2<<<numGroups, 64, 0, stream>>>(
            static_cast<const int32_t *>(indices.cudaData),
            planPages, planMasks, planCounts,
            rows, width, key.dims[1], maxPlanPages,
            address.kvShardHalf, address.pageLen);

        pairBarrierFn(pairBarrierCtx);

        const float roundedScale = __half2float(__float2half_rn(scale));
        for (int q = 0; q < 4; ++q) {
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairQPush[q][peer], 0);
            if (address.fp8) {
                Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true><<<dim3(qGroups, 1), 256, 0, stream>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(localO.cudaData),
                    rows, 8, key.dims[1], maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, nullptr,
                    reinterpret_cast<float2 *>(localLse.cudaData),
                    static_cast<const half *>(peerQ.cudaData), localHalf, q * qGroups);
            } else {
                Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false><<<dim3(qGroups, 1), 256, 0, stream>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks, planCounts,
                    static_cast<half *>(localO.cudaData),
                    rows, 8, key.dims[1], maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, nullptr,
                    reinterpret_cast<float2 *>(localLse.cudaData),
                    static_cast<const half *>(peerQ.cudaData), localHalf, q * qGroups);
            }
            cudaEventRecord(g_qwen4Tp4P2P.evPairOReady[q][rank], stream);
            cudaStreamWaitEvent(dmaOStream, g_qwen4Tp4P2P.evPairOReady[q][rank], 0);
            const size_t oOff = size_t(q) * qRowBytes;
            const size_t lOff = size_t(q) * lseRowBytes;
            for (int h = 0; h < 4 && errP2p == cudaSuccess; ++h) {
                const size_t srcO = size_t(peerHalf * 4 + h) * qHeadStrideBytes + oOff;
                const size_t dstO = size_t(h) * qHeadStrideBytes + oOff;
                errP2p = cudaMemcpyPeerAsync(
                    static_cast<uint8_t *>(g_qwen4Tp4P2P.pairPeerDst1[peer]) + dstO, peerDev,
                    static_cast<const uint8_t *>(localO.cudaData) + srcO, dev, qRowBytes, dmaOStream);
            }
            for (int h = 0; h < 4 && errP2p == cudaSuccess; ++h) {
                const size_t srcL = size_t(peerHalf * 4 + h) * lseHeadStrideBytes + lOff;
                const size_t dstL = size_t(h) * lseHeadStrideBytes + lOff;
                errP2p = cudaMemcpyPeerAsync(
                    static_cast<uint8_t *>(g_qwen4Tp4P2P.pairPeerDst2[peer]) + dstL, peerDev,
                    static_cast<const uint8_t *>(localLse.cudaData) + srcL, dev, lseRowBytes, dmaOStream);
            }
            cudaEventRecord(g_qwen4Tp4P2P.evPairOPush[q][rank], dmaOStream);
        }

        pairBarrierFn(pairBarrierCtx);

        // MergeGate(Q0..Q2) overlaps localO/lse(Q3) P2P push!
        const int qMergeBlocks = (qRows * 4 + 7) / 8;
        for (int q = 0; q < 4; ++q) {
            cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairOPush[q][peer], 0);
            Qwen4PairSplitKvMergeGateKernel<<<qMergeBlocks, 256, 0, stream>>>(
                static_cast<const half *>(localO.cudaData),
                reinterpret_cast<const float2 *>(localLse.cudaData),
                static_cast<const half *>(peerO.cudaData),
                reinterpret_cast<const float2 *>(peerLse.cudaData),
                gatePtr, static_cast<half *>(output.cudaData),
                rows, localHalf, q * qRows, qRows);
        }
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairQPush[3][rank], 0);
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairOPush[3][rank], 0);
        const auto errFinal = cudaGetLastError();
        if (ownPlan) DeviceSync();
        FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
        return errP2p == cudaSuccess && errFinal == cudaSuccess;
    }

    const size_t qHalfBytes = size_t(4) * rows * 256 * sizeof(half);
    Data fullQ(FLOAT16, {8, rows, 256});
    fullQ.cudaWorkspace = query.cudaWorkspace;
    fullQ.ToDevice(CUDA, {dev}, false);
    fullQ.Allocate(false);

    // Overlap peer Q P2P push on dmaStream with local Q copy + PlanHash on cudaStreamPerThread!
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    cudaEventRecord(g_qwen4Tp4P2P.evPairReady[rank], stream);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[rank], 0);
    g_qwen4Tp4P2P.pairPeerDst0[rank] = static_cast<uint8_t *>(fullQ.cudaData) + peerHalf * qHalfBytes;
    pairBarrierFn(pairBarrierCtx);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[peer], 0);
    cudaError_t errQPush = cudaMemcpyPeerAsync(
        g_qwen4Tp4P2P.pairPeerDst0[peer], peerDev, query.cudaData, dev, qHalfBytes, dmaStream);
    cudaEventRecord(g_qwen4Tp4P2P.evPairPush[rank], dmaStream);

    cudaMemcpyAsync(static_cast<uint8_t *>(fullQ.cudaData) + localHalf * qHalfBytes,
                    query.cudaData, qHalfBytes, cudaMemcpyDeviceToDevice, stream);

    const int numGroups = useBq4 ? ((rows + 3) / 4) : ((rows + 1) / 2);
    const int maxPlanPages = std::min(numPages, (useBq4 ? 4 : 2) * ((width + 3) / 4 + 1));
    const size_t pagesBytes = (size_t(numGroups) * maxPlanPages * sizeof(int32_t) + 255) & ~size_t(255);
    const size_t masksBytes = (size_t(numGroups) * maxPlanPages * sizeof(uint32_t) + 255) & ~size_t(255);
    const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
    const size_t planNeed = pagesBytes + masksBytes + countsBytes;
    size_t planAvail = 0;
    bool ownPlan = false;
    void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);
    if (!planScratch || planAvail < planNeed) {
        pairBarrierFn(pairBarrierCtx);
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairPush[peer], 0);
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairPush[rank], 0);
        if (planScratch) FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
        return false;
    }
    auto *base = static_cast<uint8_t *>(planScratch);
    auto *planPages = reinterpret_cast<int32_t *>(base);
    auto *planMasks = reinterpret_cast<uint32_t *>(base + pagesBytes);
    auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);

    Data localO(FLOAT16, {8, rows, 256}), localLse(FLOAT32, {8, rows, 2});
    localO.cudaWorkspace = query.cudaWorkspace; localO.ToDevice(CUDA, {dev}, false); localO.Allocate(false);
    localLse.cudaWorkspace = query.cudaWorkspace; localLse.ToDevice(CUDA, {dev}, false); localLse.Allocate(false);

    if (useBq4) {
        Qwen4SparsePage4PlanHashBq4<<<numGroups, 128, 0, stream>>>(
            static_cast<const int32_t *>(indices.cudaData),
            planPages, planMasks, planCounts,
            rows, width, key.dims[1], maxPlanPages,
            address.kvShardHalf, address.pageLen);
    } else {
        Qwen4SparsePage4PlanHashBq2<<<numGroups, 64, 0, stream>>>(
            static_cast<const int32_t *>(indices.cudaData),
            planPages, planMasks, planCounts,
            rows, width, key.dims[1], maxPlanPages,
            address.kvShardHalf, address.pageLen);
    }

    pairBarrierFn(pairBarrierCtx);
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairPush[peer], 0);
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairPush[rank], 0);
    if (errQPush != cudaSuccess) {
        if (ownPlan) DeviceSync();
        FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
        return false;
    }
    const float roundedScale = __half2float(__float2half_rn(scale));
    if (useBq4) {
        if (address.fp8) {
            Qwen4SparseFlashPage4Sm75G8Bq4Bn32<true><<<dim3(numGroups, 1), 512, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(fullQ.cudaData), keyData, valueData,
                planPages, planMasks, planCounts,
                static_cast<half *>(localO.cudaData),
                rows, 8, key.dims[1], maxPlanPages,
                key.strides[0], value.strides[0], roundedScale, address, nullptr,
                reinterpret_cast<float2 *>(localLse.cudaData));
        } else {
            Qwen4SparseFlashPage4Sm75G8Bq4Bn32<false><<<dim3(numGroups, 1), 512, 0, cudaStreamPerThread>>>(
                static_cast<const half *>(fullQ.cudaData), keyData, valueData,
                planPages, planMasks, planCounts,
                static_cast<half *>(localO.cudaData),
                rows, 8, key.dims[1], maxPlanPages,
                key.strides[0], value.strides[0], roundedScale, address, nullptr,
                reinterpret_cast<float2 *>(localLse.cudaData));
        }
    } else if (address.fp8) {
        Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true><<<dim3(numGroups, 1), 256, 0, cudaStreamPerThread>>>(
            static_cast<const half *>(fullQ.cudaData), keyData, valueData,
            planPages, planMasks, planCounts,
            static_cast<half *>(localO.cudaData),
            rows, 8, key.dims[1], maxPlanPages,
            key.strides[0], value.strides[0], roundedScale, address, nullptr,
            reinterpret_cast<float2 *>(localLse.cudaData));
    } else {
        Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false><<<dim3(numGroups, 1), 256, 0, cudaStreamPerThread>>>(
            static_cast<const half *>(fullQ.cudaData), keyData, valueData,
            planPages, planMasks, planCounts,
            static_cast<half *>(localO.cudaData),
            rows, 8, key.dims[1], maxPlanPages,
            key.strides[0], value.strides[0], roundedScale, address, nullptr,
            reinterpret_cast<float2 *>(localLse.cudaData));
    }
    const auto errFlash = cudaGetLastError();
    if (ownPlan) DeviceSync();
    FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
    fullQ.FreeSpace();
    if (errFlash != cudaSuccess) return false;

    const size_t oHalfBytes = size_t(4) * rows * 256 * sizeof(half);
    const size_t lseHalfBytes = size_t(4) * rows * sizeof(float2);
    Data peerO(FLOAT16, {4, rows, 256}), peerLse(FLOAT32, {4, rows, 2});
    peerO.cudaWorkspace = query.cudaWorkspace; peerO.ToDevice(CUDA, {dev}, false); peerO.Allocate(false);
    peerLse.cudaWorkspace = query.cudaWorkspace; peerLse.ToDevice(CUDA, {dev}, false); peerLse.Allocate(false);
    if (!FastllmCudaQwen4PairExchangeBuffers(
            rank, devices4,
            static_cast<const uint8_t *>(localO.cudaData) + peerHalf * oHalfBytes, peerO.cudaData, oHalfBytes,
            static_cast<const uint8_t *>(localLse.cudaData) + peerHalf * lseHalfBytes, peerLse.cudaData, lseHalfBytes,
            pairBarrierFn, pairBarrierCtx)) {
        return false;
    }

    if (gate) {
        Qwen4AttentionAllocate(output, *gate, gate->dims, false);
    } else {
        output.dataType = FLOAT16;
        output.UpdateUnitSize();
        output.cudaWorkspace = query.cudaWorkspace;
        output.Resize(query.dims);
        output.ToDevice(CUDA, {dev}, false);
        output.Allocate(false);
    }
    const int totalVecs = 4 * rows * 32;
    const int mergeBlocks = std::min(1024, (totalVecs + 255) / 256);
    Qwen4PairSplitKvMergeGateKernel<<<mergeBlocks, 256, 0, cudaStreamPerThread>>>(
        static_cast<const half *>(localO.cudaData),
        reinterpret_cast<const float2 *>(localLse.cudaData),
        static_cast<const half *>(peerO.cudaData),
        reinterpret_cast<const float2 *>(peerLse.cudaData),
        gatePtr, static_cast<half *>(output.cudaData),
        rows, localHalf);
    return cudaGetLastError() == cudaSuccess;
#endif
}

bool FastllmCudaQwen4PairSplitSparsePrefillFromQsaAsync(
        int rank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value,
        const fastllm::Data *gate, fastllm::Data &output, float scale,
        int rows, int keyLength, int tokenBudget, int compressRatio, int queryStart,
        void (*tp4BarrierFn)(void *), void *tp4BarrierCtx,
        void (*pairBarrierFn)(void *), void *pairBarrierCtx,
        void (*onHalf0ReadyFn)(void *) = nullptr, void *onHalf0ReadyCtx = nullptr,
        void (*onQuarter2ReadyFn)(void *) = nullptr, void *onQuarter2ReadyCtx = nullptr) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    static const bool enableDirectBq2 = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_PAIR_DIRECT_BQ2");
        return !(e && e[0] == '0');
    }();
    static const bool enableDirectBq4 = []() {
        const char *e = std::getenv("FASTLLM_QWEN4_PAIR_DIRECT_BQ4");
        return e && e[0] == '1';
    }();
    if (!enableDirectBq2 || !devices4 || !tp4BarrierFn || !pairBarrierFn ||
        rank < 0 || rank >= 4 || compressRatio != 4 || tokenBudget <= 0 ||
        (tokenBudget % 4) != 0 || queryStart < 0 || rows < 2048 || (rows % 8) != 0) {
        return false;
    }
    const bool useBq4 = enableDirectBq4 && ((rows % 16) == 0);
    const int selectedK = tokenBudget / 4;
    if (selectedK <= 0 || selectedK > 512) return false;

    const int dev = devices4[rank];
    cudaSetDevice(dev);
    const auto address = Qwen4GetCacheAddress(key, value);
    const auto *keyData = static_cast<const half *>(Qwen4CachePayload(key));
    const auto *valueData = static_cast<const half *>(Qwen4CachePayload(value));
    const half *gatePtr = gate ? static_cast<const half *>(gate->cudaData) : nullptr;
    if (FastllmCudaRuntimeArch() != 75 || FastllmCudaGraphIsCapturingFast() ||
        address.kvShardHalf < 0 || address.pageLen <= 0 || (address.pageLen % 8) != 0 ||
        !keyData || !valueData || (reinterpret_cast<uintptr_t>(keyData) & 15) ||
        (reinterpret_cast<uintptr_t>(valueData) & 15) || Qwen4GetKvMem(key) ||
        (gatePtr && (reinterpret_cast<uintptr_t>(gatePtr) & 15)) ||
        query.dataType != FLOAT16 || query.dims.size() != 3 ||
        query.dims[0] != 4 || query.dims[1] != rows || query.dims[2] != 256 ||
        key.dims.size() != 3 || key.dims[0] != 1 || key.dims[1] != keyLength || key.dims[2] != 256 ||
        !EnsureQwen4Tp4P2PInit(devices4) || !g_qwen4Tp4P2P.dQsaSel[rank]) {
        return false;
    }
    const int numPages = (keyLength + 3) / 4;
    if (numPages <= 0) return false;

    static thread_local int pairDirectBq2Dev = -1;
    if (pairDirectBq2Dev != dev) {
        cudaFuncSetAttribute(Qwen4SparsePage4PlanDirectBq2, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparsePage4PlanDirectBq4, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false, true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true, true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4Bn32DbKv<false>, cudaFuncAttributeMaxDynamicSharedMemorySize, int(sizeof(Sm75G8Bq4DbKvSmem)));
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4Bn32DbKv<false>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4Bn32DbKv<true>, cudaFuncAttributeMaxDynamicSharedMemorySize, int(sizeof(Sm75G8Bq4DbKvSmem)));
        cudaFuncSetAttribute(Qwen4SparseFlashPage4Sm75G8Bq4Bn32DbKv<true>, cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaGetLastError();
        pairDirectBq2Dev = dev;
    }

    const int numGroups = useBq4 ? (rows / 4) : (rows / 2);
    const int maxPlanPages = useBq4 ? std::min(numPages, 4 * (selectedK + 1)) : std::min(numPages, 2 * (selectedK + 1));
    const size_t pagesBytes = (size_t(numGroups) * maxPlanPages * sizeof(int32_t) + 255) & ~size_t(255);
    const size_t masksBytes = (size_t(numGroups) * maxPlanPages * (useBq4 ? sizeof(uint16_t) : sizeof(uint8_t)) + 255) & ~size_t(255);
    const size_t countsBytes = (size_t(numGroups) * sizeof(int32_t) + 255) & ~size_t(255);
    const size_t planNeed = pagesBytes + masksBytes + countsBytes;
    size_t planAvail = 0;
    bool ownPlan = false;
    void *planScratch = FastllmBorrowCudaTempBuffer(planNeed, &planAvail, &ownPlan);

    const int localHalf = rank & 1;
    const int peerHalf = localHalf ^ 1;
    const int peer = rank ^ 1;
    const int peerDev = devices4[peer];

    Data peerQ(FLOAT16, {4, rows, 256});
    Data localO(FLOAT16, {8, rows, 256}), localLse(FLOAT32, {8, rows, 2});
    Data peerO(FLOAT16, {4, rows, 256}), peerLse(FLOAT32, {4, rows, 2});
    cudaStream_t stream = cudaStreamPerThread;
    cudaStream_t dmaStream = g_qwen4Tp4P2P.dmaStream[rank];
    cudaStream_t dmaOStream = g_qwen4Tp4P2P.dmaAgStream[rank];

    if (planScratch && planAvail >= planNeed) {
        peerQ.cudaWorkspace = query.cudaWorkspace; peerQ.ToDevice(CUDA, {dev}, false); peerQ.Allocate(false);
        localO.cudaWorkspace = query.cudaWorkspace; localO.ToDevice(CUDA, {dev}, false); localO.Allocate(false);
        localLse.cudaWorkspace = query.cudaWorkspace; localLse.ToDevice(CUDA, {dev}, false); localLse.Allocate(false);
        peerO.cudaWorkspace = query.cudaWorkspace; peerO.ToDevice(CUDA, {dev}, false); peerO.Allocate(false);
        peerLse.cudaWorkspace = query.cudaWorkspace; peerLse.ToDevice(CUDA, {dev}, false); peerLse.Allocate(false);
        if (gate) {
            Qwen4AttentionAllocate(output, *gate, gate->dims, false);
        } else {
            output.dataType = FLOAT16;
            output.UpdateUnitSize();
            output.cudaWorkspace = query.cudaWorkspace;
            output.Resize(query.dims);
            output.ToDevice(CUDA, {dev}, false);
            output.Allocate(false);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evPairReady[rank], stream);
        g_qwen4Tp4P2P.pairPeerDst0[rank] = peerQ.cudaData;
        g_qwen4Tp4P2P.pairPeerDst1[rank] = peerO.cudaData;
        g_qwen4Tp4P2P.pairPeerDst2[rank] = peerLse.cudaData;
    } else {
        g_qwen4Tp4P2P.pairPeerDst0[rank] = nullptr;
    }

    // Barrier #1 (TP4): syncs both evQsaPush[0..3] (from Begin) AND evPairReady/pairPeerDst0..2!
    tp4BarrierFn(tp4BarrierCtx);

    const bool allReady = (g_qwen4Tp4P2P.pairPeerDst0[0] && g_qwen4Tp4P2P.pairPeerDst0[1] &&
                           g_qwen4Tp4P2P.pairPeerDst0[2] && g_qwen4Tp4P2P.pairPeerDst0[3]);
    if (!allReady) {
        if (planScratch) FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
        return false;
    }

    auto *base = static_cast<uint8_t *>(planScratch);
    auto *planPages = reinterpret_cast<int32_t *>(base);
    auto *planMasks8 = reinterpret_cast<uint8_t *>(base + pagesBytes);
    auto *planMasks16 = reinterpret_cast<uint16_t *>(base + pagesBytes);
    auto *planCounts = reinterpret_cast<int32_t *>(base + pagesBytes + masksBytes);

    // Wait BOTH local & peer evPairReady before pushing peerQ / peerO / peerLse (pool-reuse safety)!
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[rank], 0);
    cudaStreamWaitEvent(dmaStream, g_qwen4Tp4P2P.evPairReady[peer], 0);
    cudaStreamWaitEvent(dmaOStream, g_qwen4Tp4P2P.evPairReady[peer], 0);

    const int qRows = rows / 4;
    const int qGroups = useBq4 ? (qRows / 4) : (qRows / 2);
    const size_t qRowBytes = size_t(qRows) * 256 * sizeof(half);
    const size_t qHeadStrideBytes = size_t(rows) * 256 * sizeof(half);
    const size_t lseRowBytes = size_t(qRows) * sizeof(float2);
    const size_t lseHeadStrideBytes = size_t(rows) * sizeof(float2);

    cudaError_t errP2p = cudaSuccess;
    for (int q = 0; q < 4; ++q) {
        const size_t qOff = size_t(q) * qRowBytes;
        for (int h = 0; h < 4 && errP2p == cudaSuccess; ++h) {
            const size_t off = size_t(h) * qHeadStrideBytes + qOff;
            errP2p = cudaMemcpyPeerAsync(
                static_cast<uint8_t *>(g_qwen4Tp4P2P.pairPeerDst0[peer]) + off, peerDev,
                static_cast<const uint8_t *>(query.cudaData) + off, dev, qRowBytes, dmaStream);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evPairQPush[q][rank], dmaStream);
    }

    // Direct Merge-Path planner reads dQsaSel directly (eliminating Qwen4QSAExpandIndicesKernel!),
    // overlapping peerQ(Q0) P2P push!
    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evQsaPush[o], 0);
    }
    if (useBq4) {
        Qwen4SparsePage4PlanDirectBq4<<<numGroups, 128, 0, stream>>>(
            g_qwen4Tp4P2P.dQsaSel[rank], planPages, planMasks16, planCounts,
            rows, selectedK, keyLength, queryStart, maxPlanPages,
            address.kvShardHalf, address.pageLen);
    } else {
        Qwen4SparsePage4PlanDirectBq2<<<numGroups, 64, 0, stream>>>(
            g_qwen4Tp4P2P.dQsaSel[rank], planPages, planMasks8, planCounts,
            rows, selectedK, keyLength, queryStart, maxPlanPages,
            address.kvShardHalf, address.pageLen);
    }
    cudaEventRecord(g_qwen4Tp4P2P.evQsaDone[rank], stream);
    g_qwen4Tp4P2P.qsaUsedOnce[rank] = true;

    // Barrier #2 (Pair): ensures evPairQPush[0..3][peer] are recorded before waiting on them.
    pairBarrierFn(pairBarrierCtx);

    const float roundedScale = __half2float(__float2half_rn(scale));
    const uint32_t *masksAsU32 = reinterpret_cast<const uint32_t *>(planMasks8);
    const int qMergeBlocks = (qRows * 4 + 7) / 8;
    const bool doMidPipe = (onHalf0ReadyFn != nullptr && onQuarter2ReadyFn != nullptr);
    for (int q = 0; q < 4; ++q) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairQPush[q][peer], 0);
        if (useBq4) {
            if (address.fp8) {
                Qwen4SparseFlashPage4Sm75G8Bq4Bn32DbKv<true><<<dim3(qGroups, 1), 512, sizeof(Sm75G8Bq4DbKvSmem), stream>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks16, planCounts,
                    static_cast<half *>(localO.cudaData),
                    rows, 8, keyLength, maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, nullptr,
                    reinterpret_cast<float2 *>(localLse.cudaData),
                    static_cast<const half *>(peerQ.cudaData), localHalf, q * qGroups);
            } else {
                Qwen4SparseFlashPage4Sm75G8Bq4Bn32DbKv<false><<<dim3(qGroups, 1), 512, sizeof(Sm75G8Bq4DbKvSmem), stream>>>(
                    static_cast<const half *>(query.cudaData), keyData, valueData,
                    planPages, planMasks16, planCounts,
                    static_cast<half *>(localO.cudaData),
                    rows, 8, keyLength, maxPlanPages,
                    key.strides[0], value.strides[0], roundedScale, address, nullptr,
                    reinterpret_cast<float2 *>(localLse.cudaData),
                    static_cast<const half *>(peerQ.cudaData), localHalf, q * qGroups);
            }
        } else if (address.fp8) {
            Qwen4SparseFlashPage4Sm75G8Bq2Bn32<true, true><<<dim3(qGroups, 1), 256, 0, stream>>>(
                static_cast<const half *>(query.cudaData), keyData, valueData,
                planPages, masksAsU32, planCounts,
                static_cast<half *>(localO.cudaData),
                rows, 8, keyLength, maxPlanPages,
                key.strides[0], value.strides[0], roundedScale, address, nullptr,
                reinterpret_cast<float2 *>(localLse.cudaData),
                static_cast<const half *>(peerQ.cudaData), localHalf, q * qGroups);
        } else {
            Qwen4SparseFlashPage4Sm75G8Bq2Bn32<false, true><<<dim3(qGroups, 1), 256, 0, stream>>>(
                static_cast<const half *>(query.cudaData), keyData, valueData,
                planPages, masksAsU32, planCounts,
                static_cast<half *>(localO.cudaData),
                rows, 8, keyLength, maxPlanPages,
                key.strides[0], value.strides[0], roundedScale, address, nullptr,
                reinterpret_cast<float2 *>(localLse.cudaData),
                static_cast<const half *>(peerQ.cudaData), localHalf, q * qGroups);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evPairOReady[q][rank], stream);
        cudaStreamWaitEvent(dmaOStream, g_qwen4Tp4P2P.evPairOReady[q][rank], 0);
        const size_t oOff = size_t(q) * qRowBytes;
        const size_t lOff = size_t(q) * lseRowBytes;
        for (int h = 0; h < 4 && errP2p == cudaSuccess; ++h) {
            const size_t srcO = size_t(peerHalf * 4 + h) * qHeadStrideBytes + oOff;
            const size_t dstO = size_t(h) * qHeadStrideBytes + oOff;
            errP2p = cudaMemcpyPeerAsync(
                static_cast<uint8_t *>(g_qwen4Tp4P2P.pairPeerDst1[peer]) + dstO, peerDev,
                static_cast<const uint8_t *>(localO.cudaData) + srcO, dev, qRowBytes, dmaOStream);
        }
        for (int h = 0; h < 4 && errP2p == cudaSuccess; ++h) {
            const size_t srcL = size_t(peerHalf * 4 + h) * lseHeadStrideBytes + lOff;
            const size_t dstL = size_t(h) * lseHeadStrideBytes + lOff;
            errP2p = cudaMemcpyPeerAsync(
                static_cast<uint8_t *>(g_qwen4Tp4P2P.pairPeerDst2[peer]) + dstL, peerDev,
                static_cast<const uint8_t *>(localLse.cudaData) + srcL, dev, lseRowBytes, dmaOStream);
        }
        cudaEventRecord(g_qwen4Tp4P2P.evPairOPush[q][rank], dmaOStream);
        if (doMidPipe && q == 1) {
            // Wave 3C: Half 0 (q=0,1) complete -> MergeGate(0,1) -> o_proj(H0)+RS(H0) BEFORE q=2 so q=2 hides RS(H0)!
            pairBarrierFn(pairBarrierCtx);
            for (int mq = 0; mq < 2; ++mq) {
                cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairOPush[mq][peer], 0);
                Qwen4PairSplitKvMergeGateKernel<<<qMergeBlocks, 256, 0, stream>>>(
                    static_cast<const half *>(localO.cudaData),
                    reinterpret_cast<const float2 *>(localLse.cudaData),
                    static_cast<const half *>(peerO.cudaData),
                    reinterpret_cast<const float2 *>(peerLse.cudaData),
                    gatePtr, static_cast<half *>(output.cudaData),
                    rows, localHalf, mq * qRows, qRows);
            }
            onHalf0ReadyFn(onHalf0ReadyCtx);
        } else if (doMidPipe && q == 2) {
            // Wave 3C: RS(H0) hid behind q=2 -> run Mid-Block MLP-HC(H0)+AG(H0) BEFORE q=3 so q=3 hides AG(H0)!
            onQuarter2ReadyFn(onQuarter2ReadyCtx);
        }
    }

    // Barrier #3 (Pair): ensures evPairOPush[peer] are recorded before MergeGate waits on them.
    pairBarrierFn(pairBarrierCtx);

    const int mergeStartQ = doMidPipe ? 2 : 0;
    for (int q = mergeStartQ; q < 4; ++q) {
        cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairOPush[q][peer], 0);
        Qwen4PairSplitKvMergeGateKernel<<<qMergeBlocks, 256, 0, stream>>>(
            static_cast<const half *>(localO.cudaData),
            reinterpret_cast<const float2 *>(localLse.cudaData),
            static_cast<const half *>(peerO.cudaData),
            reinterpret_cast<const float2 *>(peerLse.cudaData),
            gatePtr, static_cast<half *>(output.cudaData),
            rows, localHalf, q * qRows, qRows);
    }
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairQPush[3][rank], 0);
    cudaStreamWaitEvent(stream, g_qwen4Tp4P2P.evPairOPush[3][rank], 0);
    const auto errFinal = cudaGetLastError();
    if (ownPlan) DeviceSync();
    FastllmReleaseCudaTempBuffer(planScratch, ownPlan);
    return errP2p == cudaSuccess && errFinal == cudaSuccess;
#endif
}

namespace {
__global__ void Qwen4FillDenseCausalIndicesKernel(
        int32_t * __restrict__ indices, int rows, int prevLen, int totalLen) {
    const size_t total = size_t(rows) * size_t(totalLen);
    for (size_t i = size_t(blockIdx.x) * blockDim.x + threadIdx.x; i < total;
         i += size_t(gridDim.x) * blockDim.x) {
        const int r = int(i / size_t(totalLen));
        const int c = int(i - size_t(r) * size_t(totalLen));
        indices[i] = (c <= prevLen + r) ? c : -1;
    }
}
} // namespace

bool FastllmCudaQwen4PairSplitDenseCausalPrefill(
        int rank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data *gate,
        fastllm::Data &output, float scale, int previousLength,
        void (*pairBarrierFn)(void *), void *pairBarrierCtx) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if (FastllmCudaRuntimeArch() != 75 || FastllmCudaGraphIsCapturingFast() ||
        query.dataDevice != CUDA || key.dataDevice != CUDA || value.dataDevice != CUDA ||
        query.dims.size() != 3 || key.dims.size() != 3 || query.dims[0] != 4 ||
        query.dims[2] != 256 || key.dims[0] != 1 || key.dims[2] != 256 ||
        previousLength < 0 || key.dims[1] != previousLength + query.dims[1] ||
        key.dims[1] <= 0 || key.dims[1] > 2052 || query.dims[1] < 32) {
        return false;
    }
    const int dev = devices4[rank];
    cudaSetDevice(dev);
    const int rows = query.dims[1];
    const int totalLen = key.dims[1];
    Data denseIdx(INT32, {rows, totalLen});
    denseIdx.cudaWorkspace = query.cudaWorkspace;
    denseIdx.ToDevice(CUDA, {dev}, false);
    denseIdx.Allocate(false);
    const size_t total = size_t(rows) * size_t(totalLen);
    const int blocks = int(std::min<size_t>(1024, (total + 255) / 256));
    Qwen4FillDenseCausalIndicesKernel<<<blocks, 256, 0, cudaStreamPerThread>>>(
        static_cast<int32_t *>(denseIdx.cudaData), rows, previousLength, totalLen);
    if (cudaGetLastError() != cudaSuccess) return false;
    return FastllmCudaQwen4PairSplitSparsePrefill(
        rank, devices4, query, key, value, denseIdx, gate, output, scale,
        pairBarrierFn, pairBarrierCtx);
#endif
}

bool FastllmCudaQwen4CausalPrefillPairSplit(
        int rank, const int *devices4,
        const fastllm::Data &query, const fastllm::Data &key,
        const fastllm::Data &value, const fastllm::Data &indices,
        fastllm::Data &output, int groups, float scale, int previousLength,
        int denseContextLimit, void (*pairBarrierFn)(void *), void *pairBarrierCtx) {
#if defined(USE_ROCM) || defined(CUDA_NO_TENSOR_CORE)
    return false;
#else
    using namespace fastllm;
    if (query.dataType != FLOAT16 || (key.dataType != FLOAT16 && key.dataType != FP8_E4M3) || value.dataType != key.dataType ||
        indices.dataType != INT32 || query.dims.size() != 3 || key.dims.size() != 3 ||
        value.dims != key.dims || indices.dims.size() != 2 || groups <= 0 ||
        query.dims[0] != key.dims[0] * groups || query.dims[2] != key.dims[2] ||
        query.dims[1] != indices.dims[0] || query.dims[2] != 256 ||
        indices.dims[1] <= 0 || indices.dims[1] > 2052 ||
        query.dataDevice != CUDA || key.dataDevice != CUDA || value.dataDevice != CUDA ||
        indices.dataDevice != CUDA || !query.cudaData || !key.cudaData || !value.cudaData ||
        !indices.cudaData || previousLength < 0 || denseContextLimit <= previousLength ||
        denseContextLimit > 4096 || key.dims[1] != previousLength + query.dims[1] ||
        query.strides != std::vector<uint64_t>({uint64_t(query.dims[1]) * query.dims[2],
            uint64_t(query.dims[2]), 1}) ||
        indices.strides != std::vector<uint64_t>({uint64_t(indices.dims[1]), 1}) ||
        FastllmCudaGraphIsCapturingFast()) return false;
    const int prefix = denseContextLimit - previousLength, rows = query.dims[1];
    if (prefix < 32 || rows - prefix < 32) return false;
    const int heads = query.dims[0], dim = query.dims[2], width = indices.dims[1];
    const int device = devices4[rank];
    cudaSetDevice(device);
    const auto stream = cudaStreamPerThread;
    auto allocate = [&](Data &data) {
        data.cudaWorkspace = query.cudaWorkspace;
        data.dataDevice = CUDA;
        data.dataDeviceIds = {device};
        data.Allocate(false);
    };
    output.dataType = FLOAT16;
    output.UpdateUnitSize();
    output.Resize(query.dims);
    output.dataDevice = CUDA;
    output.dataDeviceIds = {device};
    output.Allocate(false);
    for (int part = 0; part < 2; ++part) {
        const int start = part ? prefix : 0, n = part ? rows - prefix : prefix;
        Data q(FLOAT16, {heads, n, dim}), result(FLOAT16, {heads, n, dim});
        allocate(q); allocate(result);
        AssertInFastLLM(cudaMemcpy2DAsync(q.cudaData, size_t(n) * dim * 2,
            static_cast<const half *>(query.cudaData) + size_t(start) * dim,
            size_t(rows) * dim * 2, size_t(n) * dim * 2, heads,
            cudaMemcpyDeviceToDevice, stream) == cudaSuccess, "QSA pair-split query slice failed");
        Data selected(INT32, {n, width}, CUDA,
            static_cast<int32_t *>(indices.cudaData) + size_t(start) * width);
        selected.cudaDataBorrowed = true;
        selected.dataDeviceIds = {device};
        if (part == 0) {
            Data prefixIds(INT32, {1, denseContextLimit});
            allocate(prefixIds);
            Qwen4FillArangeKernel<<<(denseContextLimit + 255) / 256, 256, 0, stream>>>(
                static_cast<int32_t *>(prefixIds.cudaData), denseContextLimit);
            Data k(FLOAT16, {key.dims[0], denseContextLimit, dim}), v(FLOAT16, k.dims);
            Data mask(FLOAT16, {1, n, denseContextLimit});
            allocate(k); allocate(v); allocate(mask);
            if (!FastllmCudaQwen4GatherKVPairSplit(
                    rank, devices4, key, value, prefixIds, k, v, pairBarrierFn, pairBarrierCtx)) {
                return false;
            }
            AssertInFastLLM(FastllmCudaQwen4QSABuildMask(selected, q, mask, denseContextLimit),
                           "QSA pair-split prefix mask failed");
            if (!FastllmCudaHalfAttention(q, k, v, mask, result, groups, scale, 1)) return false;
        } else if (!FastllmCudaQwen4PairSplitSparsePrefill(
                rank, devices4, q, key, value, selected, nullptr, result, scale, pairBarrierFn, pairBarrierCtx)) {
            return false;
        }
        AssertInFastLLM(cudaMemcpy2DAsync(static_cast<half *>(output.cudaData) + size_t(start) * dim,
            size_t(rows) * dim * 2, result.cudaData, size_t(n) * dim * 2,
            size_t(n) * dim * 2, heads, cudaMemcpyDeviceToDevice, stream) == cudaSuccess,
            "QSA pair-split output slice failed");
    }
    return true;
#endif
}

bool FastllmCudaQwen4PrepareIndexerVec8(
        const fastllm::Data &packed, const fastllm::Data &weight, const fastllm::Data &positions,
        int heads, int channels, int rotary, float eps, float theta,
        fastllm::Data &query, fastllm::Data &key) {
    if (packed.dataDevice != fastllm::DataDevice::CUDA || weight.dataDevice != fastllm::DataDevice::CUDA ||
        positions.dataDevice != fastllm::DataDevice::CUDA ||
        packed.dataType != fastllm::DataType::FLOAT16 || weight.dataType != fastllm::DataType::FLOAT32 ||
        positions.dataType != fastllm::DataType::FLOAT32 ||
        packed.dims.size() != 3 || packed.dims[0] != 1 || packed.dims[1] < 64 ||
        channels != 128 || heads < 1 || heads > 8 || rotary <= 0 || rotary > 64 || (rotary & 1) != 0 ||
        packed.dims[2] != (heads + 1) * channels ||
        positions.dims.size() != 2 || positions.dims[0] != 1 || positions.dims[1] < packed.dims[1] ||
        !packed.cudaData || !weight.cudaData || !positions.cudaData ||
        (uintptr_t(packed.cudaData) & 7u) != 0u) {
        return false;
    }
    const int dev = packed.dataDeviceIds.empty() ? FastllmCudaGetDevice() : packed.dataDeviceIds[0];
    const int seq = packed.dims[1];
    auto prep = [&](fastllm::Data &d, const std::vector<int> &dims) {
        d.dataType = fastllm::DataType::FLOAT16;
        d.UpdateUnitSize();
        d.dataDevice = fastllm::DataDevice::CUDA;
        d.dataDeviceIds = {dev};
        d.Resize(dims);
        d.Allocate(false);
    };
    prep(query, {1, seq, heads, channels});
    prep(key, {1, seq, channels});
    Qwen4PrepareIndexerVec8Kernel<<<(seq + 7) / 8, 256, 0, cudaStreamPerThread>>>(
        static_cast<const half *>(packed.cudaData),
        static_cast<const float *>(weight.cudaData),
        static_cast<const float *>(positions.cudaData),
        static_cast<half *>(query.cudaData),
        static_cast<half *>(key.cudaData),
        seq, positions.dims[1], heads, rotary, eps, theta);
    return cudaPeekAtLastError() == cudaSuccess;
}

void *FastllmCudaQwen4PinSharedHostBuffer(void *cpuPtr, size_t bytes) {
    if (!cpuPtr || bytes == 0) return nullptr;
    std::lock_guard<std::mutex> regLock(g_fastllmPinnedPleRegMutex);
    cudaError_t rc = cudaHostRegister(cpuPtr, bytes, cudaHostRegisterMapped | cudaHostRegisterPortable);
    if (rc != cudaSuccess && rc != cudaErrorHostMemoryAlreadyRegistered) {
        cudaGetLastError();
        rc = cudaHostRegister(cpuPtr, bytes, cudaHostRegisterMapped);
    }
    if (rc != cudaSuccess && rc != cudaErrorHostMemoryAlreadyRegistered) {
        cudaGetLastError();
        return nullptr;
    }
    if (rc == cudaErrorHostMemoryAlreadyRegistered) cudaGetLastError();
    void *dPtr = nullptr;
    if (cudaHostGetDevicePointer(&dPtr, cpuPtr, 0) != cudaSuccess || !dPtr) {
        cudaGetLastError();
        return nullptr;
    }
    return dPtr;
}

// ============================================================================
// M10A: Hyper-Connection (HC) TP4 Channel-Sharding Kernels (d = 512 / GPU)
// ============================================================================
namespace {

template <bool HasBlock, typename InT>
__global__ __launch_bounds__(256)
void Qwen4ShardedHyperNormKernel(
        const InT * __restrict__ hyperInput,
        const void * __restrict__ blockOutput, int blockType,
        const void * __restrict__ prevInj, int prevInjType,
        const float * __restrict__ normWeight,
        InT * __restrict__ residualOut,
        float * __restrict__ normalizedLocalOut,
        int rows, int groups, int groupChannels, float eps,
        int shardRank, int shardCount) {
    const int item = blockIdx.x;
    if (item >= rows * groups) return;
    const int group = item % groups;
    const int row = item / groups;
    const int fullCh = groups * groupChannels;
    const uint64_t hyperBase = uint64_t(row) * fullCh + uint64_t(group) * groupChannels;
    const uint64_t blockBase = uint64_t(row) * groupChannels;
    float injScale = 0.0f;
    if constexpr (HasBlock) {
        const uint64_t injIdx = uint64_t(row) * groups + group;
        if (prevInjType == (int)fastllm::DataType::FLOAT32) injScale = static_cast<const float *>(prevInj)[injIdx];
        else if (prevInjType == (int)fastllm::DataType::FLOAT16) injScale = __half2float(static_cast<const half *>(prevInj)[injIdx]);
        else injScale = __bfloat162float(static_cast<const __nv_bfloat16 *>(prevInj)[injIdx]);
    }

    const int packedCh = groupChannels >> 2; // 512 for D=2048
    const int localPacked = packedCh / shardCount; // 128
    const int shardStart = shardRank * localPacked;
    const int localGroupCh = groupChannels / shardCount; // 512
    const float4 *packedW = reinterpret_cast<const float4 *>(normWeight + uint64_t(group) * groupChannels);

    float4 regVal[2]; // covers up to groupChannels=2048 (512 float4s / 256 threads = 2)
    float sum = 0.0f;
    int it = 0;
    for (int idx = threadIdx.x; idx < packedCh; idx += 256, ++it) {
        float4 h;
        if constexpr (std::is_same_v<InT, float>) {
            h = reinterpret_cast<const float4 *>(hyperInput + hyperBase)[idx];
        } else {
            const ushort4 raw = reinterpret_cast<const ushort4 *>(hyperInput + hyperBase)[idx];
            h = make_float4(__bfloat162float(__ushort_as_bfloat16(raw.x)),
                            __bfloat162float(__ushort_as_bfloat16(raw.y)),
                            __bfloat162float(__ushort_as_bfloat16(raw.z)),
                            __bfloat162float(__ushort_as_bfloat16(raw.w)));
        }
        float4 v = h;
        if constexpr (HasBlock) {
            float4 b;
            if (blockType == (int)fastllm::DataType::FLOAT16) {
                const ushort4 raw = reinterpret_cast<const ushort4 *>(static_cast<const half *>(blockOutput) + blockBase)[idx];
                b = make_float4(__half2float(__ushort_as_half(raw.x)), __half2float(__ushort_as_half(raw.y)),
                                __half2float(__ushort_as_half(raw.z)), __half2float(__ushort_as_half(raw.w)));
            } else if (blockType == (int)fastllm::DataType::FLOAT32) {
                b = reinterpret_cast<const float4 *>(static_cast<const float *>(blockOutput) + blockBase)[idx];
            } else {
                const ushort4 raw = reinterpret_cast<const ushort4 *>(static_cast<const __nv_bfloat16 *>(blockOutput) + blockBase)[idx];
                b = make_float4(__bfloat162float(__ushort_as_bfloat16(raw.x)), __bfloat162float(__ushort_as_bfloat16(raw.y)),
                                __bfloat162float(__ushort_as_bfloat16(raw.z)), __bfloat162float(__ushort_as_bfloat16(raw.w)));
            }
            v.x = h.x + b.x * injScale;
            v.y = h.y + b.y * injScale;
            v.z = h.z + b.z * injScale;
            v.w = h.w + b.w * injScale;
            if constexpr (std::is_same_v<InT, float>) {
                reinterpret_cast<float4 *>(residualOut + hyperBase)[idx] = v;
            } else {
                const __nv_bfloat16 b0 = __float2bfloat16(v.x), b1 = __float2bfloat16(v.y);
                const __nv_bfloat16 b2 = __float2bfloat16(v.z), b3 = __float2bfloat16(v.w);
                reinterpret_cast<ushort4 *>(residualOut + hyperBase)[idx] = make_ushort4(
                    __bfloat16_as_ushort(b0), __bfloat16_as_ushort(b1),
                    __bfloat16_as_ushort(b2), __bfloat16_as_ushort(b3));
                v = make_float4(__bfloat162float(b0), __bfloat162float(b1),
                                __bfloat162float(b2), __bfloat162float(b3));
            }
        }
        if (it < 2) regVal[it] = v;
        sum += v.x * v.x + v.y * v.y + v.z * v.z + v.w * v.w;
    }

    for (int off = 16; off > 0; off >>= 1) sum += __shfl_down_sync(0xffffffffu, sum, off);
    __shared__ float warpSums[8];
    __shared__ float normScale;
    const int lane = threadIdx.x & 31;
    const int warp = threadIdx.x >> 5;
    if (lane == 0) warpSums[warp] = sum;
    __syncthreads();
    if (warp == 0) {
        float tot = lane < 8 ? warpSums[lane] : 0.0f;
        for (int off = 4; off > 0; off >>= 1) tot += __shfl_down_sync(0xffffffffu, tot, off);
        if (lane == 0) normScale = rsqrtf(tot / float(groupChannels) + eps);
    }
    __syncthreads();

    const float sc = normScale;
    float4 *localOut = reinterpret_cast<float4 *>(
        normalizedLocalOut + uint64_t(row) * (groups * localGroupCh) + uint64_t(group) * localGroupCh);
    it = 0;
    for (int idx = threadIdx.x; idx < packedCh; idx += 256, ++it) {
        if (idx >= shardStart && idx < shardStart + localPacked) {
            const float4 v = (it < 2) ? regVal[it] : make_float4(0.f, 0.f, 0.f, 0.f);
            const float4 w = __ldg(packedW + idx);
            localOut[idx - shardStart] = make_float4(v.x * sc * w.x, v.y * sc * w.y,
                                                     v.z * sc * w.z, v.w * sc * w.w);
        }
    }
}

template <int ROWS>
__global__ __launch_bounds__(128)
void Qwen4Sm75HyperProjectRawPartialKernel(
        const float * __restrict__ normLocal,
        const half * __restrict__ downWeight,
        const half * __restrict__ injectWeight,
        float * __restrict__ packedOut,
        int kDim, int downRows, int injectRows) {
    const int totalRows = downRows + injectRows;
    const int outRow = (blockIdx.x << 2) + (threadIdx.x >> 5);
    if (outRow >= totalRows) return;
    const int lane = threadIdx.x & 31;
    const half * __restrict__ wRow = (outRow < downRows)
        ? (downWeight + size_t(outRow) * kDim)
        : (injectWeight + size_t(outRow - downRows) * kDim);

    float acc[ROWS];
#pragma unroll
    for (int r = 0; r < ROWS; ++r) acc[r] = 0.0f;

    for (int i = lane * 8; i < kDim; i += 256) {
        const uint4 wb = __ldg(reinterpret_cast<const uint4 *>(wRow + i));
        const half2 *hb = reinterpret_cast<const half2 *>(&wb);
        const float2 b0 = __half22float2(hb[0]);
        const float2 b1 = __half22float2(hb[1]);
        const float2 b2 = __half22float2(hb[2]);
        const float2 b3 = __half22float2(hb[3]);
#pragma unroll
        for (int r = 0; r < ROWS; ++r) {
            const float4 a0 = __ldg(reinterpret_cast<const float4 *>(normLocal + size_t(r) * kDim + i));
            const float4 a1 = __ldg(reinterpret_cast<const float4 *>(normLocal + size_t(r) * kDim + i + 4));
            acc[r] = fmaf(a0.x, b0.x, acc[r]);
            acc[r] = fmaf(a0.y, b0.y, acc[r]);
            acc[r] = fmaf(a0.z, b1.x, acc[r]);
            acc[r] = fmaf(a0.w, b1.y, acc[r]);
            acc[r] = fmaf(a1.x, b2.x, acc[r]);
            acc[r] = fmaf(a1.y, b2.y, acc[r]);
            acc[r] = fmaf(a1.z, b3.x, acc[r]);
            acc[r] = fmaf(a1.w, b3.y, acc[r]);
        }
    }
#pragma unroll
    for (int r = 0; r < ROWS; ++r) {
        float v = acc[r];
#pragma unroll
        for (int off = 16; off > 0; off >>= 1) v += __shfl_xor_sync(0xffffffffu, v, off);
        if (lane == 0) {
            packedOut[size_t(r) * 264 + outRow] = v;
            if (outRow == 0) {
                packedOut[size_t(r) * 264 + 260] = 0.0f;
                packedOut[size_t(r) * 264 + 261] = 0.0f;
                packedOut[size_t(r) * 264 + 262] = 0.0f;
                packedOut[size_t(r) * 264 + 263] = 0.0f;
                if (injectRows == 0) {
                    packedOut[size_t(r) * 264 + 256] = 0.0f;
                    packedOut[size_t(r) * 264 + 257] = 0.0f;
                    packedOut[size_t(r) * 264 + 258] = 0.0f;
                    packedOut[size_t(r) * 264 + 259] = 0.0f;
                }
            }
        }
    }
}

__global__ void Qwen4UnpackAgChannels4Kernel(
        const uint4 * __restrict__ srcStacked, uint4 * __restrict__ dstFull,
        int rows, int localVecs) {
    const int total = rows * localVecs;
    for (int idx = blockIdx.x * blockDim.x + threadIdx.x; idx < total; idx += gridDim.x * blockDim.x) {
        const int row = idx / localVecs;
        const int colVec = idx - row * localVecs;
        uint4 *dstRow = dstFull + size_t(row) * 4 * localVecs;
        dstRow[0 * localVecs + colVec] = srcStacked[size_t(0) * total + idx];
        dstRow[1 * localVecs + colVec] = srcStacked[size_t(1) * total + idx];
        dstRow[2 * localVecs + colVec] = srcStacked[size_t(2) * total + idx];
        dstRow[3 * localVecs + colVec] = srcStacked[size_t(3) * total + idx];
    }
}

__global__ void Qwen4UnpackHcWeights4Kernel(
        const uint4 * __restrict__ downStacked, // [4, 256, 2048] half -> 256*256 uint4s per rank
        const uint4 * __restrict__ upStacked,   // [4, 2048, 256] half -> 2048*32 uint4s per rank
        const uint4 * __restrict__ injStacked,  // [4, 4, 2048]   half -> 4*256 uint4s per rank
        uint4 * __restrict__ downFull,          // [256, 8192]    half -> 256*1024 uint4s
        uint4 * __restrict__ upFull,            // [8192, 256]    half -> 8192*32 uint4s
        uint4 * __restrict__ injFull,           // [4, 8192]      half -> 4*1024 uint4s
        int rankDim, int groups, int localGroupCh) {
    // 1 uint4 = 8 halfs. localGroupVecs = localGroupCh / 8 (64 for 512).
    const int localGroupVecs = localGroupCh >> 3;
    const int fullGroupVecs = localGroupVecs * 4;
    const int downLocalVecs = rankDim * groups * localGroupVecs;
    const int tid = blockIdx.x * blockDim.x + threadIdx.x;
    const int stride = gridDim.x * blockDim.x;
    // Unpack W_down: [r][k][g][d_vec] -> [k][g][r][d_vec]
    for (int idx = tid; idx < downLocalVecs * 4; idx += stride) {
        const int r = idx / downLocalVecs;
        const int rem = idx - r * downLocalVecs;
        const int k = rem / (groups * localGroupVecs);
        const int rem2 = rem - k * (groups * localGroupVecs);
        const int g = rem2 / localGroupVecs;
        const int d = rem2 - g * localGroupVecs;
        const size_t dstIdx = (size_t(k) * groups + g) * fullGroupVecs + size_t(r) * localGroupVecs + d;
        downFull[dstIdx] = downStacked[idx];
    }
    // Unpack W_up: [r][g][d_loc][k_vec] -> [g][r][d_loc][k_vec]
    const int rankVecs = rankDim >> 3; // 32 for 256
    const int upLocalVecs = groups * localGroupCh * rankVecs;
    for (int idx = tid; idx < upLocalVecs * 4; idx += stride) {
        const int r = idx / upLocalVecs;
        const int rem = idx - r * upLocalVecs;
        const int g = rem / (localGroupCh * rankVecs);
        const int rem2 = rem - g * (localGroupCh * rankVecs);
        const int d = rem2 / rankVecs;
        const int kv = rem2 - d * rankVecs;
        const size_t dstRow = (size_t(g) * 4 + r) * localGroupCh + d;
        upFull[dstRow * rankVecs + kv] = upStacked[idx];
    }
    // Unpack W_inj: [r][gOut][gIn][d_vec] -> [gOut][gIn][r][d_vec]
    const int injLocalVecs = groups * groups * localGroupVecs;
    for (int idx = tid; idx < injLocalVecs * 4; idx += stride) {
        const int r = idx / injLocalVecs;
        const int rem = idx - r * injLocalVecs;
        const int k = rem / (groups * localGroupVecs);
        const int rem2 = rem - k * (groups * localGroupVecs);
        const int g = rem2 / localGroupVecs;
        const int d = rem2 - g * localGroupVecs;
        const size_t dstIdx = (size_t(k) * groups + g) * fullGroupVecs + size_t(r) * localGroupVecs + d;
        injFull[dstIdx] = injStacked[idx];
    }
}

struct Qwen4Tp4HcAgState {
    std::mutex mu;
    bool initialized = false;
    int devs[4] = {-1, -1, -1, -1};
    // Persistent channel AllGather staging (grown on demand)
    void *dChanStage[4] = {nullptr, nullptr, nullptr, nullptr};
    size_t chanStageBytes = 0;
    cudaEvent_t evChanPush[4] = {nullptr, nullptr, nullptr, nullptr};
    cudaEvent_t evChanDone[4] = {nullptr, nullptr, nullptr, nullptr};
    bool chanUsedOnce[4] = {false, false, false, false};
    // Persistent ZeRO-3 HC Weight AllGather staging (2-slot posted P2P PUSH on dedicated DMA stream)
    cudaStream_t hcWeightStream[4] = {nullptr, nullptr, nullptr, nullptr};
    void *dWDownStack[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    void *dWUpStack[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    void *dWInjStack[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    void *dWDownFull[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    void *dWUpFull[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    void *dWInjFull[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    size_t wDownLocalBytes = 0, wUpLocalBytes = 0, wInjLocalBytes = 0;
    cudaEvent_t evWPush[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    cudaEvent_t evWUnpackDone[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    cudaEvent_t evWConsumed[4][2] = {{nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}, {nullptr, nullptr}};
    std::atomic<bool> wUnpackOnce[4][2] = {};
    bool wConsumedOnce[4][2] = {{false, false}, {false, false}, {false, false}, {false, false}};
    std::string wSlotKey[4][2];
};
static Qwen4Tp4HcAgState g_qwen4Tp4HcAg;

static bool EnsureQwen4Tp4HcAgInit(const int *devices4) {
    if (g_qwen4Tp4HcAg.initialized) return true;
    std::lock_guard<std::mutex> lock(g_qwen4Tp4HcAg.mu);
    if (g_qwen4Tp4HcAg.initialized) return true;
    int prevDev = 0;
    cudaGetDevice(&prevDev);
    for (int r = 0; r < 4; ++r) {
        g_qwen4Tp4HcAg.devs[r] = devices4[r];
        cudaSetDevice(devices4[r]);
        cudaStreamCreateWithFlags(&g_qwen4Tp4HcAg.hcWeightStream[r], cudaStreamNonBlocking);
        cudaEventCreateWithFlags(&g_qwen4Tp4HcAg.evChanPush[r], cudaEventDisableTiming);
        cudaEventCreateWithFlags(&g_qwen4Tp4HcAg.evChanDone[r], cudaEventDisableTiming);
        for (int s = 0; s < 2; ++s) {
            cudaEventCreateWithFlags(&g_qwen4Tp4HcAg.evWPush[r][s], cudaEventDisableTiming);
            cudaEventCreateWithFlags(&g_qwen4Tp4HcAg.evWUnpackDone[r][s], cudaEventDisableTiming);
            cudaEventCreateWithFlags(&g_qwen4Tp4HcAg.evWConsumed[r][s], cudaEventDisableTiming);
        }
    }
    cudaSetDevice(prevDev);
    g_qwen4Tp4HcAg.initialized = true;
    return true;
}

static bool EnsureQwen4Tp4HcWeightBufsAll(const int *devices4, size_t downBytes, size_t upBytes, size_t injBytes,
                                          void (*barrierFn)(void *), void *barrierCtx) {
    if (g_qwen4Tp4HcAg.wDownLocalBytes >= downBytes &&
        g_qwen4Tp4HcAg.wUpLocalBytes >= upBytes &&
        g_qwen4Tp4HcAg.wInjLocalBytes >= injBytes) {
        return true;
    }
    barrierFn(barrierCtx);
    bool ok = true;
    {
        std::lock_guard<std::mutex> lock(g_qwen4Tp4HcAg.mu);
        if (g_qwen4Tp4HcAg.wDownLocalBytes < downBytes ||
            g_qwen4Tp4HcAg.wUpLocalBytes < upBytes ||
            g_qwen4Tp4HcAg.wInjLocalBytes < injBytes) {
            int prevDev = 0; cudaGetDevice(&prevDev);
            for (int r = 0; r < 4; ++r) {
                cudaSetDevice(devices4[r]);
                cudaDeviceSynchronize();
            }
            auto freeAllHcW = [&]() {
                for (int r = 0; r < 4; ++r) {
                    cudaSetDevice(devices4[r]);
                    for (int s = 0; s < 2; ++s) {
                        if (g_qwen4Tp4HcAg.dWDownStack[r][s]) cudaFree(g_qwen4Tp4HcAg.dWDownStack[r][s]);
                        if (g_qwen4Tp4HcAg.dWUpStack[r][s]) cudaFree(g_qwen4Tp4HcAg.dWUpStack[r][s]);
                        if (g_qwen4Tp4HcAg.dWInjStack[r][s]) cudaFree(g_qwen4Tp4HcAg.dWInjStack[r][s]);
                        if (g_qwen4Tp4HcAg.dWDownFull[r][s]) cudaFree(g_qwen4Tp4HcAg.dWDownFull[r][s]);
                        if (g_qwen4Tp4HcAg.dWUpFull[r][s]) cudaFree(g_qwen4Tp4HcAg.dWUpFull[r][s]);
                        if (g_qwen4Tp4HcAg.dWInjFull[r][s]) cudaFree(g_qwen4Tp4HcAg.dWInjFull[r][s]);
                        g_qwen4Tp4HcAg.dWDownStack[r][s] = nullptr;
                        g_qwen4Tp4HcAg.dWUpStack[r][s] = nullptr;
                        g_qwen4Tp4HcAg.dWInjStack[r][s] = nullptr;
                        g_qwen4Tp4HcAg.dWDownFull[r][s] = nullptr;
                        g_qwen4Tp4HcAg.dWUpFull[r][s] = nullptr;
                        g_qwen4Tp4HcAg.dWInjFull[r][s] = nullptr;
                        g_qwen4Tp4HcAg.wUnpackOnce[r][s].store(false, std::memory_order_release);
                        g_qwen4Tp4HcAg.wConsumedOnce[r][s] = false;
                        g_qwen4Tp4HcAg.wSlotKey[r][s].clear();
                    }
                }
                g_qwen4Tp4HcAg.wDownLocalBytes = 0;
                g_qwen4Tp4HcAg.wUpLocalBytes = 0;
                g_qwen4Tp4HcAg.wInjLocalBytes = 0;
            };
            freeAllHcW();
            for (int r = 0; r < 4 && ok; ++r) {
                cudaSetDevice(devices4[r]);
                for (int s = 0; s < 2 && ok; ++s) {
                    if (cudaMalloc(&g_qwen4Tp4HcAg.dWDownStack[r][s], downBytes * 4) != cudaSuccess ||
                        cudaMalloc(&g_qwen4Tp4HcAg.dWUpStack[r][s], upBytes * 4) != cudaSuccess ||
                        cudaMalloc(&g_qwen4Tp4HcAg.dWInjStack[r][s], injBytes * 4) != cudaSuccess ||
                        cudaMalloc(&g_qwen4Tp4HcAg.dWDownFull[r][s], downBytes * 4) != cudaSuccess ||
                        cudaMalloc(&g_qwen4Tp4HcAg.dWUpFull[r][s], upBytes * 4) != cudaSuccess ||
                        cudaMalloc(&g_qwen4Tp4HcAg.dWInjFull[r][s], injBytes * 4) != cudaSuccess) {
                        cudaGetLastError();
                        ok = false;
                    }
                }
            }
            if (ok) {
                g_qwen4Tp4HcAg.wDownLocalBytes = downBytes;
                g_qwen4Tp4HcAg.wUpLocalBytes = upBytes;
                g_qwen4Tp4HcAg.wInjLocalBytes = injBytes;
            } else {
                freeAllHcW();
            }
            cudaSetDevice(prevDev);
        }
        ok = (g_qwen4Tp4HcAg.wDownLocalBytes >= downBytes &&
              g_qwen4Tp4HcAg.wUpLocalBytes >= upBytes &&
              g_qwen4Tp4HcAg.wInjLocalBytes >= injBytes);
    }
    barrierFn(barrierCtx);
    return ok;
}

} // namespace

bool FastllmCudaQwen4ShardedHyperNorm(
        const fastllm::Data &input, const fastllm::Data *block, const fastllm::Data *prevInj,
        const fastllm::Data &normWeight, float eps, int groups, int shardRank, int shardCount,
        fastllm::Data *residualOut, fastllm::Data &normalizedLocalOut) {
    using namespace fastllm;
    if (input.dataDevice != CUDA || !input.cudaData || normWeight.dataDevice != CUDA || !normWeight.cudaData ||
        normWeight.dataType != FLOAT32 || (input.dataType != FLOAT32 && input.dataType != BFLOAT16) ||
        groups <= 0 || shardCount <= 0 || shardRank < 0 || shardRank >= shardCount || input.dims.empty()) {
        return false;
    }
    const int fullCh = input.dims.back();
    if (fullCh <= 0 || (fullCh % groups) != 0) return false;
    const int groupCh = fullCh / groups;
    if (groupCh > 2048 || (groupCh % (shardCount * 4)) != 0) return false;
    const int rows = int(input.Count(0) / fullCh);
    if (rows <= 0) return false;
    const bool hasBlock = (block != nullptr && prevInj != nullptr);
    if (hasBlock) {
        if (!residualOut || block->dataDevice != CUDA || !block->cudaData ||
            prevInj->dataDevice != CUDA || !prevInj->cudaData ||
            residualOut->dataDevice != CUDA || !residualOut->cudaData ||
            residualOut->dataType != input.dataType || residualOut->dims != input.dims) {
            return false;
        }
    }
    if (normalizedLocalOut.dataDevice != CUDA || !normalizedLocalOut.cudaData ||
        normalizedLocalOut.dataType != FLOAT32 ||
        normalizedLocalOut.Count(0) != uint64_t(rows) * (fullCh / shardCount)) {
        return false;
    }
    const dim3 grid(rows * groups);
    if (input.dataType == FLOAT32) {
        if (hasBlock) {
            Qwen4ShardedHyperNormKernel<true, float><<<grid, 256, 0, cudaStreamPerThread>>>(
                (const float *)input.cudaData, block->cudaData, (int)block->dataType,
                prevInj->cudaData, (int)prevInj->dataType, (const float *)normWeight.cudaData,
                (float *)residualOut->cudaData, (float *)normalizedLocalOut.cudaData,
                rows, groups, groupCh, eps, shardRank, shardCount);
        } else {
            Qwen4ShardedHyperNormKernel<false, float><<<grid, 256, 0, cudaStreamPerThread>>>(
                (const float *)input.cudaData, nullptr, 0, nullptr, 0,
                (const float *)normWeight.cudaData, nullptr, (float *)normalizedLocalOut.cudaData,
                rows, groups, groupCh, eps, shardRank, shardCount);
        }
    } else {
        if (hasBlock) {
            Qwen4ShardedHyperNormKernel<true, __nv_bfloat16><<<grid, 256, 0, cudaStreamPerThread>>>(
                (const __nv_bfloat16 *)input.cudaData, block->cudaData, (int)block->dataType,
                prevInj->cudaData, (int)prevInj->dataType, (const float *)normWeight.cudaData,
                (__nv_bfloat16 *)residualOut->cudaData, (float *)normalizedLocalOut.cudaData,
                rows, groups, groupCh, eps, shardRank, shardCount);
        } else {
            Qwen4ShardedHyperNormKernel<false, __nv_bfloat16><<<grid, 256, 0, cudaStreamPerThread>>>(
                (const __nv_bfloat16 *)input.cudaData, nullptr, 0, nullptr, 0,
                (const float *)normWeight.cudaData, nullptr, (float *)normalizedLocalOut.cudaData,
                rows, groups, groupCh, eps, shardRank, shardCount);
        }
    }
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4HyperProjectRawPartial(
        const fastllm::Data &normalizedLocal, const fastllm::Data &downWeight,
        const fastllm::Data *injectWeight, fastllm::Data &packedPartialOut) {
    using namespace fastllm;
    if (normalizedLocal.dataDevice != CUDA || !normalizedLocal.cudaData || normalizedLocal.dataType != FLOAT32 ||
        downWeight.dataDevice != CUDA || !downWeight.cudaData || downWeight.dataType != FLOAT16 ||
        downWeight.dims.size() != 2 || downWeight.dims[0] != 256 ||
        normalizedLocal.dims.empty() || normalizedLocal.dims.back() != downWeight.dims[1]) {
        return false;
    }
    const int kDim = downWeight.dims[1];
    if ((kDim & 7) != 0) return false;
    const int rows = int(normalizedLocal.Count(0) / kDim);
    if (rows < 1 || rows > 8) return false;
    int injRows = 0;
    const half *injPtr = nullptr;
    if (injectWeight != nullptr) {
        if (injectWeight->dataDevice != CUDA || !injectWeight->cudaData || injectWeight->dataType != FLOAT16 ||
            injectWeight->dims.size() != 2 || injectWeight->dims[0] != 4 || injectWeight->dims[1] != kDim) {
            return false;
        }
        injRows = 4;
        injPtr = (const half *)injectWeight->cudaData;
    }
    if (packedPartialOut.dataDevice != CUDA || !packedPartialOut.cudaData ||
        packedPartialOut.dataType != FLOAT32 || packedPartialOut.Count(0) != uint64_t(rows) * 264) {
        return false;
    }
    if ((((uintptr_t)normalizedLocal.cudaData | (uintptr_t)downWeight.cudaData |
          (uintptr_t)injPtr | (uintptr_t)packedPartialOut.cudaData) & 15u) != 0) {
        return false;
    }
    const int blocks = (256 + injRows + 3) >> 2;
    switch (rows) {
        case 1: Qwen4Sm75HyperProjectRawPartialKernel<1><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 2: Qwen4Sm75HyperProjectRawPartialKernel<2><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 3: Qwen4Sm75HyperProjectRawPartialKernel<3><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 4: Qwen4Sm75HyperProjectRawPartialKernel<4><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 5: Qwen4Sm75HyperProjectRawPartialKernel<5><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 6: Qwen4Sm75HyperProjectRawPartialKernel<6><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 7: Qwen4Sm75HyperProjectRawPartialKernel<7><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        case 8: Qwen4Sm75HyperProjectRawPartialKernel<8><<<blocks, 128, 0, cudaStreamPerThread>>>(
            (const float *)normalizedLocal.cudaData, (const half *)downWeight.cudaData, injPtr,
            (float *)packedPartialOut.cudaData, kDim, 256, injRows); break;
        default: return false;
    }
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4AllGatherChannels(
        int rank, const int *devices4, const void *localIn, void *fullOut,
        int rows, int localCols, int dataType,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (rank < 0 || rank >= 4 || !devices4 || !localIn || !fullOut || !barrierFn || rows <= 0 || localCols <= 0) {
        return false;
    }
    const int elemBytes = (dataType == fastllm::DataType::FLOAT16) ? 2
                        : (dataType == fastllm::DataType::FLOAT32 ? 4 : 0);
    if (elemBytes == 0) return false;
    const size_t localBytes = size_t(rows) * localCols * elemBytes;
    if ((size_t(localCols) * elemBytes) % 16 != 0) return false;
    if (!EnsureQwen4Tp4P2PInit(devices4) || !EnsureQwen4Tp4HcAgInit(devices4)) return false;

    const size_t needBytes = localBytes * 4;
    if (g_qwen4Tp4HcAg.chanStageBytes < needBytes) {
        barrierFn(barrierCtx);
        {
            std::lock_guard<std::mutex> lock(g_qwen4Tp4HcAg.mu);
            if (g_qwen4Tp4HcAg.chanStageBytes < needBytes) {
                int prevDev = 0; cudaGetDevice(&prevDev);
                for (int r = 0; r < 4; ++r) {
                    cudaSetDevice(devices4[r]);
                    cudaDeviceSynchronize();
                }
                auto freeAllChan = [&]() {
                    for (int r = 0; r < 4; ++r) {
                        cudaSetDevice(devices4[r]);
                        if (g_qwen4Tp4HcAg.dChanStage[r]) cudaFree(g_qwen4Tp4HcAg.dChanStage[r]);
                        g_qwen4Tp4HcAg.dChanStage[r] = nullptr;
                        g_qwen4Tp4HcAg.chanUsedOnce[r] = false;
                    }
                    g_qwen4Tp4HcAg.chanStageBytes = 0;
                };
                freeAllChan();
                bool ok = true;
                for (int r = 0; r < 4 && ok; ++r) {
                    cudaSetDevice(devices4[r]);
                    if (cudaMalloc(&g_qwen4Tp4HcAg.dChanStage[r], needBytes) != cudaSuccess) {
                        cudaGetLastError();
                        ok = false;
                    }
                }
                if (ok) {
                    g_qwen4Tp4HcAg.chanStageBytes = needBytes;
                } else {
                    freeAllChan();
                }
                cudaSetDevice(prevDev);
            }
        }
        barrierFn(barrierCtx);
        if (g_qwen4Tp4HcAg.chanStageBytes < needBytes) return false;
    }

    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t stream = cudaStreamPerThread;
    if (g_qwen4Tp4HcAg.chanUsedOnce[rank]) {
        for (int o = 0; o < 4; ++o) {
            if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4HcAg.evChanDone[o], 0);
        }
    }
    // Copy local slice to self slot and peer slots
    cudaMemcpyAsync(static_cast<char *>(g_qwen4Tp4HcAg.dChanStage[rank]) + size_t(rank) * localBytes,
                    localIn, localBytes, cudaMemcpyDeviceToDevice, stream);
    for (int step = 1; step < 4; ++step) {
        const int dst = (rank + step) & 3;
        cudaMemcpyPeerAsync(static_cast<char *>(g_qwen4Tp4HcAg.dChanStage[dst]) + size_t(rank) * localBytes,
                            devices4[dst], localIn, myDev, localBytes, stream);
    }
    cudaEventRecord(g_qwen4Tp4HcAg.evChanPush[rank], stream);
    barrierFn(barrierCtx);
    for (int o = 0; o < 4; ++o) {
        if (o != rank) cudaStreamWaitEvent(stream, g_qwen4Tp4HcAg.evChanPush[o], 0);
    }
    const int localVecs = int((size_t(localCols) * elemBytes) / 16);
    const int blocks = std::min(512, (rows * localVecs + 255) / 256);
    Qwen4UnpackAgChannels4Kernel<<<blocks, 256, 0, stream>>>(
        reinterpret_cast<const uint4 *>(g_qwen4Tp4HcAg.dChanStage[rank]),
        reinterpret_cast<uint4 *>(fullOut), rows, localVecs);
    cudaEventRecord(g_qwen4Tp4HcAg.evChanDone[rank], stream);
    barrierFn(barrierCtx);
    g_qwen4Tp4HcAg.chanUsedOnce[rank] = true;
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4Tp4PrefetchHcWeightsAsync(
        int rank, const int *devices4, int slot, const char *key,
        const void *wDownLocal, const void *wUpLocal, const void *wInjLocal,
        int rankDim, int localCh, int groups,
        void (*barrierFn)(void *), void *barrierCtx) {
    if (rank < 0 || rank >= 4 || !devices4 || (slot != 0 && slot != 1) || !key || !barrierFn ||
        !wDownLocal || !wUpLocal || !wInjLocal || (localCh % (groups * 8)) != 0 || (rankDim & 7) != 0) {
        return false;
    }
    if (!EnsureQwen4Tp4P2PInit(devices4) || !EnsureQwen4Tp4HcAgInit(devices4)) return false;
    const size_t downBytes = size_t(rankDim) * localCh * sizeof(half);
    const size_t upBytes = size_t(localCh) * rankDim * sizeof(half);
    const size_t injBytes = size_t(groups) * localCh * sizeof(half);
    if (!EnsureQwen4Tp4HcWeightBufsAll(devices4, downBytes, upBytes, injBytes, barrierFn, barrierCtx)) {
        return false;
    }
    if (g_qwen4Tp4HcAg.wSlotKey[0][slot] == key && g_qwen4Tp4HcAg.wSlotKey[1][slot] == key &&
        g_qwen4Tp4HcAg.wSlotKey[2][slot] == key && g_qwen4Tp4HcAg.wSlotKey[3][slot] == key) {
        return true;
    }

    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStream_t wStream = g_qwen4Tp4HcAg.hcWeightStream[rank];
    // Wait for all peers' previous unpack on this slot to finish before overwriting their stack[slot]
    for (int dst = 0; dst < 4; ++dst) {
        if (g_qwen4Tp4HcAg.wUnpackOnce[dst][slot].load(std::memory_order_acquire)) {
            cudaStreamWaitEvent(wStream, g_qwen4Tp4HcAg.evWUnpackDone[dst][slot], 0);
        }
    }
    // Posted P2P WRITE (PUSH) at full 12.59 GB/s on dedicated DMA stream!
    cudaMemcpyAsync(static_cast<char *>(g_qwen4Tp4HcAg.dWDownStack[rank][slot]) + size_t(rank) * downBytes,
                    wDownLocal, downBytes, cudaMemcpyDeviceToDevice, wStream);
    cudaMemcpyAsync(static_cast<char *>(g_qwen4Tp4HcAg.dWUpStack[rank][slot]) + size_t(rank) * upBytes,
                    wUpLocal, upBytes, cudaMemcpyDeviceToDevice, wStream);
    cudaMemcpyAsync(static_cast<char *>(g_qwen4Tp4HcAg.dWInjStack[rank][slot]) + size_t(rank) * injBytes,
                    wInjLocal, injBytes, cudaMemcpyDeviceToDevice, wStream);
    for (int step = 1; step < 4; ++step) {
        const int dst = (rank + step) & 3;
        cudaMemcpyPeerAsync(static_cast<char *>(g_qwen4Tp4HcAg.dWDownStack[dst][slot]) + size_t(rank) * downBytes,
                            devices4[dst], wDownLocal, myDev, downBytes, wStream);
        cudaMemcpyPeerAsync(static_cast<char *>(g_qwen4Tp4HcAg.dWUpStack[dst][slot]) + size_t(rank) * upBytes,
                            devices4[dst], wUpLocal, myDev, upBytes, wStream);
        cudaMemcpyPeerAsync(static_cast<char *>(g_qwen4Tp4HcAg.dWInjStack[dst][slot]) + size_t(rank) * injBytes,
                            devices4[dst], wInjLocal, myDev, injBytes, wStream);
    }
    cudaEventRecord(g_qwen4Tp4HcAg.evWPush[rank][slot], wStream);
    barrierFn(barrierCtx);
    for (int src = 0; src < 4; ++src) {
        if (src != rank) cudaStreamWaitEvent(wStream, g_qwen4Tp4HcAg.evWPush[src][slot], 0);
    }
    if (g_qwen4Tp4HcAg.wConsumedOnce[rank][slot]) {
        cudaStreamWaitEvent(wStream, g_qwen4Tp4HcAg.evWConsumed[rank][slot], 0);
    }
    Qwen4UnpackHcWeights4Kernel<<<256, 256, 0, wStream>>>(
        reinterpret_cast<const uint4 *>(g_qwen4Tp4HcAg.dWDownStack[rank][slot]),
        reinterpret_cast<const uint4 *>(g_qwen4Tp4HcAg.dWUpStack[rank][slot]),
        reinterpret_cast<const uint4 *>(g_qwen4Tp4HcAg.dWInjStack[rank][slot]),
        reinterpret_cast<uint4 *>(g_qwen4Tp4HcAg.dWDownFull[rank][slot]),
        reinterpret_cast<uint4 *>(g_qwen4Tp4HcAg.dWUpFull[rank][slot]),
        reinterpret_cast<uint4 *>(g_qwen4Tp4HcAg.dWInjFull[rank][slot]),
        rankDim, groups, localCh / groups);
    cudaEventRecord(g_qwen4Tp4HcAg.evWUnpackDone[rank][slot], wStream);
    g_qwen4Tp4HcAg.wUnpackOnce[rank][slot].store(true, std::memory_order_release);
    g_qwen4Tp4HcAg.wSlotKey[rank][slot] = key;
    barrierFn(barrierCtx);
    return cudaGetLastError() == cudaSuccess;
}

void FastllmCudaQwen4Tp4P2PResetSlots() {
    {
        std::lock_guard<std::mutex> lock(g_qwen4Tp4P2P.mu);
        if (g_qwen4Tp4P2P.inited && g_qwen4Tp4P2P.available) {
            int prevDev = -1;
            cudaGetDevice(&prevDev);
            for (int r = 0; r < 4; ++r) {
                cudaSetDevice(g_qwen4Tp4P2P.devs[r]);
                cudaDeviceSynchronize();
                g_qwen4Tp4P2P.smallGen[r] = 0;
                g_qwen4Tp4P2P.largeGen[r] = 0;
                g_qwen4Tp4P2P.qsaUsedOnce[r] = false;
                for (int sl = 0; sl < Qwen4Tp4P2PState::kLargeSlots; ++sl) {
                    g_qwen4Tp4P2P.largeSlotUsed[sl][r].store(false, std::memory_order_release);
                }
            }
            if (prevDev >= 0) cudaSetDevice(prevDev);
        }
    }
    {
        std::lock_guard<std::mutex> lock(g_qwen4Tp4HcAg.mu);
        if (g_qwen4Tp4HcAg.initialized) {
            int prevDev = -1;
            cudaGetDevice(&prevDev);
            for (int r = 0; r < 4; ++r) {
                cudaSetDevice(g_qwen4Tp4HcAg.devs[r]);
                cudaDeviceSynchronize();
                g_qwen4Tp4HcAg.chanUsedOnce[r] = false;
                for (int s = 0; s < 2; ++s) {
                    g_qwen4Tp4HcAg.wUnpackOnce[r][s].store(false, std::memory_order_release);
                    g_qwen4Tp4HcAg.wConsumedOnce[r][s] = false;
                    g_qwen4Tp4HcAg.wSlotKey[r][s].clear();
                }
            }
            if (prevDev >= 0) cudaSetDevice(prevDev);
        }
    }
}

bool FastllmCudaQwen4Tp4AcquireHcWeightsAsync(
        int rank, const int *devices4, int slot, const char *key,
        const void *wDownLocal, const void *wUpLocal, const void *wInjLocal,
        int rankDim, int localCh, int groups,
        fastllm::Data &fullDownOut, fastllm::Data &fullUpOut, fastllm::Data &fullInjOut,
        void (*barrierFn)(void *), void *barrierCtx) {
    using namespace fastllm;
    if (!FastllmCudaQwen4Tp4PrefetchHcWeightsAsync(
            rank, devices4, slot, key, wDownLocal, wUpLocal, wInjLocal,
            rankDim, localCh, groups, barrierFn, barrierCtx)) {
        return false;
    }
    const int myDev = devices4[rank];
    cudaSetDevice(myDev);
    cudaStreamWaitEvent(cudaStreamPerThread, g_qwen4Tp4HcAg.evWUnpackDone[rank][slot], 0);
    auto wrapBorrowed = [&](Data &out, void *ptr, const std::vector<int> &dims) {
        out.FreeSpace();
        out.dataType = FLOAT16;
        out.UpdateUnitSize();
        out.dataDevice = CUDA;
        out.dataDeviceIds = {myDev};
        out.isFake = true;
        out.cudaDataBorrowed = true;
        out.cudaData = ptr;
        out.Resize(dims);
        out.expansionDims = dims;
        out.expansionSize = out.Count(0);
        out.expansionBytes = out.GetBytes();
    };
    wrapBorrowed(fullDownOut, g_qwen4Tp4HcAg.dWDownFull[rank][slot], {rankDim, localCh * 4});
    wrapBorrowed(fullUpOut, g_qwen4Tp4HcAg.dWUpFull[rank][slot], {localCh * 4, rankDim});
    wrapBorrowed(fullInjOut, g_qwen4Tp4HcAg.dWInjFull[rank][slot], {groups, localCh * 4});
    return cudaGetLastError() == cudaSuccess;
}

void FastllmCudaQwen4Tp4ReleaseHcWeightsAsync(int rank, const int *devices4, int slot) {
    if (rank < 0 || rank >= 4 || !devices4 || (slot != 0 && slot != 1) || !g_qwen4Tp4HcAg.initialized) return;
    cudaSetDevice(devices4[rank]);
    cudaEventRecord(g_qwen4Tp4HcAg.evWConsumed[rank][slot], cudaStreamPerThread);
    g_qwen4Tp4HcAg.wConsumedOnce[rank][slot] = true;
}


// M12C-4 Knife G1+G2: Fast BF16 Embedding gather + BF16->FP32 Repeat4 + No-Block Factored Norm for Layer 0/1 attn_hc.
namespace {
__global__ void Qwen4GatherBf16EmbedKernel(
        const float * __restrict__ ids, const uint4 * __restrict__ weight,
        uint4 * __restrict__ out, int vecs, int vocabSize) {
    int tok = (int)(ids[blockIdx.x] + 1e-5f);
    if (tok < 0 || tok >= vocabSize) tok = 0;
    const uint4 *src = weight + int64_t(tok) * vecs;
    uint4 *dst = out + int64_t(blockIdx.x) * vecs;
    for (int v = threadIdx.x; v < vecs; v += blockDim.x) {
        dst[v] = src[v];
    }
}

__device__ __forceinline__ uint16_t Qwen4Fp32ToBf16Rne(float v) {
    uint32_t u = __float_as_uint(v);
    if ((u & 0x7FFFFFFFu) > 0x7F800000u) return 0x7FC0u; // NaN -> qNaN
    u += 0x7FFFu + ((u >> 16) & 1u);
    return static_cast<uint16_t>(u >> 16);
}

__global__ void Qwen4ScatterVisualFp32ToBf16Kernel(
        const float4 * __restrict__ visFp32,
        const int32_t * __restrict__ tokenOffsets,
        ushort4 * __restrict__ embBf16,
        int numRows, int vecs4, int seqLen) {
    const int r = blockIdx.x;
    if (r >= numRows) return;
    const int dstTok = tokenOffsets[r];
    if (dstTok < 0 || dstTok >= seqLen) return;
    const float4 *src = visFp32 + int64_t(r) * vecs4;
    ushort4 *dst = embBf16 + int64_t(dstTok) * vecs4;
    for (int v = threadIdx.x; v < vecs4; v += blockDim.x) {
        const float4 f = src[v];
        dst[v] = make_ushort4(
            Qwen4Fp32ToBf16Rne(f.x), Qwen4Fp32ToBf16Rne(f.y),
            Qwen4Fp32ToBf16Rne(f.z), Qwen4Fp32ToBf16Rne(f.w));
    }
}

__global__ void Qwen4Bf16ToFp32Repeat4Kernel(
        const uint4 * __restrict__ srcBf16, float4 * __restrict__ dstFp32,
        int tokens, int vecs8) {
    const int tok = blockIdx.x;
    if (tok >= tokens) return;
    const uint4 *s = srcBf16 + int64_t(tok) * vecs8;
    const int dstGroupVecs4 = vecs8 * 2;
    float4 *dBase = dstFp32 + int64_t(tok) * (dstGroupVecs4 * 4);
    for (int v = threadIdx.x; v < vecs8; v += blockDim.x) {
        const uint4 raw = s[v];
        const float4 f0 = make_float4(
            __uint_as_float((raw.x & 0xFFFFu) << 16), __uint_as_float(raw.x & 0xFFFF0000u),
            __uint_as_float((raw.y & 0xFFFFu) << 16), __uint_as_float(raw.y & 0xFFFF0000u));
        const float4 f1 = make_float4(
            __uint_as_float((raw.z & 0xFFFFu) << 16), __uint_as_float(raw.z & 0xFFFF0000u),
            __uint_as_float((raw.w & 0xFFFFu) << 16), __uint_as_float(raw.w & 0xFFFF0000u));
        #pragma unroll
        for (int g = 0; g < 4; ++g) {
            dBase[g * dstGroupVecs4 + v * 2 + 0] = f0;
            dBase[g * dstGroupVecs4 + v * 2 + 1] = f1;
        }
    }
}

template<int Threads, int Tiles>
__global__ void Qwen4FactoredPrefillNormNoBlockKernel(
        const float4 * __restrict__ input, const float4 * __restrict__ weight,
        float * __restrict__ scales, ushort4 * __restrict__ projection,
        int vectors, int groups, float eps) {
    const int item = blockIdx.x;
    const int group = item % groups;
    const uint64_t base = uint64_t(item) * vectors;
    float4 retained[Tiles];
    float sum = 0.0f;
#pragma unroll
    for (int tile = 0; tile < Tiles; ++tile) {
        const int i = threadIdx.x + tile * Threads;
        if (i >= vectors) continue;
        const float4 y = input[base + i];
        retained[tile] = y;
        sum += y.x * y.x + y.y * y.y + y.z * y.z + y.w * y.w;
    }
    __shared__ float warps[Threads / 32], scale;
    const int lane = threadIdx.x & 31;
#pragma unroll
    for (int offset = 16; offset > 0; offset >>= 1) sum += __shfl_down_sync(0xffffffffu, sum, offset);
    if (lane == 0) warps[threadIdx.x >> 5] = sum;
    __syncthreads();
    if (threadIdx.x < 32) {
        sum = lane < (Threads / 32) ? warps[lane] : 0.0f;
#pragma unroll
        for (int offset = 16; offset > 0; offset >>= 1) sum += __shfl_down_sync(0xffffffffu, sum, offset);
        if (lane == 0) scales[item] = scale = rsqrtf(sum / float(vectors * 4) + eps);
    }
    __syncthreads();
#pragma unroll
    for (int tile = 0; tile < Tiles; ++tile) {
        const int i = threadIdx.x + tile * Threads;
        if (i >= vectors) continue;
        const float4 x = retained[tile];
        const float4 w = weight[group * vectors + i];
        projection[base + i] = make_ushort4(
            __half_as_ushort(__float2half_rz(x.x * scale * w.x)),
            __half_as_ushort(__float2half_rz(x.y * scale * w.y)),
            __half_as_ushort(__float2half_rz(x.z * scale * w.z)),
            __half_as_ushort(__float2half_rz(x.w * scale * w.w)));
    }
}
} // namespace

bool FastllmCudaQwen4GatherBf16Embed(const fastllm::Data &inputIds, const fastllm::Data &weight,
                                     fastllm::Data &outBf16) {
    using namespace fastllm;
    if (weight.dataDevice != CUDA || weight.dataType != BFLOAT16 || !weight.cudaData ||
        weight.dims.size() != 2 || (weight.dims[1] & 7) != 0 ||
        inputIds.dataType != FLOAT32 || inputIds.Count(0) == 0) {
        fprintf(stderr, "[GatherBf16Embed] arg check fail: wDev=%d wDtype=%d wPtr=%p wDims=%zu inDtype=%d cnt=%llu\n",
                (int)weight.dataDevice, (int)weight.dataType, weight.cudaData, weight.dims.size(),
                (int)inputIds.dataType, (unsigned long long)inputIds.Count(0));
        return false;
    }
    const int tokens = int(inputIds.Count(0));
    const int vocab = weight.dims[0], dim = weight.dims[1];
    const int dev = FastllmCudaGetDevice();
    cudaError_t preErr = cudaPeekAtLastError();
    if (preErr != cudaSuccess) {
        fprintf(stderr, "[GatherBf16Embed] pre-existing CUDA error on dev=%d: %d (%s)\n",
                dev, (int)preErr, cudaGetErrorString(preErr));
    }
    if (!qwen4::PrepareOutput(outBf16, BFLOAT16, {1, tokens, dim}, dev)) {
        fprintf(stderr, "[GatherBf16Embed] PrepareOutput fail dev=%d tokens=%d dim=%d err=%s\n",
                dev, tokens, dim, cudaGetErrorString(cudaPeekAtLastError()));
        return false;
    }
    const float *idsPtr = static_cast<const float *>(FastllmCudaPrepareInput(inputIds));
    if (!idsPtr) {
        fprintf(stderr, "[GatherBf16Embed] PrepareInput fail dev=%d err=%s\n",
                dev, cudaGetErrorString(cudaPeekAtLastError()));
        return false;
    }
    Qwen4GatherBf16EmbedKernel<<<tokens, 128, 0, cudaStreamPerThread>>>(
        idsPtr, static_cast<const uint4 *>(weight.cudaData),
        static_cast<uint4 *>(outBf16.cudaData), dim >> 3, vocab);
    FastllmCudaFinishInput(inputIds, const_cast<float *>(idsPtr));
    cudaError_t postErr = cudaGetLastError();
    if (postErr != cudaSuccess) {
        fprintf(stderr, "[GatherBf16Embed] post-launch CUDA error dev=%d: %d (%s)\n",
                dev, (int)postErr, cudaGetErrorString(postErr));
        return false;
    }
    return true;
}

bool FastllmCudaQwen4ScatterVisualFp32ToBf16(
        fastllm::Data &embBf16, const int32_t *tokenOffsetsHost,
        const float *visualFp32Host, int numRows, int hiddenSize) {
    using namespace fastllm;
    if (numRows <= 0) return true;
    if (!tokenOffsetsHost || !visualFp32Host || hiddenSize <= 0 || (hiddenSize & 3) != 0 ||
        embBf16.dataDevice != CUDA || embBf16.dataType != BFLOAT16 || !embBf16.cudaData ||
        embBf16.dims.size() != 3 || embBf16.dims[0] != 1 || embBf16.dims[2] != hiddenSize) {
        return false;
    }
    const int seqLen = embBf16.dims[1];
    const size_t offBytes = size_t(numRows) * sizeof(int32_t);
    const size_t visBytes = size_t(numRows) * size_t(hiddenSize) * sizeof(float);
    int32_t *dOff = static_cast<int32_t *>(FastllmCudaMalloc(offBytes));
    float *dVis = dOff ? static_cast<float *>(FastllmCudaMalloc(visBytes)) : nullptr;
    if (!dOff || !dVis) {
        if (dVis) FastllmCudaFree(dVis);
        if (dOff) FastllmCudaFree(dOff);
        return false;
    }
    cudaError_t rc1 = cudaMemcpyAsync(dOff, tokenOffsetsHost, offBytes, cudaMemcpyHostToDevice, cudaStreamPerThread);
    cudaError_t rc2 = (rc1 == cudaSuccess)
        ? cudaMemcpyAsync(dVis, visualFp32Host, visBytes, cudaMemcpyHostToDevice, cudaStreamPerThread)
        : rc1;
    bool ok = (rc2 == cudaSuccess);
    if (ok) {
        Qwen4ScatterVisualFp32ToBf16Kernel<<<numRows, 256, 0, cudaStreamPerThread>>>(
            reinterpret_cast<const float4 *>(dVis), dOff,
            reinterpret_cast<ushort4 *>(embBf16.cudaData), numRows, hiddenSize >> 2, seqLen);
        ok = (cudaGetLastError() == cudaSuccess);
    }
    FastllmCudaFree(dVis);
    FastllmCudaFree(dOff);
    return ok;
}

bool FastllmCudaQwen4Bf16ToFp32Repeat4(const fastllm::Data &srcBf16, fastllm::Data &dstFp32) {
    using namespace fastllm;
    if (srcBf16.dataDevice != CUDA || srcBf16.dataType != BFLOAT16 || !srcBf16.cudaData ||
        srcBf16.dims.size() != 3 || srcBf16.dims[0] != 1 || (srcBf16.dims[2] & 7) != 0) return false;
    const int tokens = srcBf16.dims[1], dim = srcBf16.dims[2];
    const int dev = FastllmCudaGetDevice();
    if (!qwen4::PrepareOutput(dstFp32, FLOAT32, {1, tokens, dim * 4}, dev)) return false;
    Qwen4Bf16ToFp32Repeat4Kernel<<<tokens, 128, 0, cudaStreamPerThread>>>(
        static_cast<const uint4 *>(srcBf16.cudaData), static_cast<float4 *>(dstFp32.cudaData),
        tokens, dim >> 3);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4FactoredNormNoBlock(const fastllm::Data &input, const fastllm::Data &weight,
                                         int groups, float eps, fastllm::Data &scales, fastllm::Data &projection) {
    using namespace fastllm;
    constexpr int threads = 512, tiles = 2;
    if (groups != 4 || input.dataDevice != CUDA || input.dataType != FLOAT32 || !input.cudaData ||
        weight.dataDevice != CUDA || weight.dataType != FLOAT32 || !weight.cudaData ||
        input.dims.empty() || input.dims.back() <= 0 || (input.dims.back() % (4 * groups)) != 0 ||
        input.dataDeviceIds.size() != 1 || input.dataDeviceIds.front() != FastllmCudaGetDevice()) return false;
    const int width = input.dims.back() / groups;
    const uint64_t n = input.Count(0) / input.dims.back();
    if (n < 32 || n > INT_MAX / groups || width > tiles * threads * 4 ||
        weight.Count(0) != size_t(input.dims.back()) ||
        (uintptr_t(input.cudaData) & 15u) != 0u || (uintptr_t(weight.cudaData) & 15u) != 0u) return false;
    const int dev = input.dataDeviceIds.front(), rows = int(n);
    if (!qwen4::PrepareOutput(scales, FLOAT32, {rows, groups}, dev) ||
        !qwen4::PrepareOutput(projection, FLOAT16, input.dims, dev)) return false;
    Qwen4FactoredPrefillNormNoBlockKernel<threads, tiles><<<rows * groups, threads, 0, cudaStreamPerThread>>>(
        static_cast<const float4 *>(input.cudaData), static_cast<const float4 *>(weight.cudaData),
        static_cast<float *>(scales.cudaData), static_cast<ushort4 *>(projection.cudaData),
        width / 4, groups, eps);
    return cudaGetLastError() == cudaSuccess;
}

// ============================================================================
// Wave 10A: Dedicated SM75 Vision Encoder Kernels (cuda:4 fast multimodal path)
// ============================================================================
namespace {

__device__ __forceinline__ float Qwen4VisionBicubicWeightDev(float x) {
    constexpr float a = -0.75f;
    x = fabsf(x);
    if (x <= 1.0f) return ((a + 2.0f) * x - (a + 3.0f)) * x * x + 1.0f;
    if (x < 2.0f) return ((a * x - 5.0f * a) * x + 8.0f * a) * x - 4.0f * a;
    return 0.0f;
}

template <bool IS_UINT8, bool NEED_RESIZE>
__global__ void Qwen4VisionPreprocessKernel(
        const void * __restrict__ rawMedia,
        int sourceFrames, int sourceH, int sourceW,
        int gridT, int gridH, int gridW,
        int patchSize, int temporalPatchSize, int mergeSize,
        float mean0, float mean1, float mean2,
        float invStd0, float invStd1, float invStd2,
        half * __restrict__ patchesOut,
        float * __restrict__ posHOut,
        float * __restrict__ posWOut) {
    const int p = blockIdx.x;
    const int blockHCount = gridH / mergeSize;
    const int blockWCount = gridW / mergeSize;
    const int mergeArea = mergeSize * mergeSize;
    const int spatialPatches = gridH * gridW;
    const int t = p / spatialPatches;
    int rem = p - t * spatialPatches;
    const int blockIdx2 = rem / mergeArea;
    rem -= blockIdx2 * mergeArea;
    const int bH = blockIdx2 / blockWCount;
    const int bW = blockIdx2 - bH * blockWCount;
    const int mH = rem / mergeSize;
    const int mW = rem - mH * mergeSize;
    const int patchH = bH * mergeSize + mH;
    const int patchW = bW * mergeSize + mW;
    if (threadIdx.x == 0) {
        posHOut[p] = (float)patchH;
        posWOut[p] = (float)patchW;
    }

    const int targetH = gridH * patchSize;
    const int targetW = gridW * patchSize;
    const int patchArea = patchSize * patchSize;
    const int chanStride = temporalPatchSize * patchArea;
    const int patchDim = 3 * chanStride;
    half *dst = patchesOut + (uint64_t)p * patchDim;

    const float scaleY = (float)sourceH / (float)targetH;
    const float scaleX = (float)sourceW / (float)targetW;
    const float means[3] = {mean0, mean1, mean2};
    const float invStds[3] = {invStd0, invStd1, invStd2};

    auto readSrc = [&](int frame, int y, int x, int ch) -> float {
        const size_t idx = ((size_t)frame * sourceH * sourceW + (size_t)y * sourceW + x) * 3 + ch;
        if constexpr (IS_UINT8) {
            return (float)static_cast<const uint8_t *>(rawMedia)[idx];
        } else {
            return static_cast<const float *>(rawMedia)[idx];
        }
    };

    for (int idx = threadIdx.x; idx < patchDim; idx += blockDim.x) {
        const int ch = idx / chanStride;
        int r2 = idx - ch * chanStride;
        const int temporal = r2 / patchArea;
        r2 -= temporal * patchArea;
        const int py = r2 / patchSize;
        const int px = r2 - py * patchSize;
        const int srcFrame = min(t * temporalPatchSize + temporal, sourceFrames - 1);
        const int ty = patchH * patchSize + py;
        const int tx = patchW * patchSize + px;
        float pixel = 0.0f;
        if constexpr (!NEED_RESIZE) {
            pixel = readSrc(srcFrame, ty, tx, ch);
        } else {
            const float sy = ((float)ty + 0.5f) * scaleY - 0.5f;
            const float sx = ((float)tx + 0.5f) * scaleX - 0.5f;
            const int baseY = (int)floorf(sy);
            const int baseX = (int)floorf(sx);
            float wy[4], wx[4];
            int iy[4], ix[4];
            #pragma unroll
            for (int k = 0; k < 4; ++k) {
                iy[k] = max(0, min(sourceH - 1, baseY + k - 1));
                wy[k] = Qwen4VisionBicubicWeightDev(sy - (float)(baseY + k - 1));
                ix[k] = max(0, min(sourceW - 1, baseX + k - 1));
                wx[k] = Qwen4VisionBicubicWeightDev(sx - (float)(baseX + k - 1));
            }
            float acc = 0.0f;
            #pragma unroll
            for (int ky = 0; ky < 4; ++ky) {
                float rowAcc = 0.0f;
                #pragma unroll
                for (int kx = 0; kx < 4; ++kx) {
                    rowAcc = fmaf(readSrc(srcFrame, iy[ky], ix[kx], ch), wx[kx], rowAcc);
                }
                acc = fmaf(rowAcc, wy[ky], acc);
            }
            pixel = fminf(255.0f, fmaxf(0.0f, acc));
        }
        const float norm = (pixel * (1.0f / 255.0f) - means[ch]) * invStds[ch];
        dst[idx] = __float2half_rn(norm);
    }
}

template <int POS_DTYPE>
__global__ void Qwen4VisionAddPosEmbedKernel(
        half * __restrict__ hiddenStates,
        const void * __restrict__ posWeight,
        int hiddenSize, int gridPerSide,
        int gridT, int gridH, int gridW, int mergeSize) {
    const int p = blockIdx.x;
    const int blockWCount = gridW / mergeSize;
    const int mergeArea = mergeSize * mergeSize;
    const int spatialPatches = gridH * gridW;
    int rem = p % spatialPatches;
    const int blockIdx2 = rem / mergeArea;
    rem -= blockIdx2 * mergeArea;
    const int bH = blockIdx2 / blockWCount;
    const int bW = blockIdx2 - bH * blockWCount;
    const int mH = rem / mergeSize;
    const int mW = rem - mH * mergeSize;
    const int h = bH * mergeSize + mH;
    const int w = bW * mergeSize + mW;

    const float hIdx = gridH > 1 ? (float)h * (float)(gridPerSide - 1) / (float)(gridH - 1) : 0.0f;
    const float wIdx = gridW > 1 ? (float)w * (float)(gridPerSide - 1) / (float)(gridW - 1) : 0.0f;
    const int lowH = (int)floorf(hIdx);
    const int highH = min(lowH + 1, gridPerSide - 1);
    const float fracH = hIdx - (float)lowH;
    const int lowW = (int)floorf(wIdx);
    const int highW = min(lowW + 1, gridPerSide - 1);
    const float fracW = wIdx - (float)lowW;
    const float hh = fracH * fracW;
    const float hl = fracH - hh;
    const float lh = fracW - hh;
    const float ll = 1.0f - fracH - lh;

    const size_t o00 = ((size_t)lowH * gridPerSide + lowW) * hiddenSize;
    const size_t o01 = ((size_t)lowH * gridPerSide + highW) * hiddenSize;
    const size_t o10 = ((size_t)highH * gridPerSide + lowW) * hiddenSize;
    const size_t o11 = ((size_t)highH * gridPerSide + highW) * hiddenSize;

    auto readW = [&](size_t idx) -> float {
        if constexpr (POS_DTYPE == 0) return static_cast<const float *>(posWeight)[idx];
        else if constexpr (POS_DTYPE == 1) return __half2float(static_cast<const half *>(posWeight)[idx]);
        else return __bfloat162float(static_cast<const __nv_bfloat16 *>(posWeight)[idx]);
    };

    half *dst = hiddenStates + (size_t)p * hiddenSize;
    for (int col = threadIdx.x; col < hiddenSize; col += blockDim.x) {
        const float pe = readW(o00 + col) * ll + readW(o01 + col) * lh +
                         readW(o10 + col) * hl + readW(o11 + col) * hh;
        dst[col] = __float2half_rn(__half2float(dst[col]) + __half2float(__float2half_rn(pe)));
    }
}

__global__ void Qwen4VisionQkvSplitRopePermuteKernel(
        const half * __restrict__ qkv,
        const float * __restrict__ posH,
        const float * __restrict__ posW,
        half * __restrict__ qOut,
        half * __restrict__ kOut,
        half * __restrict__ vOut,
        int patchCount, int numHeads, int headDim,
        int temporalChunks, int spatialPatchCount) {
    const int p = blockIdx.x;
    const int h = blockIdx.y;
    const int j = threadIdx.x;
    const int quarter = headDim >> 2;
    const int halfD = headDim >> 1;
    if (j >= quarter) return;

    const int hidden = numHeads * headDim;
    const int t = p / spatialPatchCount;
    const int s = p - t * spatialPatchCount;
    const uint64_t dstBase = ((uint64_t)(h * temporalChunks + t) * spatialPatchCount + s) * headDim;
    const uint64_t srcRow = (uint64_t)p * (3 * hidden);

    const float invFreq = 1.0f / powf(10000.0f, (float)(2 * j) / (float)halfD);
    float sinH, cosH, sinW, cosW;
    sincosf(posH[p] * invFreq, &sinH, &cosH);
    sincosf(posW[p] * invFreq, &sinW, &cosW);

    const half *qSrc = qkv + srcRow + h * headDim;
    const half *kSrc = qSrc + hidden;
    const half *vSrc = kSrc + hidden;
    half *qDst = qOut + dstBase;
    half *kDst = kOut + dstBase;
    half *vDst = vOut + dstBase;

    const float q0 = __half2float(qSrc[j]);
    const float q1 = __half2float(qSrc[quarter + j]);
    const float q2 = __half2float(qSrc[halfD + j]);
    const float q3 = __half2float(qSrc[halfD + quarter + j]);
    qDst[j] = __float2half_rn(q0 * cosH - q2 * sinH);
    qDst[halfD + j] = __float2half_rn(q0 * sinH + q2 * cosH);
    qDst[quarter + j] = __float2half_rn(q1 * cosW - q3 * sinW);
    qDst[halfD + quarter + j] = __float2half_rn(q1 * sinW + q3 * cosW);

    const float k0 = __half2float(kSrc[j]);
    const float k1 = __half2float(kSrc[quarter + j]);
    const float k2 = __half2float(kSrc[halfD + j]);
    const float k3 = __half2float(kSrc[halfD + quarter + j]);
    kDst[j] = __float2half_rn(k0 * cosH - k2 * sinH);
    kDst[halfD + j] = __float2half_rn(k0 * sinH + k2 * cosH);
    kDst[quarter + j] = __float2half_rn(k1 * cosW - k3 * sinW);
    kDst[halfD + quarter + j] = __float2half_rn(k1 * sinW + k3 * cosW);

    vDst[j] = vSrc[j];
    vDst[quarter + j] = vSrc[quarter + j];
    vDst[halfD + j] = vSrc[halfD + j];
    vDst[halfD + quarter + j] = vSrc[halfD + quarter + j];
}

// SM75 WMMA Non-Causal Vision FlashAttention2 for head_dim=72 (padded to 80 in SMEM).
// Fuses output permute [H*T, S, 72] -> [T*S, H*72].
// BQ=64 (4 warps=128 threads), BK=64, 130 TFLOP/s FP16-accum QK^T & PV with FP32 accO,
// 2-pass register-parallel online softmax (zero sMax/sSum/sAlpha SMEM), 28.0 KiB SMEM -> 2 CTAs/SM.
__global__ __launch_bounds__(128, 2) void Qwen4VisionFlashAttnSm75D72Kernel(
        const half * __restrict__ Q,
        const half * __restrict__ K,
        const half * __restrict__ V,
        half * __restrict__ out,
        int S, int H, int T, float scale) {
#if __CUDA_ARCH__ >= 700
    using namespace nvcuda;
    constexpr int D = 72;
    constexpr int DPAD = 80;
    constexpr int BQ = 64;
    constexpr int BK = 64;
    constexpr float LOG2E = 1.4426950408889634f;

    union SmemUnion {
        struct {
            half sQ[BQ][DPAD];      // 10,240 B
            half sKV[BK][DPAD];     // 10,240 B (reused for K then V!)
            half sP[4][16][BK];     //  8,192 B (per-warp isolated QK scores -> softmax probs!)
        } loop;                     // 28,672 B
        float sOut[4][16][DPAD];    // 20,480 B
    };
    __shared__ __align__(32) SmemUnion smem;

    const int tid = threadIdx.x;
    const int warp = tid >> 5;
    const int lane = tid & 31;
    const int qBase = blockIdx.x * BQ;
    const int bh = blockIdx.y;
    const int h = bh / T;
    const int t = bh - h * T;
    const uint64_t bhStride = (uint64_t)S * D;
    const half *qHead = Q + (uint64_t)bh * bhStride;
    const half *kHead = K + (uint64_t)bh * bhStride;
    const half *vHead = V + (uint64_t)bh * bhStride;

    // Load sQ[64][80] pre-scaled by scale so FP16-accum QK^T stays strictly in FP16 range.
    const half2 hScale2 = __float2half2_rn(scale);
    for (int i = tid; i < BQ * 10; i += 128) {
        const int r = i / 10;
        const int c8 = i - r * 10;
        const int gr = qBase + r;
        union { uint4 u4; half2 h2[4]; } v;
        if (c8 < 9 && gr < S) {
            v.u4 = __ldg(reinterpret_cast<const uint4 *>(qHead + (uint64_t)gr * D + c8 * 8));
            v.h2[0] = __hmul2(v.h2[0], hScale2);
            v.h2[1] = __hmul2(v.h2[1], hScale2);
            v.h2[2] = __hmul2(v.h2[2], hScale2);
            v.h2[3] = __hmul2(v.h2[3], hScale2);
        } else {
            v.u4 = make_uint4(0, 0, 0, 0);
        }
        *reinterpret_cast<uint4 *>(&smem.loop.sQ[r][c8 * 8]) = v.u4;
    }
    __syncthreads();

    wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> fragQ[5];
    #pragma unroll
    for (int dt = 0; dt < 5; ++dt) {
        wmma::load_matrix_sync(fragQ[dt], &smem.loop.sQ[warp * 16][dt * 16], DPAD);
    }
    wmma::fragment<wmma::accumulator, 16, 16, 16, float> accO[5];
    #pragma unroll
    for (int dt = 0; dt < 5; ++dt) {
        wmma::fill_fragment(accO[dt], 0.0f);
    }

    // Each lane owns row r0 = (lane >> 2) and r1 = r0 + 8 in accO AND in the 2-pass softmax!
    // 4 lanes per row (cGroup = lane & 3), each lane handles 16 consecutive keys (2x uint4).
    const int accR0 = lane >> 2;
    const int accR1 = accR0 + 8;
    const int cGroup = lane & 3;
    const int cColBase = cGroup * 16;
    float mRow0 = -1.0e38f, mRow1 = -1.0e38f;
    float lRow0 = 0.0f, lRow1 = 0.0f;

    for (int kBase = 0; kBase < S; kBase += BK) {
        // 1. Load sK[64][80]
        for (int i = tid; i < BK * 10; i += 128) {
            const int r = i / 10;
            const int c8 = i - r * 10;
            const int gk = kBase + r;
            uint4 kv = make_uint4(0, 0, 0, 0);
            if (c8 < 9 && gk < S) {
                kv = __ldg(reinterpret_cast<const uint4 *>(kHead + (uint64_t)gk * D + c8 * 8));
            }
            *reinterpret_cast<uint4 *>(&smem.loop.sKV[r][c8 * 8]) = kv;
        }
        __syncthreads();

        // 2. QK^T at full 130 TFLOP/s FP16-accum: [16, 80] x [64, 80]^T -> sP[warp][16][64]
        {
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::col_major> fragK;
            wmma::fragment<wmma::accumulator, 16, 16, 16, half> fragS[4];
            #pragma unroll
            for (int kt = 0; kt < 4; ++kt) wmma::fill_fragment(fragS[kt], __float2half(0.0f));
            #pragma unroll
            for (int dt = 0; dt < 5; ++dt) {
                #pragma unroll
                for (int kt = 0; kt < 4; ++kt) {
                    wmma::load_matrix_sync(fragK, &smem.loop.sKV[kt * 16][dt * 16], DPAD);
                    wmma::mma_sync(fragS[kt], fragQ[dt], fragK, fragS[kt]);
                }
            }
            #pragma unroll
            for (int kt = 0; kt < 4; ++kt) {
                wmma::store_matrix_sync(&smem.loop.sP[warp][0][kt * 16], fragS[kt], BK, wmma::mem_row_major);
            }
        }
        __syncthreads();

        // 3. Load sV[64][80] into sKV (K is dead now!)
        for (int i = tid; i < BK * 10; i += 128) {
            const int r = i / 10;
            const int c8 = i - r * 10;
            const int gk = kBase + r;
            uint4 vv = make_uint4(0, 0, 0, 0);
            if (c8 < 9 && gk < S) {
                vv = __ldg(reinterpret_cast<const uint4 *>(vHead + (uint64_t)gk * D + c8 * 8));
            }
            *reinterpret_cast<uint4 *>(&smem.loop.sKV[r][c8 * 8]) = vv;
        }

        // 4. 2-pass warp-parallel online softmax (overlapped with V loads before __syncthreads!)
        auto softmaxRow = [&](int r, float &mRow, float &lRow) -> float {
            union { uint4 u4[2]; half2 h2[8]; } sPack;
            sPack.u4[0] = *reinterpret_cast<const uint4 *>(&smem.loop.sP[warp][r][cColBase]);
            sPack.u4[1] = *reinterpret_cast<const uint4 *>(&smem.loop.sP[warp][r][cColBase + 8]);
            float vals[16];
            float mx = -1.0e38f;
            #pragma unroll
            for (int j = 0; j < 8; ++j) {
                const float2 fv = __half22float2(sPack.h2[j]);
                const int k0 = kBase + cColBase + j * 2;
                const float v0 = (k0 < S) ? (fv.x * LOG2E) : -1.0e38f;
                const float v1 = (k0 + 1 < S) ? (fv.y * LOG2E) : -1.0e38f;
                vals[j * 2] = v0;
                vals[j * 2 + 1] = v1;
                mx = fmaxf(mx, fmaxf(v0, v1));
            }
            mx = fmaxf(mx, __shfl_xor_sync(0xffffffffu, mx, 1));
            mx = fmaxf(mx, __shfl_xor_sync(0xffffffffu, mx, 2));
            const float newM = fmaxf(mRow, mx);
            const float alpha = (mRow <= -1.0e30f) ? 0.0f : qwen4FastExp2(mRow - newM);
            float sm = 0.0f;
            #pragma unroll
            for (int j = 0; j < 8; ++j) {
                const int k0 = kBase + cColBase + j * 2;
                const float p0 = (k0 < S) ? qwen4FastExp2(vals[j * 2] - newM) : 0.0f;
                const float p1 = (k0 + 1 < S) ? qwen4FastExp2(vals[j * 2 + 1] - newM) : 0.0f;
                sm += p0 + p1;
                sPack.h2[j] = __floats2half2_rn(p0, p1);
            }
            sm += __shfl_xor_sync(0xffffffffu, sm, 1);
            sm += __shfl_xor_sync(0xffffffffu, sm, 2);
            *reinterpret_cast<uint4 *>(&smem.loop.sP[warp][r][cColBase]) = sPack.u4[0];
            *reinterpret_cast<uint4 *>(&smem.loop.sP[warp][r][cColBase + 8]) = sPack.u4[1];
            mRow = newM;
            lRow = lRow * alpha + sm;
            return alpha;
        };
        const float a0 = softmaxRow(accR0, mRow0, lRow0);
        const float a1 = softmaxRow(accR1, mRow1, lRow1);
        __syncthreads();

        // 5. P @ V at full 130 TFLOP/s FP16-accum -> FP32 accO[5]
        {
            wmma::fragment<wmma::matrix_a, 16, 16, 16, half, wmma::row_major> pa[4];
            #pragma unroll
            for (int kt = 0; kt < 4; ++kt) {
                wmma::load_matrix_sync(pa[kt], &smem.loop.sP[warp][0][kt * 16], BK);
            }
            wmma::fragment<wmma::matrix_b, 16, 16, 16, half, wmma::row_major> vb;
            wmma::fragment<wmma::accumulator, 16, 16, 16, half> pv;
            #pragma unroll
            for (int dt = 0; dt < 5; ++dt) {
                wmma::fill_fragment(pv, __float2half(0.0f));
                #pragma unroll
                for (int kt = 0; kt < 4; ++kt) {
                    wmma::load_matrix_sync(vb, &smem.loop.sKV[kt * 16][dt * 16], DPAD);
                    wmma::mma_sync(pv, pa[kt], vb, pv);
                }
                accO[dt].x[0] = fmaf(accO[dt].x[0], a0, __half2float(pv.x[0]));
                accO[dt].x[1] = fmaf(accO[dt].x[1], a0, __half2float(pv.x[1]));
                accO[dt].x[4] = fmaf(accO[dt].x[4], a0, __half2float(pv.x[4]));
                accO[dt].x[5] = fmaf(accO[dt].x[5], a0, __half2float(pv.x[5]));
                accO[dt].x[2] = fmaf(accO[dt].x[2], a1, __half2float(pv.x[2]));
                accO[dt].x[3] = fmaf(accO[dt].x[3], a1, __half2float(pv.x[3]));
                accO[dt].x[6] = fmaf(accO[dt].x[6], a1, __half2float(pv.x[6]));
                accO[dt].x[7] = fmaf(accO[dt].x[7], a1, __half2float(pv.x[7]));
            }
        }
        __syncthreads();
    }

    // Epilogue: normalize by lRow0/lRow1 in registers BEFORE storing to sOut!
    const float invL0 = 1.0f / fmaxf(lRow0, 1.0e-20f);
    const float invL1 = 1.0f / fmaxf(lRow1, 1.0e-20f);
    #pragma unroll
    for (int dt = 0; dt < 5; ++dt) {
        accO[dt].x[0] *= invL0; accO[dt].x[1] *= invL0;
        accO[dt].x[4] *= invL0; accO[dt].x[5] *= invL0;
        accO[dt].x[2] *= invL1; accO[dt].x[3] *= invL1;
        accO[dt].x[6] *= invL1; accO[dt].x[7] *= invL1;
        wmma::store_matrix_sync(&smem.sOut[warp][0][dt * 16], accO[dt], DPAD, wmma::mem_row_major);
    }
    __syncwarp();

    const int hidden = H * D;
    for (int i = lane; i < 16 * 9; i += 32) {
        const int r = i / 9;
        const int c8 = i - r * 9;
        const int gr = qBase + warp * 16 + r;
        if (gr < S) {
            const float *src = &smem.sOut[warp][r][c8 * 8];
            union { half2 h2[4]; uint4 u4; } pack;
            #pragma unroll
            for (int k = 0; k < 4; ++k) {
                pack.h2[k] = __floats2half2_rn(src[k * 2], src[k * 2 + 1]);
            }
            const uint64_t pIdx = (uint64_t)t * S + gr;
            *reinterpret_cast<uint4 *>(out + pIdx * hidden + (uint64_t)h * D + c8 * 8) = pack.u4;
        }
    }
#endif
}

template <bool USE_TANH>
__global__ void Qwen4VisionGeluFp16InplaceKernel(half2 * __restrict__ data, size_t n2) {
    const size_t i = (size_t)blockIdx.x * blockDim.x + threadIdx.x;
    if (i >= n2) return;
    const float2 v = __half22float2(data[i]);
    auto act = [](float x) -> float {
        if constexpr (USE_TANH) {
            return 0.5f * x * (1.0f + tanhf(0.7978845608028654f * (x + 0.044715f * x * x * x)));
        } else {
            return 0.5f * x * (1.0f + erff(x * 0.7071067811865475f));
        }
    };
    data[i] = __floats2half2_rn(act(v.x), act(v.y));
}

} // namespace

bool FastllmCudaQwen4VisionPreprocess(
        const fastllm::Data &rawInput,
        int sourceFrames, int sourceH, int sourceW,
        int gridT, int gridH, int gridW,
        int patchSize, int temporalPatchSize, int mergeSize,
        const std::vector<float> &mean, const std::vector<float> &stdv,
        int gpuDev,
        fastllm::Data &patchesHalf, fastllm::Data &posHGpu, fastllm::Data &posWGpu) {
    using namespace fastllm;
    const bool isUint8 = (rawInput.dataType == INT8);
    if ((!isUint8 && rawInput.dataType != FLOAT32) || mean.size() != 3 || stdv.size() != 3) return false;
    const int patchCount = gridT * gridH * gridW;
    const int patchDim = 3 * temporalPatchSize * patchSize * patchSize;
    if (patchCount <= 0 || patchDim <= 0) return false;

    const int prevDev = FastllmCudaGetDevice();
    FastllmCudaSetDevice(gpuDev);
    const size_t rawBytes = rawInput.GetBytes();
    void *dRaw = FastllmCudaMalloc(rawBytes);
    if (!dRaw) { FastllmCudaSetDevice(prevDev); return false; }
    if (rawInput.dataDevice == CUDA && rawInput.cudaData) {
        cudaMemcpyAsync(dRaw, rawInput.cudaData, rawBytes, cudaMemcpyDeviceToDevice, cudaStreamPerThread);
    } else if (rawInput.cpuData) {
        cudaMemcpyAsync(dRaw, rawInput.cpuData, rawBytes, cudaMemcpyHostToDevice, cudaStreamPerThread);
    } else {
        FastllmCudaFree(dRaw);
        FastllmCudaSetDevice(prevDev);
        return false;
    }

    if (!qwen4::PrepareOutput(patchesHalf, FLOAT16, {patchCount, patchDim}, gpuDev) ||
        !qwen4::PrepareOutput(posHGpu, FLOAT32, {1, patchCount}, gpuDev) ||
        !qwen4::PrepareOutput(posWGpu, FLOAT32, {1, patchCount}, gpuDev)) {
        FastllmCudaFree(dRaw);
        FastllmCudaSetDevice(prevDev);
        return false;
    }

    const bool needResize = (sourceH != gridH * patchSize || sourceW != gridW * patchSize);
    const float inv0 = 1.0f / stdv[0], inv1 = 1.0f / stdv[1], inv2 = 1.0f / stdv[2];
    if (isUint8 && !needResize) {
        Qwen4VisionPreprocessKernel<true, false><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            dRaw, sourceFrames, sourceH, sourceW, gridT, gridH, gridW, patchSize, temporalPatchSize, mergeSize,
            mean[0], mean[1], mean[2], inv0, inv1, inv2,
            static_cast<half *>(patchesHalf.cudaData),
            static_cast<float *>(posHGpu.cudaData), static_cast<float *>(posWGpu.cudaData));
    } else if (isUint8 && needResize) {
        Qwen4VisionPreprocessKernel<true, true><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            dRaw, sourceFrames, sourceH, sourceW, gridT, gridH, gridW, patchSize, temporalPatchSize, mergeSize,
            mean[0], mean[1], mean[2], inv0, inv1, inv2,
            static_cast<half *>(patchesHalf.cudaData),
            static_cast<float *>(posHGpu.cudaData), static_cast<float *>(posWGpu.cudaData));
    } else if (!isUint8 && !needResize) {
        Qwen4VisionPreprocessKernel<false, false><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            dRaw, sourceFrames, sourceH, sourceW, gridT, gridH, gridW, patchSize, temporalPatchSize, mergeSize,
            mean[0], mean[1], mean[2], inv0, inv1, inv2,
            static_cast<half *>(patchesHalf.cudaData),
            static_cast<float *>(posHGpu.cudaData), static_cast<float *>(posWGpu.cudaData));
    } else {
        Qwen4VisionPreprocessKernel<false, true><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            dRaw, sourceFrames, sourceH, sourceW, gridT, gridH, gridW, patchSize, temporalPatchSize, mergeSize,
            mean[0], mean[1], mean[2], inv0, inv1, inv2,
            static_cast<half *>(patchesHalf.cudaData),
            static_cast<float *>(posHGpu.cudaData), static_cast<float *>(posWGpu.cudaData));
    }
    FastllmCudaFree(dRaw);
    const bool ok = (cudaGetLastError() == cudaSuccess);
    FastllmCudaSetDevice(prevDev);
    return ok;
}

bool FastllmCudaQwen4VisionAddPosEmbed(
        fastllm::Data &hiddenStates, const fastllm::Data &posWeight,
        int gridPerSide, int gridT, int gridH, int gridW, int mergeSize) {
    using namespace fastllm;
    if (hiddenStates.dataDevice != CUDA || hiddenStates.dataType != FLOAT16 || !hiddenStates.cudaData ||
        posWeight.dataDevice != CUDA || !posWeight.cudaData ||
        hiddenStates.dims.size() != 3 || hiddenStates.dims[0] != 1) return false;
    const int patchCount = hiddenStates.dims[1];
    const int hiddenSize = hiddenStates.dims[2];
    if (patchCount != gridT * gridH * gridW) return false;
    if (posWeight.dataType == FLOAT32) {
        Qwen4VisionAddPosEmbedKernel<0><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            static_cast<half *>(hiddenStates.cudaData), posWeight.cudaData,
            hiddenSize, gridPerSide, gridT, gridH, gridW, mergeSize);
    } else if (posWeight.dataType == FLOAT16) {
        Qwen4VisionAddPosEmbedKernel<1><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            static_cast<half *>(hiddenStates.cudaData), posWeight.cudaData,
            hiddenSize, gridPerSide, gridT, gridH, gridW, mergeSize);
    } else if (posWeight.dataType == BFLOAT16) {
        Qwen4VisionAddPosEmbedKernel<2><<<patchCount, 256, 0, cudaStreamPerThread>>>(
            static_cast<half *>(hiddenStates.cudaData), posWeight.cudaData,
            hiddenSize, gridPerSide, gridT, gridH, gridW, mergeSize);
    } else {
        return false;
    }
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4VisionQkvSplitRopePermute(
        const fastllm::Data &qkv, const fastllm::Data &posHGpu, const fastllm::Data &posWGpu,
        int numHeads, int headDim, int temporalChunks, int spatialPatchCount,
        fastllm::Data &qOut, fastllm::Data &kOut, fastllm::Data &vOut) {
    using namespace fastllm;
    if (qkv.dataDevice != CUDA || qkv.dataType != FLOAT16 || !qkv.cudaData ||
        posHGpu.dataDevice != CUDA || posWGpu.dataDevice != CUDA ||
        (headDim & 3) != 0 || headDim > 256) return false;
    const int patchCount = temporalChunks * spatialPatchCount;
    const int dev = qkv.dataDeviceIds.empty() ? FastllmCudaGetDevice() : qkv.dataDeviceIds.front();
    if (!qwen4::PrepareOutput(qOut, FLOAT16, {numHeads * temporalChunks, spatialPatchCount, headDim}, dev) ||
        !qwen4::PrepareOutput(kOut, FLOAT16, {numHeads * temporalChunks, spatialPatchCount, headDim}, dev) ||
        !qwen4::PrepareOutput(vOut, FLOAT16, {numHeads * temporalChunks, spatialPatchCount, headDim}, dev)) return false;
    const int threads = ((headDim >> 2) + 31) & ~31;
    Qwen4VisionQkvSplitRopePermuteKernel<<<dim3(patchCount, numHeads), threads, 0, cudaStreamPerThread>>>(
        static_cast<const half *>(qkv.cudaData),
        static_cast<const float *>(posHGpu.cudaData),
        static_cast<const float *>(posWGpu.cudaData),
        static_cast<half *>(qOut.cudaData),
        static_cast<half *>(kOut.cudaData),
        static_cast<half *>(vOut.cudaData),
        patchCount, numHeads, headDim, temporalChunks, spatialPatchCount);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4VisionFlashAttnSm75(
        const fastllm::Data &q, const fastllm::Data &k, const fastllm::Data &v,
        int numHeads, int temporalChunks, int spatialPatchCount, float scale,
        fastllm::Data &outputMerged) {
    using namespace fastllm;
    if (q.dataDevice != CUDA || q.dataType != FLOAT16 || !q.cudaData ||
        k.dataDevice != CUDA || k.dataType != FLOAT16 || !k.cudaData ||
        v.dataDevice != CUDA || v.dataType != FLOAT16 || !v.cudaData ||
        q.dims.size() != 3 || q.dims[2] != 72 ||
        q.dims[0] != numHeads * temporalChunks || q.dims[1] != spatialPatchCount) return false;
    const int dev = q.dataDeviceIds.empty() ? FastllmCudaGetDevice() : q.dataDeviceIds.front();
    static thread_local int visFlashDev = -1;
    if (visFlashDev != dev) {
        cudaFuncSetAttribute(Qwen4VisionFlashAttnSm75D72Kernel,
                             cudaFuncAttributePreferredSharedMemoryCarveout, 100);
        cudaGetLastError();
        visFlashDev = dev;
    }
    const int patchCount = temporalChunks * spatialPatchCount;
    if (!qwen4::PrepareOutput(outputMerged, FLOAT16, {1, patchCount, numHeads * 72}, dev)) return false;
    dim3 grid((spatialPatchCount + 63) / 64, numHeads * temporalChunks);
    Qwen4VisionFlashAttnSm75D72Kernel<<<grid, 128, 0, cudaStreamPerThread>>>(
        static_cast<const half *>(q.cudaData),
        static_cast<const half *>(k.cudaData),
        static_cast<const half *>(v.cudaData),
        static_cast<half *>(outputMerged.cudaData),
        spatialPatchCount, numHeads, temporalChunks, scale);
    return cudaGetLastError() == cudaSuccess;
}

bool FastllmCudaQwen4VisionGeluFp16Inplace(fastllm::Data &data, bool useTanh) {
    using namespace fastllm;
    if (data.dataDevice != CUDA || data.dataType != FLOAT16 || !data.cudaData) return false;
    const uint64_t total = data.Count(0);
    if ((total & 1u) != 0u || total == 0) return false;
    const size_t n2 = total >> 1;
    const int blocks = (int)((n2 + 255) / 256);
    if (useTanh) {
        Qwen4VisionGeluFp16InplaceKernel<true><<<blocks, 256, 0, cudaStreamPerThread>>>(
            static_cast<half2 *>(data.cudaData), n2);
    } else {
        Qwen4VisionGeluFp16InplaceKernel<false><<<blocks, 256, 0, cudaStreamPerThread>>>(
            static_cast<half2 *>(data.cudaData), n2);
    }
    return cudaGetLastError() == cudaSuccess;
}
