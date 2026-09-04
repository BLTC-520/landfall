import type { Hash } from 'viem'
import type { Deployment } from '../lib/chain'
import { explorerAddress } from '../lib/chain'
import { chainLabel } from '../lib/liveDeployments'
import { truncHash, units } from '../lib/format'
import type { SolvencyView, StepReceipt } from '../state/demo'
import { HashLink } from './HashLink'

/**
 * Frontend PRD 4, Section 4 - solvency and receipts.
 *
 * This section exists to be clicked. No styling flourish: a bar for the PRD 5.5 invariant and a
 * plain table of every contract on every chain with its verified-source link.
 */

interface Props {
  solvency: SolvencyView | null
  deployments: Deployment[]
  liveDeployments?: Deployment[]
  steps: StepReceipt[]
  onOpenReceipt: (hash: Hash) => void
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

function ContractRows({
  deployments,
  names,
}: {
  deployments: Deployment[]
  names: readonly (keyof Pick<
    Deployment,
    'hook' | 'reserve' | 'handler' | 'poolManager' | 'spokePool'
  >)[]
}) {
  const label: Record<(typeof names)[number], string> = {
    hook: 'LandfallHook',
    reserve: 'LandfallReserve',
    handler: 'LandfallHandler',
    poolManager: 'PoolManager',
    spokePool: 'SpokePool',
  }
  return (
    <>
      {deployments.flatMap((d) =>
        names.map((key) => {
          const addr = d[key]
          const href = explorerAddress(d.chainId, addr)
          return (
            <tr key={`${d.chainId}-${key}`} className="border-b border-chart-depth/15">
              <td className="py-1.5 pr-3 text-caption whitespace-nowrap">{label[key]}</td>
              <td className="py-1.5 pr-3 text-caption text-chart-depth whitespace-nowrap">
                {chainLabel(d.chainId)}
              </td>
              <td className="py-1.5 tnum text-caption text-right">
                {href ? (
                  <a
                    className="underline decoration-chart-depth/40 underline-offset-2"
                    href={href}
                    target="_blank"
                    rel="noreferrer"
                  >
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
    </>
  )
}

export function ReserveReceipts({
  solvency,
  deployments,
  liveDeployments = [],
  steps,
  onOpenReceipt,
}: Props) {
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
          <p className="tnum text-caption text-chart-depth/70">—</p>
        )}
      </div>

      <div>
        <h3 className="font-display text-h3 mb-3">Receipts</h3>
        <table className="w-full border-collapse mb-6">
          <tbody>
            {steps.map((s) => (
              <tr key={s.id} className="border-b border-chart-depth/15">
                <td className="py-1.5 pr-4 text-caption text-chart-depth whitespace-nowrap">{s.label}</td>
                <td className="py-1.5 tnum text-caption text-right">
                  {s.hash ? (
                    <HashLink hash={s.hash} onOpen={onOpenReceipt} />
                  ) : (
                    <span className="text-chart-depth/70">{s.note ?? '—'}</span>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>

        <h4 className="text-eyebrow uppercase tracking-widest text-chart-depth mb-2">
          This run · Anvil
        </h4>
        <table className="w-full border-collapse">
          <tbody>
            {deployments.length === 0 && (
              <tr>
                <td className="py-2 tnum text-caption text-chart-depth/70">—</td>
              </tr>
            )}
            <ContractRows
              deployments={deployments}
              names={['hook', 'reserve', 'handler', 'poolManager', 'spokePool']}
            />
          </tbody>
        </table>

        {liveDeployments.length > 0 && (
          <>
            <h4 className="text-eyebrow uppercase tracking-widest text-chart-depth mt-6 mb-1">
              Live testnets
            </h4>
            <p className="text-caption text-chart-depth mb-2">
              Same contracts, installed against each chain&apos;s canonical Uniswap v4 PoolManager.
            </p>
            <table className="w-full border-collapse">
              <tbody>
                <ContractRows
                  deployments={liveDeployments}
                  names={['hook', 'reserve', 'handler']}
                />
              </tbody>
            </table>
          </>
        )}
      </div>
    </div>
  )
}
