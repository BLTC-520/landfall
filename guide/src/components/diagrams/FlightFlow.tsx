import { useState } from 'react'

const BEATS = [
  {
    id: 'deposit',
    title: 'A 鏈存款',
    body: 'Alice 呼叫 Across 的 depositV3()。message 裡寫死了目的地要做哪一筆 swap。Relayer 之後必須一字不差重放這段資料，才能拿回墊付的錢。所以這不是可以加密的秘密。',
  },
  {
    id: 'public',
    title: '公開事件',
    body: '鏈上冒出 V3FundsDeposited。池子、方向、大概金額，現在全世界都知道了。攻擊者開始倒數。',
  },
  {
    id: 'register',
    title: '飛行中登記',
    body: '這 60 到 180 秒本來是空窗。Landfall 拿來做 register()：付一點保費和保證金，鎖一個對 Alice 比較有利的價格。她本人不必在 B 鏈按任何按鈕。',
  },
  {
    id: 'fill',
    title: 'B 鏈成交',
    body: 'Relayer 在 SpokePool.fillRelay。Across 回呼 LandfallHandler.handleV3AcrossMessage。Handler 再去 PoolManager.swap，並把 relayHash 塞進 hookData。',
  },
  {
    id: 'decide',
    title: 'Hook 選路',
    body: 'beforeSwap 寫一筆觀測、讀 60 秒平均價、決定走直通、攔截或放棄。錢只會打給 Across message 裡解出來的收款人，登記的人改不了地址。',
  },
] as const

export function FlightFlow() {
  const [i, setI] = useState(0)

  return (
    <figure className="border hairline">
      <div className="border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">一筆跨鏈單的壽命</figcaption>
      </div>
      <svg viewBox="0 0 760 220" className="hidden w-full bg-water/35 md:block" role="img" aria-label="跨鏈飛行時間線">
        <line x1="50" y1="110" x2="710" y2="110" stroke="#13323f" strokeWidth="1.5" />
        {BEATS.map((b, idx) => {
          const x = 70 + idx * 155
          const on = idx === i
          const done = idx < i
          return (
            <g key={b.id}>
              <circle
                cx={x}
                cy="110"
                r={on ? 16 : 11}
                fill={on ? '#13323f' : done ? '#2e7d5b' : '#f2ecdc'}
                stroke="#13323f"
                strokeWidth="1.5"
              />
              <text
                x={x}
                y="154"
                textAnchor="middle"
                fontSize="12"
                fill="#13323f"
                fontFamily="IBM Plex Sans"
              >
                {b.title}
              </text>
            </g>
          )
        })}
        <rect x="220" y="40" width="250" height="28" fill="none" stroke="#3e7a8c" strokeDasharray="4 3" />
        <text x="345" y="59" textAnchor="middle" fontSize="11" fill="#3e7a8c" fontFamily="IBM Plex Sans">
          飛行空窗 60–180 秒
        </text>
      </svg>
      <div className="grid gap-3 px-4 py-4">
        <ol className="flex flex-wrap gap-2">
          {BEATS.map((b, idx) => (
            <li key={b.id}>
              <button
                type="button"
                onClick={() => setI(idx)}
                className={`px-3 py-1 text-[13px] ${i === idx ? 'bg-ink text-paper' : 'border hairline text-depth'}`}
              >
                {b.title}
              </button>
            </li>
          ))}
        </ol>
        <p className="max-w-prose text-[15px] leading-7">{BEATS[i].body}</p>
      </div>
    </figure>
  )
}
