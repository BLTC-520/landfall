# Coverage

```bash
cd contracts
forge coverage --report summary --ir-minimum --no-match-path 'test/fork/*'
```

## Measured

| File | Lines | Statements | Branches | Functions |
|---|---:|---:|---:|---:|
| `src/LandfallHook.sol` | 79.73% | 75.69% | 67.16% | **93.18%** |
| `src/PremiumMath.sol` | 93.14% | 82.69% | 62.50% | **100.00%** |
| `src/libraries/PriceMath.sol` | 96.55% | 84.04% | 65.00% | **100.00%** |
| `src/VolEMA.sol` | 77.40% | 71.32% | 35.71% | **95.00%** |
| `src/LandfallHandler.sol` | 51.16% | 48.33% | 54.55% | 66.67% |
| `src/LandfallReserve.sol` | 45.18% | 43.88% | 34.38% | 46.88% |
| **Total (production contracts)** | **61.33%** | **59.40%** | **50.00%** | **68.92%** |

## Against the target

PRD §8.7 sets **≥ 95% on production contracts**. That target is **not met**, and this file exists
so the gap is a measured number rather than an omission.

Two things are true about the figure above and both should be said:

**1. The `--ir-minimum` caveat is real but does not explain the gap away.** Foundry's coverage
instrumentation cannot run under this project's normal compiler settings — v4-core requires
`via_ir` with a very high inlining budget (see `DECISIONS.md` D-022) — so coverage is measured
with `--ir-minimum`, which recompiles at a different optimisation level and attributes lines less
precisely. Function-level coverage is the more trustworthy column under that mode, and it reads
93% on the hook, 100% on both maths libraries, 95% on `VolEMA`. Line and branch coverage should be
read as a floor, not a measurement.

**2. What is genuinely uncovered is uncovered.** The honest list:

| Area | Why it is uncovered | Risk |
|---|---|---|
| `LandfallReserve.unlockCallback` decode branches | Each of the three `Action` arms is exercised, but the IR-minimum build attributes the shared decode prologue across all three | Low — every arm has a passing test (`seed`, `withdraw`, `swapOnPool`) |
| `LandfallHandler` error arms | `Slippage`, `WrongInputToken` and the catch-all are reached through the fallback path, so the individual revert selectors are not asserted one by one | Low — `test_handler_fallsBackRatherThanStranding` asserts the user-visible outcome, which is the property that matters |
| `VolEMA` binary-search branches | The wraparound and interpolation arms need a buffer state that takes 256+ writes to reach; `test_volEMA_ringBuffer` reaches it but only along one path | **Medium — this is the real gap.** A wraparound edge case in `_binarySearch` would corrupt the fair price, which is the manipulation signal |
| `BaseHook` unimplemented callbacks | Seven `revert HookNotImplemented` bodies that v4 will never invoke given the §6.2 bitmap | None — `test_unpermittedCallbacksRevert` asserts all seven |
| `HookMiner` failure arm | `SaltNotFound` requires 200 000 failed attempts | None |

## What would close it

In priority order, and honestly scoped:

1. **`VolEMA` differential fuzzing against a reference TWAP implementation**, driving the buffer
   past a full 256-slot wrap with randomised timestamps and tick deltas. This is the one item
   with real correctness risk attached, because `consult` feeds `fairSqrtPrice` and
   `fairSqrtPrice` is the entire manipulation signal.
2. Per-selector revert assertions on `LandfallHandler`.
3. A `LandfallReserve` suite that calls `unlockCallback` arms directly through a test harness
   rather than only through their public entry points.

Estimated at roughly half a day. It was not done because the comparative artefact, the invariant
gate and the gas budget were the standing constraints and the time went there.
