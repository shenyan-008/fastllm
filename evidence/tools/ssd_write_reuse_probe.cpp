#include "utils/disk_prefix_cache.h"
#include "utils/disk_prefix_write_coordinator.h"

#include <filesystem>
#include <iostream>
#include <stdexcept>

using fastllm::DiskPrefixCache;
using fastllm::DiskPrefixV4Store;
using Json = DiskPrefixCache::Json;

static void Require(bool value, const std::string &message) {
    if (!value) throw std::runtime_error(message);
}

int main(int argc, char **argv) {
    if (argc != 2 || std::filesystem::exists(argv[1])) return 2;
    try {
        namespace write = fastllm::prefix_write;
        auto coordinator = write::CreateCoordinator(64ULL << 20);
        write::TicketId owner;
        Require(coordinator->TryAdmit({1,0},"same-prefix",4096,owner) == write::Admission::Accepted,
                "owner admission failed");
        write::TicketId duplicate;
        Require(coordinator->TryAdmit({2,0},"same-prefix",4096,duplicate) == write::Admission::Joined,
                "equivalent repeat was rejected");
        Require(coordinator->HostCreditsInUse() == 4096,"duplicate reserved another payload");
        coordinator->Complete(owner,write::Terminal::Committed);
        Require(coordinator->HostCreditsInUse() == 0,"owner completion retained duplicate credit");
        std::cout << "T0 in-flight duplicate belongs to existing owner: PASS\n";
        std::filesystem::create_directories(argv[1]);
        const auto identity = DiskPrefixCache::Digest("reuse-probe-identity");
        const auto key = DiskPrefixCache::Digest("reuse-probe-key");
        const std::string payload(4096, 'R');
        const auto hash = DiskPrefixCache::Digest(payload);
        const Json state = Json::object{{"kind","prefix"},{"length",128},
            {"family_identity",identity},{"kv_dtype","fp8_e4m3"},{"provenance","native"},
            {"prefix",key},{"linear_chunks",Json::array{
                Json::object{{"sha256",hash},{"bytes",4096}}}}};
        std::string error;
        auto store = DiskPrefixV4Store::Open(argv[1],64ULL << 20,error);
        Require(bool(store),error);
        for (int replay = 0; replay < 3; ++replay) {
            Require(store->SubmitStaged(key,identity,identity,state,true,{{hash,payload}},error),error);
            Require(store->ReapCheckpoint(nullptr,error),error);
            // Barrier on the existing actor also observes any erroneous
            // preserve-before-drop repost after a successful deduplication.
            Require(store->PutMetadata("probe-barrier","{}",error),error);
        }
        std::string parseError;
        auto profile = Json::parse(store->Profile(),parseError);
        std::cout << "T0 reuse profile: " << profile.dump() << '\n';
        Require(profile["preserved_on_drop"].number_value() == 0,
                "successful duplicate was reposted as an unprepared preservation");
        Require(profile["reused_checkpoints_cum"].number_value() == 2 &&
                profile["failed_checkpoints_cum"].number_value() == 0,"replay result accounting");
        Require(store->InFlightBytes() == 0,"replay retained in-flight bytes");
        std::vector<std::string> bytes;
        Require(store->Load(key,identity,bytes,error),error);
        Require(std::find(bytes.begin(),bytes.end(),payload) != bytes.end(),"payload changed");
        // A failed accepted write must stay observable after nonblocking reap
        // removes its in-flight bytes. Empty queues alone cannot mean success.
        Require(store->SubmitStaged(DiskPrefixCache::Digest("bad-key"),identity,identity,
            Json::object{{"kind","prefix"},{"length",128},{"family_identity",identity},{"kv","invalid"}},
            false,{},error),error);
        Require(!store->ReapCheckpoint(nullptr,error),"bad accepted write reported success");
        Require(store->InFlightBytes() == 0,"failed write retained queue bytes");
        profile = Json::parse(store->Profile(),parseError);
        Require(profile["failed_checkpoints_cum"].number_value() > 0,"reap erased write failure");
        std::cout << "T0 accepted-write failure after drain: PASS\n";
        store.reset();
        store = DiskPrefixV4Store::Open(argv[1],64ULL << 20,error);
        Require(bool(store),error);
        Require(store->Load(key,identity,bytes,error),error);
        std::cout << "T0 duplicate submission/durable reopen: PASS\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << "T0 reuse: FAIL " << error.what() << '\n';
        return 1;
    }
}
