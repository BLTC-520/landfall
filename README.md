# Landfall

live here : https://landfall-black.vercel.app

**Guaranteed arrival pricing for cross-chain swaps.** A Uniswap v4 hook that locks a price for a
bridge transfer while it is still in flight, and — if the destination pool has been manipulated by
the time the transfer lands — takes the trade away from the pool entirely and fills the user from
reserve inventory at the locked price.

---

## The problem

**A bridge arrival is the only large swap in DeFi that announces itself in advance.**

When a user bridges with Across and asks for a swap on the far side, the `message` encoding that
destination swap is committed in the origin-chain deposit and must be reproduced *verbatim* by the
relayer in the fill. So anyone watching knows the pool, the direction and roughly the size — from
tens of seconds to minutes before execution.

This is not a leak that can be patched. The relayer needs that message to get repaid.

Every standard MEV defence assumes the trade can be hidden: private mempools, commit-reveal,
batching, encrypted orderflow. **None of them are available here.** The result is a class of users
who get sandwiched systematically and have no product-level answer.

## What Landfall does

Landfall stops fighting the announcement and prices it instead.

| | |
|---|---|
| 🔒 **Locks a price during flight** | The arrival registers with the destination hook while the bridge transfer is in the air, and is quoted a price from a manipulation-resistant snapshot. |
| 🛡 **Intercepts manipulated landings** | If the pool has been pushed off that snapshot, the hook consumes the swap so the `PoolManager` performs **no swap at all**, and the reserve fills the user at the locked price. The frontrunner finds no victim. |
| ⏱ **Costs zero added latency** | Protection is bought with flight time the user was already spending. Nothing is added to the critical path at landing. |
| 💸 **Pays LPs instead of attackers** | The user pays a small volatility-priced premium, 70 % of which is donated to the pool's LPs. Value that was leaving as MEV stays in the pool. |

**The attack is not deterred. It is made loss-making.**

## Does it work?

Identical arrival, identical block, identical `SandwichBot`, two pools that differ **only** in
whether the hook is installed:

| | Unprotected pool | Landfall pool |
|---|---:|---:|
| User received | `2.873015 WETH` | **`2.993500 WETH`** |
| **Attacker P&L** | **`+328.99 USDC`** | **`−59.40 USDC`** |
| Path taken | — | `INTERCEPT` |

**User keeps 419 bps more. The attacker's P&L flips sign** — the frontrun position has to be
unwound into a pool that never traded.

```bash
cd contracts && forge test --match-test test_Comparative -vv
```

Full write-up, including how P&L is measured so it cannot be argued with:
[`reports/comparative.md`](reports/comparative.md).

---

## Who it's for

| | What they get | What they do |
|---|---|---|
| **Bridge users** | A price quoted before the transfer leaves, honoured on arrival — or a fill from reserve if the pool was tampered with | Nothing. Protection is arranged during flight by the relayer or a solver. |
| **Relayers & bridge integrators** | Fills that land at the quoted price instead of a sandwiched one, and a `PathSelected` receipt explaining every landing | Call `register()` during flight; route the fill through `LandfallHandler` |
| **LPs** | 70 % of every premium donated to the pool, and sandwich flow that no longer extracts from their liquidity | Provide liquidity to a Landfall-enabled pool as usual |
| **Pool operators** | A pool that is a *safe destination* for announced flow — a differentiator for bridge routing | Deploy the pool with the Landfall hook, seed the reserve |

---

## How it works

Three paths, one decision, always logged.

```mermaid
flowchart LR
  subgraph ORIGIN["Origin chain"]
    D["depositV3()<br/>message = destination swap calldata"]
    E["V3FundsDeposited<br/><b>publicly readable</b>"]
    D --> E
  end

  subgraph FLIGHT["In flight — 60–180 s of dead time"]
    R["register(relayHash)<br/>+ bond + premium"]
    S["hook snapshots<br/>lockedSqrtPrice"]
    R --> S
  end

  subgraph DEST["Destination chain"]
    F["SpokePool.fillRelay"]
    H["LandfallHandler<br/>.handleV3AcrossMessage"]
    P["PoolManager.swap"]
    B["LandfallHook.beforeSwap"]
    F --> H --> P --> B
  end

  E -.->|attacker reads<br/>and frontruns| ATK["SandwichBot"]
  E --> R
  S --> F
  ATK -.->|pushes the pool| P

  B --> C1{"reserve can<br/>cover the band?"}
  C1 -- no --> DEC["<b>DECLINE</b><br/>plain v4 swap"]
  C1 -- yes --> C2{"lock absurd?<br/>fav > 3 × band"}
  C2 -- yes --> DEC
  C2 -- no --> TH{"|spot − fair|<br/>adverse > θ?"}
  TH -- no --> PA["<b>PASS-THROUGH</b><br/>pool executes,<br/>afterSwap trues up<br/>within ±band"]
  TH -- yes --> PB["<b>INTERCEPT</b><br/>pool untouched,<br/>reserve fills at<br/>the locked price"]

  classDef bad fill:#fdeae6,stroke:#c8462f,color:#7a2a1c
  classDef good fill:#e6f2ec,stroke:#2e7d5b,color:#1c4a36
  classDef quiet fill:#eef4f7,stroke:#3e7a8c,color:#13323f
  class ATK bad
  class PB good
  class DEC quiet
```

| | When | What the user gets |
|---|---|---|
| **A — Pass-through** | Pool is where it should be (`\|spot − fair\|` within θ) | Pool executes normally; `afterSwap` trues up the difference against the locked price, symmetrically, capped at `bandBps` |
| **B — Intercept** | Pool has been pushed adversely beyond θ | Full `BeforeSwapDelta` consumes the swap; the `PoolManager` performs **no swap**; the reserve fills at the locked price |
| **C — Decline** | Reserve can't cover it, lock is absurd, oracle is stale, or the hook is disabled | An ordinary v4 swap — and the event says exactly which reason |

Every landing emits one `PathSelected` log carrying the path, the reason and all three reference
prices, so any integrator can explain a landing without inferring anything.

### The load-bearing detail

θ is measured against **`fairSqrtPrice`** — a 60-second TWAP read at the *landing* block — never
against the lock. Deviation from the lock is legitimate market movement during flight; deviation
from a recent TWAP at the moment of landing is the signature of a frontrun. Conflating them lets a
favourable drift mask an adverse sandwich.

`test_attack1b_driftMaskedSandwich` reproduces exactly that counterexample:

```
deviation vs LOCK after the attack  +62 bps   (looks favourable — a lock-referenced θ never fires)
deviation vs FAIR price at landing  −26 bps   (plainly adverse — Landfall intercepts)
```

---

## Integrating

Landfall never holds a recipient address supplied by a registrant, so registration is
permissionless and cannot be used to redirect anyone's payout.

**1. During flight — register the arrival and lock the price.**

```solidity
LandfallHook hook = LandfallHook(LANDFALL_HOOK);

RegisterParams memory p = RegisterParams({
    key:        poolKey,        // the destination pool
    zeroForOne: true,           // swap direction
    notional:   10_000e6,       // expected amountIn, input-token units
    landBy:     uint32(block.timestamp + 90)  // ≤ maxWindowSeconds (600 s)
});

LandfallHook.Quote memory q = hook.quoteRegistration(p);   // premium + bond, before committing
IERC20(inputToken).approve(address(hook), q.premium);

hook.register{value: q.bond}(relayHash, p);   // premium in input token, bond in native ETH
```

`relayHash` is the Across relay hash — the same identity the fill will present, so the lock is
bound to that specific transfer and nothing else.

**2. On arrival — route the fill through the handler.**

`LandfallHandler` implements Across's `handleV3AcrossMessage`. Point the deposit's message at it
and the payout follows the recipient decoded *from that message*, never anything a registrant
asserted. The hook, symmetrically, only honours a relay hash presented by a handler it trusts.
Those two facts together close the redirection attack.

**3. After landing — reclaim the bond.** The registrant calls `claimBond(relayHash)`. It is
deliberately *not* credited inside `beforeSwap`: a fresh non-zero storage write there costs 22 100
gas, more than a third of the entire Path A budget, and buys nothing.

If nothing lands before `landBy`, anyone can call `expire(relayHash)`: the exposure is released and
the bond goes to the reserve, so cheap reserve-blocking registrations aren't free.

### What it costs

| | |
|---|---|
| **Premium** | `max(3 bps of notional, notional × k × σ̂ × √T)` — volatility- and duration-priced, so a calm 90-second flight is near the floor. In the comparative scenario the LP share alone was `3.870449 USDC` on a 10 000 USDC arrival, so the full premium was ≈ **5.53 USDC (≈ 5.5 bps)** against 419 bps recovered. |
| **Premium split** | 70 % donated to the pool's LPs, 30 % to the reserve that backs the guarantee |
| **Bond** | `max(0.001 ETH, 3 × 250 000 × basefee)` — reclaimable via `claimBond` after landing, forfeited to the reserve on expiry |
| **Gas** | Path A overhead **44 477** steady state (89 044 first touch), against a 60 k target — [`reports/gas.md`](reports/gas.md) |

---

## Getting started

**App:** https://landfall-black.vercel.app

```bash
git clone --recurse-submodules <repo> && cd landfall

# headline claim (~30 s)
cd contracts && forge test --match-test test_Comparative -vv

# full suite (~15 s)
forge test

# frontend
cd ../frontend && npm install && npm run dev
```

Prerequisites: [Foundry](https://getfoundry.sh) and Node 18+.

New to the problem? `cd guide && npm install && npm run dev` serves a plain-language explainer of
what a sandwich is, why bridge arrivals are exposed, and what the hook does about it.

---

## Verification status

| Claim | Status | Where |
|---|---|---|
| Attacker P&L negative on the protected pool | ✅ `−59.40 USDC` | `test_Comparative` |
| Control: the sandwich works unprotected | ✅ `+328.99 USDC` | `test_Comparative` |
| User improvement ≥ 30 bps | ✅ **419 bps** | `test_Comparative` |
| Solvency invariant, 10 000 runs | ✅ **480 000 calls, 0 reverts** | `reports/invariant-10k.txt` |
| Path A gas overhead < 60 k | ✅ **44 477** steady state (89 044 first touch) | `reports/gas.md` |
| CREATE2 hook address matches the `0x10CC` bitmap | ✅ | `test_hookAddressMatchesPermissionBitmap` |
| Adversarial suite, 1:1 with PRD §7 | ✅ 12 tests | `test/adversarial` |
| Every landing emits its decision | ✅ all five path/reason combinations | `test_everyLandingEmitsPathSelected` |
| Zero added latency | ✅ by construction — registration happens during flight | — |
| Coverage ≥ 95 % on production contracts | ⚠️ **79.7 % lines on the hook** | `reports/coverage.md` |
| Live Sepolia + Base Sepolia deployments | ⛔ **not done** — no RPC egress from the build environment | `DECISIONS.md` B-001 |
| Live fork tests against Sepolia `PoolManager` / Across `SpokePool` | ⛔ **written, gated, reported as SKIP** | `test/fork` |

**11 suites, 146 tests: 145 pass, 0 fail, 1 skips (the fork layer) and says so.**

### The one thing that is not done, and why

This repository was built in an environment with **no JSON-RPC egress** — every public Sepolia and
Base Sepolia endpoint is refused by the network proxy, and there is no funded deployer key. Live
deployments, live fork tests and on-chain testnet receipts therefore could not be produced. That is
recorded in full in [`docs/DECISIONS.md`](docs/DECISIONS.md) B-001 rather than glossed.

What was done instead, so the gap is as small as it can honestly be:

- **The real `PoolManager`, never a mock.** Every integration, adversarial, comparative and
  invariant test deploys Uniswap's actual `PoolManager.sol` — the same source deployed on Sepolia
  — into the test EVM. Hook-side delta accounting, the unlock cycle, `BeforeSwapDelta` arithmetic
  and `CurrencyNotSettled` behave exactly as they do on chain. There is **no mock pool manager
  anywhere in this repository**.
- **The fork layer is written and committed**, gated on `SEPOLIA_RPC_URL`, and reports `SKIP`
  rather than passing when the variable is absent.
- **`script/Deploy.s.sol` is complete and chain-agnostic**, mining the CREATE2 salt against the
  canonical deterministic factory so both chains get the same hook address.

Supplying `SEPOLIA_RPC_URL`, `BASE_SEPOLIA_RPC_URL` and a funded `PRIVATE_KEY` completes the
remaining items with no code changes:

```bash
cd contracts
SEPOLIA_RPC_URL=... forge test --match-path 'test/fork/*' -vv
forge script script/Deploy.s.sol:Deploy --rpc-url sepolia --broadcast --verify
forge script script/Deploy.s.sol:Deploy --rpc-url base_sepolia --broadcast --verify
```

---

## What's in the repo

```
landfall/
├── contracts/          Foundry project
│   ├── src/            LandfallHook, LandfallReserve, LandfallHandler, VolEMA, PremiumMath
│   ├── test/           unit · integration · adversarial · invariant · fork
│   └── script/         Deploy.s.sol (any chain)
├── frontend/           Vite + React + TS + Tailwind, viem, no backend
├── guide/              plain-language explainer for readers new to MEV
├── docs/               architecture.md (mermaid) · DECISIONS.md
├── reports/            gas.md · comparative.md · invariant-10k.txt · coverage.md
└── scripts/            deploy-testnet.sh
```

## Not in scope yet

Stated as boundaries rather than half-built (PRD §10):

- On-chain verification that the origin deposit exists. The bond is the economic substitute — see
  `test_attack5_fakeRelayHashSucceedsOnBondAlone`, which **asserts the limitation** rather than
  hiding it.
- An LP-funded ERC-4626 reserve (today the reserve is seeded by the operator)
- `exactOutput` interception, multi-hop routes, cross-chain reserve rebalancing
- Dynamic `k` / `θ` fitted from realised outcomes

Native-currency pools are refused rather than half-handled ([`DECISIONS.md`](docs/DECISIONS.md) D-021).

## Further reading

- [`docs/architecture.md`](docs/architecture.md) — diagrams, the unlock cycle, failure posture
- [`docs/DECISIONS.md`](docs/DECISIONS.md) — every judgement call, the deviations from the PRD
  text, and the two blockers
- [`reports/comparative.md`](reports/comparative.md) — the headline artefact
- [`reports/gas.md`](reports/gas.md) — both gas figures and where they go
- [`reports/coverage.md`](reports/coverage.md) — measured coverage and what is uncovered
- [`STATUS.md`](STATUS.md) — current state, what remains

Source files carry `SPDX-License-Identifier: MIT`.
