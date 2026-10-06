"""CPU-only final verdict checks; never create a server or CUDA context."""
from pathlib import Path
import runpy
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "evidence/pp2-implementation-20261001/retest_pp2_8k.py"
CODE = runpy.run_path(str(SCRIPT))


class ResultTests(unittest.TestCase):
    def verdict(self, status="LOADING", tests=None, returncode=0,
                verified=True, log="", ready=False, before=0, **extra):
        report = dict(status=status, mtp_verified_before_requests=before, **extra)
        return CODE["finalize_report"](report, tests or {}, returncode, verified, log, ready)

    @staticmethod
    def success_log():
        layers = "\n".join(
            f"[Qwen4 PP2 layer] stage={stage} rank={rank} layer={layer}"
            for stage, layer in ((0,23),(1,47)) for rank in range(5))
        return layers + "\n[Qwen4 PP2] cudaMemcpyPeerAsync 0 -> 5 bytes=40960, CPU_STAGING=0.\n[Qwen4 MTP] verified drafts=1 accepted=0 input_position=24.\n"

    def test_zero_exit_during_load_is_failure(self):
        self.assertEqual(self.verdict()["status"], "FAIL_STARTUP")

    def test_zero_exit_after_ready_is_failure(self):
        self.assertEqual(self.verdict(ready=True)["status"], "FAIL_PROCESS_EXIT")

    def test_error_with_zero_exit_is_failure(self):
        result = self.verdict(log="FastLLM Error: required MTP path missing.\n")
        self.assertEqual(result["status"], "FAIL_RUNTIME")
        self.assertIn("required MTP",result["fatal_errors"][0])

    def test_signal_with_ready_is_failure(self):
        self.assertEqual(self.verdict(returncode=139,ready=True)["status"], "FAIL_PROCESS_EXIT")

    def test_request_failure_is_preserved(self):
        result = self.verdict(status="REQUEST_TESTS",tests={"status":"FAIL","error":"HTTP 500"},ready=True)
        self.assertEqual(result["status"], "FAIL")

    def test_guards_are_preserved(self):
        for status in ("STOP_MEMORY_GUARD","STOP_FOREIGN_GPU_PROCESS","STOP_TRANSPORT_GUARD"):
            self.assertEqual(self.verdict(status=status,returncode=-15,verified=False)["status"],status)

    def test_no_mtp_execution_cannot_pass(self):
        log=self.success_log().replace("[Qwen4 MTP] verified drafts=1 accepted=0 input_position=24.","")
        self.assertEqual(self.verdict(status="PASS",tests={"status":"PASS"},ready=True,log=log)["status"],"FAIL_MTP_NOT_EXECUTED")

    def test_warmup_only_mtp_cannot_pass(self):
        self.assertEqual(self.verdict(status="PASS",tests={"status":"PASS"},ready=True,log=self.success_log(),before=1)["status"],"FAIL_MTP_NOT_EXECUTED")

    def test_wrong_library_cannot_pass(self):
        self.assertEqual(self.verdict(status="PASS",tests={"status":"PASS"},ready=True,log=self.success_log(),verified=False)["status"],"FAIL_WRONG_LIBRARY")

    def test_missing_stage_rank_cannot_pass(self):
        log=self.success_log().replace("[Qwen4 PP2 layer] stage=1 rank=4 layer=47","")
        self.assertEqual(self.verdict(status="PASS",tests={"status":"PASS"},ready=True,log=log)["status"],"FAIL_PIPELINE_INCOMPLETE")

    def test_missing_peer_path_cannot_pass(self):
        log=self.success_log().replace("[Qwen4 PP2] cudaMemcpyPeerAsync 0 -> 5 bytes=40960, CPU_STAGING=0.","")
        self.assertEqual(self.verdict(status="PASS",tests={"status":"PASS"},ready=True,log=log)["status"],"FAIL_PIPELINE_INCOMPLETE")

    def test_pass_requires_positive_execution_evidence(self):
        result=self.verdict(status="PASS",tests={"status":"PASS"},ready=True,log=self.success_log(),returncode=0)
        self.assertEqual(result["status"],"PASS")
        self.assertEqual(result["mtp_verified_during_requests"],1)
        self.assertEqual(result["child_returncode"],0)

    def test_crash_after_responses_cannot_pass(self):
        result=self.verdict(status="PASS",tests={"status":"PASS"},ready=True,
                            log=self.success_log(),returncode=139)
        self.assertEqual(result["status"],"FAIL_PROCESS_EXIT")

    def test_intentional_own_cleanup_is_distinguished(self):
        result=self.verdict(status="PASS",tests={"status":"PASS"},ready=True,
                            log=self.success_log(),returncode=143,
                            stop_reason="request validation complete")
        self.assertEqual(result["status"],"PASS")


if __name__ == "__main__":
    unittest.main()
