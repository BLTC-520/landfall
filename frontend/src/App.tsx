import { useCallback, useEffect, useRef, useState } from 'react'
import { ApproachPlate } from './components/ApproachPlate'
import { FlightTracker } from './components/FlightTracker'
import { MechanismInspector } from './components/MechanismInspector'
import { Race } from './components/Race'
import { ReserveReceipts } from './components/ReserveReceipts'
import { useRun } from './hooks/useRun'
import { DECLINE_LABEL } from './lib/chain'
import { deviationBps } from './lib/format'
import type { StepReceipt } from './state/demo'

const SECTIONS = [
  { id: 'race', n: 1, title: 'The Race', eyebrow: 'same attacker, same block, both pools' },
  { id: 'flight', n: 2, title: 'Flight Tracker', eyebrow: 'the announcement you cannot remove' },
  { id: 'inspector', n: 3, title: 'Mechanism Inspector', eyebrow: 'check the maths' },
  { id: 'receipts', n: 4, title: 'Reserve & Receipts', eyebrow: 'every number has a hash' },
] as const

export default function App() {
  const { state, load, fire, pullStatus, attachStatus } = useRun()
  const [showHelp, setShowHelp] = useState(false)
  const refs = useRef<Record<string, HTMLElement | null>>({})

  const loadReplay = useCallback(
    () => void load('/replay/archived-run.json', true, 'archived run'),
    [load],
  )

  useEffect(() => {
    let cancelled = false
    void (async () => {
      const s = await pullStatus()
      if (cancelled) return
      if (s?.ready && s.deployment) {
        await attachStatus(s)
        return
      }
      await load('/run/live.json', false)
    })()
    return () => {
      cancelled = true
    }
  }, [attachStatus, load, pullStatus])

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement) return
      if (e.key >= '1' && e.key <= '4') {
        const s = SECTIONS[Number(e.key) - 1]
        refs.current[s.id]?.scrollIntoView({ behavior: 'smooth', block: 'start' })
      } else if (e.key === ' ') {
        e.preventDefault()
        void fire()
      } else if (e.key === 'r' || e.key === 'R') {
        loadReplay()
      } else if (e.key === '?' || (e.key === '/' && e.shiftKey)) {
        setShowHelp((v) => !v)
      } else if (e.key === 'Escape') {
        setShowHelp(false)
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [fire, loadReplay])

  const { arrival, decision, poolState, deployment, solvency } = state

  // The plate is oriented so "smaller" always means "adverse to this arrival": for a
  // oneForZero arrival the sign is flipped once, here, rather than in five places downstream.
  const orient = arrival && !arrival.zeroForOne ? -1 : 1
  const lockRef = decision?.lockedSqrtPriceX96 ?? arrival?.lockedSqrtPriceX96
  const spotBps =
    orient * deviationBps(decision?.spotSqrtPriceX96 ?? poolState?.spotSqrtPriceX96, lockRef)
  const fairBps = orient * deviationBps(decision?.fairSqrtPriceX96 ?? poolState?.twapSqrtPriceX96, lockRef)

  const steps: StepReceipt[] = [
    state.flight.originTx ? { id: 'deposit', label: 'origin deposit', hash: state.flight.originTx } : { id: 'deposit', label: 'origin deposit', hash: null },
    state.flight.registerTx ? { id: 'register', label: 'register()', hash: state.flight.registerTx } : { id: 'register', label: 'register()', hash: null },
    state.unprotected.frontrun ?? { id: 'fu', label: 'frontrun · unprotected', hash: null },
    state.unprotected.execution ?? { id: 'eu', label: 'swap · unprotected', hash: null },
    state.unprotected.backrun ?? { id: 'bu', label: 'backrun · unprotected', hash: null },
    state.landfall.frontrun ?? { id: 'fp', label: 'frontrun · Landfall', hash: null },
    state.landfall.execution ?? { id: 'ep', label: 'landing · Landfall', hash: null },
    state.landfall.backrun ?? { id: 'bp', label: 'backrun · Landfall', hash: null },
  ]

  return (
    <div className="min-h-screen bg-chart-shoal text-chart-ink">
      {state.replay?.active && (
        <div
          className="sticky top-0 z-40 w-full px-4 py-2 tnum text-caption font-bold tracking-wide text-center"
          style={{ background: 'var(--signal-buoy)', color: 'var(--chart-shoal)' }}
          role="status"
        >
          REPLAY — {state.replay.label} · re-read live from chain, not hardcoded
        </div>
      )}

      <header className="max-w-[1180px] mx-auto px-5 pt-10 pb-6">
        <div className="flex flex-wrap items-end justify-between gap-4">
          <div>
            <div className="eyebrow text-eyebrow">approach control</div>
            <h1 className="font-display text-hero leading-none">Landfall</h1>
            <p className="mt-3 max-w-[62ch] text-body text-chart-ink/90">
              A bridge arrival is the only large swap in DeFi that announces itself in advance. Landfall
              stops fighting the announcement and prices it: the arrival locks a price during flight, and
              if the pool has been pushed off that snapshot when the fill lands, the hook takes the trade
              away from the pool entirely.
            </p>
          </div>
          <div className="flex flex-col items-end gap-2">
            <span
              className="tnum text-caption px-2 py-1 border"
              style={{
                borderColor: state.chainStatus === 'connected' ? 'var(--signal-clear)' : 'var(--chart-depth)',
                color: state.chainStatus === 'connected' ? 'var(--signal-clear)' : 'var(--chart-depth)',
              }}
            >
              {state.busy
                ? state.ticker ?? 'firing'
                : state.chainStatus === 'connected'
                  ? `chain ${deployment?.chainId ?? '—'} · armed`
                  : state.chainStatus === 'unavailable'
                    ? 'awaiting chain'
                    : 'connecting…'}
            </span>
            <div className="flex gap-2">
              <button
                className="text-caption px-3 py-1.5 border border-chart-ink hover:bg-chart-water disabled:opacity-50"
                onClick={() => void fire()}
                disabled={state.busy}
              >
                {state.busy ? 'Firing…' : 'Run live'} <span className="tnum opacity-60">[space]</span>
              </button>
              <button
                className="text-caption px-3 py-1.5 border border-chart-depth text-chart-depth hover:bg-chart-water"
                onClick={loadReplay}
              >
                Replay <span className="tnum opacity-60">[r]</span>
              </button>
              <button
                className="text-caption px-3 py-1.5 border border-chart-depth text-chart-depth hover:bg-chart-water"
                onClick={() => setShowHelp(true)}
                aria-label="Keyboard shortcuts"
              >
                ?
              </button>
            </div>
          </div>
        </div>

        {state.error && (
          <p className="mt-5 text-caption text-chart-depth border-l-2 pl-3" style={{ borderColor: 'var(--chart-depth)' }}>
            {state.error}
          </p>
        )}
      </header>

      {/* the signature element owns the top of the page */}
      <div className="max-w-[1180px] mx-auto px-5 pb-10">
        <ApproachPlate
          spotBps={spotBps}
          fairBps={fairBps}
          bandBps={arrival?.bandBps ?? poolState?.bandBps ?? 50}
          thetaBps={arrival?.thetaBps ?? poolState?.thetaBps ?? 15}
          path={state.pathTaken}
          armed={!!arrival}
          reasonLabel={decision ? DECLINE_LABEL[decision.reason] : undefined}
        />
      </div>

      <main className="max-w-[1180px] mx-auto px-5 pb-24 flex flex-col gap-16">
        {SECTIONS.map((s) => (
          <section
            key={s.id}
            id={s.id}
            ref={(el) => {
              refs.current[s.id] = el
            }}
            className="scroll-mt-16"
          >
            <div className="flex items-baseline gap-3 mb-5">
              <span className="tnum text-caption text-chart-depth">{s.n}</span>
              <h2 className="font-display text-h1">{s.title}</h2>
              <span className="eyebrow text-eyebrow">{s.eyebrow}</span>
            </div>

            {s.id === 'race' && (
              <Race
                unprotected={state.unprotected}
                landfall={state.landfall}
                deployment={deployment}
                interceptedNoExit={state.pathTaken === 'intercept'}
              />
            )}
            {s.id === 'flight' && <FlightTracker flight={state.flight} deployment={deployment} />}
            {s.id === 'inspector' && (
              <MechanismInspector
                arrival={arrival}
                decision={decision}
                poolState={poolState}
                notionalDecimals={deployment?.token0Decimals ?? 6}
                notionalSymbol={deployment?.token0Symbol ?? 'token0'}
              />
            )}
            {s.id === 'receipts' && (
              <ReserveReceipts
                solvency={solvency}
                deployments={deployment ? [deployment] : []}
                steps={steps}
                chainId={deployment?.chainId ?? 0}
              />
            )}
          </section>
        ))}

        <footer className="rule pt-6 text-caption text-chart-depth">
          <p className="max-w-prose">
            Every figure on this page is decoded from a transaction log the chain still holds. Nothing is
            simulated. When the RPC is unreachable the panels read <span className="tnum">awaiting chain</span>{' '}
            rather than showing a plausible number.
          </p>
        </footer>
      </main>

      {showHelp && (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center p-6"
          style={{ background: 'color-mix(in srgb, var(--chart-ink) 55%, transparent)' }}
          onClick={() => setShowHelp(false)}
          role="dialog"
          aria-modal="true"
          aria-label="Keyboard shortcuts"
        >
          <div
            className="bg-chart-shoal border-2 border-chart-ink p-6 max-w-md w-full"
            onClick={(e) => e.stopPropagation()}
          >
            <h3 className="font-display text-h2 mb-4">Keyboard</h3>
            <dl className="grid grid-cols-[auto_1fr] gap-x-5 gap-y-2 text-caption">
              <dt className="tnum">1 – 4</dt>
              <dd>jump to section</dd>
              <dt className="tnum">space</dt>
              <dd>fire both lanes on the live chain</dd>
              <dt className="tnum">r</dt>
              <dd>load the archived replay (labelled at all times)</dd>
              <dt className="tnum">?</dt>
              <dd>this overlay</dd>
              <dt className="tnum">esc</dt>
              <dd>close</dd>
            </dl>
            <button
              className="mt-6 text-caption px-3 py-1.5 border border-chart-ink hover:bg-chart-water"
              onClick={() => setShowHelp(false)}
            >
              Close
            </button>
          </div>
        </div>
      )}
    </div>
  )
}
