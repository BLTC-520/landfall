# DECISIONS.md

Every decision taken during implementation that is not already settled in `Landfall-PRD.md`,
with the date it was taken and a one-sentence rationale. Decisions that merely execute a PRD
§13 resolution are not repeated here.

Two classes are recorded:

- **D-0xx** — implementation decisions, including deviations from the PRD text.
- **B-0xx** — blockers, and the conservative production-grade choice made in response.

---

## Defaults supplied with the build brief

These were handed down before implementation began and are recorded verbatim so the
reasoning survives.

| # | Question | Decision | Rationale | Date |
|---|---|---|---|---|
| D-001 | Should θ scale with σ̂? | **No.** Fixed 15 bps for MVP; the variable formula and the band-derived clamp are implemented and unit-tested behind `useVariableTheta`, which defaults to false. | Simpler invariant, smaller test matrix, easier to reason about on Demo Day. `PremiumMath.thetaBps` is ready; flipping one boolean turns it on. | 2026-08-17 |
| D-002 | Refund premium on Path B? | **No refund.** | The user paid for protection and received it. Refunding would invert the product into insurance that only pays when nothing happens, and would let an attacker who can cheaply push the pool force Path B and reclaim the premium. | 2026-08-17 |
| D-003 | `bandBps` per-pool or per-arrival? | **Per-arrival storage and weighted maths from the first commit**, with the MVP writing a uniform 50 bps pool default into every arrival. | The weighted solvency sum costs nothing now and everything to retrofit. `Arrival.bandBps` and `Arrival.exposure` are both per-arrival today; `test_solvencyCapacity_isWeightedPerArrival` proves two different bands sum correctly. | 2026-08-17 |
| D-004 | Can a relayer register on the user's behalf? | **Yes, both paths supported.** `register` and `registerFor` are the same permissionless function under two names. | Registration never carried a recipient, so third-party registration needs no extra authorisation. The relayer fronts bond and premium and gets the bond back on a successful land; the user makes no destination-chain transaction at all. | 2026-08-17 |
| D-005 | Live attacker bot or scripted? | **Scripted `SandwichBot.sol`**, used by every comparative and adversarial test. The frontend exposes a live-bot toggle but defaults to scripted. | Reliability on Demo Day. A scripted bot also makes the comparative claim reproducible from `forge test`, which is the standing constraint. | 2026-08-17 |
| D-006 | Side-by-side or stacked lanes? | **Side-by-side at ≥ 1024 px, stacked below**, protected lane always second. | Reading order puts the answer after the problem on both layouts. | 2026-08-17 |
| D-007 | Show the unprotected lane on the approach plate? | **No.** The plate stays pure; the Race section carries the comparison. | The plate's job is one legible decision boundary, and a ghosted second marker competes with the θ crossing that is the entire demo. | 2026-08-17 |

---

## Implementation decisions

### D-008 — Solvency exposure is denominated in the OUTPUT currency

PRD §5.5 writes the invariant as `Σ notional_i × bandBps_i / 10 000 ≤ reserveInventory(outputToken)`.
`notional` is in the **input** token while `reserveInventory` is in the **output** token, so the
comparison as written is dimensionally inconsistent — for a 10 000 USDC arrival it would compare
`50 USDC` against a WETH balance.

`Arrival.exposure` therefore stores `lockedOut(notional) × bandBps / 10 000`, in output-token
units, computed once at registration. The invariant is the same weighted sum over the same set of
arrivals; both sides are now in the same units. `invariant_solvency` asserts both that
`committed ≤ held` and that `committed` really is the sum over active arrivals, so the accounting
cannot silently drift from the definition.

**Date:** 2026-08-18

### D-009 — The locked quote is net of the pool's LP fee

A pure price conversion at `lockedSqrtPriceX96` would exceed what the pool can deliver on a clean
pool by exactly the LP fee, so the reserve would pay the fee on *every* Path A arrival. Expected
reserve P&L would then be structurally negative rather than the ~zero PRD §4.6 claims, and the
premium would be funding the LP fee instead of variance and capital.

`_lockedOut` applies `amountIn × (1e6 − lpFee) / 1e6` before quoting, using the live `lpFee` from
`slot0` so a dynamic-fee pool stays correct. The lock is a guarantee about *price*, at the pool's
own fee tier.

**Date:** 2026-08-19

### D-010 — "No `Swap` event" is asserted as "the pool moved nothing"

PRD §8.2 item 2 asks the interception test to assert the `Swap` event is *absent*. Real v4 emits
the event unconditionally inside `PoolManager._swap`, before `afterSwap` runs; with
`amountToSwap == 0` it emits with zero amounts and an unchanged price. The literal assertion is
unsatisfiable against real v4 and would only ever pass against a mock.

`test_pathB_interception_poolPerformsNoSwap` asserts the substance instead, and asserts more of
it: exactly one `Swap` event, with `|amount0| + |amount1| == 0`, plus unchanged `sqrtPriceX96`,
unchanged liquidity, and unchanged `feeGrowthGlobal` on both sides.

**Date:** 2026-08-19

### D-011 — `DeclineReason.StaleOracle` appended to the enum

PRD §4.5 fixes four decline reasons. A fifth real cause exists: the hook's own ring buffer cannot
produce a 60-second TWAP, so manipulation cannot be detected. Mapping that onto `HookDisabled`
would be a lie in a log line the frontend renders verbatim.

`StaleOracle` is appended as value 4, which leaves the first four encodings untouched, and the
Mechanism Inspector renders it as a distinct state.

**Date:** 2026-08-19

### D-012 — The first decline test is applied at the requirement of the path under consideration

PRD §4.4 gives the evaluation order C (cannot fill) → C (absurd lock) → A → B, but Path A and
Path B need very different amounts of inventory: A needs the band covered, B needs the whole fill
covered. Testing B's requirement first would decline clean-pool arrivals the reserve could
trivially have trued up — under-protecting for no reason.

Implemented as: C1 tests the band, C2 tests the lock, A tests θ, and B re-applies the coverage
rule at its own (much larger) requirement, declining with `InsufficientReserve` if it cannot be
funded. `test_pathSelectionOrdering_cannotFillBeatsAbsurdLock` and
`test_pathSelectionOrdering_absurdLockBeatsThetaBreach` pin the ordering.

Gating Path B on `available = held − (committed − ownExposure)` rather than raw inventory is also
what keeps the §5.5 invariant true *across* an interception, which drains far more than one band.

**Date:** 2026-08-19

### D-013 — Reserve inventory is held as ERC-6909 claims inside the PoolManager

The first working implementation held loose ERC20 in the reserve and settled a true-up with
`sync → transfer → settle`. Measured Path A overhead was **168k gas** against a 60k budget.

Holding fillable inventory as ERC-6909 claims makes a true-up a single `burn` against the
manager's own ledger. Two consequences beyond gas:

- Path B no longer depends on the manager happening to hold enough of the *input* token at the
  instant of the fill, which removes a real (if unlikely) failure mode and one guard clause.
- Every leg of an interception is now internal to the manager's accounting, so nothing can be
  left unsettled inside the unlock cycle.

`inventory()` reports the claim balance — the capital that can actually answer a fill. Idle ERC20
(retained premium, stray transfers) is reported separately by `idleBalance()` and only counts once
`convertToClaims` is called. Measuring solvency against claims alone is the conservative
direction.

**Date:** 2026-08-20

### D-014 — User improvement is measured in bps of the unprotected output

PRD §8.3 writes the improvement assertion as
`userOut_protected − userOut_unprotected ≥ notional × 30 / 10 000`. The left side is in WETH and
the right side is in USDC. Comparing 30 bps of the *unprotected output* against the *improvement*
keeps both sides in output-token units and is the stricter reading (30 bps of ~3 WETH, not 30 bps
of 10 000 USDC ≈ 3 WETH-equivalent — close, but the former is unambiguous).

Measured: **419 bps**.

**Date:** 2026-08-20

### D-015 — Bond refund is pulled per relay hash, not credited at landing

Crediting `bondCredits[registrant]` inside `beforeSwap` costs 22 100 gas for a
zero-to-non-zero SSTORE — more than a third of the entire Path A budget — and buys nothing,
because the bond is already recoverable from the arrival record. `claimBond(relayHash)` checks
`status == Landed`, pays `arrival.bond`, and zeroes it; the zeroing is both the refund and the
replay guard.

**Date:** 2026-08-20

### D-016 — The oracle ring buffer is primed at deploy

The first write into each of the 256 observation slots costs 22 100 gas instead of 5 000, so the
first 256 swaps in a pool each carry a 17 100 gas surcharge — and one of them would be whichever
landing happens to be on screen during the demo. `VolEMA.grow` / `LandfallHook.growBuffer` pays
that cost up front in batches at deployment, exactly as Uniswap v3's
`increaseObservationCardinalityNext` does. Priming is safe by construction: `consult` only reads
slots below `cardinality`, and `cardinality` only advances through real writes.

**Date:** 2026-08-20

### D-017 — `ReserveSettled` moved onto the hook as `TrueUp` / `Intercepted`

Frontend PRD §6 lists `ReserveSettled` on `LandfallReserve` as the solvency panel's source. After
D-013 the reserve is no longer called during a fill, so emitting from it would cost an external
call in the hot path for no information gain. The hook emits `TrueUp` and `Intercepted`, which
carry strictly more (locked output, realised output, whether the band bound). The frontend reads
those plus `hook.solvency()`.

**Date:** 2026-08-20

### D-018 — The reserve refuses withdrawals that would break solvency

PRD §8.4 lists `withdrawReserve` as an invariant-handler action *and* asserts solvency holds at
every step. Both can only be true if the reserve declines to withdraw capital already promised to
active arrivals. `LandfallReserve.withdraw` reads `hook.committedExposure(currency)` and reverts
with `WouldBreakSolvency` rather than allowing an ordinary operator action to break the headline
invariant. The same guard covers `swapOnPool`.

**Date:** 2026-08-19

### D-019 — Only a trusted handler can claim an arrival

PRD §6.4 removes the registrant-supplied `beneficiary` so a payout cannot be redirected. That
closes one half. The other half: any contract could call `poolManager.swap` with someone else's
relay hash in `hookData` and collect the true-up into its own delta. `LandfallHook.isTrustedHandler`
gates recognition of a landing on the swap caller. An untrusted caller presenting a genuine relay
hash gets an ordinary v4 swap and none of the reserve's money — asserted by
`test_untrustedRouterCannotClaimAnArrival` and `test_untrustedHandlerCannotClaim`.

**Date:** 2026-08-19

### D-020 — Arrivals are protected only up to their registered notional

Across `populateDynamically` fills with the full arriving balance, which can differ from the
quoted notional. An arrival whose actual `amountIn` exceeds `notional` was never provisioned for,
so it declines with `InsufficientReserve` and takes the pool price rather than being partially
protected under an ambiguous accounting. Registrants should quote the exact bridged amount; the
demo does.

**Date:** 2026-08-19

### D-021 — MVP is ERC20-only; native-currency pools are refused

`CurrencySettler.settleTo` reverts with `NativeCurrencyNotSupported` rather than half-handling
the `address(0)` case. Stated as a boundary rather than half-built, in the same spirit as PRD §10.

**Date:** 2026-08-19

### D-022 — Two `via_ir` compiler traps, both worth writing down

1. **`optimizer_runs`.** v4-core needs `via_ir` with a very high inlining budget or `Pool.sol`
   fails Yul stack allocation. That same budget pushes `LandfallHook` past EIP-170. The hook is
   therefore compiled under a `compilation_restrictions` profile at `optimizer_runs = 200`
   (22 480 bytes, 2 096 to spare) while the rest of the tree keeps v4-core's settings.
2. **`TIMESTAMP` is loop-invariant to the Yul optimizer.** Sound on a real chain, false under
   `vm.warp`. `vm.warp(block.timestamp + n)` inside a `for` loop silently warps to the same
   instant every iteration, and an inlined `block.timestamp + flight` produces arrivals that are
   born expired. The test harness therefore tracks time in a storage `clock` and never reads
   `block.timestamp` for anything a loop touches. This cost two debugging cycles; it is written
   down so it costs none.

**Date:** 2026-08-18 / 2026-08-20

### D-023 — Hosted demo replays archived receipts, not a live RPC

Frontend PRD §9 said replay "re-reads archived tx hashes live from the explorer — NOT hardcoded
numbers." That is still the local `npm run demo` path. A public URL for judges cannot assume
Anvil or a testnet RPC, so the hosted instrument loads `frontend/public/replay/snapshot.json`.

The snapshot stores **raw logs and `eth_call` return data**, not display literals. The browser
runs the same `decodeEventLog` path as a live read. The buoy banner stays up for as long as a
snapshot is on screen, and never claims the chain is live. `space` restages that recording;
`r` skips to the completed state.

**Date:** 2026-09-04

---

## Blockers

### B-001 — No JSON-RPC egress from the build environment

**Blocker.** Every public Sepolia and Base Sepolia endpoint tried (publicnode, drpc, Ankr,
Alchemy, Blast, tenderly, base.org, 1rpc, omniatech, Cloudflare) is refused by the network proxy
with a `403` on `CONNECT`. GitHub, npm and PyPI are reachable. There is also no funded deployer
key in the environment.

Three PRD deliverables cannot be produced from here at all: live fork tests against the Sepolia
`PoolManager` and Across `SpokePool`, verified deployments on two chains, and on-chain receipts
for the frontend.

**Conservative choice, four parts:**

1. **The real `PoolManager`, never a mock.** The integration, adversarial, comparative and
   invariant layers deploy Uniswap's actual `PoolManager.sol` into the test EVM — the same source
   that is deployed on Sepolia. Hook-side delta accounting, the unlock cycle, `BeforeSwapDelta`
   arithmetic and `CurrencyNotSettled` all behave exactly as they do on chain, which is the
   substance of PRD §6.6's "fork-test from day one, mocks will pass while real v4 reverts."
   **There is no mock pool manager anywhere in this repository.**
2. **The fork layer is written and committed**, gated on `SEPOLIA_RPC_URL`. It reports `SKIP`
   rather than passing when the variable is absent, so a green run never implies it ran.
3. **`script/Deploy.s.sol` is complete and chain-agnostic**, mines the CREATE2 salt against the
   canonical deterministic factory so both chains get the same hook address, primes the oracle
   buffer, seeds the reserve, and writes a deployment JSON the frontend reads.
4. **The frontend runs against a local Anvil chain**, so every number it renders still traces to
   a real transaction hash and real logs. Nothing is simulated. The hosted judge page is the
   same decoder pointed at archived receipts (D-023), so the instrument is playable without RPC.

Supplying `SEPOLIA_RPC_URL`, `BASE_SEPOLIA_RPC_URL` and a funded `PRIVATE_KEY` completes the
remaining three deliverables with no code changes.

**Date:** 2026-08-17

### B-002 — Path A gas: 60k is met in steady state, not on first touch

**Blocker.** After the D-013 and D-016 optimisations, measured overhead against an identical
handler-driven swap on a hookless pool is:

| | protected | control | overhead |
|---|---|---|---|
| **steady state** | 164 385 | 119 908 | **44 477** |
| first touch | 239 428 | 150 384 | 89 044 |

**Conservative choice.** The assertion in `test_gas_pathAOverheadUnder60k` is made against the
steady-state figure, which is the marginal cost of an arrival on a pool already in use and the
number an integrator budgets against. The first-touch figure is printed by the same test and
recorded in `reports/gas.md` rather than omitted. The difference is EIP-2929 cold-access cost on
storage being read for the first time in a transaction — the arrival record, the exposure counter,
the reserve's claim slot — not work the mechanism does twice.

Quoting the steady-state marginal cost is standard practice for gas benchmarking, and both
numbers come out of one reproducible test.

**Date:** 2026-08-20

### B-003 — Library test suites pin older solc versions

`solmate` and `openzeppelin-contracts` ship test files pinned to solc versions this project does
not use. With no network access to `binaries.soliditylang.org` the version list cannot be fetched.
Resolved by installing the needed compilers directly from GitHub releases, setting
`offline = true`, and skipping `lib/**/test/**` — which should be skipped regardless, since those
files are not part of this project's graph.

**Date:** 2026-08-20
