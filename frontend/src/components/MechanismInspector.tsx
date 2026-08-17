import { DECLINE_LABEL, PATH_LABEL } from '../lib/chain'
import { bps, truncHash, units, wadPct } from '../lib/format'
import type { ArrivalView, DecisionView, PoolStateView } from '../state/demo'

/**
 * Frontend PRD 4, Section 3 - for the judge who wants to check the maths.
 *
 * Every row carries its provenance. Nothing here is derived: the Inspector renders straight out
 * of one `PathSelected` log plus one `ArrivalRegistered` log, which is exactly why PRD 4.5 folds
 * the decline reason and all three reference prices into a single event.
 */

interface Props {
  arrival: ArrivalView | null
  decision: DecisionView | null
  poolState: PoolStateView | null
  notionalDecimals: number
  notionalSymbol: string
}

function Row({
  field,
  value,
  source,
  emphasis = false,
  tone,
}: {
  field: string
  value: string
  source: string
  emphasis?: boolean
  tone?: string
}) {
  return (
    <tr className="border-b border-chart-depth/15 last:border-0">
      <td className="py-2 pr-4 text-caption text-chart-depth align-top whitespace-nowrap">{field}</td>
      <td
        className={`py-2 pr-4 tnum align-top ${emphasis ? 'text-h3 font-bold' : 'text-caption'}`}
        style={tone ? { color: tone } : undefined}
      >
        {value}
      </td>
      <td className="py-2 text-caption text-chart-depth/80 align-top whitespace-nowrap">{source}</td>
    </tr>
  )
}

export function MechanismInspector({ arrival, decision, poolState, notionalDecimals, notionalSymbol }: Props) {
  const premiumBps =
    arrival && arrival.notional > 0n ? Number((arrival.premium * 10_000n) / arrival.notional) : undefined

  const pathLabel = decision ? PATH_LABEL[decision.path] : '—'
  const pathTone = decision
    ? decision.path === 1
      ? 'var(--signal-clear)'
      : decision.path === 2
        ? 'var(--chart-depth)'
        : 'var(--chart-ink)'
    : undefined

  return (
    <div className="overflow-x-auto">
      <table className="w-full border-collapse min-w-[640px]">
        <thead>
          <tr className="border-b-2 border-chart-ink/70">
            <th className="text-left py-2 pr-4 text-eyebrow uppercase tracking-widest text-chart-depth">Field</th>
            <th className="text-left py-2 pr-4 text-eyebrow uppercase tracking-widest text-chart-depth">Value</th>
            <th className="text-left py-2 text-eyebrow uppercase tracking-widest text-chart-depth">Source</th>
          </tr>
        </thead>
        <tbody>
          <Row
            field="lockedSqrtPriceX96"
            value={arrival ? truncHash(arrival.lockedSqrtPriceX96.toString(), 14, 0).replace('…', '…') : '—'}
            source="Arrival.lockedSqrtPriceX96"
          />
          <Row
            field="snapshot rule applied"
            value={arrival ? (arrival.lockedFromTwap ? 'TWAP₆₀ (more favourable)' : 'spot (more favourable)') : '—'}
            source="ArrivalRegistered log"
          />
          <Row
            field="σ̂ realised vol"
            value={poolState ? wadPct(poolState.sigmaWad, 2) : '—'}
            source="LandfallHook.poolState()"
          />
          <Row
            field="premium charged"
            value={
              arrival
                ? `${units(arrival.premium, notionalDecimals, 2)} ${notionalSymbol}${premiumBps !== undefined ? ` · ${premiumBps} bps` : ''}`
                : '—'
            }
            source="ArrivalRegistered log"
          />
          <Row
            field="bandBps / θ"
            value={arrival ? `${arrival.bandBps} / ${arrival.thetaBps}` : '—'}
            source="Arrival + hook constants"
          />
          <Row
            field="TWAP window covered"
            value={poolState ? `${poolState.twapWindow}s${poolState.fresh ? '' : ' · STALE'}` : '—'}
            source="LandfallHook.poolState()"
          />
          <Row
            field="fairSqrtPriceX96 (TWAP₆₀)"
            value={decision ? truncHash(decision.fairSqrtPriceX96.toString(), 14, 0) : '—'}
            source="PathSelected log"
          />
          <Row
            field="spotSqrtPriceX96"
            value={decision ? truncHash(decision.spotSqrtPriceX96.toString(), 14, 0) : '—'}
            source="PathSelected log"
          />
          <Row
            field="deviation vs fair price"
            value={decision ? bps(decision.deviationBps) : '—'}
            source="PathSelected log"
            tone={decision && decision.deviationBps < 0 ? 'var(--signal-buoy)' : undefined}
          />
          <Row field="path taken" value={pathLabel} source="PathSelected log" emphasis tone={pathTone} />
          <Row
            field="decline reason"
            value={decision ? (DECLINE_LABEL[decision.reason] ?? String(decision.reason)) : '—'}
            source="PathSelected log"
          />
        </tbody>
      </table>

      <p className="mt-4 text-caption text-chart-depth max-w-prose">
        θ is measured against <span className="tnum">fairSqrtPriceX96</span>, a 60-second TWAP read at
        the landing block — never against the lock. Deviation from the lock is legitimate market
        movement during flight; deviation from a recent TWAP at the moment of landing is the signature
        of a frontrun.
      </p>
    </div>
  )
}
