import { useState } from 'react'

const STEPS = [
  {
    title: '跨鏈單被公開',
    body: 'Alice 在 A 鏈存了 10 000 USDC，並寫明到 B 鏈要換成 WETH。這張單從這一秒開始，任何人都能讀。',
  },
  {
    title: '攻擊者先買',
    body: '攻擊者在 B 鏈用 60 000 USDC 先買走一批 WETH。池子裡 WETH 變少，價格變差。',
  },
  {
    title: 'Alice 落地',
    body: '沒保護時，她只能吃被推高的價格。有 Landfall 時，這筆單根本不進池子，改由庫存按鎖定價成交。',
  },
  {
    title: '攻擊者賣掉',
    body: '沒保護時，他賣回 USDC 就賺走差價。有 Landfall 時，池子需求沒變，他等於自己把價格推歪再買回來，還付了兩次手續費。',
  },
] as const

export function SandwichFlow() {
  const [step, setStep] = useState(0)
  const [protectedLane, setProtectedLane] = useState(false)

  const aliceX = [90, 90, 560, 560][step]
  const attackerX = [90, 300, 300, 560][step]
  const poolPushed = step >= 1 && !(protectedLane && step >= 2)
  const intercepted = protectedLane && step >= 2
  const attackerLost = protectedLane && step >= 3
  const attackerWon = !protectedLane && step >= 3

  return (
    <figure className="border hairline bg-paper">
      <div className="flex flex-wrap items-center justify-between gap-3 border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">夾心攻擊怎麼賺錢，又怎麼虧錢</figcaption>
        <div className="flex gap-2">
          <button
            type="button"
            onClick={() => setProtectedLane(false)}
            className={`px-3 py-1 text-[13px] ${!protectedLane ? 'bg-buoy text-paper' : 'border hairline text-depth'}`}
          >
            沒保護
          </button>
          <button
            type="button"
            onClick={() => setProtectedLane(true)}
            className={`px-3 py-1 text-[13px] ${protectedLane ? 'bg-clear text-paper' : 'border hairline text-depth'}`}
          >
            有 Landfall
          </button>
        </div>
      </div>

      <svg viewBox="0 0 720 300" className="w-full bg-water/40" role="img" aria-label="夾心攻擊流程圖">
        <text x="40" y="28" fill="#3e7a8c" fontSize="12" fontFamily="IBM Plex Sans">
          A 鏈公告
        </text>
        <text x="276" y="28" fill="#3e7a8c" fontSize="12" fontFamily="IBM Plex Sans">
          B 鏈流動池
        </text>
        <text x="530" y="28" fill="#3e7a8c" fontSize="12" fontFamily="IBM Plex Sans">
          成交
        </text>

        <line x1="40" y1="80" x2="680" y2="80" stroke="#3e7a8c" strokeOpacity="0.35" />
        <line x1="40" y1="230" x2="680" y2="230" stroke="#3e7a8c" strokeOpacity="0.35" />
        <text x="40" y="64" fill="#3e7a8c" fontSize="11" fontFamily="IBM Plex Sans">
          Alice
        </text>
        <text x="40" y="214" fill="#3e7a8c" fontSize="11" fontFamily="IBM Plex Sans">
          攻擊者
        </text>

        <rect
          x="250"
          y="118"
          width="140"
          height="64"
          fill={poolPushed ? '#f3d6cf' : intercepted ? '#d8e6ee' : '#d8e6ee'}
          stroke="#13323f"
          strokeWidth="1.5"
        />
        <text x="320" y="146" textAnchor="middle" fontSize="12" fill="#13323f" fontFamily="IBM Plex Sans">
          USDC / WETH
        </text>
        <text x="320" y="166" textAnchor="middle" fontSize="11" fill="#3e7a8c" fontFamily="IBM Plex Sans">
          {poolPushed ? 'WETH 被買貴了' : intercepted ? '池子沒被踩到' : '價格還在原位'}
        </text>

        {intercepted && (
          <g>
            <rect x="500" y="48" width="176" height="44" fill="#2e7d5b" />
            <text x="588" y="75" textAnchor="middle" fontSize="13" fill="#f2ecdc" fontFamily="IBM Plex Sans">
              庫存按鎖定價出貨
            </text>
          </g>
        )}

        <circle cx={aliceX} cy="80" r="16" fill={intercepted ? '#2e7d5b' : '#13323f'} />
        <text x={aliceX} y="84" textAnchor="middle" fontSize="11" fill="#f2ecdc" fontFamily="IBM Plex Sans">
          你
        </text>

        <circle cx={attackerX} cy="230" r="16" fill={step >= 1 ? '#c8462f' : '#13323f'} />
        <text x={attackerX} y="234" textAnchor="middle" fontSize="11" fill="#f2ecdc" fontFamily="IBM Plex Sans">
          搶
        </text>

        {attackerWon && (
          <text x="588" y="270" textAnchor="middle" fontSize="13" fill="#c8462f" fontFamily="IBM Plex Sans">
            攻擊者 +328 USDC
          </text>
        )}
        {attackerLost && (
          <text x="588" y="270" textAnchor="middle" fontSize="13" fill="#c8462f" fontFamily="IBM Plex Sans">
            攻擊者 −59 USDC
          </text>
        )}
      </svg>

      <div className="grid gap-4 px-4 py-4 md:grid-cols-[auto_1fr]">
        <ol className="flex flex-wrap gap-2">
          {STEPS.map((s, i) => (
            <li key={s.title}>
              <button
                type="button"
                onClick={() => setStep(i)}
                className={`px-3 py-1 text-[13px] ${step === i ? 'bg-ink text-paper' : 'border hairline text-depth'}`}
              >
                {s.title}
              </button>
            </li>
          ))}
        </ol>
        <p className="max-w-prose text-[15px] leading-7 text-ink">{STEPS[step].body}</p>
      </div>
    </figure>
  )
}
