"""Exercise the actual CUDA snapshot finder on CPU-only metadata stubs.

The code under test is extracted unchanged from qwen3_5.cpp. No model, GPU,
SSD store or copied implementation of the matching policy is used.
"""
import datetime
import hashlib
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
WORKSPACE = ROOT.parent
BUILD = WORKSPACE / "build/request-observability-20261016/host-probes/source-finder"
LOGS = WORKSPACE / "logs"


def record(**fields):
    with (LOGS / "actions.jsonl").open("a", encoding="utf-8") as stream:
        stream.write(json.dumps({"timestamp_utc": datetime.datetime.now(
            datetime.timezone.utc).isoformat(), **fields}, ensure_ascii=False) + "\n")
        stream.flush()
        os.fsync(stream.fileno())


def function(source, marker):
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        if source[end] == "{":
            depth += 1
        elif source[end] == "}":
            depth -= 1
        end += 1
    return source[start:end]


PREFIX = r'''
#include "utils/multimodal_prefix_cache.h"
#include "utils/snapshot_prefix_identity.h"
#include <algorithm>
#include <cassert>
#include <map>
#include <memory>
#include <utility>
namespace fastllm {
int GetPageLen() { return 128; }
enum class DataDevice { CPU, CUDA };
struct Data {
    std::vector<int> dims;
    DataDevice dataDevice = DataDevice::CPU;
    const void *cpuData = reinterpret_cast<void *>(1);
};
struct ResponseContext {
    std::vector<int> allTokens, currentTokens;
    std::vector<std::string> prefixCachePageKeys, prefixCacheBasePageKeys;
    std::string prefixCacheProvenance;
    std::vector<MultimodalPrefixSpan> multimodalPrefixSpans;
    std::map<std::string, int> multimodalInput;
'''

SNAPSHOT = r'''
};
struct Qwen3_5Model {};
struct Qwen35LinearPrefixSnapshot {
    int cachedLen = 0;
    long long timestamp = 1;
    std::vector<int> tokens;
    std::vector<std::string> mediaPageKeys;
    SnapshotPrefixIdentity matchIdentity;
    bool mtpValid = false, dflashValid = false;
    int mtpTokens = 0, dflashTokens = 0;
    Data mtpKey, mtpValue;
    std::vector<std::pair<Data, Data>> dflashKeyValues;
};
auto &Qwen35LinearPrefixSnapshots() {
    static std::map<const Qwen3_5Model *,
        std::vector<std::shared_ptr<Qwen35LinearPrefixSnapshot>>> snapshots;
    return snapshots;
}
'''

CASES = r'''
}
int main() {
    using namespace fastllm;
    Qwen3_5Model model;
    ResponseContext text;
    for (int i=0; i<384; ++i) text.allTokens.push_back(i+1000);
    text.currentTokens = text.allTokens;
    text.prefixCachePageKeys = {"text-hash-0", "text-hash-1", "text-hash-2"};
    text.prefixCacheBasePageKeys = text.prefixCachePageKeys;
    auto snapshot = std::make_shared<Qwen35LinearPrefixSnapshot>();
    snapshot->cachedLen = 256;
    snapshot->tokens.assign(text.allTokens.begin(), text.allTokens.begin()+256);
    snapshot->mediaPageKeys.assign(text.prefixCachePageKeys.begin(), text.prefixCachePageKeys.begin()+2);
    assert(Qwen35SetSnapshotMatchIdentity(&text, *snapshot));
    Qwen35LinearPrefixSnapshots()[&model] = {snapshot};
    auto find = [&](ResponseContext &ctx, bool mtp=false, bool dflash=false) {
        return Qwen35FindLinearPrefixSnapshotLocked(&model, ctx.currentTokens,
            &ctx, 256, -1, mtp, dflash, 1, 2, 4);
    };
    assert(find(text) == snapshot.get());
    ResponseContext image = text;
    image.multimodalInput["image_frames"] = 1;
    MultimodalPrefixSpan span; span.begin=256; span.end=320; span.digest.fill(7);
    image.multimodalPrefixSpans = {span};
    std::vector<int> positions;
    for (int axis=0; axis<3; ++axis)
        for (int i=0; i<384; ++i) positions.push_back(i);
    image.prefixCachePageKeys = BuildMultimodalPrefixPageKeys(image.allTokens, positions,
        image.multimodalPrefixSpans, 128);
    image.prefixCacheBasePageKeys = image.prefixCachePageKeys;
    assert(find(image) == snapshot.get()); // actual finder, not just predicate
    image.currentTokens[0]++;
    assert(find(image) == nullptr);
    image.currentTokens = image.allTokens;
    image.prefixCacheBasePageKeys[0] = "changed-position";
    assert(find(image) == nullptr);
    image.prefixCacheBasePageKeys = image.prefixCachePageKeys;
    image.prefixCacheProvenance = "other-conversion";
    assert(find(image) == nullptr);
    image.prefixCacheProvenance.clear();
    assert(find(image, true) == nullptr);
    snapshot->mtpValid=true; snapshot->mtpTokens=256;
    snapshot->mtpKey.dims={1,256,4}; snapshot->mtpValue.dims={1,256,4};
    assert(find(image, true) == snapshot.get());
    snapshot->mtpValue.dims[1]=128;
    assert(find(image, true) == nullptr);
    assert(find(image, false, true) == nullptr);
    snapshot->dflashValid=true; snapshot->dflashTokens=256;
    Data key; key.dims={2,256,4};
    snapshot->dflashKeyValues={{key,key}};
    assert(find(image, false, true) == snapshot.get());
    snapshot->dflashKeyValues[0].second.cpuData=nullptr;
    assert(find(image, false, true) == nullptr);

    // An image inside the candidate remains a distinct snapshot identity.
    span.begin=64; span.end=80; image.multimodalPrefixSpans={span};
    image.prefixCachePageKeys=BuildMultimodalPrefixPageKeys(image.allTokens, positions,
        image.multimodalPrefixSpans,128);
    image.prefixCacheBasePageKeys=image.prefixCachePageKeys;
    assert(find(image) == nullptr);
    auto media=std::make_shared<Qwen35LinearPrefixSnapshot>();
    media->cachedLen=256; media->tokens=snapshot->tokens;
    media->mediaPageKeys.assign(image.prefixCachePageKeys.begin(),image.prefixCachePageKeys.begin()+2);
    assert(Qwen35SetSnapshotMatchIdentity(&image,*media));
    Qwen35LinearPrefixSnapshots()[&model]={media};
    assert(find(image) == media.get());
    assert(find(text) == nullptr); // reverse-direction image-to-text safety
    image.multimodalPrefixSpans[0].digest.fill(8);
    image.prefixCacheBasePageKeys=BuildMultimodalPrefixPageKeys(image.allTokens,positions,
        image.multimodalPrefixSpans,128);
    assert(find(image) == nullptr);
    return 0;
}
'''


def main():
    paths = [ROOT / "src/models/qwen3_5.cpp", ROOT / "include/models/basellm.h"]
    record(action="snapshot_source_t0_read", phase="before",
           paths=[str(path) for path in paths], expected="Extract actual production matching functions")
    source, context = [path.read_text() for path in paths]
    record(action="snapshot_source_t0_read", phase="after", exit_code=0,
           sha256={str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths})
    methods = "\n".join(function(context, marker) for marker in (
        "        bool HasMultimodalPrefixIdentity() const",
        "        bool CanUsePagedPrefixCache() const",
        "        const std::vector<std::string> *PrefixCachePageKeys() const"))
    helpers = source[source.index("        static const std::vector<std::string> *Qwen35SnapshotBaseKeys("):
                     source.index("        struct Qwen35LoadProfile {")]
    code = PREFIX + methods + SNAPSHOT + helpers + "\n" + function(
        source, "        static bool Qwen35DFlashSnapshotMatches(") + "\n" + function(
        source, "        static const Qwen35LinearPrefixSnapshot *Qwen35FindLinearPrefixSnapshotLocked(") + CASES
    record(action="snapshot_source_t0_stage", phase="before", build=str(BUILD),
           expected="Write host-only extracted code and Makefile inside fixed build")
    BUILD.mkdir(parents=True, exist_ok=True)
    (BUILD / "probe.cpp").write_text(code)
    (BUILD / "Makefile").write_text(
        "probe: probe.cpp\n\t$(CXX) -std=c++17 -O2 -Wall -Wextra -Werror -I" +
        str(ROOT / "include") + " probe.cpp -o probe\n")
    record(action="snapshot_source_t0_stage", phase="after", exit_code=0, build=str(BUILD))
    for label, command in (("compile", ["make", "-j36"]), ("run", ["./probe"])):
        target = LOGS / ("t0-snapshot-source-" + label + "-20261017.log")
        record(action="snapshot_source_t0_" + label, phase="before", cwd=str(BUILD),
               command=command, log=str(target), expected="Actual finder metadata assertions pass without GPU")
        with target.open("xb") as output:
            result = subprocess.run(command, cwd=BUILD, stdout=output, stderr=subprocess.STDOUT)
        record(action="snapshot_source_t0_" + label, phase="after", command=command,
               exit_code=result.returncode, log=str(target))
        if result.returncode:
            raise SystemExit(result.returncode)
    print("Actual snapshot finder T0 passed")


if __name__ == "__main__":
    main()
