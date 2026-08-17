import type { Deployment } from '../lib/chain'
import { explorerAddress, explorerTx } from '../lib/chain'
import { truncHash, units } from '../lib/format'
import type { SolvencyView, StepReceipt } from '../state/demo'

/**
 * Frontend PRD 4, Section 4 - solvency and receipts.
 *
 * This section exists to be clicked. No styling flourish: a bar for the PRD 5.5 invariant and a
 * plain table of every contract on every chain with its verified-source link.
 */

interface Props {
  solvency: SolvencyView | null
  deployments: Deployment[]
  steps: StepReceipt[]
  chainId: number
}

function SolvencyBar({
  label,
  committed,
  held,
  decimals,
  symbol,
}: {
  label: string
  committed: bigint
  held: bigint
  decimals: number
  symbol: string
}) {
  const pct = held > 0n ? Number((committed * 1000n) / held) / 10 : 0
  const breached = committed > held
  return (
    <div className="mb-4">
      <div className="flex items-baseline justify-between mb-1">
        <span className="text-caption text-chart-depth">{label}</span>
        <span className="tnum text-caption">
          {units(committed, decimals, 2)} / {units(held, decimals, 2)} {symbol}
        </span>
      </div>
      <div
        className="h-5 w-full border"
        style={{ borderColor: 'var(--chart-depth)', background: 'color-mix(in srgb, var(--chart-water) 55%, transparent)' }}
        role="meter"
        aria-valuenow={pct}
        aria-valuemin={0}
        aria-valuemax={100}
        aria-label={`${label} active exposure against capacity`}
      >
        <div
          className="h-full"
          style={{
            width: `${Math.min(100, pct)}%`,
            background: breached ? 'var(--signal-buoy)' : 'var(--chart-depth)',
          }}
        />
      </div>
      <div className="mt-1 text-caption text-chart-depth/80 tnum">
        {breached ? 'INVARIANT BREACHED' : `${pct.toFixed(1)}% of capacity committed`}
      </div>
    </div>
  )
}

export function ReserveReceipts({ solvency, deployments, steps, chainId }: Props) {
  const primary = deployments[0]
  const d0 = primary?.token0Decimals ?? 6
  const d1 = primary?.token1Decimals ?? 18
  const s0 = primary?.token0Symbol ?? 'token0'
  const s1 = primary?.token1Symbol ?? 'token1'

  return (
    <div className="grid gap-8 lg:grid-cols-[1fr_1.35fr]">
      <div>
        <h3 className="font-display text-h3 mb-1">Solvency</h3>
        <p className="text-caption text-chart-depth mb-4">
          Σ over active arrivals of (locked output × bandBps ⁄ 10 000) ≤ reserve inventory. Enforced at
          registration, asserted at every step of the invariant suite.
        </p>
        {solvency ? (
          <>
            <SolvencyBar
              label={`active exposure · ${s0}`}
              committed={solvency.committed0}
              held={solvency.held0}
              decimals={d0}
              symbol={s0}
            />
            <SolvencyBar
              label={`active exposure · ${s1}`}
              committed={solvency.committed1}
              held={solvency.held1}
              decimals={d1}
              symbol={s1}
            />
          </>
        ) : (
          <p className="tnum text-caption text-chart-depth/70">awaiting chain</p>
        )}
      </div>

      <div>
        <h3 className="font-display text-h3 mb-3">Receipts</h3>
        <table className="w-full border-collapse mb-6">
          <tbody>
            {steps.map((s) => {
              const href = s.hash ? explorerTx(chainId, s.hash) : null
              return (
                <tr key={s.id} className="border-b border-chart-depth/15">
                  <td className="py-1.5 pr-4 text-caption text-chart-depth whitespace-nowrap">{s.label}</td>
                  <td className="py-1.5 tnum text-caption text-right">
                    {s.hash ? (
                      href ? (
                        <a className="underline decoration-chart-depth/40 underline-offset-2" href={href} target="_blank" rel="noreferrer">
                          {truncHash(s.hash)}
                        </a>
                      ) : (
                        truncHash(s.hash)
                      )
                    ) : (
                      <span className="text-chart-depth/70">{s.note ?? 'awaiting chain'}</span>
                    )}
                  </td>
                </tr>
              )
            })}
          </tbody>
        </table>

        <h4 className="text-eyebrow uppercase tracking-widest text-chart-depth mb-2">Contracts</h4>
        <table className="w-full border-collapse">
          <tbody>
            {deployments.length === 0 && (
              <tr>
                <td className="py-2 tnum text-caption text-chart-depth/70">awaiting chain</td>
              </tr>
            )}
            {deployments.flatMap((d) =>
              (
                [
                  ['LandfallHook', d.hook],
                  ['LandfallReserve', d.reserve],
                  ['LandfallHandler', d.handler],
                  ['PoolManager', d.poolManager],
                  ['SpokePool', d.spokePool],
                ] as const
              ).map(([name, addr]) => {
                const href = explorerAddress(d.chainId, addr)
                return (
                  <tr key={`${d.chainId}-${name}`} className="border-b border-chart-depth/15">
                    <td className="py-1.5 pr-3 text-caption whitespace-nowrap">{name}</td>
                    <td className="py-1.5 pr-3 text-caption text-chart-depth whitespace-nowrap">
                      chain {d.chainId}
                    </td>
                    <td className="py-1.5 tnum text-caption text-right">
                      {href ? (
                        <a className="underline decoration-chart-depth/40 underline-offset-2" href={href} target="_blank" rel="noreferrer">
                          {truncHash(addr, 10, 6)}
                        </a>
                      ) : (
                        truncHash(addr, 10, 6)
                      )}
                    </td>
                  </tr>
                )
              }),
            )}
          </tbody>
        </table>
      </div>
    </div>
  )
}
