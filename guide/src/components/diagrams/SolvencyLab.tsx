import { useMemo, useState } from 'react'

export function SolvencyLab() {
  const inventory = 10
  const [arrivals, setArrivals] = useState([
    { id: 'A', out: 3.0, band: 50 },
    { id: 'B', out: 2.4, band: 50 },
    { id: 'C', out: 1.8, band: 50 },
  ])

  const rows = useMemo(
    () =>
      arrivals.map((a) => ({
        ...a,
        exposure: (a.out * a.band) / 10_000,
      })),
    [arrivals],
  )
  const committed = rows.reduce((s, r) => s + r.exposure, 0)
  const ok = committed <= inventory
  const pct = Math.min(100, (committed / inventory) * 100)

  function bump(id: string, band: number) {
    setArrivals((xs) => xs.map((x) => (x.id === id ? { ...x, band } : x)))
  }

  return (
    <figure className="border hairline">
      <div className="border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">金庫為什麼不會被同時飛來的單抽乾</figcaption>
      </div>
      <div className="p-4">
        <p className="max-w-prose text-[15px] leading-7">
          每一筆登記，不是把整筆輸出都鎖住，只鎖「band 那麼寬的緩衝」。預設 50 bps，就是 0.5%。三筆在飛的單，承諾加起來必須小於金庫現有的輸出幣。單位兩邊都是輸出幣，避免用 USDC 去比 WETH。
        </p>
        <div className="mt-5 h-3 w-full bg-water">
          <div
            className={`h-3 ${ok ? 'bg-clear' : 'bg-buoy'}`}
            style={{ width: `${pct}%` }}
          />
        </div>
        <p className="tnum mt-2 text-[13px] text-depth">
          已承諾 {committed.toFixed(4)} WETH / 庫存 {inventory} WETH
          {ok ? ' · 還能再接單' : ' · 下一筆 register 會被拒絕'}
        </p>
        <ul className="mt-5 grid gap-3">
          {rows.map((r) => (
            <li key={r.id} className="grid gap-2 border-t hairline pt-3 sm:grid-cols-[80px_1fr_160px] sm:items-center">
              <span className="font-mono text-[13px]">單 {r.id}</span>
              <label className="text-[13px] text-depth">
                band {r.band} bps
                <input
                  className="mt-2 w-full"
                  type="range"
                  min={10}
                  max={200}
                  step={10}
                  value={r.band}
                  onChange={(e) => bump(r.id, Number(e.target.value))}
                />
              </label>
              <span className="tnum text-[13px]">承諾 {r.exposure.toFixed(4)} WETH</span>
            </li>
          ))}
        </ul>
      </div>
    </figure>
  )
}
