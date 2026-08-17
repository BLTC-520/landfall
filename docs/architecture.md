# Architecture

## The mechanism in one diagram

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

**The load-bearing detail:** θ is measured against `fairSqrtPrice` — a 60-second TWAP read at the
*landing* block — never against the lock. Deviation from the lock is legitimate market movement
during flight. Deviation from a recent TWAP at the moment of landing is the signature of a
frontrun. Conflating the two lets a favourable drift mask an adverse sandwich (PRD §13.6); the
regression guard is `test_attack1b_driftMaskedSandwich`.

---

## Contracts

```mermaid
classDiagram
  class LandfallHook {
    +afterInitialize()
    +beforeSwap()
    +afterSwap()
    +register() / registerFor()
    +expire() / claimBond()
    +selectPath() view
    +emergencyDisable()
    -arrivals: relayHash to Arrival
    -committedExposure: Currency to uint
    -_oracle: PoolId to VolEMA.State
  }
  class LandfallReserve {
    +inventory() ERC-6909 claims
    +seed() / withdraw()
    +swapOnPool() operator unwind
    -refuses withdrawals that
     break the solvency invariant
  }
  class LandfallHandler {
    +handleV3AcrossMessage()
    -payout follows the DECODED
     Across recipient, never a
     registrant-supplied address
  }
  class VolEMA {
    <<library>>
    256-slot ring buffer
    60 s TWAP + variance EMA
  }
  class PremiumMath {
    <<library>>
    premium, theta clamp, sqrt
  }
  class PriceMath {
    <<library>>
    quote, deviation, snapshot rule
  }

  LandfallHook --> LandfallReserve : burns/mints claims
  LandfallHook ..> VolEMA
  LandfallHook ..> PremiumMath
  LandfallHook ..> PriceMath
  LandfallHandler --> LandfallHook : only trusted handlers
  LandfallHandler --> LandfallReserve : never directly
```

### Responsibilities

| Contract | Holds | Can |
|---|---|---|
| `LandfallHook` | the arrival registry, the oracle, the exposure counter | select a path, move the reserve's claims inside the PoolManager, nothing else |
| `LandfallReserve` | two-sided inventory as ERC-6909 claims | fund fills, refuse withdrawals that break solvency, run an operator unwind |
| `LandfallHandler` | nothing between transactions | perform the destination swap and forward proceeds to the decoded Across recipient |

The hook can move the reserve's claims but cannot withdraw them to an arbitrary address. The
handler can trigger a landing but never touches the reserve. The reserve can be drained only by
its owner, and only down to committed exposure.

---

## The unlock cycle

PRD §6.6: positive hook deltas must be resolved inside the unlock cycle or `unlockCallback`
reverts with `CurrencyNotSettled`. Every asserted delta is paired.

```mermaid
sequenceDiagram
  participant HD as LandfallHandler
  participant PM as PoolManager
  participant HK as LandfallHook
  participant RS as Reserve claims

  HD->>PM: unlock()
  PM->>HD: unlockCallback
  HD->>PM: swap(key, -amountIn, hookData = relayHash)
  PM->>HK: beforeSwap(sender = handler, ...)
  Note over HK: write observation<br/>consult TWAP60<br/>select path

  alt Path B — INTERCEPT
    HK->>PM: burn(reserve, outCurrency, amountOut)
    Note right of PM: hook delta +amountOut
    HK->>PM: mint(reserve, inCurrency, amountIn)
    Note right of PM: hook delta −amountIn
    HK-->>PM: BeforeSwapDelta(+amountIn, −amountOut)
    Note over PM: amountToSwap = 0 → pool no-ops
  else Path A — PASS-THROUGH
    HK-->>PM: ZERO_DELTA
    PM->>PM: pool executes the swap
    PM->>HK: afterSwap(delta)
    HK->>PM: burn or mint, capped at ±bandBps
    HK-->>PM: ±trueUp
  else Path C — DECLINE
    HK-->>PM: ZERO_DELTA
    Note over PM: ordinary v4 swap
  end

  PM-->>HD: swapDelta
  HD->>PM: settle(inCurrency), take(outCurrency)
  HD->>HD: transfer to the decoded recipient
```

Both interception legs move as ERC-6909 claims rather than ERC20 transfers. That removes the one
failure mode a transfer-based interception has — needing the manager to hold enough of the *input*
token at the instant of the fill — and is most of what brings Path A inside its gas budget.

---

## Solvency

```
Σ over active arrivals ( lockedOut(notional_i) × bandBps_i / 10 000 )  ≤  reserve.inventory(outputToken)
```

Both sides are in **output-token** units (see `DECISIONS.md` D-008). Three things keep it true:

1. **Registration** reverts with `InsufficientReserveCapacity` when the sum would exceed inventory.
2. **Path B** is gated on `available = held − (committed − ownExposure)`, not on raw inventory, so
   an interception that drains far more than one band still leaves every other active arrival
   covered.
3. **Withdrawal** reverts with `WouldBreakSolvency` rather than letting an ordinary operator
   action break the invariant.

Asserted continuously by `invariant_solvency` over **480 000 calls with 0 reverts**
(`reports/invariant-10k.txt`).

---

## Failure posture

| Condition | Behaviour |
|---|---|
| reserve cannot cover the band | `DECLINE / InsufficientReserve` → plain v4 swap |
| reserve cannot fund an interception | `DECLINE / InsufficientReserve` → plain v4 swap |
| lock has gone stale (spot better by > 3 × band) | `DECLINE / FavourablePriceMove` → user keeps the whole move |
| hook disabled by owner | `DECLINE / HookDisabled` → plain v4 swap |
| oracle cannot produce a 60 s window | `DECLINE / StaleOracle` → plain v4 swap |
| fill arrives after `landBy` | not a landing at all; ordinary swap, arrival expires |
| untrusted caller presents a real relay hash | ordinary swap, reserve pays nothing |
| exactOutput swap | ordinary swap; interception is exact-input only |

Every degradation path ends in an ordinary Uniswap v4 swap. **Landfall can under-protect; it
cannot brick the pool.**
