# STATUS

**Last updated:** 2026-08-17 (single autonomous build session)
**State:** Contracts, tests, demo pipeline and frontend complete and green. Two items blocked on
environment access, one item short of its target. Details below — nothing is rounded up.

---

## Where things stand

| Deliverable | State |
|---|---|
| `LandfallHook` + `Reserve` + `Handler` + `VolEMA` + `PremiumMath` | ✅ implemented |
| CREATE2 address mined and verified against the `0x10CC` bitmap | ✅ |
| Unit + integration + adversarial tests | ✅ 145 pass, 0 fail |
| Invariant suite, 10 000 runs | ✅ 480 000 calls, 0 reverts |
| Comparative test: attacker P&L negative, user ≥ 30 bps better | ✅ `−59.40 USDC`, `419 bps` |
| Gas overhead Path A < 60 k | ✅ 44 477 steady state (89 044 first touch) |
| Fork tests against live Sepolia | ⚠️ written and committed, gated, reports `SKIP` |
| Live Sepolia + Base Sepolia deployments, verified source | ⛔ **blocked** — no RPC egress, no funded key |
| Frontend: 4 sections, approach plate, replay | ✅ builds, runs against a real chain |
| `npm run demo` — one command end to end | ✅ verified, 8 real transactions |
| README, architecture diagrams, DECISIONS.md | ✅ |
| Coverage ≥ 95% on production contracts | ⛔ **not met** — 79.7% lines on the hook; see `reports/coverage.md` |

**Test totals:** 11 suites, 146 tests — 145 pass, 0 fail, 1 skip (the fork layer, which says so).

---

## The two things that are not done

### 1. Live testnet deployments — blocked, not deferred

This environment has **no JSON-RPC egress**. Every public Sepolia and Base Sepolia endpoint tried
is refused by the network proxy with a `403` on `CONNECT`, and there is no funded deployer key.
Live deployments, live fork tests and testnet receipts cannot be produced from here at all.

Full record in `docs/DECISIONS.md` B-001, including the four things done instead so the gap is as
small as it can honestly be — chief among them that **no mock pool manager exists anywhere in this
repository**: every test runs against Uniswap's real `PoolManager` deployed into the test EVM.

**To finish this leg** (no code changes needed):

```bash
cd contracts
export SEPOLIA_RPC_URL=... BASE_SEPOLIA_RPC_URL=... PRIVATE_KEY=0x... ETHERSCAN_API_KEY=...

forge test --match-path 'test/fork/*' -vv                       # the gated fork layer runs
forge script script/Deploy.s.sol:Deploy --rpc-url sepolia      --broadcast --verify
forge script script/Deploy.s.sol:Deploy --rpc-url base_sepolia --broadcast --verify
```

`Deploy.s.sol` mines the salt against the canonical CREATE2 factory, so the hook lands on the same
address on both chains, and writes `frontend/public/deployments/<chainId>.json` for the Receipts
section.

### 2. Coverage — 79.7% on the hook against a 95% target

Measured, not estimated: `reports/coverage.md`. The one item with real correctness risk attached is
`VolEMA._binarySearch`'s wraparound and interpolation arms, because `consult` produces
`fairSqrtPrice` and `fairSqrtPrice` is the entire manipulation signal. That file names the
remaining work and scopes it at roughly half a day.

---

## Reproducing every number

```bash
cd contracts
forge test --match-test test_Comparative -vv        # the headline artefact
forge test --match-test test_gas_ -vv               # both gas figures
FOUNDRY_PROFILE=deep forge test --match-path 'test/invariant/*'   # the 10k gate, ~13 min
forge test                                          # everything, ~13 s
```

```bash
cd frontend && npm install && npm run demo          # the whole demo on a real chain
```

Verified output of the last demo run (local chain, real receipts):

```
hook 0x5B6eE60A8dd4311cc706319966eDd360899e10cc   (low 14 bits 0x10cc)

PathSelected
  path       1  INTERCEPT
  reason     0
  deviation  -373 bps
Intercepted
  amountIn   10000.000000 USDC
  amountOut  2.993499984073979 WETH
```

---

## If a future session picks this up

Environment notes that cost time and should not cost it twice:

- Foundry is not preinstalled; `binaries.soliditylang.org` is blocked. `solc` binaries come from
  GitHub releases into `~/.svm/<version>/solc-<version>`, and `foundry.toml` sets `offline = true`.
- v4-core needs `via_ir` with `optimizer_runs = 44444444` or `Pool.sol` fails Yul stack
  allocation; that budget pushes `LandfallHook` past EIP-170, so the hook is compiled under a
  `compilation_restrictions` profile at 200 runs. Do not "simplify" this back to one profile.
- **The Yul optimizer treats `TIMESTAMP` as loop-invariant.** `vm.warp(block.timestamp + n)` inside
  a loop warps to the same instant every iteration. The test harness tracks a storage `clock`
  instead. This bit twice; `DECISIONS.md` D-022 has the details.
- The box has 2 CPUs. The 10k invariant run takes ~13 minutes and will starve anything running
  alongside it.

Priorities in order, if there is time:

1. `VolEMA` differential fuzz against a reference TWAP (the real coverage gap).
2. Live deployments the moment an RPC and a funded key exist.
3. `LandfallRebalancer` — PRD §13.8's stretch goal, and the strongest remaining Across
   sponsor-track story, since it makes Landfall a *producer* of Across messages as well as a
   consumer.
