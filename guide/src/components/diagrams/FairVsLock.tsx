import { useState } from 'react'

export function FairVsLock() {
  const [attack, setAttack] = useState(false)
  const lock = 0
  const fair = attack ? 8 : 4
  const spot = attack ? -26 : 3
  const theta = 15

  return (
    <figure className="border hairline">
      <div className="flex flex-wrap items-center justify-between gap-3 border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">為什麼要比公平價，不能只比鎖定價</figcaption>
        <button
          type="button"
          onClick={() => setAttack((v) => !v)}
          className={`px-3 py-1 text-[13px] ${attack ? 'bg-buoy text-paper' : 'border hairline'}`}
        >
          {attack ? '關掉搶跑' : '加上搶跑'}
        </button>
      </div>
      <svg viewBox="0 0 720 220" className="w-full" role="img" aria-label="鎖定價與公平價">
        <text x="48" y="28" fontSize="12" fill="#3e7a8c" fontFamily="IBM Plex Sans">
          對這筆單更差
        </text>
        <text x="600" y="28" fontSize="12" fill="#3e7a8c" fontFamily="IBM Plex Sans">
          對這筆單更好
        </text>
        <line x1="48" y1="110" x2="672" y2="110" stroke="#13323f" />

        <rect
          x={map(fair - theta)}
          y="78"
          width={map(fair + theta) - map(fair - theta)}
          height="64"
          fill="#2e7d5b"
          fillOpacity="0.12"
          stroke="#2e7d5b"
          strokeDasharray="4 3"
        />
        <text
          x={map(fair)}
          y="58"
          textAnchor="middle"
          fontSize="11"
          fill="#2e7d5b"
          fontFamily="IBM Plex Sans"
        >
          公平價 ±θ
        </text>

        <Rule x={map(lock)} color="#13323f" label="鎖定價" y={168} />
        <Rule x={map(fair)} color="#3e7a8c" label="公平價" y={188} dashed />
        <circle cx={map(spot)} cy="110" r="10" fill={attack ? '#c8462f' : '#2e7d5b'} />
        <text
          x={map(spot)}
          y={attack ? 42 : 146}
          textAnchor="middle"
          fontSize="12"
          fill="#13323f"
          fontFamily="IBM Plex Sans"
        >
          現價 {spot} bps
        </text>
      </svg>
      <p className="max-w-prose px-4 py-4 text-[15px] leading-7">
        {attack
          ? '飛行途中價格本來就可能往對 Alice 好的方向漂。若只用鎖定價當基準，漂 + 搶跑可能互相抵消，看起來還好。相對公平價，現價明顯被推壞，Landfall 會攔截。回歸測試叫 test_attack1b_driftMaskedSandwich。'
          : '鎖定價是起飛時答應 Alice 的價錢。公平價是落地這一刻往回看 60 秒的平均。市場自己走，鎖定價和公平價可以分開。搶跑只會把現價打離公平價。'}
      </p>
    </figure>
  )
}

function map(bps: number) {
  return 360 + bps * 6
}

function Rule({
  x,
  color,
  label,
  y,
  dashed,
}: {
  x: number
  color: string
  label: string
  y: number
  dashed?: boolean
}) {
  return (
    <g>
      <line
        x1={x}
        y1="70"
        x2={x}
        y2="150"
        stroke={color}
        strokeDasharray={dashed ? '5 4' : undefined}
      />
      <text x={x + 8} y={y} fontSize="11" fill={color} fontFamily="IBM Plex Sans">
        {label}
      </text>
    </g>
  )
}
