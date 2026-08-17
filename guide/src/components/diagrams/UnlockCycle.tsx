import { useState } from 'react'

const STEPS = [
  { who: 'Handler', act: 'unlock()', why: 'Uniswap v4 規定：要動池子或債權，必須先走進管理員的解鎖週期。' },
  { who: 'PoolManager', act: 'unlockCallback', why: '管理員回呼 Handler。接下來所有加減都要在這一次裡對平，否則整筆交易會還原。' },
  { who: 'Handler', act: 'swap(..., hookData=relayHash)', why: '真正下單。hookData 只帶這筆跨鏈單的指紋，別的資料 hook 自己有。' },
  { who: 'Hook', act: 'beforeSwap', why: '寫 oracle、認人、選路。不是這筆落地單，就當普通交易放行。' },
  { who: 'Hook / Pool', act: '三條路擇一', why: '攔截：燒庫存的輸出債權、鑄輸入債權、回傳 delta 讓池子成交量變 0。直通：池子成交，afterSwap 再補差。放棄：普通成交。' },
  { who: 'Handler', act: 'settle / take / 轉給收款人', why: '把該付的幣結清，然後轉給 Across message 解出來的地址，不是登記人填的地址。' },
] as const

export function UnlockCycle() {
  const [i, setI] = useState(0)

  return (
    <figure className="border hairline">
      <div className="flex flex-wrap items-center justify-between gap-3 border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">解鎖週期裡發生什麼</figcaption>
        <div className="flex gap-2">
          <button
            type="button"
            className="border hairline px-3 py-1 text-[13px]"
            onClick={() => setI((n) => Math.max(0, n - 1))}
          >
            上一步
          </button>
          <button
            type="button"
            className="bg-ink px-3 py-1 text-[13px] text-paper"
            onClick={() => setI((n) => Math.min(STEPS.length - 1, n + 1))}
          >
            下一步
          </button>
        </div>
      </div>
      <svg viewBox="0 0 720 200" className="w-full bg-water/30" role="img" aria-label="解鎖週期">
        {['Handler', 'PoolManager', 'Hook', 'Reserve 債權'].map((name, idx) => {
          const x = 40 + idx * 175
          const hot = STEPS[i].who.includes(name.split(' ')[0]) || (name.startsWith('Reserve') && i === 4)
          return (
            <g key={name}>
              <rect
                x={x}
                y="36"
                width="150"
                height="128"
                fill={hot ? '#13323f' : '#f2ecdc'}
                stroke="#13323f"
              />
              <text
                x={x + 75}
                y="104"
                textAnchor="middle"
                fontSize="14"
                fill={hot ? '#f2ecdc' : '#13323f'}
                fontFamily="IBM Plex Sans"
              >
                {name}
              </text>
            </g>
          )
        })}
      </svg>
      <div className="px-4 py-4">
        <p className="font-mono text-[13px] text-depth">
          {i + 1} / {STEPS.length} · {STEPS[i].who} · {STEPS[i].act}
        </p>
        <p className="mt-2 max-w-prose text-[15px] leading-7">{STEPS[i].why}</p>
      </div>
    </figure>
  )
}
