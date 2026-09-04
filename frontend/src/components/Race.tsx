import type { Hash } from 'viem'
import type { Deployment } from '../lib/chain'
import { signedUnits, truncHash, units } from '../lib/format'
import type { LaneState, StepReceipt } from '../state/demo'
import { HashLink } from './HashLink'

/**
 * Frontend PRD 4, Section 1 - the hero. Two panels, identical inputs, both with SandwichBot armed.
 *
 * The two rows that matter are set at display scale; everything else is caption-sized. The sign
 * flip on attacker P&L is the single most important pixel on the page, so it is the only place
 * outside the plate where --signal-buoy and --signal-clear appear together.
 *
 * Layout: side by side at >= 1024 px, stacked below, protected lane always second (DECISIONS D-006).
 */

interface Props {
  unprotected: LaneState
  landfall: LaneState
  deployment: Deployment | null
  interceptedNoExit: boolean
  onOpenReceipt: (hash: Hash) => void
}

function TxRow({
  label,
  step,
  onOpen,
}: {
  label: string
  step: StepReceipt | null
  onOpen: (hash: Hash) => void
}) {
  return (
    <div className="flex items-baseline justify-between gap-4 py-1.5">
      <span className="text-caption text-chart-depth shrink-0">{label}</span>
      {step?.hash ? (
        <HashLink hash={step.hash} onOpen={onOpen} />
      ) : (
        <span className="tnum text-caption text-chart-depth/70">{step?.note ?? '—'}</span>
      )}
    </div>
  )
}

function Lane({
  lane,
  accent,
  deployment,
  noExitNote,
  onOpen,
}: {
  lane: LaneState
  accent: 'buoy' | 'clear'
  deployment: Deployment | null
  noExitNote?: string
  onOpen: (hash: Hash) => void
}) {
  const pnl = lane.attackerPnl
  const pnlPositive = pnl !== undefined && pnl > 0n
  const pnlColour =
    pnl === undefined ? 'var(--chart-depth)' : pnlPositive ? 'var(--signal-buoy)' : 'var(--signal-clear)'
  const d1 = deployment?.token1Decimals ?? 18
  const d0 = deployment?.token0Decimals ?? 6
  const s1 = deployment?.token1Symbol ?? 'token1'
  const s0 = deployment?.token0Symbol ?? 'token0'

  return (
    <section
      className="flex-1 min-w-0 bg-chart-shoal border border-chart-depth/30 p-5"
      style={{ borderTopWidth: 3, borderTopColor: accent === 'buoy' ? 'var(--signal-buoy)' : 'var(--signal-clear)' }}
    >
      <h3 className="font-display text-h3 mb-1">{lane.label}</h3>
      <p className="text-caption text-chart-depth mb-4">
        {lane.poolId ? <span className="tnum">{truncHash(lane.poolId, 12, 6)}</span> : '—'}
      </p>

      <div className="rule pt-3">
        <TxRow label="attacker frontrun" step={lane.frontrun} onOpen={onOpen} />
        <TxRow label="swap execution" step={lane.execution} onOpen={onOpen} />
        <TxRow
          label="attacker backrun"
          step={lane.backrun ?? (noExitNote ? { id: 'x', label: 'x', hash: null, note: noExitNote } : null)}
          onOpen={onOpen}
        />
      </div>

      <div className="rule mt-4 pt-4">
        <div className="text-eyebrow uppercase text-chart-depth tracking-widest mb-1">User received</div>
        <div className="tnum text-display leading-none">
          {units(lane.userOut, d1, 4)} <span className="text-h3 text-chart-depth">{s1}</span>
        </div>
      </div>

      <div className="mt-5">
        <div className="text-eyebrow uppercase text-chart-depth tracking-widest mb-1">Attacker P&amp;L</div>
        <div className="tnum text-display leading-none" style={{ color: pnlColour }}>
          {signedUnits(pnl, d0, 2)} <span className="text-h3">{s0}</span>
        </div>
      </div>

      <div className="mt-4 rule pt-3 flex items-baseline justify-between">
        <span className="text-caption text-chart-depth">LP earned</span>
        <span className="tnum text-caption">
          {lane.lpEarned === undefined ? '—' : `${units(lane.lpEarned, d0, 2)} ${s0}`}
        </span>
      </div>
    </section>
  )
}

export function Race({ unprotected, landfall, deployment, interceptedNoExit, onOpenReceipt }: Props) {
  return (
    <div className="flex flex-col lg:flex-row gap-5">
      <Lane lane={unprotected} accent="buoy" deployment={deployment} onOpen={onOpenReceipt} />
      <Lane
        lane={landfall}
        accent="clear"
        deployment={deployment}
        noExitNote={interceptedNoExit ? 'no exit — pool untouched' : undefined}
        onOpen={onOpenReceipt}
      />
    </div>
  )
}
