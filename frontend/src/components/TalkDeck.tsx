/**
 * Five viewport slides for the 2-minute spoken intro. Chart-paper, same tokens as the
 * instrument. After slide 5 the rest of the page is the product.
 */

export const TALK_SLIDE_IDS = ['talk-1', 'talk-2', 'talk-3', 'talk-4', 'talk-5'] as const

const PATHS = [
  { code: 'A', name: 'Pass-through', line: 'Pool is clean. Swap runs. Drift is trued up against the lock.' },
  { code: 'B', name: 'Intercept', line: 'Pool was pushed. The hook consumes the swap. Reserve fills at the lock.' },
  { code: 'C', name: 'Decline', line: 'Cannot cover, or the lock is stale. Ordinary v4 swap — and the event says why.' },
] as const

const REFUSALS = [
  { no: 'Encrypt it', because: 'The relayer has to read the message to get repaid.' },
  { no: 'Delay it', because: 'The user is already waiting. Across is speed.' },
  { no: 'Hide the pool', because: 'The destination is named in the deposit, in public.' },
] as const

interface Props {
  onSkip: () => void
}

export function TalkDeck({ onSkip }: Props) {
  return (
    <div id="talk" className="talk-deck" aria-label="Talk slides">
      <section className="talk-slide" id="talk-1" data-n="01" aria-label="Slide 1 of 5: Landfall">
        <div className="talk-slide-body">
          <p className="talk-kicker">UHI10 · Fair Flow Frontier · Across</p>
          <h1 className="talk-title">Landfall</h1>
          <p className="talk-lede mt-[clamp(0.8rem,2vh,1.6rem)]">
            Guaranteed arrival pricing for announced cross-chain swaps.
          </p>
        </div>
        <Chrome n={1} onSkip={onSkip} hint="scroll" />
      </section>

      <section className="talk-slide" id="talk-2" data-n="02" aria-label="Slide 2 of 5: Across announces the swap">
        <div className="talk-slide-body">
          <p className="talk-kicker">the observation</p>
          <p className="talk-mark">Across</p>
          <h2 className="talk-h">
            A bridge arrival is the only large swap in DeFi that announces itself in advance.
          </h2>
          <p className="talk-public mt-[clamp(1.2rem,3vh,2.4rem)]">PUBLIC FROM t=0</p>
          <p className="talk-note mt-[clamp(0.6rem,1.5vh,1.1rem)]">
            The Across deposit commits pool, direction, size on origin. The relayer must replay that
            message verbatim to get repaid — sixty to a hundred and eighty seconds before the fill.
          </p>
        </div>
        <Chrome n={2} onSkip={onSkip} />
      </section>

      <section className="talk-slide" id="talk-3" data-n="03" aria-label="Slide 3 of 5: Why hiding fails">
        <div className="talk-slide-body">
          <p className="talk-kicker">what you cannot do</p>
          <ul className="talk-list">
            {REFUSALS.map((row) => (
              <li key={row.no} className="talk-list-row">
                <span className="talk-list-no">{row.no}</span>
                <span className="talk-list-because">{row.because}</span>
              </li>
            ))}
          </ul>
          <p className="talk-punch">So Landfall stops hiding the trade. It prices it.</p>
        </div>
        <Chrome n={3} onSkip={onSkip} />
      </section>

      <section className="talk-slide" id="talk-4" data-n="04" aria-label="Slide 4 of 5: Three paths">
        <div className="talk-slide-body">
          <p className="talk-kicker">one lock, three paths</p>
          <h2 className="talk-h talk-h-tight">During flight the arrival locks a price.</h2>
          <ol className="talk-paths">
            {PATHS.map((p) => (
              <li key={p.code} className="talk-path">
                <span className="talk-path-code tnum">{p.code}</span>
                <div>
                  <div className="talk-path-name">{p.name}</div>
                  <p className="talk-path-line">{p.line}</p>
                </div>
              </li>
            ))}
          </ol>
          <p className="talk-punch">The attack is not deterred. It is made&nbsp;loss-making.</p>
        </div>
        <Chrome n={4} onSkip={onSkip} />
      </section>

      <section className="talk-slide" id="talk-5" data-n="05" aria-label="Slide 5 of 5: Same attacker, same block">
        <div className="talk-slide-body">
          <p className="talk-kicker">same attacker · same block · two pools</p>
          <div className="talk-lanes">
            <article className="talk-lane" data-lane="buoy">
              <h3 className="talk-lane-title">Unprotected</h3>
              <p className="talk-lane-user">
                <span className="talk-lane-label">User received</span>
                <span className="tnum talk-lane-num">2.87 WETH</span>
              </p>
              <p className="talk-lane-pnl" data-sign="plus">
                <span className="talk-lane-label">Attacker P&amp;L</span>
                <span className="tnum talk-lane-num">+329 USDC</span>
              </p>
            </article>
            <article className="talk-lane" data-lane="clear">
              <h3 className="talk-lane-title">Landfall</h3>
              <p className="talk-lane-user">
                <span className="talk-lane-label">User received</span>
                <span className="tnum talk-lane-num">2.99 WETH</span>
              </p>
              <p className="talk-lane-pnl" data-sign="minus">
                <span className="talk-lane-label">Attacker P&amp;L</span>
                <span className="tnum talk-lane-num">−59 USDC</span>
              </p>
            </article>
          </div>
          <p className="talk-note mt-[clamp(1rem,2.5vh,1.8rem)]">
            Scroll for the recorded run. Then press space.
          </p>
        </div>
        <Chrome n={5} onSkip={onSkip} hint="the race" />
      </section>
    </div>
  )
}

function Chrome({ n, onSkip, hint }: { n: number; onSkip: () => void; hint?: string }) {
  return (
    <div className="talk-chrome">
      <span className="tnum talk-chrome-index">
        {String(n).padStart(2, '0')} / 05
        {hint ? <span className="talk-chrome-hint"> · {hint}</span> : null}
      </span>
      <button type="button" className="talk-skip" onClick={onSkip}>
        Skip to the race
      </button>
    </div>
  )
}
