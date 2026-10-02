// 对照实验：GPU->GPU 直连 P2P  vs  GPU->主机内存->GPU 中转
#include <cuda_runtime.h>
#include <cstdio>
#include <cstdlib>
#define CK(x) do{cudaError_t s=(x); if(s!=cudaSuccess){printf("CUDA %s @%d\n",cudaGetErrorString(s),__LINE__);exit(1);} }while(0)
static double bw(long long bytes,int iters,float ms){return (double)bytes*iters/(ms/1000.0)/1e9;}
int main(){
    const long long bytes=256LL<<20; const int iters=10, warm=2;
    int a=0,b=1;
    CK(cudaSetDevice(b)); int can=0; CK(cudaDeviceCanAccessPeer(&can,b,a));
    printf("cudaDeviceCanAccessPeer(%d,%d)=%d\n",b,a,can);
    cudaError_t en=cudaDeviceEnablePeerAccess(a,0);
    printf("cudaDeviceEnablePeerAccess=%s\n",cudaGetErrorString(en));
    if(!can){printf("直连不可用，无法对照\n");return 0;}
    void *pa=nullptr,*pb=nullptr,*host=nullptr;
    CK(cudaSetDevice(a)); CK(cudaMalloc(&pa,bytes)); CK(cudaMemset(pa,1,bytes));
    CK(cudaSetDevice(b)); CK(cudaMalloc(&pb,bytes));
    CK(cudaHostAlloc(&host,bytes,cudaHostAllocDefault));   // 可分页锁定主机内存
    CK(cudaDeviceSynchronize());
    cudaEvent_t ev0,ev1; CK(cudaEventCreate(&ev0)); CK(cudaEventCreate(&ev1));
    // 1) 直连 P2P
    for(int i=0;i<warm;i++) CK(cudaMemcpyPeerAsync(pb,b,pa,a,bytes));
    CK(cudaDeviceSynchronize()); CK(cudaEventRecord(ev0));
    for(int i=0;i<iters;i++) CK(cudaMemcpyPeerAsync(pb,b,pa,a,bytes));
    CK(cudaEventRecord(ev1)); CK(cudaEventSynchronize(ev1));
    float ms1=0; CK(cudaEventElapsedTime(&ms1,ev0,ev1));
    // 2) 经主机内存中转
    CK(cudaSetDevice(a)); CK(cudaMemcpyAsync(host,pa,bytes,cudaMemcpyDeviceToHost));
    CK(cudaDeviceSynchronize());
    CK(cudaSetDevice(b)); CK(cudaMemcpyAsync(pb,host,bytes,cudaMemcpyHostToDevice));
    CK(cudaDeviceSynchronize()); CK(cudaEventRecord(ev0));
    for(int i=0;i<iters;i++){
        CK(cudaSetDevice(a)); CK(cudaMemcpyAsync(host,pa,bytes,cudaMemcpyDeviceToHost));
        CK(cudaDeviceSynchronize());
        CK(cudaSetDevice(b)); CK(cudaMemcpyAsync(pb,host,bytes,cudaMemcpyHostToDevice));
        CK(cudaDeviceSynchronize());
    }
    CK(cudaEventRecord(ev1)); CK(cudaEventSynchronize(ev1));
    float ms2=0; CK(cudaEventElapsedTime(&ms2,ev0,ev1));
    printf("直连 P2P      : %.2f GB/s\n", bw(bytes,iters,ms1));
    printf("经CPU内存中转 : %.2f GB/s\n", bw(bytes,iters,ms2));
    printf("倍数          : %.2fx\n", bw(bytes,iters,ms1)/bw(bytes,iters,ms2));
    return 0;
}
