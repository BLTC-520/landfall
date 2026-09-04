import { useMemo } from 'react'
import { clamp } from '../lib/format'
import type { PathTaken } from '../state/demo'

/**
 * Frontend PRD 3.4 - the signature element, hand-built SVG.
 *
 * Every structural device maps to a real protocol parameter:
 *   corridor  -> +/- bandBps, the reserve's maximum exposure per arrival (PRD 5.3)
 *   theta gate-> the interception threshold, drawn against fairSqrtPrice, NOT the lock (PRD 4.3)
 *   solid rule-> the lock
 *   dashed rule-> the 60 s TWAP fair price
 *   live marker-> the pool's current price
 *
 * The gap between the solid and dashed rules IS the drift-masked-sandwich argument made visible:
 * when they diverge during a long flight, deviation measured from the lock stops being a usable
 * manipulation signal. That is the one thing on screen a v4 engineer recognises as non-obvious.
 */

export interface PlateProps {
  /** Live pool price, in bps relative to the lock. Signed, arrival-oriented. */
  spotBps: number
  /** Fair price (TWAP60) in bps relative to the lock. Null until a TWAP is sourced. */
  fairBps: number | null
  bandBps: number
  thetaBps: number
  path: PathTaken
  /** false until an arrival has been registered - nothing is drawn from guesses. */
  armed: boolean
  reasonLabel?: string
}

const W = 1000
const H = 210
const AXIS_Y = 128
const PAD = 56

export function ApproachPlate({ spotBps, fairBps, bandBps, thetaBps, path, armed, reasonLabel }: PlateProps) {
  // Horizontal scale: the corridor occupies the middle 44% of the plate, so a theta breach
  // travels visibly outside it without ever leaving the frame.
  const span = Math.max(bandBps * 2.6, 60)
  const x = useMemo(
    () => (b: number) => PAD + ((clamp(b, -span, span) + span) / (2 * span)) * (W - 2 * PAD),
    [span],
  )

  const xLock = x(0)
  const xFair = fairBps === null ? null : x(fairBps)
  const xSpot = x(spotBps)
  const xBandLo = x(-bandBps)
  const xBandHi = x(bandBps)
  // The gate sits at theta ADVERSE of the fair price. For a zeroForOne arrival that is to the
  // left; the caller has already oriented spotBps/fairBps so that "adverse" means "smaller".
  const xGate = fairBps === null ? null : x(fairBps - thetaBps)
  const breached = armed && fairBps !== null && spotBps < fairBps - thetaBps

  const gate =
    path === 'intercept'
      ? { label: 'INTERCEPT', fill: 'var(--signal-clear)', ink: 'var(--chart-shoal)' }
      : path === 'decline'
        ? { label: 'DECLINE', fill: 'transparent', ink: 'var(--chart-depth)' }
        : path === 'passthrough'
          ? { label: 'PASS-THROUGH', fill: 'var(--chart-water)', ink: 'var(--chart-ink)' }
          : { label: 'AWAITING ARRIVAL', fill: 'transparent', ink: 'var(--chart-depth)' }

  const markerColour = breached ? 'var(--signal-buoy)' : 'var(--chart-ink)'

  return (
    <figure className="w-full m-0" aria-label="Approach plate">
      <svg
        viewBox={`0 0 ${W} ${H}`}
        className="w-full h-auto select-none"
        role="img"
        aria-label={`Approach plate. Pool price ${spotBps.toFixed(0)} basis points from the locked price. Gate state ${gate.label}.`}
      >
        {/* chart-paper grain: faint contour ticks, the way a real plate carries depth soundings */}
        <g opacity="0.35">
          {Array.from({ length: 41 }, (_, i) => {
            const b = -span + (i * (2 * span)) / 40
            const px = x(b)
            const major = i % 5 === 0
            return (
              <line
                key={i}
                x1={px}
                x2={px}
                y1={AXIS_Y - (major ? 10 : 5)}
                y2={AXIS_Y + (major ? 10 : 5)}
                stroke="var(--chart-depth)"
                strokeWidth={major ? 1 : 0.5}
              />
            )
          })}
        </g>

        {/* the safe corridor */}
        <rect
          x={xBandLo}
          y={AXIS_Y - 46}
          width={xBandHi - xBandLo}
          height={92}
          fill="var(--chart-water)"
          opacity="0.85"
        />
        <line x1={xBandLo} x2={xBandLo} y1={AXIS_Y - 46} y2={AXIS_Y + 46} stroke="var(--chart-depth)" strokeWidth="1.5" />
        <line x1={xBandHi} x2={xBandHi} y1={AXIS_Y - 46} y2={AXIS_Y + 46} stroke="var(--chart-depth)" strokeWidth="1.5" />
        <text
          x={(xBandLo + xBandHi) / 2}
          y={AXIS_Y + 30}
          textAnchor="middle"
          className="eyebrow"
          fontSize="12"
          fill="var(--chart-depth)"
        >
          safe corridor · ±{bandBps} bps
        </text>

        {/* the axis */}
        <line x1={PAD} x2={W - PAD} y1={AXIS_Y} y2={AXIS_Y} stroke="var(--chart-ink)" strokeWidth="1.5" />

        {/* the lock: a solid rule */}
        <line x1={xLock} x2={xLock} y1={AXIS_Y - 62} y2={AXIS_Y + 62} stroke="var(--signal-clear)" strokeWidth="2.5" />
        <text x={xLock} y={AXIS_Y - 70} textAnchor="middle" fontSize="12" className="tnum" fill="var(--signal-clear)">
          LOCKED
        </text>

        {/* the fair price: a dashed rule. Their divergence is the drift argument. */}
        {armed && xFair !== null && (
          <>
            <line
              x1={xFair}
              x2={xFair}
              y1={AXIS_Y - 56}
              y2={AXIS_Y + 56}
              stroke="var(--chart-depth)"
              strokeWidth="2"
              strokeDasharray="7 5"
            />
            <text x={xFair} y={AXIS_Y + 78} textAnchor="middle" fontSize="11" className="tnum" fill="var(--chart-depth)">
              FAIR · TWAP&#8320;
            </text>
          </>
        )}

        {/* the theta gate: dashed vertical at the interception threshold, drawn off FAIR */}
        {armed && xGate !== null && (
          <>
            <line
              x1={xGate}
              x2={xGate}
              y1={AXIS_Y - 88}
              y2={AXIS_Y + 88}
              stroke={breached ? 'var(--signal-buoy)' : 'var(--chart-ink)'}
              strokeWidth="1.5"
              strokeDasharray="3 6"
            />
            <text
              x={xGate}
              y={AXIS_Y - 94}
              textAnchor="middle"
              fontSize="11"
              className="tnum"
              fill={breached ? 'var(--signal-buoy)' : 'var(--chart-ink)'}
            >
              θ {thetaBps} bps
            </text>
          </>
        )}

        {/* the live marker */}
        {armed && (
          <g className="marker-slide" style={{ transform: `translateX(${xSpot - W / 2}px)` }}>
            <polygon
              points={`${W / 2},${AXIS_Y - 14} ${W / 2 - 11},${AXIS_Y - 34} ${W / 2 + 11},${AXIS_Y - 34}`}
              fill={markerColour}
            />
            <line
              x1={W / 2}
              x2={W / 2}
              y1={AXIS_Y - 34}
              y2={AXIS_Y + 44}
              stroke={markerColour}
              strokeWidth="2.5"
            />
            <text
              x={W / 2}
              y={AXIS_Y + 60}
              textAnchor="middle"
              fontSize="13"
              className="tnum"
              fill={markerColour}
            >
              {spotBps > 0 ? '+' : spotBps < 0 ? '−' : ''}
              {Math.abs(spotBps).toFixed(0)} bps
            </text>
          </g>
        )}

        {/* scale captions */}
        <text x={PAD} y={AXIS_Y + 96} fontSize="11" className="tnum" fill="var(--chart-depth)">
          −{span.toFixed(0)}
        </text>
        <text x={W - PAD} y={AXIS_Y + 96} textAnchor="end" fontSize="11" className="tnum" fill="var(--chart-depth)">
          +{span.toFixed(0)}
        </text>
      </svg>

      <figcaption className="mt-3 flex flex-wrap items-center gap-3">
        <span
          className="gate-flip inline-flex items-center px-4 py-2 tnum text-sm font-bold tracking-wider border-2"
          style={{
            background: gate.fill,
            color: gate.ink,
            borderColor: path === 'decline' || !armed ? 'var(--chart-depth)' : gate.fill,
          }}
          aria-live="polite"
        >
          {gate.label}
        </span>
        {reasonLabel && reasonLabel !== '—' && (
          <span className="text-caption text-chart-depth">reason · {reasonLabel}</span>
        )}
        <span className="text-caption text-chart-depth ml-auto">
          θ measured against the 60&nbsp;s TWAP, not the lock — PRD §4.3
        </span>
      </figcaption>
    </figure>
  )
}
