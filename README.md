# Landfall

**Announced cross-chain arrivals get a locked price. If the destination pool is manipulated, the swap never hits it.**

A Uniswap v4 hook for Across fills. Built for UHI10 *Fair Flow Frontier* and the Across sponsor track.

A bridge arrival is the only large swap in DeFi that publishes itself before it executes. The Across `message` is committed on the origin chain and must be replayed verbatim on the destination, or the relayer is not repaid. Pool, direction, and size are public for 60 to 180 seconds. Every standard MEV defence assumes you can hide the trade. You cannot hide this one.

Landfall does not try. During flight it quotes a **locked price** from a manipulation-resistant snapshot. If the pool is still clean at landing, the swap goes through and the hook trues up drift. If someone has pushed the pool off that snapshot, Landfall **takes the trade away from the pool** and fills from reserve inventory at the lock. The frontrun finds no victim. The attacker is left holding an off-market position in a pool that never traded.

**The attack is not deterred. It is made loss-making.**

---

## The proof

Same arrival, same block, same `SandwichBot`. The only difference is the hook.

| | Unprotected | Landfall |
|---|---:|---:|
| User received | 2.873 WETH | **2.994 WETH** |
| Attacker P&L | **+328.99 USDC** | **−59.40 USDC** |
| Path | pool sandwich | `INTERCEPT` |

**+419 bps for the user.** Attacker P&L flips sign.

```bash
cd contracts && forge test --match-test test_Comparative -vv
```

Write-up: [`reports/comparative.md`](reports/comparative.md).

---

## How it works

Landfall does not bridge. Across moves the funds. The hook lives on the destination pool and uses the flight window the user is already paying for. Added latency: zero.

| Path | When | What happens |
|---|---|---|
| **A · Pass-through** | `\|spot − fair\|` inside θ | Pool executes. `afterSwap` trues up to the lock, both sides, capped at `bandBps`. |
| **B · Intercept** | Adverse move vs fair beyond θ | `BeforeSwapDelta` consumes the swap. Pool volume is 0. Reserve fills at the locked price. |
| **C · Decline** | Reserve cannot cover, lock absurd, hook off, oracle stale | Ordinary v4 swap. The event names the reason. |

Every landing emits one `PathSelected` log: path, reason, lock, fair, spot. The UI does not invent numbers.

θ is measured against **`fairSqrtPrice`**, a 60-second TWAP at the *landing* block, never against the lock. Drift from the lock is the market. Drift from a recent TWAP is a frontrun. Mixing them lets a favourable move hide a sandwich. `test_attack1b_driftMaskedSandwich` is the counterexample:

```
vs LOCK after the attack   +62 bps    looks fine, a lock-referenced θ never fires
vs FAIR at landing         −26 bps    plainly adverse, Landfall intercepts
```

Landfall can under-protect. It cannot brick the pool. Every failure path degrades to a normal swap.

---

## Try it

Foundry and Node 18+.

```bash
git clone --recurse-submodules <repo> && cd landfall

# the claim
cd contracts && forge test --match-test test_Comparative -vv && forge test

# live demo: local chain, real PoolManager, eight broadcast txs
cd ../frontend && npm install && npm run demo
```

`npm run demo` boots Anvil, deploys Uniswap v4 and Landfall, warms the 60s oracle, then waits. Press **space** in http://localhost:5173 to fire both lanes. Hashes stream in. Every figure on screen is decoded from a receipt.

```bash
# explainer: flight, fire, maths, code (Chinese)
cd ../guide && npm install && npm run dev -- --port 5174
```

Demo instrument: http://localhost:5173. Explainer, including how a real two-chain fire should look: http://localhost:5174.

Keyboard on the demo: `1`–`4` jump sections, `space` fires, `r` replays archived hashes from chain, `?` shortcuts.

---

## Who it is for

- **Someone bridging then swapping.** They do not have to understand MEV. A registered arrival is locked. If the pool is attacked, the reserve takes the hit.
- **Across relayers.** Destination execution stops being sandwich bait. `registerFor` lets the relayer post the bond. The user never has to send a destination-chain transaction.
- **LPs on the Landfall pool.** 70% of premium is donated into the pool. A stubborn attacker still pays LP fees. The reserve is not competing for flow.

---

## In this repo

```
landfall/
├── contracts/          LandfallHook, Reserve, Handler, VolEMA, PremiumMath
│                       unit · integration · adversarial · invariant · fork
│                       Deploy.s.sol (any chain) · Demo.s.sol (the scenario)
├── frontend/           judge / demo instrument. viem, no wallet required to watch
├── guide/              product explainer: flow, fire, maths, code
├── docs/               architecture.md · DECISIONS.md
├── reports/            comparative.md · gas.md · invariant-10k.txt
└── scripts/            demo.mjs · deploy-testnet.sh
```

The integration suite deploys Uniswap's real `PoolManager`. There is no mock pool manager in this repository.

Path A overhead is **44 477 gas** in steady state (budget 60k). Solvency held across **480 000** invariant calls, 0 reverts. CREATE2 hook flags are `0x10CC`.

---

## Deploy

`script/Deploy.s.sol` is chain-agnostic. Same CREATE2 salt, same hook address on every chain the canonical factory exists.

```bash
cp .env.example .env          # RPC, key, explorers, tokens
./scripts/deploy-testnet.sh   # Sepolia + Base Sepolia, verify, write frontend JSON
```

The script refuses to broadcast if tests are red, the RPC is wrong, or there is no bytecode at `PoolManager`.

A live Across fire is not `Demo.s.sol`. Origin: `SpokePool.depositV3` with `recipient = dest Handler` and `message = abi.encode(Instruction)`. During flight: `register` on the destination hook. Destination: Across fill, which calls the handler. The explainer page **上鏈** walks that sequence. One Anvil is a timed simulation, not two chains.

---

## Out of scope, on purpose

On-chain proof that the origin deposit exists (the bond is the economic substitute; `test_attack5_fakeRelayHashSucceedsOnBondAlone` asserts the limit). LP-funded ERC-4626 reserve. `exactOutput` intercept. Multi-hop. Cross-chain reserve rebalancing. Dynamic `k` / θ from realised outcomes. Native-currency pools are refused, not half-handled.

Fork tests against live Sepolia `PoolManager` / Across `SpokePool` are written and gated on `SEPOLIA_RPC_URL`. They `SKIP` rather than fake a pass when the RPC is missing.

---

## Docs

- [`guide/`](guide/) — start here if you want the product in plain language
- [`docs/architecture.md`](docs/architecture.md) — unlock cycle, failure posture
- [`docs/DECISIONS.md`](docs/DECISIONS.md) — every judgement call
- [`reports/comparative.md`](reports/comparative.md) — the headline artefact
- [`reports/gas.md`](reports/gas.md)
- [`STATUS.md`](STATUS.md) — what is done, what is blocked
