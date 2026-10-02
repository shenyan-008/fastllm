// Standalone GPU peer-to-peer bandwidth probe for the TP5 x PP2 deployment.
//
// Measures, for a list of (src -> dst) card pairs:
//   * CUDA P2P capability, as reported by cudaDeviceCanAccessPeer;
//   * the exact call the PP2 handoff uses: cudaMemcpyPeerAsync;
//   * a kernel running on the destination that reads the peer buffer.
//
// It only allocates memory on the cards, does not touch other processes and
// prints one JSON object so the numbers can be filed as evidence.
//
// Build:
//   nvcc -O3 -arch=sm_75 -o p2p_bandwidth p2p_bandwidth.cu
// Run:
//   ./p2p_bandwidth --bytes 268435456 --iters 20

#include <cuda_runtime.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#define CUDA_CHECK(call)                                                     \
    do {                                                                     \
        cudaError_t status = (call);                                         \
        if (status != cudaSuccess) {                                         \
            std::fprintf(stderr, "CUDA error %s at %s:%d\n",                 \
                         cudaGetErrorString(status), __FILE__, __LINE__);    \
            std::exit(1);                                                    \
        }                                                                    \
    } while (0)

// Reads the peer buffer once so the copy cannot be optimised away.
__global__ void PeerReadKernel(const float4 *__restrict__ src,
                               float *__restrict__ sink, long long count) {
    const long long stride = (long long)blockDim.x * gridDim.x;
    float acc = 0.0f;
    for (long long i = (long long)blockIdx.x * blockDim.x + threadIdx.x;
         i < count; i += stride) {
        const float4 value = src[i];
        acc += value.x + value.y + value.z + value.w;
    }
    if (acc == 12345.678f) {  // never true; keeps the loads alive
        sink[threadIdx.x] = acc;
    }
}

struct PairResult {
    int src = 0;
    int dst = 0;
    bool canPeer = false;
    double memcpyGbPerSec = 0.0;
    double kernelReadGbPerSec = 0.0;
    std::string error;
};

int main(int argc, char **argv) {
    long long bytes = 256LL * 1024 * 1024;
    int iters = 20;
    int warmup = 3;
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--bytes") && i + 1 < argc) {
            bytes = std::atoll(argv[++i]);
        } else if (!std::strcmp(argv[i], "--iters") && i + 1 < argc) {
            iters = std::atoi(argv[++i]);
        } else if (!std::strcmp(argv[i], "--warmup") && i + 1 < argc) {
            warmup = std::atoi(argv[++i]);
        }
    }

    int deviceCount = 0;
    CUDA_CHECK(cudaGetDeviceCount(&deviceCount));
    int wantSrc = -1;
    int wantDst = -1;
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--src") && i + 1 < argc) {
            wantSrc = std::atoi(argv[++i]);
        } else if (!std::strcmp(argv[i], "--dst") && i + 1 < argc) {
            wantDst = std::atoi(argv[++i]);
        }
    }
    if (deviceCount < 10 && (wantSrc < 0 || wantDst < 0)) {
        std::fprintf(stderr, "need 10 devices, found %d\n", deviceCount);
        return 1;
    }

    int onlySrc = wantSrc;
    int onlyDst = wantDst;

    // --multi: several destination cards read from one source concurrently.
    // Aggregate throughput is the definition a multi-card P2P figure reports.
    int multiDsts[8];
    int multiCount = 0;
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--multi") && i + 1 < argc) {
            char *token = std::strtok(argv[++i], ",");
            while (token != nullptr && multiCount < 8) {
                multiDsts[multiCount++] = std::atoi(token);
                token = std::strtok(nullptr, ",");
            }
        }
    }
    if (multiCount > 0) {
        if (wantSrc < 0) {
            std::fprintf(stderr, "--multi needs --src\n");
            return 1;
        }
        const int src = wantSrc;
        void *peerBuffer = nullptr;
        CUDA_CHECK(cudaSetDevice(src));
        if (cudaMalloc(&peerBuffer, bytes) != cudaSuccess) {
            std::fprintf(stderr, "cudaMalloc on source failed\n");
            return 1;
        }
        CUDA_CHECK(cudaMemsetAsync(peerBuffer, 1, bytes));
        CUDA_CHECK(cudaDeviceSynchronize());
        std::vector<void *> buffers(multiCount, nullptr);
        std::vector<cudaStream_t> streams(multiCount, nullptr);
        std::vector<cudaEvent_t> starts(multiCount, nullptr);
        std::vector<cudaEvent_t> stops(multiCount, nullptr);
        for (int i = 0; i < multiCount; ++i) {
            const int dst = multiDsts[i];
            CUDA_CHECK(cudaSetDevice(dst));
            int canPeer = 0;
            CUDA_CHECK(cudaDeviceCanAccessPeer(&canPeer, dst, src));
            if (!canPeer) {
                std::fprintf(stderr, "dst %d cannot peer src %d\n", dst, src);
                return 1;
            }
            cudaError_t enabled = cudaDeviceEnablePeerAccess(src, 0);
            if (enabled != cudaSuccess &&
                enabled != cudaErrorPeerAccessAlreadyEnabled) {
                std::fprintf(stderr, "peer enable %d->%d: %s\n", dst, src,
                             cudaGetErrorString(enabled));
                return 1;
            }
            CUDA_CHECK(cudaMalloc(&buffers[i], bytes));
            CUDA_CHECK(cudaStreamCreate(&streams[i]));
            CUDA_CHECK(cudaEventCreate(&starts[i]));
            CUDA_CHECK(cudaEventCreate(&stops[i]));
        }
        for (int round = 0; round < warmup; ++round) {
            for (int i = 0; i < multiCount; ++i) {
                CUDA_CHECK(cudaMemcpyPeerAsync(buffers[i], multiDsts[i],
                                               peerBuffer, src, bytes,
                                               streams[i]));
            }
            for (int i = 0; i < multiCount; ++i) {
                CUDA_CHECK(cudaSetDevice(multiDsts[i]));
                CUDA_CHECK(cudaDeviceSynchronize());
            }
        }
        for (int i = 0; i < multiCount; ++i) {
            CUDA_CHECK(cudaSetDevice(multiDsts[i]));
            CUDA_CHECK(cudaEventRecord(starts[i], streams[i]));
        }
        for (int round = 0; round < iters; ++round) {
            for (int i = 0; i < multiCount; ++i) {
                CUDA_CHECK(cudaMemcpyPeerAsync(buffers[i], multiDsts[i],
                                               peerBuffer, src, bytes,
                                               streams[i]));
            }
        }
        double worstMs = 0.0;
        for (int i = 0; i < multiCount; ++i) {
            CUDA_CHECK(cudaSetDevice(multiDsts[i]));
            CUDA_CHECK(cudaEventRecord(stops[i], streams[i]));
            CUDA_CHECK(cudaEventSynchronize(stops[i]));
            float ms = 0.0f;
            CUDA_CHECK(cudaEventElapsedTime(&ms, starts[i], stops[i]));
            if (ms > worstMs) {
                worstMs = ms;
            }
        }
        const double totalBytes = (double)bytes * iters * multiCount;
        const double aggregate = totalBytes / (worstMs / 1000.0) / 1e9;
        const double perPair = (double)bytes * iters / (worstMs / 1000.0) / 1e9;

        // Second path: plain cudaMemcpyAsync inside one device's context.
        // Separating the two shows whether the ceiling is peer address
        // translation or the shared PCIe fabric.
        CUDA_CHECK(cudaSetDevice(src));
        for (int i = 0; i < multiCount; ++i) {
            CUDA_CHECK(cudaMemcpyAsync(buffers[i], peerBuffer, bytes,
                                       cudaMemcpyDefault, streams[i]));
        }
        for (int i = 0; i < multiCount; ++i) {
            CUDA_CHECK(cudaSetDevice(src));
            CUDA_CHECK(cudaEventRecord(starts[i], streams[i]));
        }
        for (int round = 0; round < iters; ++round) {
            for (int i = 0; i < multiCount; ++i) {
                CUDA_CHECK(cudaMemcpyAsync(buffers[i], peerBuffer, bytes,
                                           cudaMemcpyDefault, streams[i]));
            }
        }
        double plainWorstMs = 0.0;
        for (int i = 0; i < multiCount; ++i) {
            CUDA_CHECK(cudaEventRecord(stops[i], streams[i]));
            CUDA_CHECK(cudaEventSynchronize(stops[i]));
            float ms = 0.0f;
            CUDA_CHECK(cudaEventElapsedTime(&ms, starts[i], stops[i]));
            if (ms > plainWorstMs) {
                plainWorstMs = ms;
            }
        }
        const double plainAggregate =
            (double)bytes * iters * multiCount / (plainWorstMs / 1000.0) / 1e9;
        const double plainPerPair =
            (double)bytes * iters / (plainWorstMs / 1000.0) / 1e9;
        std::printf("[\n  {\"src\": %d, \"dsts\": [", src);
        for (int i = 0; i < multiCount; ++i) {
            std::printf("%s%d", i ? ", " : "", multiDsts[i]);
        }
        std::printf("], \"concurrent\": %d, \"aggregate_gb_s\": %.2f, "
                    "\"per_pair_gb_s\": %.2f, \"error\": \"\"}\n]\n",
                    multiCount, aggregate, perPair);
        std::printf("{\"plain_memcpy_aggregate_gb_s\": %.2f, "
                    "\"plain_memcpy_per_pair_gb_s\": %.2f}\n",
                    plainAggregate, plainPerPair);
        for (int i = 0; i < multiCount; ++i) {
            CUDA_CHECK(cudaSetDevice(multiDsts[i]));
            cudaEventDestroy(starts[i]);
            cudaEventDestroy(stops[i]);
            cudaStreamDestroy(streams[i]);
            cudaFree(buffers[i]);
        }
        CUDA_CHECK(cudaSetDevice(src));
        cudaFree(peerBuffer);
        return 0;
    }

    const int pairs[][2] = {
        {0, 1}, {1, 0}, {0, 2}, {0, 4},   // inside PEX group 0
        {5, 6}, {6, 5}, {5, 9},           // inside PEX group 1
        {0, 5}, {5, 0}, {4, 9}, {9, 4},   // across the two groups
    };
    int pairCount = (int)(sizeof(pairs) / sizeof(pairs[0]));
    int singlePair[1][2];
    const int (*pairList)[2] = pairs;
    if (onlySrc >= 0 && onlyDst >= 0) {
        singlePair[0][0] = onlySrc;
        singlePair[0][1] = onlyDst;
        pairList = singlePair;
        pairCount = 1;
    }

    std::vector<PairResult> results;
    std::printf("[\n");
    bool first = true;
    for (int p = 0; p < pairCount; ++p) {
        const int src = pairList[p][0];
        const int dst = pairList[p][1];
        PairResult row;
        row.src = src;
        row.dst = dst;

        const bool selfCopy = (src == dst);
        int canPeer = 0;
        CUDA_CHECK(cudaSetDevice(dst));
        if (!selfCopy) {
            CUDA_CHECK(cudaDeviceCanAccessPeer(&canPeer, dst, src));
        }
        row.canPeer = selfCopy ? true : (canPeer == 1);
        if (!row.canPeer) {
            row.error = "cudaDeviceCanAccessPeer=0";
            results.push_back(row);
            continue;
        }
        cudaError_t enabled = selfCopy ? cudaSuccess
                                       : cudaDeviceEnablePeerAccess(src, 0);
        if (!selfCopy && enabled != cudaSuccess &&
            enabled != cudaErrorPeerAccessAlreadyEnabled) {
            row.error = cudaGetErrorString(enabled);
            results.push_back(row);
            continue;
        }

        void *peerBuffer = nullptr;
        void *localBuffer = nullptr;
        void *sink = nullptr;
        CUDA_CHECK(cudaSetDevice(src));
        if (cudaMalloc(&peerBuffer, bytes) != cudaSuccess) {
            row.error = "cudaMalloc on source failed";
            results.push_back(row);
            continue;
        }
        CUDA_CHECK(cudaSetDevice(dst));
        if (cudaMalloc(&localBuffer, bytes) != cudaSuccess ||
            cudaMalloc(&sink, 4096) != cudaSuccess) {
            row.error = "cudaMalloc on destination failed";
            (void)cudaSetDevice(src);
            cudaFree(peerBuffer);
            results.push_back(row);
            continue;
        }
        CUDA_CHECK(cudaMemsetAsync(peerBuffer, 1, bytes));
        CUDA_CHECK(cudaDeviceSynchronize());

        // --- cudaMemcpyPeerAsync, the same primitive as the PP2 handoff ---
        cudaEvent_t start = nullptr;
        cudaEvent_t stop = nullptr;
        CUDA_CHECK(cudaEventCreate(&start));
        CUDA_CHECK(cudaEventCreate(&stop));
        for (int i = 0; i < warmup; ++i) {
            CUDA_CHECK(cudaMemcpyPeerAsync(localBuffer, dst, peerBuffer, src,
                                           bytes));
        }
        CUDA_CHECK(cudaDeviceSynchronize());
        CUDA_CHECK(cudaEventRecord(start));
        for (int i = 0; i < iters; ++i) {
            CUDA_CHECK(cudaMemcpyPeerAsync(localBuffer, dst, peerBuffer, src,
                                           bytes));
        }
        CUDA_CHECK(cudaEventRecord(stop));
        CUDA_CHECK(cudaEventSynchronize(stop));
        float memcpyMs = 0.0f;
        CUDA_CHECK(cudaEventElapsedTime(&memcpyMs, start, stop));
        row.memcpyGbPerSec =
            (double)bytes * iters / (memcpyMs / 1000.0) / 1e9;

        // --- kernel on destination reading the peer buffer directly ---
        const long long vectors = bytes / (long long)sizeof(float4);
        const int threads = 256;
        const int blocks = 1024;
        for (int i = 0; i < warmup; ++i) {
            PeerReadKernel<<<blocks, threads>>>(
                reinterpret_cast<const float4 *>(peerBuffer),
                reinterpret_cast<float *>(sink), vectors);
        }
        CUDA_CHECK(cudaDeviceSynchronize());
        CUDA_CHECK(cudaEventRecord(start));
        for (int i = 0; i < iters; ++i) {
            PeerReadKernel<<<blocks, threads>>>(
                reinterpret_cast<const float4 *>(peerBuffer),
                reinterpret_cast<float *>(sink), vectors);
        }
        CUDA_CHECK(cudaEventRecord(stop));
        CUDA_CHECK(cudaEventSynchronize(stop));
        float kernelMs = 0.0f;
        CUDA_CHECK(cudaEventElapsedTime(&kernelMs, start, stop));
        row.kernelReadGbPerSec = (double)bytes * iters / (kernelMs / 1000.0) / 1e9;

        CUDA_CHECK(cudaEventDestroy(start));
        CUDA_CHECK(cudaEventDestroy(stop));
        cudaFree(localBuffer);
        cudaFree(sink);
        CUDA_CHECK(cudaSetDevice(src));
        cudaFree(peerBuffer);
        results.push_back(row);
    }

    for (const PairResult &row : results) {
        if (!first) {
            std::printf(",\n");
        }
        first = false;
        std::printf(
            "  {\"src\": %d, \"dst\": %d, \"can_peer\": %s, "
            "\"memcpy_peer_gb_s\": %.2f, \"kernel_read_gb_s\": %.2f, "
            "\"error\": \"%s\"}",
            row.src, row.dst, row.canPeer ? "true" : "false",
            row.memcpyGbPerSec, row.kernelReadGbPerSec, row.error.c_str());
    }
    std::printf("\n]\n");

    const char *visible = std::getenv("CUDA_VISIBLE_DEVICES");
    std::fprintf(stderr, "bytes=%lld iters=%d warmup=%d visible=%s\n", bytes,
                 iters, warmup, visible == nullptr ? "(all)" : visible);
    return 0;
}
