import { FairVsLock } from '../components/diagrams/FairVsLock'
import { PremiumLab } from '../components/diagrams/PremiumLab'
import { SolvencyLab } from '../components/diagrams/SolvencyLab'
import { SqrtPrice } from '../components/diagrams/SqrtPrice'

export function MathPage() {
  return (
    <main className="mx-auto max-w-page px-4 py-10">
      <header className="max-w-prose">
        <h1 className="font-cond text-[40px] font-bold leading-[1.12] md:text-[48px]">無聊的數學，用白話講</h1>
        <p className="mt-4 text-[17px] leading-8">
          這裡沒有新發明的高深公式。用到的是「一百等分的萬分之一」、「很短時間的波動」、「平均價」和「金庫不能超賣」。
        </p>
      </header>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">bps 是什麼</h2>
        <p>
          1 bps = 0.01%。10 000 bps = 100%。銀行講利率也用這個單位，因為百分比太粗。50 bps 就是 0.50%。15 bps 就是 0.15%。
        </p>
        <p>
          Alice 換出約 3 WETH。被夾少拿 0.12 WETH，大約 419 bps。目標只要證明「至少好 30 bps」，實際好很多。
        </p>
      </section>

      <section className="mt-10">
        <SqrtPrice />
      </section>

      <section className="mt-10">
        <FairVsLock />
      </section>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">θ 這道門</h2>
        <p>
          θ（theta）是「現價跟公平價差多少，才算被動手腳」。MVP 固定 15 bps，並且被夾在 band 的 80% 以下，避免門比走廊還寬。
        </p>
        <p>
          程式裡其實寫好了「隨波動變大而變寬」的版本，開關叫 useVariableTheta，預設關。公式是 σ × kθ × √T，再夾進 [8 bps, band×4/5]。Demo Day 用固定值，比較好講。
        </p>
        <p>
          對 Alice 來說，賣 token0 時價格變低才是壞事。所以 adverseBps 會依方向翻號。不要用「價格變高」當壞事，方向反了會保護錯邊。
        </p>
      </section>

      <section className="mt-10">
        <PremiumLab />
      </section>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">波動 σ 從哪裡來</h2>
        <p>
          Uniswap v4 原生池沒有自帶 oracle。Hook 自己養一個 256 格的環形筆記本。每次有人 swap（不管是不是跨鏈單），beforeSwap 先記下當下的 tick。
        </p>
        <p>
          60 秒平均：把這段時間的 tick 累積值除以秒數，得到平均 tick，再轉成平方根價格。這就是公平價。少於 20 秒的資料當過期，寧願放棄保護。
        </p>
        <p>
          波動：相鄰兩筆觀測的 tick 差，乘上 ln(1.0001)，得到近似對數報酬。平方、除以間隔、再年化，然後做分母 16 的指數平均。σ 是這個變異的平方根。
        </p>
        <p>
          同一個區塊只寫一次，避免有人在一格裡刷筆記。部署時先把 256 格預熱，不然前 256 次 swap 每次都要多付一筆昂貴的空白寫入。
        </p>
      </section>

      <section className="mt-10">
        <SolvencyLab />
      </section>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">鎖定價為什麼要先扣 LP 費</h2>
        <p>
          池子自己抽 5 bps 手續費。如果鎖定價用「純價格」來算 Alice 該拿多少，那每一次乾淨落地，金庫都得幫她付這 5 bps。長期下來金庫穩賠，保費就變成在補手續費，不是在補波動。
        </p>
        <p>所以先把輸入乘上 (1 − lpFee) 再報價。答應的是價格，不是「連手續費一起免單」。</p>
      </section>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8 pb-8">
        <h2 className="font-cond text-[28px] font-bold">直通時的補差為什麼左右對稱</h2>
        <p>
          池子成交比鎖定價差：金庫補。比鎖定價好：金庫收回。兩邊都最多 band 那麼多。超過 band 的好處留給 Alice。
        </p>
        <p>
          若只補虧、不收回多，任何人都能登記一筆、賭短時間價格往好處走，等於免費拿到短期選擇權。保費會被這件事吃光。
        </p>
      </section>
    </main>
  )
}
