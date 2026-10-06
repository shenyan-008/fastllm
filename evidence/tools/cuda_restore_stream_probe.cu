// Seconds, one GPU, 16 MiB: exercise the actual restore copy helper across
// the same persistent-worker/PTDS boundary used by threaded TP.
#include <cuda_runtime.h>
#include "utils/persistent_worker_group.h"
#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <vector>

extern "C" {
void FastllmCudaCopyFromHostToDevice(void *, void *, size_t);
void *FastllmCudaEventCreate();
void FastllmCudaEventRecordCurrentThread(void *);
void FastllmCudaCurrentThreadStreamWaitEvent(void *);
void FastllmCudaEventDestroy(void *);
}

static void Check(cudaError_t error) {
    if (error!=cudaSuccess) throw std::runtime_error(cudaGetErrorString(error));
}
__global__ void Verify(const uint32_t *values,int count,uint32_t expected,int *bad) {
    int index=blockIdx.x*blockDim.x+threadIdx.x;
    if(index<count && values[index]!=expected) atomicAdd(bad,1);
}
int main() {
    try {
        Check(cudaSetDevice(0));
        const int count=4*1024*1024;
        std::vector<uint32_t> source(count);
        uint32_t *values=nullptr;int *bad=nullptr;
        Check(cudaMalloc(&values,count*sizeof(uint32_t)));Check(cudaMalloc(&bad,sizeof(int)));
        void *event=FastllmCudaEventCreate();
        fastllm::PersistentWorkerGroup workers;
        int failed[2]={0,0};
        for(int mode=0;mode<2;++mode) for(int iteration=1;iteration<=20;++iteration) {
            Check(cudaMemset(values,0,count*sizeof(uint32_t)));
            Check(cudaDeviceSynchronize());
            std::fill(source.begin(),source.end(),uint32_t(iteration));
            FastllmCudaCopyFromHostToDevice(values,source.data(),count*sizeof(uint32_t));
            if(mode) FastllmCudaEventRecordCurrentThread(event);
            std::vector<std::exception_ptr> errors(2);
            workers.RunWithCaller({0,1},[&](int rank) {
                if(rank==0)return;
                Check(cudaSetDevice(0));
                if(mode)FastllmCudaCurrentThreadStreamWaitEvent(event);
                Check(cudaMemsetAsync(bad,0,sizeof(int),cudaStreamPerThread));
                Verify<<<(count+255)/256,256,0,cudaStreamPerThread>>>(values,count,iteration,bad);
                Check(cudaStreamSynchronize(cudaStreamPerThread));
                int actual=0;Check(cudaMemcpy(&actual,bad,sizeof(int),cudaMemcpyDeviceToHost));
                if(actual)++failed[mode];
            },errors);
            for(auto &error:errors)if(error)std::rethrow_exception(error);
        }
        workers.Stop();FastllmCudaEventDestroy(event);cudaFree(bad);cudaFree(values);
        std::printf("restore-copy actual helper: without_event_failures=%d with_event_failures=%d rounds=20\n",
                    failed[0],failed[1]);
        return failed[1]?1:0;
    } catch(const std::exception &error) {std::fprintf(stderr,"FAIL %s\n",error.what());return 1;}
}
