"""CPU regression for the native DFlash prefill/verify dispatch guards."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).resolve().parents[2] / "src/models/qwen3_5.cpp"


class DFlashPrefillTailTest(unittest.TestCase):
    def test_short_prompt_is_not_a_draft_verification(self):
        source = SOURCE.read_text(encoding="utf-8")
        single = source[source.index("bool Qwen3_5Model::Qwen35MTPForward("):]
        eager = single[single.index("        // Eager DFlash verification"):]
        eager = eager[:eager.index("        std::lock_guard<std::mutex> mtpCacheGuard")]
        regular = single[single.index("        bool isSpeculativeValidation ="):]
        regular = regular[:regular.index("        if (!isSpeculativeValidation)")]
        batch = source[source.index("bool Qwen3_5Model::Qwen35MTPBatchForward("):]
        batch = batch[batch.index("        const bool useDFlash = HasDFlashWeights();"):]
        batch = batch[:batch.index("        const int configuredDraftsPerStep")]
        # Compile the production guards, not copies of their predicates. The
        # verifier stub always accepts the shape, as a restored cache can have
        # valid dimensions and a stale proposal of the required length.
        probe = r"""
#include <initializer_list>
#include <iostream>
#include <vector>
enum class Qwen35InputMode { Prefill, Decode, DecodeWithPrefillTail };
struct Context { int curTokens; int preTokens; };
bool graph = false, chunkedPrefill = true;
bool Qwen35CudaGraphEnabled() { return graph; }
bool Qwen35DFlashBatchPrefixSnapshotsEnabled() { return true; }
bool Qwen35ChunkPrefillEnabled() { return chunkedPrefill; }
int DFlashDraftsPerStep() { return 7; }
constexpr int QWEN35_MTP_FAST_SEQ_MAX = 8, QWEN35_MTP_PREFIX_SNAPSHOT_MAX = 7;
template<class... Args>
bool Qwen35MTPBatchForward(bool, std::initializer_list<Context*>, Args &&...) { return true; }
template<class... Args>
bool Qwen35MTPBatchForward(bool, Qwen35InputMode mode, std::initializer_list<Context*>, Args &&...) {
    return mode == Qwen35InputMode::Decode;
}
bool Eager(Qwen35InputMode inputMode, int width) {
    struct { bool enabled = false; } kvMemConfig;
    bool useGPUForward = true, useDFlash = true;
    Context request{0, 6018};
    auto *context = &request;
    std::vector<int> seqLens{width};
    int inputIds = 0, attentionMask = 0, positionIds = 0, pastKeyValues = 0;
    int generationConfigs = 0, acceptedTokens = 0, nextInputTokens = 0, keptInputLens = 0;
""" + eager + r"""
    return false;
}
bool Regular(Qwen35InputMode inputMode, bool useDFlash, int seqLen, int generated) {
    Context request{generated, 6018};
    auto *context = &request;
    int mtpDraftsPerStep = 7, activeCacheTokens = 85248;
""" + regular + r"""
    return isSpeculativeValidation;
}
bool Batch(Qwen35InputMode inputMode, bool hasDFlash, int batch) {
    auto HasDFlashWeights = [&] { return hasDFlash; };
""" + batch + r"""
    return true;
}
int main() {
    using Mode = Qwen35InputMode;
    int failed = 0;
    auto check = [&](bool correct, const char *message) {
        if (!correct) { std::cerr << message << std::endl; ++failed; }
    };
    check(!Eager(Mode::Prefill, 2), "two-token prefill tail entered eager DFlash verify");
    check(!Eager(Mode::Prefill, 3), "three-token prefill tail entered eager DFlash verify");
    check(!Regular(Mode::Prefill, true, 2, 0), "prefill tail entered regular DFlash verify");
    check(!Batch(Mode::Prefill, true, 2), "plain prefill batch entered DFlash verify");
    check(Eager(Mode::Decode, 2) && Eager(Mode::Decode, 8), "valid eager verify disabled");
    check(!Eager(Mode::Decode, 1), "zero-draft decode entered eager verify");
    check(!Regular(Mode::Decode, true, 1, 1), "zero-draft decode entered regular verify");
    graph = true;
    check(!Eager(Mode::Decode, 2) && Regular(Mode::Decode, true, 2, 1),
          "graph no longer uses the regular verify route");
    check(Batch(Mode::Decode, true, 1) && Batch(Mode::Decode, true, 2),
          "valid decode verify batch disabled");
    check(Regular(Mode::Decode, false, 2, 1) && !Batch(Mode::Decode, false, 1),
          "existing MTP guards changed");
    chunkedPrefill = false;
    check(!Regular(Mode::Prefill, true, 2, 0),
          "non-chunked prompt entered regular DFlash verify");
    check(Regular(Mode::Decode, true, 2, 1), "valid regular verify disabled");
    return failed != 0;
}
"""
        with tempfile.TemporaryDirectory(prefix="dflash-prefill-tail-") as tmp:
            src = Path(tmp) / "probe.cpp"
            exe = Path(tmp) / "probe"
            src.write_text(probe, encoding="utf-8")
            subprocess.run([os.environ.get("CXX", "c++"), "-std=c++17", str(src),
                            "-o", str(exe)], check=True)
            result = subprocess.run([str(exe)], capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
