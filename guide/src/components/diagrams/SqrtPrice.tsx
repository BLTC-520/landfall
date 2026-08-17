export function SqrtPrice() {
  return (
    <figure className="border hairline">
      <div className="border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">Uniswap 為什麼存「價格的平方根」</figcaption>
      </div>
      <div className="grid gap-6 p-4 lg:grid-cols-2">
        <svg viewBox="0 0 360 200" className="w-full bg-water/30" role="img" aria-label="價格與平方根價格">
          <text x="24" y="28" fontSize="12" fill="#3e7a8c" fontFamily="IBM Plex Sans">
            真實價格 P = token1 / token0
          </text>
          <rect x="24" y="48" width="140" height="56" fill="#f2ecdc" stroke="#13323f" />
          <text x="94" y="82" textAnchor="middle" fontSize="14" fill="#13323f" fontFamily="IBM Plex Sans">
            P
          </text>
          <text x="184" y="82" fontSize="20" fill="#13323f">
            →
          </text>
          <rect x="214" y="48" width="122" height="56" fill="#d8e6ee" stroke="#13323f" />
          <text x="275" y="82" textAnchor="middle" fontSize="14" fill="#13323f" fontFamily="IBM Plex Sans">
            √P × 2⁹⁶
          </text>
          <text x="24" y="140" fontSize="12" fill="#13323f" fontFamily="IBM Plex Sans">
            換 1 個 token0，約得到 P 個 token1。
          </text>
          <text x="24" y="162" fontSize="12" fill="#3e7a8c" fontFamily="IBM Plex Sans">
            鏈上先算 √P，再平方回去，比較不容易爆數字。
          </text>
        </svg>
        <div className="text-[15px] leading-7">
          <p>
            假設 1 WETH = 3 333 USDC。真實價格是一個很大的分數。Uniswap 存的是它的平方根，再左移 96
            位，變成一個叫做 <span className="font-mono text-[13px]">sqrtPriceX96</span> 的整數。
          </p>
          <p className="mt-3">
            報價時不能先把 √P 平方再乘數量，靠近價格範圍頂端會超出 256 位整數。Landfall 的{' '}
            <span className="font-mono text-[13px]">PriceMath.quote</span> 拆成兩次乘法除法，中間數字不會比「本金 ×
            √P」更大。
          </p>
          <p className="mt-3 text-depth">
            比較兩個價格時，先比平方根比值，再平方，得到的是價格差，單位是 bps，不是平方根差。弄反的話，15 bps
            的門會變成錯的寬度。
          </p>
        </div>
      </div>
    </figure>
  )
}
