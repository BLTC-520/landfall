# Landfall

**A Uniswap v4 hook that gives announced cross-chain arrivals a locked execution price, and takes
the trade away from the pool when the pool has been manipulated.**

UHI10 Hookathon · *Fair Flow Frontier* track · Across Protocol sponsor track

---

## The one-minute version

A bridge arrival is the only large swap in DeFi that announces itself in advance. The Across
`message` encoding the destination swap is committed in the origin-chain deposit and must be
reproduced verbatim by the relayer in the fill — so an observer knows the pool, the direction and
roughly the size, seconds to minutes before execution. Every standard MEV defence depends on
hiding the trade. None of them are available here.

Landfall stops fighting the announcement and prices it. During the bridge flight the arrival
registers with the destination hook and is quoted a **locked price** from a manipulation-resistant
snapshot. If the pool is clean when the fill lands, the swap executes normally and the hook trues
up any drift. If the pool has been pushed off that snapshot, the hook **intercepts the swap
entirely** and fills the user from reserve inventory at the locked price — the frontrun finds no
victim, and the attacker is left unwinding an off-market position into a pool that never traded.

**The attack is not deterred. It is made loss-making.**

---

## The headline number

Identical arrival, identical block, identical `SandwichBot`, two pools that differ only in whether
the hook is installed:

| | Unprotected pool | Landfall pool |
|---|---:|---:|
| User received | `2.873015 WETH` | **`2.993500 WETH`** |
| **Attacker P&L** | **`+328.99 USDC`** | **`−59.40 USDC`** |
| Path taken | — | `INTERCEPT` |

**User improvement: 419 bps.** Attacker P&L flips sign.

```bash
cd contracts && forge test --match-test test_Comparative -vv
```

Full write-up: [`reports/comparative.md`](reports/comparative.md).

---

## For a judge, in under five minutes

```bash
git clone --recurse-submodules <repo> && cd landfall

# 1. the claim (about 30 seconds)
cd contracts
forge test --match-test test_Comparative -vv

# 2. everything else (about 15 seconds)
forge test

# 3. the demo, on a real chain, one command
cd ../frontend && npm install && npm run demo
```

`npm run demo` starts a local chain, deploys Uniswap v4 and Landfall onto it, warms the
60-second oracle with heartbeat swaps, runs the Demo Day scenario as **eight separate broadcast
transactions**, writes a manifest of the resulting transaction hashes, and serves the frontend at
<http://localhost:5173>. The frontend then decodes every number it displays out of those
transactions. Nothing on screen is a literal.

Prerequisites: [Foundry](https://getfoundry.sh) and Node 18+.

---

## What is actually here

```
landfall/
├── contracts/          Foundry project
│   ├── src/            LandfallHook, LandfallReserve, LandfallHandler, VolEMA, PremiumMath
│   ├── test/           unit · integration · adversarial · invariant · fork
│   └── script/         Deploy.s.sol (any chain) · Demo.s.sol (the scenario)
├── frontend/           Vite + React + TS + Tailwind, viem, no backend
├── docs/               architecture.md (mermaid) · DECISIONS.md
├── reports/            gas.md · comparative.md · invariant-10k.txt · coverage
└── scripts/demo.mjs    the one-command pipeline
```

### The three paths

| | Trigger | Behaviour |
|---|---|---|
| **A — Pass-through** | `\|spot − fair\|` within θ | Pool executes; `afterSwap` settles the difference against the locked price, symmetrically, capped at `bandBps` |
| **B — Intercept** | adverse deviation beyond θ | Full `BeforeSwapDelta` consumes the swap; `PoolManager` performs **no swap**; the reserve fills at the locked price |
| **C — Decline** | reserve cannot cover, lock absurd, hook disabled, or oracle stale | Ordinary v4 swap, and the event says which |

Every landing emits one `PathSelected` log carrying the decision, the reason and all three
reference prices, so the frontend's Mechanism Inspector derives nothing.

### The load-bearing design detail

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
| Live Sepolia + Base Sepolia deployments | ⛔ **not done** — no RPC egress from the build environment | `DECISIONS.md` B-001 |
| Live fork tests against Sepolia `PoolManager` / Across `SpokePool` | ⛔ **written, gated, reported as SKIP** | `test/fork` |

**110 tests pass. 0 fail. 1 suite skips (the fork layer) and says so.**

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
- **The demo runs against a real chain** (local Anvil), so every number the frontend renders still
  traces to a transaction hash.

Supplying `SEPOLIA_RPC_URL`, `BASE_SEPOLIA_RPC_URL` and a funded `PRIVATE_KEY` completes the
remaining items with no code changes:

```bash
cd contracts
SEPOLIA_RPC_URL=... forge test --match-path 'test/fork/*' -vv
forge script script/Deploy.s.sol:Deploy --rpc-url sepolia --broadcast --verify
forge script script/Deploy.s.sol:Deploy --rpc-url base_sepolia --broadcast --verify
```

---

## The frontend

A judge-facing demo instrument, not a landing page. Four sections, one page, no wallet needed to
watch.

1. **The Race** — two lanes, identical inputs, both with the bot armed. The sign flip on attacker
   P&L is the single most important pixel.
2. **Flight Tracker** — the decoded Across message, in `--signal-buoy`, with `PUBLIC FROM t=0`.
   This is the argument for the whole project.
3. **Mechanism Inspector** — every row shows its provenance, straight out of one `PathSelected` log.
4. **Reserve & Receipts** — the solvency bar and a plain table of clickable hashes.

Above them sits the **approach plate**: a hand-rolled SVG where the corridor is `±bandBps`, the
dashed gate is θ, the solid rule is the lock and the dashed rule is the fair price. When those two
rules diverge during a long flight, the gap *is* the drift-masked-sandwich argument made visible.
The gate has three terminal states — `PASS-THROUGH`, `INTERCEPT`, `DECLINE` — with decline rendered
quietly in `--chart-depth` so it never competes with the interception moment.

### Keyboard

| key | action |
|---|---|
| `1` – `4` | jump to section |
| `space` | run the live demo |
| `r` | load the archived replay |
| `?` | shortcuts overlay |
| `esc` | close |

Replay re-reads archived transaction hashes from the chain rather than replaying stored numbers,
and the bar at the top of the viewport stays `--signal-buoy` for as long as it is active. It never
auto-engages.

Responsive to 375 px, visible keyboard focus everywhere, `prefers-reduced-motion` respected (the
marker jumps rather than slides), and with the RPC unreachable the static explanation still renders
while live panels read `awaiting chain`.

---

## Demo script — three minutes

| Time | Say | Screen |
|---|---|---|
| 0:00–0:25 | "A bridge arrival is the only swap in DeFi that announces itself." | §2, decoded message in red |
| 0:25–0:40 | "This is public on the origin chain, 71 seconds before execution. You cannot encrypt it — the relayer needs it to get repaid." | timeline |
| 0:40–1:00 | Press `space`. Both lanes fire. | §1, hashes streaming |
| 1:00–1:30 | "Same attacker, same block, both pools." | marker crosses θ |
| 1:30–1:50 | "Landfall took the trade away from the pool. The frontrun has no victim." | gate flips to `INTERCEPT` |
| 1:50–2:20 | "Attacker P&L, negative. The attack now pays LPs." | sign flip at display scale |
| 2:20–2:45 | "Zero added latency — the protection used flight time the user was already spending." | §3 |
| 2:45–3:00 | "Every number is a receipt." | §4 |

If a judge asks about the third state: *"Landfall declines when the reserve can't cover it, or the
lock has gone stale, or the oracle is too thin — it degrades to a plain v4 swap and says so in the
event."*

---

## Out of scope

Stated as a boundary rather than half-built (PRD §10): on-chain verification that the origin
deposit exists (the bond is the economic substitute — see `test_attack5_fakeRelayHashSucceedsOnBondAlone`,
which asserts the limitation rather than hiding it), an LP-funded ERC-4626 reserve, `exactOutput`
interception, multi-hop routes, cross-chain reserve rebalancing, and dynamic `k`/`θ` from realised
outcomes.

Native-currency pools are also refused rather than half-handled (`DECISIONS.md` D-021).

---

## Documents

- [`docs/architecture.md`](docs/architecture.md) — diagrams, the unlock cycle, failure posture
- [`docs/DECISIONS.md`](docs/DECISIONS.md) — every judgement call, including the deviations from
  the PRD text and the two blockers
- [`reports/comparative.md`](reports/comparative.md) — the headline artefact
- [`reports/gas.md`](reports/gas.md) — both gas figures and where they go
- [`STATUS.md`](STATUS.md) — current state, what remains
