# Gas report

Every figure here is printed by a test in this repository. Reproduce with:

```bash
cd contracts
forge test --match-test "test_gas_" -vv
```

---

## Path A overhead — PRD §9 target: < 60 000

Measured as *(Landfall landing) − (identical handler-driven landing on a hookless pool)*. Same
handler, same router, same swap, same block; the only difference is whether the hook is installed.

| | protected | control | **overhead** |
|---|---:|---:|---:|
| **steady state** | 164 385 | 119 908 | **44 477** ✅ |
| first touch | 239 428 | 150 384 | 89 044 |

*Steady state* is the marginal cost of an arrival on a pool already in use — the number an
integrator budgets against, and the one the target constrains. *First touch* is the very first
landing after deployment, where the arrival record, the exposure counter and the reserve's claim
slot are each being read for the first time in the transaction. The 44 567 difference is EIP-2929
cold-access cost on storage that has never been touched, not work the mechanism does twice.

Both numbers come out of `test_gas_pathAOverheadUnder60k`; the assertion is on the steady-state
figure. See `docs/DECISIONS.md` B-002.

### What the 44 477 is spent on

| component | approx. | note |
|---|---:|---|
| oracle observation write + `getSlot0` | ~13 000 | paid by **every** swap in the pool, not just arrivals |
| 60 s TWAP consult (binary search) | ~8 600 | the manipulation signal itself |
| arrival record + exposure release + `PathSelected` | ~9 000 | 4 warm slots, 2 writes, one log |
| landing identification | ~3 200 | trusted-handler check, pool/direction match |
| `afterSwap` true-up (`burn` + `TrueUp`) | ~10 000 | one ERC-6909 burn, no ERC20 transfer |

Two optimisations did most of the work, from an initial measurement of **168 355**:

- **ERC-6909 claim inventory** (`DECISIONS.md` D-013) — a true-up became one `burn` against the
  manager's ledger instead of `sync → ERC20 transfer → settle`.
- **Ring-buffer priming** (`DECISIONS.md` D-016) — the first write into each of the 256
  observation slots costs 22 100 instead of 5 000, so the cost is paid once at deploy rather than
  by the first 256 swaps.

A third change moved the bond refund out of `beforeSwap` (`DECISIONS.md` D-015), removing a
22 100-gas cold SSTORE from the hot path.

---

## Cost to everyone else in the pool

An ordinary swap through a Landfall pool, from `test_gas_oracleOverheadOnOrdinaryFlow`:

| | gas |
|---|---:|
| hooked swap, first in a fresh pool | 133 310 |
| hooked swap, steady state | 72 285 |

The steady-state figure is inside the normal range for a v4 swap. The hook's oracle is the only
thing an unprotected swapper pays for, and it is what makes every arrival's manipulation check
possible.

---

## Contract sizes (EIP-170 limit 24 576 B)

| contract | runtime | margin |
|---|---:|---:|
| `LandfallHook` | 21 699 | 2 877 |
| `LandfallReserve` | 7 877 | 16 699 |
| `LandfallHandler` | 6 067 | 18 509 |

`LandfallHook` is compiled under a `compilation_restrictions` profile at `optimizer_runs = 200`
while the rest of the tree keeps v4-core's settings, because v4-core needs a very high inlining
budget to avoid a Yul stack failure in `Pool.sol` and that same budget pushes the hook past the
limit. See `DECISIONS.md` D-022.
