# Landfall — 5-minute talk script

Open the site. You land on **slide 1**. Scroll down after each block (or press `↓`). After slide 5, the product is the rest of the page. Press `space` once, then stop talking for six seconds.

**2 minutes** on the five slides. **3 minutes** on the recorded run.

Read the spoken lines out loud. Bracketed lines are for you, not the room.

URL: https://landfall-black.vercel.app — no wallet.

| t | You are on | Do |
|---|---|---|
| 0:00 | Slide 1 · title | Talk. Scroll. |
| 0:20 | Slide 2 · Across | Talk. Scroll. |
| 0:50 | Slide 3 · cannot hide | Talk. Scroll. |
| 1:15 | Slide 4 · three paths | Talk. Scroll. |
| 1:50 | Slide 5 · sign flip | Talk. Scroll into the race. |
| 2:00 | The Race | Press `space`. Do not talk. |
| 2:10 | The Race, settled | Read the two lanes. |
| 3:15 | Flight Tracker (`2`) | Point at `PUBLIC FROM t=0`. |
| 3:50 | Mechanism Inspector (`3`) | One sentence on θ. |
| 4:20 | Receipts (`4`) | One sentence on hashes. |
| 4:40 | The Race (`1`) | Close on the minus. |

Keys: `↓` `↑` slides · `1–4` product · `space` play · `r` skip to result · `0` back to slide 1 · `?` overlay.

If you mistime `space`, press `r` and keep talking.

---

## 0:00 – 0:20 · Slide 1

Landfall. Guaranteed arrival pricing for announced cross-chain swaps.

Two minutes on why this exists. Then the recorded run.

---

## 0:20 – 0:50 · Slide 2

Every serious MEV defence in DeFi assumes a trade can be hidden until it executes. Private mempools. Encrypted orderflow. Batch auctions. All of it is hiding.

There is one large swap that cannot be hidden. A bridge arrival. [Across is on the slide.]

When you bridge with Across, the message encoding your destination swap is committed on the origin chain — in public — at deposit time. The relayer has to reproduce it verbatim to get repaid. So anyone watching knows your pool, your direction, and roughly your size, sixty to a hundred and eighty seconds before it executes.

That is not a leak. That is the protocol working. And it means every standard defence is off the table.

---

## 0:50 – 1:15 · Slide 3

You cannot encrypt it. The relayer has to read it.

You cannot delay it. The user is already waiting, and Across's whole value is speed.

You cannot hide the pool. It is named in the message.

So Landfall stops trying to hide the trade. It prices it.

---

## 1:15 – 1:50 · Slide 4

Landfall is a Uniswap v4 hook on the destination pool. During the flight — time the user is already spending — the arrival registers, posts a bond, and locks a manipulation-resistant price.

When the fill lands, three paths.

If the pool is clean: pass-through. The swap runs. Any drift is trued up against the lock.

If the pool has been pushed: intercept. The hook consumes the entire swap. The pool does not trade. Reserve inventory fills the user at the locked price.

If we cannot cover it, we decline. An ordinary v4 swap, and the event says why. No silent failure.

The point of intercept is not that the user is protected. It is that the frontrunner arrives to find no victim, and has to unwind an off-market position into a pool that never traded.

---

## 1:50 – 2:00 · Slide 5

Same attacker. Same block. Two pools that differ only in whether the hook is installed.

Unprotected: the attacker makes three hundred and twenty-nine dollars.

Landfall: they lose fifty-nine.

The attack is not deterred. It is made loss-making.

[Scroll. You are now in the product.]

---

## 2:00 – 3:15 · The Race

[Press `space`. Both lanes fire. Hashes land. Do not talk over them. Wait for INTERCEPT and the minus sign.]

Here it is. Identical arrival, identical block, the same sandwich bot armed against both pools.

Unprotected: the user gets about 2.87 WETH. Protected: 2.99. Four hundred-odd basis points better.

The number that matters is the attacker's. Plus 329 USDC on the unprotected pool — that is the control, proving the bot actually works.

On Landfall: minus 59. The frontrun has no victim. And the premium the user paid is donated to the LPs.

---

## 3:15 – 3:50 · Flight Tracker

[Press `2`. Point at the red panel.]

This is the announcement. Public from t equals zero. You cannot take it away, because the relayer needs it. That is the argument for the whole project.

---

## 3:50 – 4:20 · Mechanism Inspector

[Press `3`.]

One design detail is load-bearing. The threshold is measured against a sixty-second TWAP at the landing block — never against the lock.

Drift from the lock is just the market moving during flight. Deviation from a fresh TWAP at landing is the signature of a frontrun. Conflate them, and a favourable drift masks an adverse sandwich. Landfall does not conflate them.

---

## 4:20 – 4:40 · Receipts

[Press `4`.]

Every number on this page was decoded in the browser from the receipts of that run. Nothing here is a literal. Each landing emits one event with the path, the reason, and all three reference prices.

Protection adds zero latency, because it used flight time the user was already spending.

---

## 4:40 – 5:00 · Close

[Press `1`. Hold the minus.]

Bridge arrivals are the one flow that announces itself. Landfall treats the announcement as the product spec: lock a price during flight, and take the trade away from the pool when the pool has been manipulated.

The attack isn't deterred. It's made loss-making.

Thanks for watching.

---

## If a judge asks

- **Is this live?** Recorded Demo Day run. Same eight transactions, decoded from archived receipts. `npm run demo` reproduces it on Anvil. This page does not need a wallet or an RPC. The hook is also deployed on Ethereum Sepolia and Base Sepolia — addresses are in the receipts table.
- **Why isn't this 2.873 / 419 bps like the README?** The README table is `forge test --match-test test_Comparative`. This page is the eight-transaction demo run. Same bot, same pools; the wei differ because the demo warms the oracle first. The sign of attacker P&L does not.
- **What if the reserve runs dry?** It declines, falls back to a plain v4 swap, and the event says which reason. Withdrawals that would break solvency are refused.
- **What stops someone registering a fake arrival?** Nothing on-chain verifies the origin deposit. The bond is the economic substitute. There is a test that asserts that limitation rather than hiding it.
- **Who pays?** The user. A premium sized by notional, realised volatility, and flight time. Seventy percent goes to LPs.
- **Isn't this just a TWAP oracle?** The TWAP is the trigger, not the fill price. The fill price was locked before the attacker knew the trade existed.
