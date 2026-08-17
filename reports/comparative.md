# Comparative result — the Demo Day artefact

PRD §8.3 and standing constraint §15.1: *"the comparative suite is the only claim that must be
perfect."* Every number the deck quotes comes from this one test and nothing else.

```bash
cd contracts
forge test --match-test test_Comparative -vv
```

## Setup

Identical arrival, identical block, identical `SandwichBot`, two pools that differ **only** in
whether the Landfall hook is installed.

| | |
|---|---|
| Arrival | 10 000 USDC → WETH |
| Pool | 3 000 000 USDC / 900 WETH full range, fee 500 (5 bps), tickSpacing 10 |
| Attacker frontrun | 60 000 USDC, same direction, both pools |
| Flight | 90 s between `register()` and the fill |
| `bandBps` / `θ` | 50 / 15 |

P&L is measured the only way that cannot be argued with: each bot starts holding USDC and nothing
else, buys WETH ahead of the victim, and sells all of it back into the same pool afterwards. P&L
is the change in its USDC balance. No mark-to-market, no oracle, no choice of numeraire.

## Result

| | Unprotected pool | Landfall pool |
|---|---:|---:|
| User received | `2.873015313139287057 WETH` | **`2.993499984073979200 WETH`** |
| **Attacker P&L** | **`+328.988409 USDC`** | **`−59.398101 USDC`** |
| Path taken | — | `INTERCEPT` |
| Deviation vs fair price | — | `−386 bps` |
| Premium donated to LPs | — | `3.870449 USDC` |

**User improvement: 419 bps** against a target of ≥ 30.

## Assertions

```solidity
assertGt(attackerPnL_unprotected, int256(0));  // control: the sandwich genuinely works
assertLt(attackerPnL_protected,   int256(0));  // the headline
assertGe(improvementBps, 30);                  // PRD section 9
assertEq(uint8(d.path), uint8(Path.Intercept)); // and for the right reason
```

The control line matters. Without `assertGt(attackerPnL_unprotected, 0)` a broken `SandwichBot`
that never profits would make the headline assertion pass vacuously — the correction noted in
PRD §8.3.

Both P&L figures are `int256`. `assertLt(uint, 0)` is unsatisfiable, which is exactly the bug the
PRD flags in the reviewed sketch.

## Why the attacker loses

1. The frontrun moves the pool, but Path B means the victim never arrives at the pool — the
   reserve fills them at the locked price and `PoolManager` performs no swap at all.
2. The attacker is left holding an off-market position and must unwind into a pool whose real
   demand never changed, so the backrun is a loss: two fee payments plus their own price impact.
3. `test_repeatedAttacksAreRepeatedLosses` runs the same attack three times and asserts each
   round loses money independently — cumulative **−178.19 USDC**. The attack is not deterred, it
   is made loss-making, and repeating it is a repeated bounded loss.

## The same run, on a live chain

`npm run demo` executes this scenario as eight separate broadcast transactions against a real
chain and writes the hashes to `frontend/public/run/live.json`. Decoded from the protected
landing's receipt:

```
PathSelected
  path       1  INTERCEPT
  reason     0
  locked     1371127415554779171999611791560517
  fair       1370099506901614943365409097900925
  spot       1344272766201557397060914252200222
  deviation  -373 bps

Intercepted
  amountIn   10000.000000 USDC
  amountOut  2.993499984073979 WETH
```
