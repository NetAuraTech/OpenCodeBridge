# Step-speed prefill anchor — verification & frozen formula (issue #533, Task 0)

Date: 2026-12-05. Verification run for spec #532 / issue #533 Task 0: which timestamp
anchor is the true prefill start for a per-session speed feed, and what the prefill
formula is. All timestamps below are UTC (event `created` fields, ms epoch; rendered
as `HH:MM:SS.mmm`). Server ground truth comes from `docker logs -t Qwen4-35B-A3B-GGUF`
(`slot launch_slot_` / `slot print_timing` lines, absolute RFC3339 timestamps), matched
by token counts and time windows.

## Environment & isolation

- Isolated `opencode serve` on **port 4097** (pid 361932), isolated XDG dirs under
  `/tmp/opencode/spec-532/xdg/`, own SQLite (`xdg/data/opencode/opencode.db`).
  The live service on :4096 (pid 8752) was **not** touched or restarted.
- Model: `local-machine/Qwen4-35B-A3B-GGUF` (llama-server via llama-swap :8080 /
  llama-proxy :8081). The driving agent session shares the same model server —
  ground-truth correlation is by token count + time window.
- Harness: `/tmp/opencode/spec-532/capture.py` (SSE subscribe, session create/reuse,
  prompt post, permission auto-approve `{"decision":"always"}`, raw JSON dump),
  `gen_prompt.py` (large-prompt generator), `analyze_gaps.py` (retrospective
  launch→pe-start gap analyzer over docker logs).
- Raw captures: `/tmp/opencode/spec-532/captures/{smoke,cold1,warm1,multi1}.json`
  (every event frame with receipt ms). Prompts: `prompts/smoke.txt` (25 B),
  `prompts/big.txt` (55,988 B ≈ 8.8k words), `prompts/tools.txt` (153 B, tool-forcing).

## Captures

| capture | session | prompt | server task | step.ended tokens | cache.read |
|---|---|---|---|---|---|
| smoke | ses_db99ad84dffeLB7Z43yiX3wIns (new) | smoke.txt | 188020 | input 8117, output 15 | 0 |
| cold1 | ses_db991350dffeSVXcnWKDXbMG0w (new) | big.txt | 228797 | input 13642, output 24 | 8101 |
| warm1 | ses_db991350dffeSVXcnWKDXbMG0w (reuse) | big.txt | 237368 | input 13644, output 26 | 21766 |
| multi1 | ses_db98ceaeeffegCu7AYAl1MtQBM (new) | tools.txt | 246079 (step 1), 246161 (step 2) | step1 input 49 / step2 input 21 | 8101 / 8229 |

Note on cold1: despite a fresh session, `cache.read: 8101` — the system-prompt prefix
is identical across sessions and the slot-level KV cache reused it. A truly
`cache.read: 0` capture at 8–14k tokens was not achievable on a warm slot; smoke
(`cache.read: 0`, 8117 tokens) covers the zero-cache case at 8k.

### Raw anchors (event `created`, ms)

smoke (1 step):

```
session.execution.started   13:29:24.293
session.step.started        created 13:29:27.916 | data.started 13:29:24.310
FIRST session.reasoning.delta created 13:29:28.020
session.step.streamed       13:29:28.102  (tokens: null)
session.step.ended          13:29:28.103  tokens {input 8117, output 15, cache.read 0}
session.execution.succeeded 13:29:28.105
```

cold1 (1 step):

```
session.execution.started   13:39:55.777
session.step.started        created 13:40:01.545 | data.started 13:39:55.791
FIRST session.reasoning.delta created 13:40:01.648
session.step.streamed       13:40:01.877  (tokens: null)
session.step.ended          13:40:01.878  tokens {input 13642, output 24, cache.read 8101}
session.execution.succeeded 13:40:01.881
```

warm1 (1 step, same session as cold1, same prompt):

```
session.execution.started   13:42:13.556
session.step.started        created 13:42:19.999 | data.started 13:42:13.568
FIRST session.reasoning.delta created 13:42:20.103
session.step.streamed       13:42:20.348  (tokens: null)
session.step.ended          13:42:20.349  tokens {input 13644, output 26, cache.read 21766}
session.usage.updated       13:42:20.350  CUMULATIVE {input 27286, output 50, cache.read 29867}
session.execution.succeeded 13:42:20.350
```

multi1 (2 steps, tool call between):

```
session.execution.started   13:44:36.891          <- once per turn
step1 started               created 13:44:37.715 | data.started 13:44:36.903
step1 FIRST reasoning.delta created 13:44:37.818
step1 tool.called           13:44:38.743
step1 step.ended            13:44:38.768  tokens {input 49, output 80, cache.read 8101}
step1 usage.updated         13:44:38.769  {input 49, output 80, cache.read 8101}
step2 started               created 13:44:38.914 | data.started 13:44:38.777   <- per step, right after step 1 ended
step2 FIRST reasoning.delta created 13:44:39.016
step2 step.ended            13:44:40.300  tokens {input 21, output 109, cache.read 8229}
step2 usage.updated         13:44:40.301  CUMULATIVE {input 70, output 189, cache.read 16330}
session.execution.succeeded 13:44:40.301
```

### Server ground truth (verbatim log lines)

```
2026-12-05T13:29:24.324Z slot launch_slot_: id 0 | task 188020 | processing task
2026-12-05T13:29:28.097Z slot print_timing: task 188020 | prompt eval time = 2582.49 ms / 8117 tokens (3143.09 tok/s)
2026-12-05T13:29:28.097Z slot print_timing: task 188020 |        eval time =  184.34 ms /   15 tokens ( 75.94 tok/s)

2026-12-05T13:39:55.859Z slot launch_slot_: id 0 | task 228797 | processing task
2026-12-05T13:40:01.870Z slot print_timing: task 228797 | prompt eval time = 4825.05 ms / 13642 tokens (2827.33 tok/s)
2026-12-05T13:40:01.870Z slot print_timing: task 228797 |        eval time =  327.38 ms /   24 tokens ( 70.26 tok/s)

2026-12-05T13:42:13.585Z slot launch_slot_: id 0 | task 237368 | processing task
2026-12-05T13:42:20.343Z slot print_timing: task 237368 | prompt eval time = 5799.43 ms / 13644 tokens (2352.65 tok/s)
2026-12-05T13:42:20.343Z slot print_timing: task 237368 |        eval time =  353.17 ms /   26 tokens ( 70.79 tok/s)

2026-12-05T13:44:36.914Z slot launch_slot_: id 0 | task 246079 | processing task
2026-12-05T13:44:38.737Z slot print_timing: task 246079 | prompt eval time =  134.81 ms /   49 tokens ( 363.49 tok/s)
2026-12-05T13:44:38.786Z slot launch_slot_: id 0 | task 246161 | processing task
2026-12-05T13:44:40.295Z slot print_timing: task 246161 | prompt eval time =  123.10 ms /   21 tokens ( 170.60 tok/s)
```

Additional fixed-overhead data point (different slot/client, same server):
`13:42:11.986 task 236865 | prompt eval time = 220.69 ms / 141 tokens (638.90 tok/s)`
— small evals run at inherently lower rates (fixed overhead), independent of any anchor.

## Candidate comparison (windows in ms, errors vs server `prompt eval time`)

| capture / step | input | A: first_delta − data.started | B: first_delta − execution.started | end-anchor: step.started.created − data.started | server truth |
|---|---|---|---|---|---|
| smoke | 8117 | 3710 ms → 2187.9 tok/s (−30.4%) | 3727 ms → 2177.9 (−30.7%) | 3606 ms → 2251.0 (−28.4%) | 2582.49 ms → 3143.09 |
| cold1 | 13642 | 5857 ms → 2329.2 (−17.6%) | 5871 ms → 2323.6 (−17.8%) | 5754 ms → 2370.9 (−16.1%) | 4825.05 ms → 2827.33 |
| warm1 | 13644 | 6535 ms → 2087.8 (−11.3%) | 6547 ms → 2084.0 (−11.4%) | 6431 ms → 2121.6 (−9.8%) | 5799.43 ms → 2352.65 |
| multi1 step 1 | 49 | 915 ms → 53.6 (−85.3%) | (exec-start anchor invalid for step 2+) | 812 ms → 60.3 (−83.4%) | 134.81 ms → 363.49 |
| multi1 step 2 | 21 | 239 ms → 87.9 (−48.5%) | n/a | 137 ms → 153.3 (−10.1%) | 123.10 ms → 170.60 |

A and B are numerically near-identical for step 1 (`data.started` ≈ `execution.started`
+ 12–17 ms in every capture), but **B is structurally wrong for steps 2+**:
`execution.started` fires once per turn. The end-anchor is marginally better
(−1.5 to −2 points) but still dominated by the same unobservable gap.

## Gap-variability table (launch → prompt-eval-start, server-internal)

The server's prompt-eval start is **not client-observable**. The window between
`slot launch_slot_` (server log) and the first `prompt processing` progress line
(measured retrospectively via `analyze_gaps.py`):

| task | gap | cause visible in logs |
|---|---|---|
| 188020 (smoke) | 1.006 s | two KV-cache evictions (2.8 + 4.4 GiB) at launch |
| 228797 (cold1) | 0.859 s | one 4.4 GiB eviction |
| 237368 (warm1) | 0.605 s | no eviction line — pure internal scheduling |
| 246079 (multi1 s1) | 0.665 s | zero log lines in the gap — purely internal |
| 246161 (multi1 s2) | 0.003 s | slot warm, nothing to evict |

The gap is eviction/scheduling-driven, **variable (0.003–1.006 s), uncorrelated with
prompt size, and unobservable from the client**. It is the entire residual error of
every candidate: error = (gap + ~100 ms first-delta buffering) / window.

Other timeline facts established:

- `step.started.created` ≈ prefill END, not start: cold1 `01.545` vs derived eval end
  `13:40:01.543` (launch 55.859 + 4825.05 ms pe + partial) — ±2 ms match. The event
  fires when the first token is ready; the naive `step.started`-based formula in the
  issue body measured post-prefill time (hence the refuted 109k tok/s).
- First delta arrives ~100–105 ms after `step.started.created` (cold1 +103 ms,
  smoke +104 ms, warm1 +104 ms, multi1 s1 +103 ms, s2 +102 ms) — first-token
  buffering, constant-ish.
- `step.streamed` carries `tokens: null` and arrives up to seconds after the first
  delta (decode anchor already settled elsewhere — first delta; not re-verified here).

## Warm-cache decision (Task 0 item 3)

**`tokens.input` already excludes `cache.read` — use it as-is, never subtract.**
Evidence: the server's `prompt eval time` token count (`pe_tok`) equals
`step.ended.data.tokens.input` **exactly** in all five tasks — 8117 (cache.read 0),
13642 (cache.read 8101), 13644 (cache.read 21766), 49 (cache.read 8101),
21 (cache.read 8229). The provider reports the fresh (non-cached) prompt tokens;
`cache.read` is reported separately and the prefill work measured by `prompt eval
time` covers exactly `tokens.input` tokens. T_in = `tokens.input`.

## Per-step vs cumulative tokens (Task 0 item 4 prerequisite)

`step.ended.data.tokens` is **per-step**; `session.usage.updated` / session-detail
tokens are **cumulative** across the session. Evidence: warm1 step input 13644 vs
usage 27286 (13642 + 13644); multi1 steps 49 + 21 vs usage 70 (49 + 21), cache.read
8101 + 8229 vs 16330. The speed feed must read `step.ended.data.tokens`, never the
cumulative usage frame.

## Multi-step anchor finding (Task 0 item 4)

`session.step.started` fires **once per step** and carries a per-step
`data.started` (logical step start): multi1 step 2 `data.started` = 13:44:38.777,
fired right after step 1 ended (13:44:38.768), while `execution.started` fired once
for the whole turn (13:44:36.891). So the per-step prefill window start anchor is
`step.started.data.started` — no `execution.started` needed, and steps 2+ get a
correct window (the refuted candidate would have used the turn-start anchor and
absorbed the whole of step 1).

## FINAL — frozen formula

**Freeze candidate A** (TTFT-in-ms fallback NOT needed):

```
prefill_tok_s = tokens.input / ((first_delta.created − step.started.data.started) / 1000)
```

- `tokens.input` = `step.ended.data.tokens.input` (per-step frame; excludes
  `cache.read` by construction — do not subtract anything).
- `step.started.data.started` = logical start of the step (per-step; ≈
  `execution.started.created` + 12–17 ms for step 1).
- `first_delta.created` = `created` of the step's first `session.text.delta` or
  `session.reasoning.delta` (whichever comes first) — the same anchor the decode
  side uses.
- Emit at `session.step.ended` (the input count is unknown before that frame).

**Guards** (in addition to the issue's existing degenerate-window ≤ 0 guard):

- Emit the prefill figure only when `tokens.input >= 1024`; below that, emit
  `prefill: null`. Rationale: below ~1k fresh tokens the unobservable server-internal
  gap (0.003–1.006 s measured) equals or exceeds the true prefill time (123–135 ms
  for 21–49-token evals), so the figure is gap-dominated noise (measured errors
  −48% to −85% on the multi-step capture's small steps). The client already renders
  the in-flight `prefill…` marker from `phase: 'prefill'` with a null speed.

**Documented semantics** (state this in the UI/docs, it is not a defect): the figure
is the wall-clock fresh-token prefill throughput from logical step start to first
output delta. It includes server-internal scheduling/eviction latency (variable,
0.003–1.006 s observed) and ~100 ms first-delta buffering, so it is a one-directional
**underestimate** of the server's compute rate: −11% to −18% at 13.6k fresh tokens,
−30% at 8.1k (eviction-heavy launch) in the controlled captures; the bias shrinks as
fresh-token count grows (≈ −1.4% projected at 44k) but is unbounded below the 1024
guard, which is why the guard exists. No client-observable anchor can do better:
prefill start is simply not in the event stream.

**Decision: anchors survive verification; freeze the formula above. The TTFT-in-ms
fallback is not taken.** The issue body's own acceptance bar ("window
`execution.started → first delta` ≈ 2,312 tok/s matches the real speed" against the
server's logged 2–3k tok/s) is met by candidate A in every large-prompt capture.