#include "models/qwen4_exp.h"
#include <cstdlib>
#include <iostream>
#include <stdexcept>

namespace fastllm {
struct Qwen4PrefixCacheTestAccess {
    static void Run() {
        SetDeviceMap({{"cpu",1}}); SetThreads(1);
        const std::vector<std::string> names = {
            "mtp.pre_fc_norm_embedding.weight", "mtp.pre_fc_norm_hidden.weight",
            "model.language_model.layers.1.ple.norm_key.weight",
            "model.language_model.layers.1.ple.norm_query.weight",
            "model.language_model.layers.1.ple.norm_conv.weight",
            "mtp.hyper_connection_mixer.hc_norm.weight",
            "mtp.layers.0.self_attn.q_norm.weight",
            "mtp.layers.0.self_attn.k_norm.weight",
            "mtp.layers.0.self_attn.indexer.q_layernorm.weight",
            "mtp.layers.0.self_attn.indexer.k_layernorm.weight"};
        for (auto type : {FLOAT32,FLOAT16,BFLOAT16}) {
            for (const auto &name : names) {
                Data norm(type,{3},std::vector<float>{0.0f,-0.5f,1.0f});
                Qwen4ExpModel::ApplyStreamingNormOffset(name,norm);
                if (norm.dataType != FLOAT32 || norm.cpuData == nullptr)
                    throw std::runtime_error("streaming norm was not expanded on CPU: " + name);
                const float *value = reinterpret_cast<const float *>(norm.cpuData);
                if (value[0]!=1.0f || value[1]!=0.5f || value[2]!=2.0f)
                    throw std::runtime_error("streaming norm differs from offset checkpoint convention: " + name);
            }
            Data linearNorm(type,{3},std::vector<float>{0.0f,-0.5f,1.0f});
            Qwen4ExpModel::ApplyStreamingNormOffset(
                "model.language_model.layers.0.linear_attn.norm.weight",linearNorm);
            Data converted; ToDataType(linearNorm,converted,FLOAT32);
            const float *value = reinterpret_cast<const float *>(converted.cpuData);
            if (linearNorm.dataType != type || value[0]!=0 || value[1]!=-0.5f || value[2]!=1)
                throw std::runtime_error("GDN absolute norm was incorrectly offset");
        }
    }
};
}
int main() {
    unsetenv("FASTLLM_TP");
    try {
        fastllm::Qwen4PrefixCacheTestAccess::Run();
        std::cout << "PASS streamed MTP/PLE norm values match checkpoint offsets without changing GDN norms\n";
        return 0;
    } catch (const std::exception &e) {std::cerr << e.what() << '\n';return 1;}
}
