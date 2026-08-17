import { useMemo, useState } from 'react'

const WAD = 1e18
const BPS = 10_000
const YEAR = 31_536_000
const K = 0.4
const MIN_BPS = 3

export function PremiumLab() {
  const [notional, setNotional] = useState(10_000)
  const [sigmaPct, setSigmaPct] = useState(40)
  const [seconds, setSeconds] = useState(90)

  const result = useMemo(() => {
    const floor = (notional * MIN_BPS) / BPS
    const tYears = seconds / YEAR
    const sqrtT = Math.sqrt(tYears)
    const sigma = sigmaPct / 100
    const raw = notional * K * sigma * sqrtT
    const premium = Math.max(floor, raw)
    return { floor, raw, premium, sqrtT, usedFloor: premium === floor && raw < floor }
  }, [notional, sigmaPct, seconds])

  return (
    <figure className="border hairline">
      <div className="border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">保費怎麼來的</figcaption>
      </div>
      <div className="grid gap-6 p-4 lg:grid-cols-[1fr_280px]">
        <div>
          <p className="font-mono text-[15px] leading-7">
            premium = max( 保底 , 本金 × k × σ × √T )
          </p>
          <p className="mt-3 max-w-prose text-[15px] leading-7">
            這是選擇權課本裡「波動 × 時間平方根」那一掛。跨鏈飛行很短，√T 很小，所以公式常會低於保底。MVP
            保底是本金的 3 bps，k 固定 0.40。70% 捐給池子 LP，剩下留在金庫。
          </p>
          <dl className="mt-5 grid grid-cols-2 gap-3 text-[14px] sm:grid-cols-4">
            <Stat k="√T（年）" v={result.sqrtT.toExponential(2)} />
            <Stat k="公式值" v={`${result.raw.toFixed(4)} USDC`} />
            <Stat k="保底" v={`${result.floor.toFixed(4)} USDC`} />
            <Stat k="實收" v={`${result.premium.toFixed(4)} USDC`} />
          </dl>
          <p className="mt-3 text-[13px] text-depth">
            {result.usedFloor
              ? '現在走保底。短窗口加上普通波動，公式會小於 3 bps。'
              : '現在走公式。波動或窗口夠大，保費高於保底。'}
          </p>
        </div>
        <div className="grid gap-5">
          <Slider
            label={`本金 ${notional.toLocaleString()} USDC`}
            min={1_000}
            max={100_000}
            step={1_000}
            value={notional}
            onChange={setNotional}
          />
          <Slider
            label={`年化波動 σ ${sigmaPct}%`}
            min={5}
            max={150}
            step={1}
            value={sigmaPct}
            onChange={setSigmaPct}
          />
          <Slider
            label={`飛行時間 T ${seconds} 秒`}
            min={20}
            max={600}
            step={10}
            value={seconds}
            onChange={setSeconds}
          />
        </div>
      </div>
      <p className="sr-only">
        內部用 WAD = {WAD} 做 18 位小數，避免鏈上浮點數。
      </p>
    </figure>
  )
}

function Stat({ k, v }: { k: string; v: string }) {
  return (
    <div className="border hairline p-3">
      <dt className="text-depth text-[12px]">{k}</dt>
      <dd className="tnum mt-1 text-[15px]">{v}</dd>
    </div>
  )
}

function Slider({
  label,
  min,
  max,
  step,
  value,
  onChange,
}: {
  label: string
  min: number
  max: number
  step: number
  value: number
  onChange: (n: number) => void
}) {
  return (
    <label className="grid gap-2 text-[13px]">
      {label}
      <input
        type="range"
        min={min}
        max={max}
        step={step}
        value={value}
        onChange={(e) => onChange(Number(e.target.value))}
      />
    </label>
  )
}
