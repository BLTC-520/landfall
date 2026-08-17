import { useMemo, useState } from 'react'

type Path = 'A' | 'B' | 'C'

export function PathDecision() {
  const [coverBand, setCoverBand] = useState(true)
  const [absurdLock, setAbsurdLock] = useState(false)
  const [beyondTheta, setBeyondTheta] = useState(true)
  const [coverFill, setCoverFill] = useState(true)

  const path: Path = useMemo(() => {
    if (!coverBand) return 'C'
    if (absurdLock) return 'C'
    if (!beyondTheta) return 'A'
    if (!coverFill) return 'C'
    return 'B'
  }, [coverBand, absurdLock, beyondTheta, coverFill])

  const copy = {
    A: {
      name: '直通',
      detail:
        '池子看起來乾淨。交易照常進 Uniswap。成交後 hook 用庫存把結果往鎖定價拉近，最多只補 band（預設 50 bps）那麼多。多出來的好處也只收到同一條上限，避免有人把保護當成免費選擇權。',
    },
    B: {
      name: '攔截',
      detail:
        '現價相對 60 秒公平價，對這筆單已經壞超過 θ（預設 15 bps）。這是搶跑的指紋。Hook 把整筆 swap 吃掉，PoolManager 實際成交量是 0。庫存按鎖定價把幣給使用者。攻擊者買到的貨沒有受害者來接。',
    },
    C: {
      name: '放棄',
      detail:
        '庫存連 band 都付不起、鎖定價已經荒謬、庫存付不起整筆攔截、oracle 太舊、或緊急關閉。結果永遠是普通 v4 swap。Landfall 可以少保護，不能把池子弄壞。',
    },
  }[path]

  return (
    <figure className="border hairline">
      <div className="border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">落地時怎麼選路</figcaption>
        <p className="mt-1 text-[14px] text-depth">下面四個開關就是合約裡的判斷順序。改一下看走哪一條。</p>
      </div>
      <div className="grid md:grid-cols-[1fr_280px]">
        <svg viewBox="0 0 520 340" className="hidden w-full bg-paper md:block" role="img" aria-label="路徑決策樹">
          <DecisionBox x={160} y={16} w={200} h={44} label="庫存付得起 band？" on={coverBand} />
          <Arrow x1={260} y1={60} x2={260} y2={84} />
          <DecisionBox x={160} y={88} w={200} h={44} label="鎖定價荒謬？(>3×band)" on={absurdLock} invert />
          <Arrow x1={260} y1={132} x2={260} y2={156} />
          <DecisionBox x={160} y={160} w={200} h={44} label="對公平價壞超過 θ？" on={beyondTheta} />
          <Arrow x1={260} y1={204} x2={260} y2={228} />
          <DecisionBox x={160} y={232} w={200} h={44} label="庫存付得起整筆攔截？" on={coverFill} />

          <PathChip x={20} y={168} label="A 直通" hot={path === 'A'} tone="clear" />
          <PathChip x={400} y={16} label="C 放棄" hot={path === 'C'} tone="quiet" />
          <PathChip x={200} y={292} label="B 攔截" hot={path === 'B'} tone="clear" />
        </svg>
        <div className="border-t hairline p-4 md:border-l md:border-t-0">
          <ul className="grid gap-3 text-[14px]">
            <Toggle label="庫存付得起 band" value={coverBand} onChange={setCoverBand} />
            <Toggle label="鎖定價已經荒謬" value={absurdLock} onChange={setAbsurdLock} />
            <Toggle label="相對公平價壞超過 θ" value={beyondTheta} onChange={setBeyondTheta} />
            <Toggle label="庫存付得起整筆攔截" value={coverFill} onChange={setCoverFill} />
          </ul>
          <p className="mt-5 font-cond text-[28px] font-bold leading-none">{copy.name}</p>
          <p className="mt-3 text-[14px] leading-6">{copy.detail}</p>
        </div>
      </div>
    </figure>
  )
}

function Toggle({
  label,
  value,
  onChange,
}: {
  label: string
  value: boolean
  onChange: (v: boolean) => void
}) {
  return (
    <li className="flex items-center justify-between gap-3">
      <span>{label}</span>
      <button
        type="button"
        role="switch"
        aria-label={label}
        aria-checked={value}
        onClick={() => onChange(!value)}
        className={`min-w-[52px] px-2 py-1 text-[12px] ${value ? 'bg-ink text-paper' : 'border hairline text-depth'}`}
      >
        {value ? '是' : '否'}
      </button>
    </li>
  )
}

function DecisionBox({
  x,
  y,
  w,
  h,
  label,
  on,
  invert,
}: {
  x: number
  y: number
  w: number
  h: number
  label: string
  on: boolean
  invert?: boolean
}) {
  const warn = invert ? on : !on
  return (
    <g>
      <rect x={x} y={y} width={w} height={h} fill={warn ? '#f2ecdc' : '#d8e6ee'} stroke="#13323f" />
      <text
        x={x + w / 2}
        y={y + 27}
        textAnchor="middle"
        fontSize="12"
        fill="#13323f"
        fontFamily="IBM Plex Sans"
      >
        {label}
      </text>
    </g>
  )
}

function Arrow({ x1, y1, x2, y2 }: { x1: number; y1: number; x2: number; y2: number }) {
  return <line x1={x1} y1={y1} x2={x2} y2={y2} stroke="#13323f" markerEnd="url(#unused)" />
}

function PathChip({
  x,
  y,
  label,
  hot,
  tone,
}: {
  x: number
  y: number
  label: string
  hot: boolean
  tone: 'clear' | 'quiet'
}) {
  const fill = hot ? (tone === 'clear' ? '#2e7d5b' : '#3e7a8c') : '#f2ecdc'
  const text = hot ? '#f2ecdc' : '#3e7a8c'
  return (
    <g>
      <rect x={x} y={y} width="100" height="36" fill={fill} stroke="#13323f" />
      <text
        x={x + 50}
        y={y + 23}
        textAnchor="middle"
        fontSize="13"
        fill={text}
        fontFamily="IBM Plex Sans"
      >
        {label}
      </text>
    </g>
  )
}
