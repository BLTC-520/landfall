# Running the Demo Day scenario on Unichain Sepolia

The scenario is **self-contained**: `script/Demo.s.sol:deployAll()` deploys its own `PoolManager`,
its own USDC/WETH, its own `MockSpokePool`, both sandwich bots and both pools. It needs no entry
from any deployment registry — only gas. That is what makes it portable to a public chain.

This is a different deployment from `script/Deploy.s.sol`, which installs Landfall against a
chain's *canonical* v4 `PoolManager`. That one is the verified-source artefact; this one is the
thing the frontend renders.

---

## 1. Get a funded key

| | |
|---|---|
| Chain | Unichain Sepolia |
| Chain ID | `1301` |
| RPC | `https://sepolia.unichain.org` |
| Explorer | <https://sepolia.uniscan.xyz> |
| Faucet | <https://faucet.quicknode.com/unichain/sepolia> |

`register()` posts the anti-grief bond in **native ETH**, so the deployer needs ETH for the bond
as well as for gas. A tenth of an ETH is comfortable.

Use a throwaway key. Nothing in this run needs a key that holds anything.

## 2. Run it

```bash
cd frontend
DEMO_RPC=https://sepolia.unichain.org \
PRIVATE_KEY=0x<funded throwaway key> \
RECIPIENT=0x<an address you control> \
npm run demo
```

`scripts/demo.mjs` detects that the chain has no `evm_increaseTime` and switches to real
wall-clock waiting, printing a countdown. It also drops `--skip-simulation` so forge estimates
gas properly, and adds `--slow` so transactions go one at a time and a dropped nonce cannot
corrupt the run.

**Expect it to take 8–12 minutes.** Roughly 4 minutes of that is the chain clock — the 60-second
TWAP has to accumulate from real blocks, which is the whole point — and the rest is 16 sequential
`forge script` invocations against a public RPC.

## 3. Read the last line before you trust the run

```
[demo] landing verified: INTERCEPT, deviation -373 bps
```

The pipeline reads the `PathSelected` log back off the chain and refuses to write a manifest
unless the protected landing actually took Path B. This matters more on a public chain than
locally: an arrival that misses its `landBy` window is treated as an ordinary late fill
(`LandfallHook.sol:287`), so the run would otherwise produce eight perfectly valid transactions
and a demo that quietly contradicts its own claim.

If it fails that check, the message says so and names the likely cause. Re-run, or raise
`LAND_BY_SECONDS` — the hook's ceiling is `maxWindowSeconds`, currently 600.

## 4. Serve it

`npm run demo` starts the frontend itself at <http://localhost:5173> with `VITE_RPC_URL` already
pointed at the chain you ran against. Every hash in the Receipts table becomes a clickable
`sepolia.uniscan.xyz` link.

To re-serve later without re-running the scenario:

```bash
cd frontend && VITE_RPC_URL=https://sepolia.unichain.org npm run dev
```

The manifest in `public/run/live.json` holds only transaction hashes — the frontend decodes every
displayed number out of the chain at render time, so a later `npm run dev` shows the same run.

Archive the run so `r` (replay) has something durable to load:

```bash
DEMO_RPC=... PRIVATE_KEY=... RECIPIENT=... npm run demo -- --archive --no-serve
```

---

## Before you record

- **Do a full dry run first.** Public RPCs rate-limit, and you do not want to discover that on
  camera.
- **Don't run the scenario live during the video.** It takes minutes. Run it beforehand, then
  film against the served frontend and press `r` for the archived replay, which re-reads the
  archived hashes from the chain rather than replaying stored numbers.
- **Check the deviation sign.** `-373 bps` is adverse, which is what triggers INTERCEPT. A
  positive number means the pool moved favourably and the hook was right not to fire.

## What this run does *not* give you

It does not close the `STATUS.md` B-001 blocker. That blocker is about Landfall running on a
chain's canonical `PoolManager` with verified source on the explorer — this run deploys its own.
For that, fill `.env` and use `scripts/deploy-testnet.sh` (Sepolia + Base Sepolia) or
`Deploy.s.sol` directly with `POOL_MANAGER` set to Unichain Sepolia's v4 deployment.

Be explicit about the difference if a judge asks. The honest framing: *"the scenario runs on a
public chain against Uniswap's real PoolManager contract, deployed by the demo script rather than
by Uniswap — same source, same bytecode, its own instance."*
