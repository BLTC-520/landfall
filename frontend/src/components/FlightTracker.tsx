import type { Deployment } from '../lib/chain'
import { explorerTx } from '../lib/chain'
import { truncHash, units } from '../lib/format'
import type { FlightView } from '../state/demo'

/**
 * Frontend PRD 4, Section 2 - makes the announcement viscerally obvious.
 *
 * The decoded message panel is the argument for the whole project: this is what the attacker
 * sees, and you cannot take it away from them, because the relayer must reproduce it verbatim
 * in the fill to be repaid. Rendered in --signal-buoy on chart paper.
 */

interface Props {
  flight: FlightView
  deployment: Deployment | null
}

function Node({
  t,
  label,
  hash,
  chainId,
  align = 'left',
}: {
  t: string
  label: string
  hash: string | null
  chainId: number
  align?: 'left' | 'right'
}) {
  const href = hash ? explorerTx(chainId, hash as `0x${string}`) : null
  return (
    <div className={`flex flex-col gap-0.5 ${align === 'right' ? 'items-end text-right' : 'items-start'}`}>
      <div className="flex items-center gap-2">
        <span
          className="inline-block w-2.5 h-2.5 rounded-full"
          style={{ background: hash ? 'var(--chart-ink)' : 'transparent', border: '1.5px solid var(--chart-ink)' }}
        />
        <span className="text-caption font-medium">{label}</span>
      </div>
      <span className="tnum text-caption text-chart-depth pl-[18px]">{t}</span>
      <span className="tnum text-caption pl-[18px]">
        {hash ? (
          href ? (
            <a className="underline decoration-chart-depth/40 underline-offset-2" href={href} target="_blank" rel="noreferrer">
              {truncHash(hash, 8, 4)}
            </a>
          ) : (
            truncHash(hash, 8, 4)
          )
        ) : (
          <span className="text-chart-depth/70">awaiting chain</span>
        )}
      </span>
    </div>
  )
}

export function FlightTracker({ flight, deployment }: Props) {
  const chainId = deployment?.chainId ?? 0
  const t0 = flight.depositAt
  const rel = (t?: number) => (t === undefined || t0 === undefined ? '—' : `t = +${t - t0}s`)
  const d0 = deployment?.token0Decimals ?? 6
  const s0 = deployment?.token0Symbol ?? 'token0'
  const s1 = deployment?.token1Symbol ?? 'token1'

  return (
    <div className="grid gap-6 lg:grid-cols-[1.15fr_1fr]">
      <div>
        <div className="flex items-baseline justify-between mb-4">
          <div>
            <div className="eyebrow text-eyebrow">origin</div>
            <div className="font-display text-h3">Sepolia</div>
          </div>
          <div className="text-right">
            <div className="eyebrow text-eyebrow">destination</div>
            <div className="font-display text-h3">Base Sepolia</div>
          </div>
        </div>

        <div className="relative rule pt-6">
          <div
            className="absolute left-0 right-0 top-0 h-px"
            style={{
              background:
                'repeating-linear-gradient(to right, var(--chart-depth) 0 8px, transparent 8px 16px)',
            }}
          />
          <div className="flex justify-between gap-4">
            <Node t={rel(flight.depositAt)} label="V3FundsDeposited" hash={flight.originTx} chainId={chainId} />
            <Node t={rel(flight.registerAt)} label="register()" hash={flight.registerTx} chainId={chainId} />
            <Node t={rel(flight.fillAt)} label="fillRelay" hash={flight.fillTx} chainId={chainId} align="right" />
          </div>
        </div>

        <p className="mt-6 text-caption text-chart-depth max-w-prose">
          The protection window <em>is</em> the flight time. Registration happens while the funds are in
          transit, so Landfall adds zero latency to a bridge-and-swap the user was already waiting for.
        </p>
      </div>

      {/* the decoded message - the whole argument */}
      <div
        className="border p-5"
        style={{ borderColor: 'var(--signal-buoy)', background: 'color-mix(in srgb, var(--signal-buoy) 4%, transparent)' }}
      >
        <div className="flex items-baseline justify-between mb-3">
          <span className="text-eyebrow uppercase tracking-widest" style={{ color: 'var(--signal-buoy)' }}>
            decoded across message
          </span>
          <span className="tnum text-caption font-bold" style={{ color: 'var(--signal-buoy)' }}>
            PUBLIC FROM t=0
          </span>
        </div>
        <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1.5 tnum text-caption" style={{ color: 'var(--signal-buoy)' }}>
          <dt className="opacity-80">target pool</dt>
          <dd className="text-right">{flight.targetPool ? truncHash(flight.targetPool, 12, 8) : '—'}</dd>
          <dt className="opacity-80">direction</dt>
          <dd className="text-right">{flight.direction ?? `${s0} → ${s1}`}</dd>
          <dt className="opacity-80">size</dt>
          <dd className="text-right">{flight.size !== undefined ? `${units(flight.size, d0, 2)} ${s0}` : '—'}</dd>
          <dt className="opacity-80">fill window</dt>
          <dd className="text-right">
            {flight.fillWindow ? `t+${flight.fillWindow[0]}s … t+${flight.fillWindow[1]}s` : '—'}
          </dd>
        </dl>
        <p className="mt-4 text-caption leading-relaxed" style={{ color: 'var(--signal-buoy)' }}>
          The relayer must reproduce this message byte-for-byte in the fill in order to be repaid, so it
          is committed on the origin chain before the destination transaction exists. No private mempool
          on the destination chain can hide it.
        </p>
      </div>
    </div>
  )
}
