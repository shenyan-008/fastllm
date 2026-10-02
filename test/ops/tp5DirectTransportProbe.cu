// Isolated hardware gate, not the later FastLLM multi-group implementation.
// CUDA_VISIBLE_DEVICES must name precisely the currently idle test devices.
#include <cuda_runtime.h>
#include <nccl.h>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

static void Check(cudaError_t error) {
    if(error!=cudaSuccess) throw std::runtime_error(cudaGetErrorString(error));
}
static void Nccl(ncclResult_t error) {
    if(error!=ncclSuccess) throw std::runtime_error(ncclGetErrorString(error));
}
static void Require(bool ok,const char *message) {
    if(!ok) throw std::runtime_error(message);
}

__global__ void Fill(float *data,int n,int owner) {
    const int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<n) data[i]=static_cast<float>(owner*10000+i);
}
__global__ void ReadPeer(const float *remote,float *local,int n) {
    const int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<n) local[i]=remote[i]*2.0f+1.0f;
}

class Buffers {
public:
    std::vector<float*> source,dest;
    std::vector<cudaStream_t> streams;
    std::vector<ncclComm_t> comms;
    explicit Buffers(int count) : source(count,nullptr),dest(count,nullptr),
        streams(count,nullptr),comms(count,nullptr) {}
    ~Buffers() {
        for(size_t i=0;i<source.size();++i) {
            cudaSetDevice(static_cast<int>(i));
            if(comms[i]) ncclCommDestroy(comms[i]);
            if(streams[i]) cudaStreamDestroy(streams[i]);
            if(source[i]) cudaFree(source[i]);
            if(dest[i]) cudaFree(dest[i]);
        }
    }
};

int main(int argc,char **argv) {
    try {
        const bool peer_only=argc==2 && std::string(argv[1])=="--peer-only";
        Require(argc==1 || peer_only,"unknown probe arguments");
        const char *visible=std::getenv("CUDA_VISIBLE_DEVICES");
        Require(visible && *visible,"explicit CUDA_VISIBLE_DEVICES is required");
        int count=0;Check(cudaGetDeviceCount(&count));
        Require(count==(peer_only?2:5),"probe requires exactly two peer devices or one TP5");
        constexpr int n=65536;
        Buffers buffers(count);
        for(int device=0;device<count;++device) {
            Check(cudaSetDevice(device));
            cudaDeviceProp props{};Check(cudaGetDeviceProperties(&props,device));
            Require(props.major==7 && props.minor==5,"this task only tests SM75");
            char bus[32];Check(cudaDeviceGetPCIBusId(bus,sizeof(bus),device));
            std::cout<<"DEVICE local="<<device<<" visible="<<visible<<" bus="<<bus
                     <<" name="<<props.name<<'\n';
            Check(cudaMalloc(reinterpret_cast<void**>(&buffers.source[device]),n*sizeof(float)));
            Check(cudaMalloc(reinterpret_cast<void**>(&buffers.dest[device]),n*sizeof(float)));
            Check(cudaStreamCreateWithFlags(&buffers.streams[device],cudaStreamNonBlocking));
            Fill<<<(n+255)/256,256,0,buffers.streams[device]>>>(buffers.source[device],n,device+1);
            Check(cudaGetLastError());Check(cudaStreamSynchronize(buffers.streams[device]));
        }
        std::vector<float> result(n);
        for(int reader=0;reader<count;++reader) for(int owner=0;owner<count;++owner) {
            if(reader==owner) continue;
            int can=0;Check(cudaDeviceCanAccessPeer(&can,reader,owner));
            Require(can!=0,"peer access capability missing; CPU staging is forbidden");
            Check(cudaSetDevice(reader));
            const auto enable=cudaDeviceEnablePeerAccess(owner,0);
            if(enable!=cudaErrorPeerAccessAlreadyEnabled) Check(enable);
            else cudaGetLastError();
            // The GPU kernel dereferences another GPU's resident allocation.
            // No host copy can substitute for this peer address load.
            ReadPeer<<<(n+255)/256,256,0,buffers.streams[reader]>>>(
                buffers.source[owner],buffers.dest[reader],n);
            Check(cudaGetLastError());Check(cudaStreamSynchronize(buffers.streams[reader]));
            Check(cudaMemcpy(result.data(),buffers.dest[reader],n*sizeof(float),cudaMemcpyDeviceToHost));
            for(int i=0;i<n;++i) Require(result[i]==static_cast<float>((owner+1)*10000+i)*2+1,
                                         "direct peer kernel returned wrong bytes");
            std::cout<<"PASS DIRECT_KERNEL reader="<<reader<<" owner="<<owner<<'\n';
        }
        if(peer_only) {std::cout<<"PASS cross-stage bidirectional direct peer loads\n";return 0;}
        const char *shm=std::getenv("NCCL_SHM_DISABLE");
        Require(shm && std::string(shm)=="1","NCCL_SHM_DISABLE=1 is required");
        std::vector<int> devices(count);
        for(int i=0;i<count;++i) devices[i]=i;
        Nccl(ncclCommInitAll(buffers.comms.data(),count,devices.data()));
        for(bool inplace:{false,true}) {
            for(int r=0;r<count;++r) {
                Check(cudaSetDevice(r));std::fill(result.begin(),result.end(),static_cast<float>(r+1));
                Check(cudaMemcpy(buffers.source[r],result.data(),n*sizeof(float),cudaMemcpyHostToDevice));
            }
            Nccl(ncclGroupStart());
            for(int r=0;r<count;++r) {
                Check(cudaSetDevice(r));
                Nccl(ncclAllReduce(buffers.source[r],inplace?buffers.source[r]:buffers.dest[r],
                                  n,ncclFloat,ncclSum,buffers.comms[r],buffers.streams[r]));
            }
            Nccl(ncclGroupEnd());
            for(int r=0;r<count;++r) {
                Check(cudaSetDevice(r));Check(cudaStreamSynchronize(buffers.streams[r]));
                Check(cudaMemcpy(result.data(),inplace?buffers.source[r]:buffers.dest[r],
                                 n*sizeof(float),cudaMemcpyDeviceToHost));
                for(float value:result) Require(value==15.0f,"TP5 all-reduce sum mismatch");
            }
            std::cout<<"PASS NCCL TP5 allreduce inplace="<<inplace<<'\n';
        }
        std::fill(result.begin(),result.end(),37.0f);
        Check(cudaSetDevice(0));
        Check(cudaMemcpy(buffers.source[0],result.data(),n*sizeof(float),cudaMemcpyHostToDevice));
        Nccl(ncclGroupStart());
        for(int r=0;r<count;++r) {
            Check(cudaSetDevice(r));
            Nccl(ncclBroadcast(buffers.source[r],buffers.dest[r],n,ncclFloat,0,
                               buffers.comms[r],buffers.streams[r]));
        }
        Nccl(ncclGroupEnd());
        for(int r=0;r<count;++r) {
            Check(cudaSetDevice(r));Check(cudaStreamSynchronize(buffers.streams[r]));
            Check(cudaMemcpy(result.data(),buffers.dest[r],n*sizeof(float),cudaMemcpyDeviceToHost));
            for(float value:result) Require(value==37.0f,"TP5 broadcast mismatch");
        }
        std::cout<<"PASS NCCL TP5 broadcast; external transport-log validation is mandatory\n";
        return 0;
    } catch(const std::exception &error) {std::cerr<<"FAIL "<<error.what()<<'\n';return 1;}
}
