import { useState } from 'react'

type View = 'demo' | 'live'

const DEMO = [
  {
    title: '按空白鍵',
    lane: '瀏覽器',
    body: '畫面自己不簽名。空白鍵或「Run live」只是 POST /api/run。真正廣播的是本機的 demo.mjs。',
  },
  {
    title: '寫 DEMO_SALT',
    lane: '控制腳本',
    body: '每次開火換一把鹽，keccak 之後當成 relayHash。同一場 session 可以連開兩次，不會撞到已登記的到達。',
  },
  {
    title: '廣播 deposit()',
    lane: '同一台 Anvil',
    body: 'MockSpokePool.depositV3。destinationChainId 就是這條鏈自己。這筆是給飛行追蹤器看的公告，不是後面落地用的那把雜湊。',
  },
  {
    title: '快轉時鐘',
    lane: 'Anvil 作弊',
    body: 'evm_increaseTime 加 evm_mine。存款後 4 秒，登記後再 90 秒。橋的飛行時間在這裡是被快轉的，不是兩條鏈在對話。',
  },
  {
    title: '廣播 register()',
    lane: '目的地 hook',
    body: '鎖價、收保證金、收保費、寫下 Arrival。金庫付不起 band 就整筆 revert。這一步在真跨鏈時也必須打在 B 鏈。',
  },
  {
    title: '搶跑兩條池',
    lane: 'SandwichBot',
    body: '同一隻機器人、同一筆 60 000 USDC，先打沒 hook 的池，再打有 Landfall 的池。這是比較測試的現場版。',
  },
  {
    title: '落地兩條',
    lane: 'Mock fill',
    body: 'fillRelay 呼叫 Handler.handleV3AcrossMessage。hookData 只帶 relayHash。這一把是 keccak(DEMO_SALT)，不是 deposit() 回傳的那一把。',
  },
  {
    title: '回補並寫雜湊',
    lane: '回執',
    body: '兩條回補之後，八筆交易雜湊寫進 public/run/live.json。前端只解碼 log。畫面上沒有寫死的數字。',
  },
] as const

const LIVE = [
  {
    title: 'A 鏈問報價',
    lane: 'Across',
    body: '真的 SpokePool 要一個有效的 quoteTimestamp。自己填時間戳，公共 relayer 不會幫你填。測試網可以指定自己當 exclusiveRelayer。',
  },
  {
    title: '組同一把雜湊',
    lane: '兩邊約定',
    body: 'Landfall 的 relayHash 不是 Across 的 depositId。登記和落地必須用同一把。最乾淨的作法是從 origin 存款身份加目的地 Instruction 一起 keccak。',
  },
  {
    title: 'A 鏈 depositV3',
    lane: '使用者簽名',
    body: 'recipient 必須是 B 鏈的 LandfallHandler。message 是 abi.encode(Instruction)。Relayer 之後必須一字不差重放這段，才能拿回墊款。',
  },
  {
    title: '事件公開',
    lane: '任何人都能讀',
    body: 'V3FundsDeposited 一出，池子、方向、大概金額就在 A 鏈上。攻擊者開始倒數。這就是整件事存在的理由。',
  },
  {
    title: 'B 鏈 register',
    lane: '任何人',
    body: '使用者本人不必在 B 鏈按任何按鈕。Relayer 或幫手可以 registerFor。付保證金的人只決定誰拿回保證金，改不了收款人。',
  },
  {
    title: 'B 鏈 fill',
    lane: 'Relayer',
    body: 'SpokePool 把輸出幣轉給 Handler，再呼叫 handleV3AcrossMessage。Message 對不上，Across 不認這筆填單。',
  },
  {
    title: 'Handler 下單',
    lane: '解鎖週期',
    body: 'unlock → swap(hookData = relayHash)。失敗不能把錢卡在 Handler 裡，否則 relayer 也拿不回墊款。失敗就轉給 fallbackRecipient。',
  },
  {
    title: 'Hook 選路',
    lane: 'A / B / C',
    body: '直通、攔截或放棄。錢只打給 Across message 解出來的收款人。不信任的呼叫者拿別人的 relayHash 來 swap，金庫一毛都不出。',
  },
] as const

export function FireActivity() {
  const [view, setView] = useState<View>('demo')
  const [i, setI] = useState(0)
  const beats = view === 'demo' ? DEMO : LIVE
  const step = beats[Math.min(i, beats.length - 1)]

  const switchView = (next: View) => {
    setView(next)
    setI(0)
  }

  return (
    <figure className="min-w-0 border hairline">
      <div className="flex flex-col gap-3 border-b hairline px-4 py-3 sm:flex-row sm:flex-wrap sm:items-center sm:justify-between">
        <figcaption className="font-cond text-[20px] font-semibold">開火時序</figcaption>
        <div className="flex flex-wrap gap-2">
          <button
            type="button"
            onClick={() => switchView('demo')}
            className={`px-3 py-1 text-[13px] ${view === 'demo' ? 'bg-ink text-paper' : 'border hairline text-depth'}`}
          >
            今天按空白鍵
          </button>
          <button
            type="button"
            onClick={() => switchView('live')}
            className={`px-3 py-1 text-[13px] ${view === 'live' ? 'bg-ink text-paper' : 'border hairline text-depth'}`}
          >
            兩條鏈該怎麼走
          </button>
        </div>
      </div>

      {view === 'demo' ? <DemoSvg i={i} /> : <LiveSvg i={i} />}

      <div className="grid gap-4 px-4 py-4">
        <ol className="flex max-w-full flex-wrap gap-2">
          {beats.map((b, idx) => (
            <li key={b.title}>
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
        <div>
          <p className="font-mono text-[13px] text-depth">
            {i + 1} / {beats.length} · {step.lane}
          </p>
          <p className="mt-2 max-w-prose text-[15px] leading-7">{step.body}</p>
        </div>
        <div className="flex gap-2">
          <button
            type="button"
            className="border hairline px-3 py-1.5 text-[14px]"
            onClick={() => setI((n) => Math.max(0, n - 1))}
          >
            上一步
          </button>
          <button
            type="button"
            className="bg-ink px-3 py-1.5 text-[14px] text-paper"
            onClick={() => setI((n) => Math.min(beats.length - 1, n + 1))}
          >
            下一步
          </button>
        </div>
      </div>
    </figure>
  )
}

function DemoSvg({ i }: { i: number }) {
  const xs = [70, 160, 250, 340, 430, 520, 610, 700]
  return (
    <svg viewBox="0 0 760 200" className="hidden w-full bg-water/35 md:block" role="img" aria-label="今天按空白鍵的活動圖">
      <rect x="40" y="36" width="680" height="88" fill="#f2ecdc" stroke="#13323f" />
      <text x="56" y="58" fill="#3e7a8c" fontSize="12" fontFamily="IBM Plex Sans">
        一台 Anvil · chainId 31337 · 一個 RPC
      </text>
      <line x1="70" y1="96" x2="700" y2="96" stroke="#13323f" strokeWidth="1.5" />
      {DEMO.map((b, idx) => {
        const x = xs[idx]
        const on = idx === i
        const done = idx < i
        return (
          <g key={b.title}>
            <circle
              cx={x}
              cy="96"
              r={on ? 14 : 10}
              fill={on ? '#13323f' : done ? '#2e7d5b' : '#f2ecdc'}
              stroke="#13323f"
              strokeWidth="1.5"
            />
            <text x={x} y="154" textAnchor="middle" fontSize="11" fill="#13323f" fontFamily="IBM Plex Sans">
              {b.title}
            </text>
          </g>
        )
      })}
    </svg>
  )
}

function LiveSvg({ i }: { i: number }) {
  const aOn = i <= 3
  const flyOn = i === 3 || i === 4
  const bOn = i >= 4
  return (
    <svg viewBox="0 0 760 248" className="hidden w-full bg-water/35 md:block" role="img" aria-label="兩條鏈開火活動圖">
      <rect x="40" y="16" width="680" height="76" fill={aOn ? '#d8e6ee' : '#f2ecdc'} stroke="#13323f" />
      <text x="56" y="36" fill="#3e7a8c" fontSize="12" fontFamily="IBM Plex Sans">
        A 鏈 · 起源 · 使用者簽名 depositV3
      </text>
      <LiveNode x={200} y={56} label="報價" hot={i === 0} done={i > 0} />
      <LiveNode x={340} y={56} label="同一把雜湊" hot={i === 1} done={i > 1} />
      <LiveNode x={500} y={56} label="depositV3" hot={i === 2} done={i > 2} />
      <LiveNode x={640} y={56} label="公開事件" hot={i === 3} done={i > 3} />

      <line
        x1="640"
        y1="92"
        x2="200"
        y2="148"
        stroke={flyOn ? '#c8462f' : '#3e7a8c'}
        strokeDasharray="5 4"
        strokeWidth="1.5"
      />
      <text x="430" y="128" textAnchor="middle" fontSize="12" fill={flyOn ? '#c8462f' : '#3e7a8c'} fontFamily="IBM Plex Sans">
        飛行 60 到 180 秒 · Landfall 不過橋
      </text>

      <rect x="40" y="148" width="680" height="80" fill={bOn ? '#d8e6ee' : '#f2ecdc'} stroke="#13323f" />
      <text x="56" y="168" fill="#3e7a8c" fontSize="12" fontFamily="IBM Plex Sans">
        B 鏈 · 目的地 · hook / handler / 金庫都在這裡
      </text>
      <LiveNode x={200} y={188} label="register" hot={i === 4} done={i > 4} />
      <LiveNode x={340} y={188} label="fill" hot={i === 5} done={i > 5} />
      <LiveNode x={500} y={188} label="Handler" hot={i === 6} done={i > 6} />
      <LiveNode x={640} y={188} label="選路" hot={i === 7} done={false} />
    </svg>
  )
}

function LiveNode({
  x,
  y,
  label,
  hot,
  done,
}: {
  x: number
  y: number
  label: string
  hot: boolean
  done: boolean
}) {
  return (
    <g>
      <circle
        cx={x}
        cy={y}
        r={hot ? 11 : 8}
        fill={hot ? '#13323f' : done ? '#2e7d5b' : '#f2ecdc'}
        stroke="#13323f"
        strokeWidth="1.5"
      />
      <text x={x} y={y + 28} textAnchor="middle" fontSize="11" fill="#13323f" fontFamily="IBM Plex Sans">
        {label}
      </text>
    </g>
  )
}
