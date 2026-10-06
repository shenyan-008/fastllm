#ifdef NDEBUG
#undef NDEBUG
#endif
#include "utils/disk_prefix_cache.h"
#include <sqlite3.h>
#include <cassert>
#include <csignal>
#include <cstring>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <map>
#include <algorithm>
#include <thread>
#include <chrono>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

using Cache=fastllm::DiskPrefixCache;
using Json=Cache::Json;
namespace fs=std::filesystem;
static const uint64_t MiB=uint64_t(1)<<20;
static const std::string identity=Cache::Digest("storage-test-target");
static const std::string family=Cache::Digest("storage-test-family");
static std::string key(const std::string &name) { return Cache::Digest(name); }
template<class F> static bool fails(F fn) { try { fn(); return false; } catch (const std::exception &) { return true; } }
static Json save(Cache &cache,const std::string &name,const std::string &data,int length=8192,const Json &shared=Json()) {
    auto writer=cache.BeginWrite(data.size()+MiB);
    auto chunks=writer.StoreBytes(data.size(),[&](size_t offset,char *out,size_t bytes) { memcpy(out,data.data()+offset,bytes); });
    Json state=Json::object{{"kind","prefix"},{"length",length},{"kv_dtype","fp8_e4m3"},{"chunks",chunks},{"shared",shared}};
    writer.Commit(key(name),state); return state;
}
static std::string load(Cache &cache,const std::string &name,size_t bytes) {
    auto reader=cache.BeginRead(); const auto state=reader.Load(key(name));
    std::string result(bytes,'\0');
    reader.ReadBytes(state["chunks"],bytes,[&](size_t offset,const char *data,size_t count) { memcpy(result.data()+offset,data,count); });
    return result;
}
static uint64_t scalar(const fs::path &root,const std::string &sql) {
    sqlite3 *db=nullptr; assert(sqlite3_open_v2((root/"v3/catalog.sqlite3").c_str(),&db,SQLITE_OPEN_READONLY,nullptr)==SQLITE_OK);
    sqlite3_stmt *stmt=nullptr; assert(sqlite3_prepare_v2(db,sql.c_str(),-1,&stmt,nullptr)==SQLITE_OK);
    assert(sqlite3_step(stmt)==SQLITE_ROW); uint64_t value=sqlite3_column_int64(stmt,0);
    sqlite3_finalize(stmt); sqlite3_close(db); return value;
}
static void sql(const fs::path &root,const std::string &command) {
    sqlite3 *db=nullptr; assert(sqlite3_open_v2((root/"v3/catalog.sqlite3").c_str(),&db,SQLITE_OPEN_READWRITE,nullptr)==SQLITE_OK);
    assert(sqlite3_exec(db,command.c_str(),nullptr,nullptr,nullptr)==SQLITE_OK); sqlite3_close(db);
}
static fs::path container(const fs::path &root,uint64_t id) {
    char name[64]; snprintf(name,sizeof(name),"container-%012llu.data",(unsigned long long)id);
    return root/"v3/containers"/name;
}
static uint64_t diskBytes(const fs::path &root) {
    uint64_t total=0;
    for (auto &entry:fs::recursive_directory_iterator(root)) if (entry.is_regular_file()) total+=entry.file_size();
    return total;
}
static void checkChild(pid_t pid,int exitCode) {
    int status=0; assert(waitpid(pid,&status,0)==pid && WIFEXITED(status) && WEXITSTATUS(status)==exitCode);
}
static void quota(Cache &cache,uint64_t limit) {
    auto status=cache.CapacityStatus();
    assert(std::stoull(status["physical_bytes"].string_value())+
           std::stoull(status["reserved_bytes"].string_value())<=limit);
}
static void crashPublication(const fs::path &root,const char *point,bool committed) {
    pid_t pid=fork(); assert(pid>=0);
    if (!pid) {
        try {
            Cache cache(root.string(),identity,128*MiB,family);
            setenv("FASTLLM_DISK_CACHE_FAILPOINT",point,1);
            save(cache,"crash",std::string(2*MiB,'q'));
            _exit(88);
        } catch (...) { _exit(89); }
    }
    checkChild(pid,87);
    Cache cache(root.string(),identity,128*MiB,family);
    if (committed) assert(load(cache,"crash",2*MiB)==std::string(2*MiB,'q'));
    else assert(fails([&] { load(cache,"crash",2*MiB); }));
    save(cache,"after-crash","new complete checkpoint");
    assert(load(cache,"after-crash",23)=="new complete checkpoint");
}
// A checksummed table alone cannot prove that every object reached storage.
// Both formats must exclude a damaged payload when rebuilding the catalog.
static void manifestRecovery(const fs::path &root,bool legacy) {
    fs::create_directories(root/"v3");
    if (legacy) { std::ofstream f(root/"v3/FORMAT"); f<<"fastllm-prefix-v3 packed-log-1\n"; }
    const std::string payload(MiB,'p');
    {
        Cache cache(root.string(),identity,128*MiB,family);
        save(cache,"bad",payload);
        save(cache,"good","safe");
    }
    const auto c=scalar(root,"SELECT container FROM objects WHERE hash='"+Cache::Digest(payload)+"'");
    const auto off=scalar(root,"SELECT offset+payload_offset+bytes-1 FROM objects WHERE hash='"+Cache::Digest(payload)+"'");
    { std::fstream f(container(root,c),std::ios::binary|std::ios::in|std::ios::out); f.seekp(off); f.put('x'); }
    {
        Cache cache(root.string(),identity,128*MiB,family);
        assert(fails([&]{load(cache,"bad",payload.size());}));
        cache.RebuildIndex();
        assert(cache.ListCheckpoints().size()==1);
        assert(load(cache,"good",4)=="safe");
        assert(fails([&]{load(cache,"bad",payload.size());}));
    }
}

static void parallelChunks(const fs::path &root) {
    const std::string payload(3*Cache::ChunkBytes+123,'h');
    {
        Cache cache(root.string(),identity,256*MiB,family);
        auto writer=cache.BeginWrite(payload.size());
        // 适配 S1 API：StoreBytes 已经按 ChunkBytes 切分并返回逐个 chunk 描述，
        // 所以大于 ChunkBytes 的 payload 同样得到 4 个 chunk。
        auto chunks=writer.StoreBytes(payload.size(),[&](size_t off,char* p,size_t n){memcpy(p,payload.data()+off,n);});
        assert(chunks.size()==4);
        writer.Commit(key("parallel"),Json::object{{"kind","prefix"},{"length",32768},{"chunks",chunks}});
    }
    Cache cache(root.string(),identity,256*MiB,family);
    assert(load(cache,"parallel",payload.size())==payload);
    cache.RebuildIndex();
    assert(load(cache,"parallel",payload.size())==payload);
}
static void crashCompaction(const fs::path &path,const char *point) {
    {
        // Multiple partially live containers force the bounded compaction path
        // after FIFO retires the oldest checkpoint.
        Cache cache(path.string(),identity,256*MiB,family,4*MiB);
        for (int i=0;i<8;++i) save(cache,"old-"+std::to_string(i),std::string(MiB,char('a'+i)),2048*(i+1));
        cache.PutMetadata("manifest",Json::object{{"contents",std::string(300000,'m')}});
    }
    pid_t child=fork(); assert(child>=0);
    if (!child) {
        setenv("FASTLLM_DISK_CACHE_FAILPOINT",point,1);
        try { Cache cache(path.string(),identity,12*MiB,family,4*MiB);
              save(cache,"incoming",std::string(MiB,'z'));
              _exit(88); }
        catch (...) { _exit(89); }
    }
    checkChild(child,87);
    Cache recovered(path.string(),identity,256*MiB,family,16*MiB);
    const auto before=recovered.ListCheckpoints();
    for (const auto &checkpoint:before) for (int i=0;i<8;++i)
        if (checkpoint.key==key("old-"+std::to_string(i)))
            assert(load(recovered,"old-"+std::to_string(i),MiB)==std::string(MiB,char('a'+i)));
    recovered.RebuildIndex();
    const auto after=recovered.ListCheckpoints(); assert(before.size()==after.size());
    for (const auto &checkpoint:before) {
        bool found=false; for (const auto &other:after) found|=checkpoint.key==other.key; assert(found);
    }
    assert(recovered.GetMetadata("manifest")["contents"].string_value()==std::string(300000,'m'));
}
static void longContextMetadata(const fs::path &path) {
    const std::string text=" \t\n\r"+std::string(R"(quote " backslash \ escaped \" pair \\ 中文)")+" \t\n";
    const Json strings=Json::object{{"text",text},{"key \" \\ \t",text},
        {"number",0.125},{"integer",-17},{"boolean",true},{"null",Json()}};
    Json expected; uint64_t prettyBytes=0,storedBytes=0;
    {
        Cache cache(path.string(),identity,512*MiB,family);
        auto writer=cache.BeginWrite(MiB);
        const auto chunks=writer.StoreBytes(1,[](size_t,char *out,size_t) { *out='x'; });
        Json::array kv; kv.reserve(262144/128*4);
        // Match the 256K/TP4 manifest geometry: 2,048 token ranges, four
        // ranks, 16 ordinary-attention layers and K/V => 262,144 segments.
        // Only serialization is under test; bundles share a one-byte fixture
        // instead of allocating the real GPU tensors described by the fields.
        for (int begin=0;begin<262144;begin+=128) for (int rank=0;rank<4;++rank) {
            Json::array segments; segments.reserve(32);
            for (int layer=0;layer<16;++layer) for (int side=0;side<2;++side)
                segments.emplace_back(Json::object{{"layer",layer*4+3},{"side",side},{"rank",rank},
                    {"begin",begin},{"tokens",128},{"page",128},{"heads",1},{"dim",256},{"dtype",3},
                    {"ranges",Json::array{Json::array{rank,rank+1}}},
                    {"bytes",double(32768)},{"offset",double((layer*2+side)*32768)}});
            kv.emplace_back(Json::object{{"bytes",double(MiB)},{"segments",std::move(segments)},{"chunks",chunks}});
        }
        expected=Json::object{{"kind","prefix"},{"length",262144},{"kv_dtype","fp8_e4m3"},
            {"kv",std::move(kv)},{"strings",strings}};
        prettyBytes=expected.dump().size();
        assert(prettyBytes>Cache::MaxMetadataBytes);
        assert(writer.Commit(key("long-metadata"),expected));
        storedBytes=scalar(path,"SELECT bytes FROM checkpoints WHERE key='"+key("long-metadata")+"'");
        assert(storedBytes>0 && storedBytes<=Cache::MaxMetadataBytes && storedBytes<prettyBytes);
    }
    {
        Cache cache(path.string(),identity,512*MiB,family);
        cache.PutMetadata("escaped-strings",strings);
        const Json tooLarge=Json::object{{"kind","prefix"},{"length",262144},
            {"contents",std::string(Cache::MaxMetadataBytes+1,'x')}};
        auto rejectsContent=[&](auto action) {
            try { action(); assert(false); }
            catch (const std::exception &error) { assert(std::string(error.what())=="manifest_too_large"); }
        };
        rejectsContent([&] { auto writer=cache.BeginWrite(MiB); writer.Commit(key("too-large"),tooLarge); });
        rejectsContent([&] { cache.PutMetadata("too-large",tooLarge); });
        assert(cache.ListCheckpoints().size()==1 && cache.GetMetadata("too-large").is_null());
    }
    const pid_t child=fork(); assert(child>=0);
    if (!child) {
        try {
            Cache reopened(path.string(),identity,512*MiB,family);
            auto reader=reopened.BeginRead(); const auto actual=reader.Load(key("long-metadata"));
            assert(actual==expected && actual["strings"]==strings);
            assert(reopened.GetMetadata("escaped-strings")==strings);
            reader.ReadBytes(actual["kv"][0]["chunks"],1,[](size_t,const char *data,size_t count) {
                assert(count==1 && *data=='x');
            });
            _exit(0);
        } catch (...) { _exit(2); }
    }
    checkChild(child,0);
    std::cout<<"SSD 256K TP4 metadata: segments=262144 pretty_bytes="<<prettyBytes
             <<" stored_bytes="<<storedBytes<<" reopen/escapes/size-bound: PASS\n";
}
// Reusable large-cache benchmark. Run write and open as separate processes;
// neither phase deletes its fixture, and write refuses an existing directory.
// rchar counts reads including the page cache; read_bytes is Linux physical I/O
// accounting. A process restart alone does not establish a physically cold SSD.
struct BenchmarkIo {
    uint64_t rchar=0,readBytes=0,writeBytes=0,readCalls=0;
};
static BenchmarkIo benchmarkIo() {
    std::ifstream input("/proc/self/io");
    if (!input) throw std::runtime_error("cannot read /proc/self/io");
    BenchmarkIo result; std::string name; uint64_t value;
    while (input>>name>>value) {
        if (name=="rchar:") result.rchar=value;
        else if (name=="read_bytes:") result.readBytes=value;
        else if (name=="write_bytes:") result.writeBytes=value;
        else if (name=="syscr:") result.readCalls=value;
    }
    return result;
}
static Json benchmarkIoDelta(const BenchmarkIo &before,const BenchmarkIo &after) {
    return Json::object{{"rchar",std::to_string(after.rchar-before.rchar)},
        {"read_bytes",std::to_string(after.readBytes-before.readBytes)},
        {"write_bytes",std::to_string(after.writeBytes-before.writeBytes)},
        {"read_syscalls",std::to_string(after.readCalls-before.readCalls)}};
}
static void packedReadReuse(const fs::path &path) {
    std::vector<std::string> values;
    for (int i=0;i<5;++i) values.emplace_back(MiB,char('a'+i));
    // Embed a valid record header with an intentionally wrong payload SHA in
    // arbitrary object bytes. The real outer PackedRecord remains valid. A
    // later catalog fault selects this previously unchecked inner offset.
    const size_t fake=4096-(128+8+3*72); // outer header + three object entries
    auto number=[&](size_t offset,uint64_t value) {
        for (int i=0;i<8;++i) values[0][fake+offset+i]=char(value>>(8*i));
    };
    std::fill(values[0].begin()+fake,values[0].begin()+fake+128,0);
    memcpy(values[0].data()+fake,"FLKV3L01",8);
    number(8,1); number(16,1); number(24,1); number(96,4096);
    memcpy(values[0].data()+fake+32,Cache::Digest("b").data(),64);
    uint32_t crc=~uint32_t(0);
    for (size_t i=0;i<104;++i) {
        crc^=uint8_t(values[0][fake+i]);
        for (int bit=0;bit<8;++bit) crc=(crc>>1)^(0xedb88320U & (0U-(crc&1)));
    }
    number(104,~crc);
    {
        Cache cache(path.string(),identity,128*MiB,family);
        for (int i=0;i<5;++i) {
            auto writer=cache.BeginWrite(3*MiB);
            const auto left=writer.StoreBytes(MiB,[&](size_t off,char *out,size_t n) { memcpy(out,values[i].data()+off,n); });
            const auto right=writer.StoreBytes(MiB,[&](size_t,char *out,size_t n) { memset(out,'A'+i,n); });
            const auto tiny=writer.StoreBytes(1,[&](size_t,char *out,size_t) { *out=char('a'+i); });
            writer.Commit(key("read-group-"+std::to_string(i)),Json::object{
                {"kind","prefix"},{"length",8192},{"left",left},{"right",right},{"tiny",tiny}});
        }
    }
    Cache cache(path.string(),identity,128*MiB,family);
    auto reader=cache.BeginRead(); std::vector<Json> states;
    for (int i=0;i<5;++i) states.push_back(reader.Load(key("read-group-"+std::to_string(i))));
    const auto leftHash=Cache::Digest(values[0]),rightHash=Cache::Digest(std::string(MiB,'A'));
    const auto tinyHash=Cache::Digest("a");
    const auto physical=scalar(path,"SELECT physical FROM objects WHERE hash='"+leftHash+"'");
    const auto offset=scalar(path,"SELECT offset FROM objects WHERE hash='"+leftHash+"'");
    const auto leftOffset=scalar(path,"SELECT payload_offset FROM objects WHERE hash='"+leftHash+"'");
    const auto rightOffset=scalar(path,"SELECT payload_offset FROM objects WHERE hash='"+rightHash+"'");
    const auto tinyOffset=scalar(path,"SELECT payload_offset FROM objects WHERE hash='"+tinyHash+"'");
    auto read=[&](const Json &chunks,const std::string &expected) {
        reader.ReadBytes(chunks,expected.size(),[&](size_t off,const char *data,size_t n) {
            assert(memcmp(data,expected.data()+off,n)==0);
        });
    };
    auto rejects=[&](const char *reason,auto action) {
        try { action(); assert(false); }
        catch (const std::exception &error) { assert(std::string(error.what())==reason); }
    };
    const auto before=benchmarkIo(); read(states[0]["left"],values[0]); const auto first=benchmarkIo();
    read(states[0]["right"],std::string(MiB,'A')); const auto second=benchmarkIo();
    assert(first.rchar-before.rchar>=physical && second.rchar-first.rchar<physical/2);
    rejects("invalid_chunk_reference",[&] {
        read(Json::array{Json::object{{"sha256",key("unallowed-read")},{"bytes",1}}},"a");
    });
    // A cached group does not make every possible record offset verified.
    sql(path,"UPDATE objects SET offset="+std::to_string(offset+4096)+",physical=4096,payload_offset=128 WHERE hash='"+tinyHash+"'");
    rejects("cache_record_checksum",[&] {
        reader.ReadMany({{states[0]["left"],MiB,[](size_t,const char *,size_t){}},
                         {states[0]["tiny"],1,[](size_t,const char *,size_t){}}});
    });
    sql(path,"UPDATE objects SET offset="+std::to_string(offset)+",physical="+std::to_string(physical)+
        ",payload_offset="+std::to_string(tinyOffset)+" WHERE hash='"+tinyHash+"'");
    // Even a verified record must still validate each selected object hash.
    sql(path,"UPDATE objects SET payload_offset="+std::to_string(leftOffset)+" WHERE hash='"+rightHash+"'");
    rejects("cache_object_checksum",[&] { read(states[0]["right"],std::string(MiB,'A')); });
    sql(path,"UPDATE objects SET payload_offset="+std::to_string(rightOffset)+" WHERE hash='"+rightHash+"'");
    for (int i=1;i<4;++i) read(states[i]["left"],values[i]);
    const auto hitBefore=benchmarkIo(); read(states[0]["left"],values[0]); const auto hitAfter=benchmarkIo();
    assert(hitAfter.rchar-hitBefore.rchar<physical/2);
    read(states[4]["left"],values[4]); // Fifth group evicts the first; hits do not refresh FIFO.
    const auto evictedBefore=benchmarkIo(); read(states[0]["left"],values[0]); const auto evictedAfter=benchmarkIo();
    assert(evictedAfter.rchar-evictedBefore.rchar>=physical);
    std::cout<<"SSD packed read reuse: first_rchar="<<first.rchar-before.rchar
        <<" second_rchar="<<second.rchar-first.rchar<<" evicted_rchar="<<evictedAfter.rchar-evictedBefore.rchar
        <<" FIFO/record/object/reference checks: PASS\n";
}
static void benchmarkPayload(uint64_t offset,char *out,size_t count) {
    // SplitMix64 of each global word index: deterministic, nonzero data with
    // unique chunks. Real StoreBytes writes are required; no truncate/fallocate.
    while (count) {
        uint64_t word=offset/8+0x9e3779b97f4a7c15ULL;
        word=(word^(word>>30))*0xbf58476d1ce4e5b9ULL;
        word=(word^(word>>27))*0x94d049bb133111ebULL;
        word^=word>>31;
        const size_t skip=offset%8,n=std::min(count,8-skip);
        for (size_t i=0;i<n;++i) out[i]=char(word>>(8*(skip+i)));
        out+=n; count-=n; offset+=n;
    }
}
static Json benchmarkFiles(const fs::path &root) {
    uint64_t containers=0,containerBytes=0,allocated=0,files=0,bytes=0;
    for (const auto &entry:fs::recursive_directory_iterator(root)) if (entry.is_regular_file()) {
        struct stat info{};
        if (stat(entry.path().c_str(),&info)!=0) throw std::runtime_error("benchmark stat failed");
        ++files; bytes+=uint64_t(info.st_size);
        if (entry.path().parent_path()==root/"v3/containers") {
            ++containers; containerBytes+=uint64_t(info.st_size); allocated+=uint64_t(info.st_blocks)*512;
        }
    }
    return Json::object{{"files",std::to_string(files)},{"file_bytes",std::to_string(bytes)},
        {"containers",std::to_string(containers)},{"container_file_bytes",std::to_string(containerBytes)},
        {"container_allocated_bytes",std::to_string(allocated)}};
}
static uint64_t benchmarkNumber(const std::string &value) {
    if (value.empty() || value.find_first_not_of("0123456789")!=std::string::npos)
        throw std::runtime_error("benchmark sizes must be positive decimal bytes");
    const uint64_t number=std::stoull(value);
    if (!number || number>uint64_t(INT64_MAX)) throw std::runtime_error("invalid benchmark size");
    return number;
}
static int benchmarkStartup(int argc,char **argv) {
    std::string phase; fs::path root;
    uint64_t payloadBytes=uint64_t(28)<<30,objectBytes=600*1024,checkpointBytes=256*MiB;
    uint64_t fileBytes=Cache::DefaultContainerBytes,quotaBytes=uint64_t(256)<<30;
    try {
        for (int i=1;i<argc;++i) {
            const std::string option=argv[i];
            if (option=="--benchmark-startup") continue;
            if (option=="--help") {
                std::cout<<"SSD startup benchmark (no GPU; preserves all files)\n"
                    "  disk_prefix_cache_test --benchmark-startup --phase write --directory NEW_PATH\n"
                    "    [--payload-bytes 30064771072] [--object-bytes 614400]\n"
                    "    [--checkpoint-bytes 268435456] [--file-bytes 2147483648]\n"
                    "    [--quota-bytes 274877906944]\n"
                    "  disk_prefix_cache_test --benchmark-startup --phase open --directory SAME_PATH\n"
                    "Open uses the recorded write configuration and verifies one payload after timing startup.\n"
                    "JSON output distinguishes logical rchar from physical read_bytes; OS caches are not cleared.\n";
                return 0;
            }
            if (++i==argc) throw std::runtime_error("missing benchmark argument");
            const std::string value=argv[i];
            if (option=="--phase") phase=value;
            else if (option=="--directory") root=value;
            else if (option=="--payload-bytes") payloadBytes=benchmarkNumber(value);
            else if (option=="--object-bytes") objectBytes=benchmarkNumber(value);
            else if (option=="--checkpoint-bytes") checkpointBytes=benchmarkNumber(value);
            else if (option=="--file-bytes") fileBytes=benchmarkNumber(value);
            else if (option=="--quota-bytes") quotaBytes=benchmarkNumber(value);
            else throw std::runtime_error("unknown benchmark option: "+option);
        }
        if (root.empty() || (phase!="write" && phase!="open"))
            throw std::runtime_error("provide --phase write|open and --directory; see --help");
        const auto marker=root/"STARTUP_BENCHMARK.json";
        Json configuration;
        if (phase=="open") {
            std::ifstream input(marker); std::string error;
            if (!input) throw std::runtime_error("not a completed startup benchmark directory");
            configuration=Json::parse(std::string(std::istreambuf_iterator<char>(input),{}),error);
            if (!error.empty() || configuration["generator"].string_value()!="splitmix64-le-v1")
                throw std::runtime_error("invalid startup benchmark marker");
            payloadBytes=benchmarkNumber(configuration["payload_bytes"].string_value());
            objectBytes=benchmarkNumber(configuration["object_bytes"].string_value());
            checkpointBytes=benchmarkNumber(configuration["checkpoint_bytes"].string_value());
            fileBytes=benchmarkNumber(configuration["file_bytes"].string_value());
            quotaBytes=benchmarkNumber(configuration["quota_bytes"].string_value());
        }
        if (objectBytes>Cache::ChunkBytes ||
            payloadBytes>uint64_t(INT64_MAX)-64*MiB || quotaBytes<payloadBytes+64*MiB ||
            fileBytes<objectBytes+16384 || fileBytes%4096)
            throw std::runtime_error("invalid benchmark geometry/quota");
        Json::object result{{"benchmark","ssd_healthy_startup"},{"phase",phase},{"directory",root.string()},
            {"cache_state","OS page cache uncontrolled; process restart is not a physical cold read"},
            {"payload_bytes",std::to_string(payloadBytes)}};
        using Clock=std::chrono::steady_clock;
        if (phase=="write") {
            if (!fs::create_directory(root)) throw std::runtime_error("write requires a new directory");
            const auto before=benchmarkIo(); const auto started=Clock::now();
            uint64_t written=0,count=0,nextProgress=uint64_t(1)<<30;
            {
                Cache cache(root.string(),identity,quotaBytes,family,fileBytes);
                while (written<payloadBytes) {
                    const uint64_t end=written+std::min(checkpointBytes,payloadBytes-written);
                    auto writer=cache.BeginWrite(end-written); Json::array chunks;
                    while (written<end) {
                        const size_t bytes=static_cast<size_t>(std::min(objectBytes,end-written));
                        auto part=writer.StoreBytes(bytes,[&](size_t offset,char *out,size_t n) {
                            benchmarkPayload(written+offset,out,n);
                        });
                        chunks.insert(chunks.end(),part.begin(),part.end()); written+=bytes;
                    }
                    writer.Commit(key("startup-"+std::to_string(count)),Json::object{
                        {"kind","prefix"},{"length",8192},{"chunks",chunks}});
                    ++count;
                    if (written>=nextProgress || written==payloadBytes) {
                        std::cerr<<"SSD benchmark written="<<written<<"/"<<payloadBytes<<" bytes\n";
                        nextProgress=written+(uint64_t(1)<<30);
                    }
                }
                result["capacity"]=cache.CapacityStatus();
            }
            result["write_seconds"]=std::chrono::duration<double>(Clock::now()-started).count();
            result["write_io"]=benchmarkIoDelta(before,benchmarkIo());
            configuration=Json::object{{"generator","splitmix64-le-v1"},{"payload_bytes",std::to_string(written)},
                {"object_bytes",std::to_string(objectBytes)},{"checkpoint_bytes",std::to_string(checkpointBytes)},
                {"checkpoints",std::to_string(count)},{"file_bytes",std::to_string(fileBytes)},
                {"quota_bytes",std::to_string(quotaBytes)}};
            std::ofstream output(marker); output<<configuration.dump()<<'\n'; output.close();
            if (!output) throw std::runtime_error("cannot write startup benchmark marker");
        } else {
#ifdef FASTLLM_DISK_PREFIX_CACHE_TESTING
            setenv("FASTLLM_DISK_CACHE_FAILPOINT","recovery_payload_read",1);
#endif
            const auto before=benchmarkIo(); const auto started=Clock::now();
            Cache cache(root.string(),identity,quotaBytes,family,fileBytes);
            result["open_seconds"]=std::chrono::duration<double>(Clock::now()-started).count();
            result["open_io"]=benchmarkIoDelta(before,benchmarkIo());
#ifdef FASTLLM_DISK_PREFIX_CACHE_TESTING
            unsetenv("FASTLLM_DISK_CACHE_FAILPOINT");
            result["recovery_payload_scan_guard"]=true;
#endif
            // Emit open results before any selected payload read or catalog scan.
            result["status"]="opened"; std::cout<<Json(result).dump()<<std::endl;
            const auto readBefore=benchmarkIo(); const auto readStarted=Clock::now();
            {
                auto reader=cache.BeginRead(); const auto state=reader.Load(key("startup-0"));
                if (state["chunks"].array_items().empty()) throw std::runtime_error("missing benchmark payload");
                const auto &chunk=state["chunks"][0];
                const size_t bytes=static_cast<size_t>(chunk["bytes"].number_value());
                if (!bytes || bytes>Cache::ChunkBytes) throw std::runtime_error("invalid sample payload size");
                std::vector<char> expected(bytes); benchmarkPayload(0,expected.data(),bytes);
                reader.ReadBytes(Json::array{chunk},bytes,[&](size_t offset,const char *data,size_t n) {
                    if (memcmp(expected.data()+offset,data,n)) throw std::runtime_error("sample payload differs");
                });
                result["sample_verified_bytes"]=std::to_string(bytes);
            }
            result["sample_read_seconds"]=std::chrono::duration<double>(Clock::now()-readStarted).count();
            result["sample_read_io"]=benchmarkIoDelta(readBefore,benchmarkIo());
            result["capacity"]=cache.CapacityStatus();
        }
        result["files"]=benchmarkFiles(root);
        result["object_catalog_bytes"]=std::to_string(scalar(root,"SELECT COALESCE(SUM(bytes),0) FROM objects"));
        result["objects"]=std::to_string(scalar(root,"SELECT COUNT(*) FROM objects"));
        result["checkpoints"]=std::to_string(scalar(root,"SELECT COUNT(*) FROM checkpoints"));
        if (benchmarkNumber(result["files"]["container_allocated_bytes"].string_value())<payloadBytes ||
            benchmarkNumber(result["object_catalog_bytes"].string_value())<payloadBytes ||
            result["checkpoints"]!=configuration["checkpoints"])
            throw std::runtime_error("payload was not fully allocated/preserved");
        result["status"]="ok"; std::cout<<Json(result).dump()<<std::endl; return 0;
    } catch (const std::exception &error) {
        std::cerr<<"SSD startup benchmark failed; files preserved at "<<root<<": "<<error.what()<<'\n'; return 1;
    }
}
// 用户硬性要求：禁止写 /tmp，所有夹具必须落在项目内。
// 这里把规则写成**可执行约束**：TMPDIR 指向 /tmp 时直接拒绝运行，而不是默默照做。
static fs::path VerifiedTempBase(const char *tag) {
    const char *tmp = std::getenv("TMPDIR");
    if (tmp != nullptr && std::string(tmp).rfind("/tmp", 0) == 0) {
        std::cerr << "REFUSED: TMPDIR points at " << tmp
                  << " but this project forbids writing under /tmp (" << tag << ")\n";
        std::exit(2);
    }
    return tmp ? fs::path(tmp) : fs::current_path();
}

int main(int argc,char **argv) {
    if (argc>1) return benchmarkStartup(argc,argv);

    std::string pattern=(VerifiedTempBase("v3cache")/"fastllm-ssd-v3-test-XXXXXX").string();
    char *name=mkdtemp(pattern.data()); assert(name); const fs::path root(name);
    try {
        manifestRecovery(root/"manifest-recovery",false);
        manifestRecovery(root/"legacy-recovery",true);
        parallelChunks(root/"parallel-chunks");
        // Old experimental v3 has no authoritative recovery log. Refuse it byte-for-byte.
        {
            const auto old=root/"old"; fs::create_directories(old/"v3/containers");
            { std::ofstream file(old/"v3/containers/legacy.data"); file<<"must not be deleted"; }
            const auto before=diskBytes(old);
            assert(fails([&] { Cache cache(old.string(),identity); }));
            assert(diskBytes(old)==before && !fs::exists(old/"v3/FORMAT"));
        }
        // PB-scale limits do not preallocate, and FILE_BYTES may exceed quota.
        {
            Cache cache((root/"sparse").string(),identity,uint64_t(1)<<50,family,uint64_t(256)<<30,3);
            assert(cache.ContainerCount()==0);
            save(cache,"tiny","tiny");
            assert(cache.ContainerCount()==1 && diskBytes(root/"sparse")<8*MiB);
            quota(cache,uint64_t(1)<<50);
        }
        const auto basic=root/"basic";
        const std::string data(2*MiB+7,'a'); Json trunk;
        {
            Cache cache(basic.string(),identity,128*MiB,family);
            trunk=save(cache,"A",data);
            const auto created=cache.ListCheckpoints(identity,"",10000)[0].createdNs;
            save(cache,"A",data);
            assert(cache.ListCheckpoints(identity,"",10000)[0].createdNs==created);
            assert(fails([&] { save(cache,"A","different"); }));
            save(cache,"B","branch",16384,trunk["chunks"]);
            assert(load(cache,"A",data.size())==data && load(cache,"B",6)=="branch");
            // Startup identity and cost profiles share the durable metadata catalog.
            const Json metadata=Json::object{{"manifest",std::string(300000,'m')},{"sha256","diagnostic-only"},{"bytes",12}};
            cache.PutMetadata("identity/test",metadata);
            assert(cache.GetMetadata("identity/test")==metadata);
            assert(scalar(basic,"SELECT MAX(length(state)) FROM checkpoints")<4096);
            quota(cache,128*MiB);
        }
        // Healthy reopen must not enter the payload scanner.
        {
            pid_t pid=fork(); assert(pid>=0);
            if (!pid) {
                setenv("FASTLLM_DISK_CACHE_FAILPOINT","recovery_payload_read",1);
                try { Cache cache(basic.string(),identity,128*MiB,family); _exit(cache.ListCheckpoints().size()==2?0:1); }
                catch (...) { _exit(2); }
            }
            checkChild(pid,0);
        }
        // Corruption in one packed data record is detected; rewriting identical
        // data repairs it without changing the immutable checkpoint/FIFO identity.
        {
            Cache cache(basic.string(),identity,128*MiB,family);
            const auto hash=Cache::Digest(data);
            const auto id=scalar(basic,"SELECT container FROM objects WHERE hash='"+hash+"'");
            const auto offset=scalar(basic,"SELECT offset+payload_offset+bytes-1 FROM objects WHERE hash='"+hash+"'");
            { std::fstream file(container(basic,id),std::ios::binary|std::ios::in|std::ios::out);
              file.seekp(offset); const char bad='b'; file.write(&bad,1); }
            assert(fails([&] { load(cache,"A",data.size()); }));
            save(cache,"A",data); assert(load(cache,"A",data.size())==data);
        }
        // A corrupt SQLite header never authorizes deleting payload. Full rebuild
        // recovers shared branches and metadata from the synced publication log.
        {
            const auto containersBefore=diskBytes(basic/"v3/containers");
            { std::fstream file(basic/"v3/catalog.sqlite3",std::ios::binary|std::ios::in|std::ios::out);
              file.write("not a sqlite db!",16); }
            Cache cache(basic.string(),identity,128*MiB,family);
            assert(load(cache,"A",data.size())==data && load(cache,"B",6)=="branch");
            auto reader=cache.BeginRead(); auto branch=reader.Load(key("B"));
            std::string shared(data.size(),'\0');
            reader.ReadBytes(branch["shared"],shared.size(),[&](size_t off,const char *ptr,size_t n) { memcpy(shared.data()+off,ptr,n); });
            assert(shared==data && diskBytes(basic/"v3/containers")==containersBefore);
            assert(cache.GetMetadata("identity/test")["manifest"].string_value().size()==300000);
        }
#ifdef FASTLLM_DISK_PREFIX_CACHE_TESTING
        // An I/O error is not proof of corruption and must never publish a
        // destructive rebuild that forgets valid checkpoint references.
        {
            Cache cache(basic.string(),identity,128*MiB,family);
            const auto count=cache.ContainerCount();
            setenv("FASTLLM_DISK_CACHE_READ_ERROR","EIO",1);
            assert(fails([&] { cache.RebuildIndex(); }));
            unsetenv("FASTLLM_DISK_CACHE_READ_ERROR");
            assert(cache.ContainerCount()==count && load(cache,"A",data.size())==data);
            assert(!fs::exists(basic/"v3/catalog.rebuild.sqlite3"));
        }
#endif
        // Damaged catalog extents are rejected before allocating or parsing an
        // undersized buffer, even when the data file itself remains healthy.
        {
            const auto path=root/"extent-bounds"; Cache cache(path.string(),identity,128*MiB,family);
            save(cache,"bounds","payload"); auto reader=cache.BeginRead(); auto state=reader.Load(key("bounds"));
            const auto hash=Cache::Digest("payload");
            const auto physical=scalar(path,"SELECT physical FROM objects WHERE hash='"+hash+"'");
            for (const auto invalid:{uint64_t(0),uint64_t(64),uint64_t(1)<<40}) {
                sql(path,"UPDATE objects SET physical="+std::to_string(invalid)+" WHERE hash='"+hash+"'");
                assert(fails([&] { reader.ReadBytes(state["chunks"],7,[](size_t,const char *,size_t){}); }));
            }
            sql(path,"UPDATE objects SET physical="+std::to_string(physical)+" WHERE hash='"+hash+"'");
        }
        // Encoding layout may differ across TP while canonical target semantics
        // stay equal. Opt-in keeps the first immutable checkpoint; default stays strict.
        {
            Cache cache((root/"equivalent").string(),identity,128*MiB,family);
            Json original;
            for (int variant=0;variant<2;++variant) {
                auto writer=cache.BeginWrite(MiB);
                auto chunks=writer.StoreBytes(4,[&](size_t,char *ptr,size_t n){ memset(ptr,'a'+variant,n); });
                auto fields=Json::object{{"kind","prefix"},{"length",8192},{"family_identity",family},
                    {"kv_dtype","float16"},{"provenance",""},{"prefix",key("semantic-prefix")},
                    {"layout",Json::object{{"abi",4},{"layers",2}}},{"encoding_tp",variant?2:4},{"chunks",chunks}};
                const Json value(fields);
                if (!variant) { assert(writer.Commit(key("equivalent"),value)); original=value; }
                else {
                    assert(!writer.Commit(key("equivalent"),value,true));
                    assert(fails([&] { writer.Commit(key("equivalent"),value); }));
                    fields["length"]=4096;
                    assert(fails([&] { writer.Commit(key("equivalent"),Json(fields),true); }));
                }
            }
            auto reader=cache.BeginRead(); assert(reader.Load(key("equivalent"))==original);
        }
        // Old live instances cannot write using a superseded larger quota/file
        // policy. Existing compatible records stay readable on either instance.
        {
            const auto path=root/"new-config";
            Cache old(path.string(),identity,128*MiB,family,8*MiB); save(old,"before","before");
            Cache current(path.string(),identity,64*MiB,family,4*MiB);
            assert(fails([&] { save(old,"stale","stale"); }));
            assert(load(old,"before",6)=="before"); save(current,"after","after");
            assert(load(current,"after",5)=="after");
        }
        // Small tensors are one physical batch, and read planning is independent
        // of callers' tensor ordering and descriptor order.
        {
            const auto path=root/"packed"; Cache cache(path.string(),identity,256*MiB,family,64*MiB,4);
            Json::array tensors; std::vector<std::string> values;
            {
                auto writer=cache.BeginWrite(4*MiB);
                for (int i=0;i<100;++i) {
                    values.push_back(std::string(20000,char(i)));
                    tensors.emplace_back(writer.StoreBytes(values.back().size(),[&](size_t off,char *out,size_t n) {
                        memcpy(out,values.back().data()+off,n);
                    }));
                }
                writer.Commit(key("packed"),Json::object{{"length",8192},{"tensors",tensors}});
            }
            assert(scalar(path,"SELECT COUNT(*) FROM records WHERE kind=1")<10);
            auto reader=cache.BeginRead(); auto state=reader.Load(key("packed"));
            std::vector<std::string> actual(100,std::string(20000,'\0'));
            std::vector<Cache::ReadSession::Request> requests;
            for (int i=99;i>=0;--i) requests.push_back({state["tensors"][i],20000,
                [&,i](size_t off,const char *ptr,size_t n) { memcpy(actual[i].data()+off,ptr,n); }});
            reader.ReadMany(requests); assert(actual==values);
        }
        // Payloads stream before the whole logical blob is supplied. This would
        // fail the old implementation that retained an entire checkpoint in RAM.
        {
            const auto path=root/"stream"; Cache cache(path.string(),identity,512*MiB,family,uint64_t(64)<<30);
            auto writer=cache.BeginWrite(uint64_t(1)<<40); bool streamed=false;
            auto chunks=writer.StoreBytes(10*Cache::ChunkBytes,[&](size_t offset,char *ptr,size_t n) {
                if (offset>=2*Cache::ChunkBytes) streamed|=cache.ContainerCount()>0;
                memset(ptr,int(offset/Cache::ChunkBytes)+1,n);
            });
            assert(streamed); writer.Commit(key("large"),Json::object{{"length",8192},{"chunks",chunks}});
        }
        // FILE_BYTES changes only affect future appends; older sealed lengths
        // and all logical identities remain readable.
        {
            const auto path=root/"rotation";
            std::map<fs::path,uint64_t> sealed;
            {
                Cache cache(path.string(),identity,128*MiB,family,MiB);
                save(cache,"wide",std::string(3*MiB,'w'));
                for (const auto &entry:fs::directory_iterator(path/"v3/containers")) sealed[entry.path()]=entry.file_size();
            }
            {
                Cache cache(path.string(),identity,256*MiB,family,2*MiB);
                assert(load(cache,"wide",3*MiB)==std::string(3*MiB,'w'));
                save(cache,"next",std::string(2*MiB,'n'));
                // Completed old containers at/near the previous cap stay intact.
                for (const auto &entry:sealed) if (entry.second>MiB/2) assert(fs::file_size(entry.first)==entry.second);
            }
        }
#ifdef FASTLLM_DISK_PREFIX_CACHE_TESTING
        crashPublication(root/"crash-payload","payload_synced",false);
        crashPublication(root/"crash-commit","commit_synced",true);
        crashPublication(root/"crash-catalog","catalog_published",true);
        crashCompaction(root/"compact-data","compaction_synced");
        crashCompaction(root/"compact-index","compaction_published");
        crashCompaction(root/"compact-unlink","before_unlink");
#endif
        // FIFO order is not renewed by reads. Shrink plus new-write pressure is
        // allowed to evict extra oldest checkpoints, never resurrecting them.
        {
            const auto path=root/"fifo"; std::vector<std::string> evicted;
            {
                Cache cache(path.string(),identity,256*MiB,family,4*MiB);
                for (int i=0;i<8;++i) save(cache,"fifo-"+std::to_string(i),std::string(2*MiB,char('a'+i)),2048*(i+1));
                assert(load(cache,"fifo-0",2*MiB)==std::string(2*MiB,'a'));
            }
            {
                Cache cache(path.string(),identity,24*MiB,family,4*MiB);
                save(cache,"newest",std::string(2*MiB,'z'),20000);
                const auto live=cache.ListCheckpoints();
                assert(!live.empty());
                for (int i=0;i<8;++i) {
                    const auto name="fifo-"+std::to_string(i); bool found=false;
                    for (auto &item:live) found|=item.key==key(name);
                    if (!found) evicted.push_back(name);
                }
                assert(!evicted.empty() && load(cache,"newest",2*MiB)==std::string(2*MiB,'z'));
                quota(cache,24*MiB);
            }
            {
                Cache cache(path.string(),identity,24*MiB,family,4*MiB);
                cache.RebuildIndex();
                for (const auto &name:evicted) assert(fails([&] { load(cache,name,2*MiB); }));
                assert(load(cache,"newest",2*MiB)==std::string(2*MiB,'z'));
            }
        }
        // Two independent processes initialized before either publishes cannot
        // expose half a checkpoint or replace an immutable conflicting key.
        {
            int ready[2],start[2]; assert(pipe(ready)==0 && pipe(start)==0); pid_t children[2];
            const auto path=root/"concurrent";
            for (int i=0;i<2;++i) {
                children[i]=fork(); assert(children[i]>=0);
                if (!children[i]) {
                    close(ready[0]); close(start[1]);
                    try {
                        Cache cache(path.string(),identity,128*MiB,family);
                        assert(write(ready[1],"r",1)==1); char go; assert(read(start[0],&go,1)==1);
                        save(cache,"same",data); _exit(0);
                    } catch (...) { _exit(2); }
                }
            }
            close(ready[1]); close(start[0]); char go;
            for (int i=0;i<2;++i) assert(read(ready[0],&go,1)==1);
            assert(write(start[1],"gg",2)==2); close(ready[0]); close(start[1]);
            for (auto pid:children) checkChild(pid,0);
            Cache cache(path.string(),identity,128*MiB,family);
            assert(cache.ListCheckpoints().size()==1 && load(cache,"same",data.size())==data);
        }
        Cache::SetStartupManifest(std::string(300000,'m'));
        assert(Cache::StartupManifest().size()==300000); Cache::SetStartupManifest(""); assert(Cache::StartupManifest().empty());
        packedReadReuse(root/"packed-read-reuse");
        longContextMetadata(root/"long-context-metadata");
        fs::remove_all(root);
        std::cout<<"SSD packed log: format guard, bounded I/O, rebuild, publication crashes, FIFO, shared refs, concurrency: PASS\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr<<"SSD test failed; fixtures preserved at "<<root<<": "<<error.what()<<'\n'; return 1;
    }
}
