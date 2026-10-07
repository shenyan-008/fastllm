# Full DFlash v4 8K speed and monitoring

- Monitor service sampled GPU0-4 every about 2 seconds; 153 samples from 11:14:27 to 11:20:30.
- Valid 8K cold request: 8049 API prompt tokens, HTTP 200, 5.17 s end-to-end, approximately 1557 prompt tokens/s end-to-end.
- Server prefill chunk speeds for the valid 8K request: 1755.5, 1408.5, 1671.5, 1622.8 tokens/s; final tail 972.0 tokens/s.
- During the valid cold request the monitor observed GPU0-3 at 100% utilization samples; draft GPU4 was 2-7% in the sampled tail.
- Hot request: 0.33 s end-to-end, cached_tokens=7936, missed_tokens=113. This is an end-to-end cache-restore result, not a standalone SSD bandwidth measurement.
- Decode output was only 2 tokens, so no meaningful steady-state decode tokens/s claim is made.
- The server's short-output `[Decode]` diagnostic is not used as a throughput result.
