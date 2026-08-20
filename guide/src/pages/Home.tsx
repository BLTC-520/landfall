import { Link } from 'react-router-dom'
import { SandwichFlow } from '../components/diagrams/SandwichFlow'

export function HomePage() {
  return (
    <main>
      <section className="mx-auto grid max-w-page gap-10 px-4 pb-16 pt-10 lg:grid-cols-[minmax(0,1fr)_minmax(0,0.9fr)] lg:pt-14">
        <div>
          <h1 className="font-cond text-[40px] font-bold leading-[1.12] tracking-tight md:text-[52px]">
            跨鏈換幣會先被公開。搶跑在這裡會虧錢。
          </h1>
          <p className="mt-5 max-w-prose text-[17px] leading-8">
            Landfall 是一個 Uniswap v4 hook。橋還沒到目的地時先鎖價。池子被推歪，就改由庫存成交。
          </p>
          <div className="mt-7 flex flex-wrap gap-3">
            <Link to="/flow" className="bg-ink px-4 py-2 text-[15px] text-paper">
              看流程
            </Link>
            <Link to="/code" className="border hairline px-4 py-2 text-[15px]">
              看程式
            </Link>
          </div>
        </div>
        <aside className="border hairline bg-water/50 p-5">
          <p className="font-cond text-[22px] font-semibold">同一筆單、同一個攻擊者</p>
          <dl className="mt-4 grid grid-cols-2 gap-4">
            <div>
              <dt className="text-[13px] text-depth">沒保護，你拿到</dt>
              <dd className="tnum mt-1 text-[20px]">2.873 WETH</dd>
              <p className="mt-2 text-[13px] text-buoy">攻擊者 +328.99 USDC</p>
            </div>
            <div>
              <dt className="text-[13px] text-depth">有 Landfall，你拿到</dt>
              <dd className="tnum mt-1 text-[20px]">2.994 WETH</dd>
              <p className="mt-2 text-[13px] text-clear">攻擊者 −59.40 USDC</p>
            </div>
          </dl>
          <p className="mt-4 text-[13px] text-depth">數字來自 forge test，不是示意。</p>
        </aside>
      </section>

      <section className="mx-auto max-w-page px-4">
        <h2 className="font-cond text-[32px] font-bold">先講人話</h2>
        <div className="mt-6 max-w-prose space-y-4 text-[16px] leading-8">
          <p>
            去中心化交易所沒有櫃檯人員。兩種幣放在同一個池子裡，誰都可以用一種換另一種。你買得越多，池子裡剩下的越少，下一個買家的價錢就越差。
          </p>
          <p>
            如果有人先看到你要買，他自己先買一小批，等你用更差的價錢買完，他再賣掉，差價就是他的。這種手法叫夾心，英文是 sandwich。一般鏈上交易還能躲進私有通道。跨鏈不行。
          </p>
          <p>
            跨鏈橋要把錢從 A 鏈搬到 B 鏈。Across 這種意圖橋會把「到了 B 鏈之後要換什麼」寫進存款。幫忙墊錢的 relayer 必須原樣重放這段話，才能拿回墊款。所以這張單在執行前幾十秒，已經公開在 A 鏈上。
          </p>
          <p>這是 DeFi 裡少數「自己預告自己」的大額交易。傳統 MEV 防禦靠藏單。這裡沒得藏。</p>
        </div>
      </section>

      <section className="mx-auto mt-16 max-w-page px-4">
        <SandwichFlow />
      </section>

      <section className="mx-auto mt-20 max-w-page px-4">
        <h2 className="font-cond text-[32px] font-bold">Alice 的 90 秒</h2>
        <ol className="mt-6 grid gap-0 md:grid-cols-3">
          {[
            {
              t: '在 A 鏈按下存款',
              d: '10 000 USDC 要到 B 鏈換成 WETH。Across 事件立刻公開：哪個池、哪個方向、大概多少。',
            },
            {
              t: '錢還在路上',
              d: 'Relayer 或任何人呼叫 register()。系統鎖一個對 Alice 比較有利的價格，並收下保費與保證金。',
            },
            {
              t: '在 B 鏈落地',
              d: 'Hook 看現價有沒有被剛推歪。乾淨就進池子並補差。被推歪就攔截，庫存按鎖定價出貨。',
            },
          ].map((item) => (
            <li key={item.t} className="border-t hairline py-5 md:border-l md:border-t-0 md:px-5 md:first:border-l-0">
              <p className="font-medium">{item.t}</p>
              <p className="mt-2 text-[15px] leading-7 text-depth">{item.d}</p>
            </li>
          ))}
        </ol>
      </section>

      <section className="mx-auto mt-20 max-w-page px-4">
        <h2 className="font-cond text-[32px] font-bold">它在解什麼問題</h2>
        <div className="mt-6 grid gap-8 lg:grid-cols-[1.1fr_0.9fr]">
          <div className="max-w-prose space-y-4 text-[16px] leading-8">
            <p>
              不是「讓跨鏈更快」。也不是「把交易藏起來」。是：這筆單反正已經被看見了，那就在被看見的這段時間先定好價。落地時若池子被操作，交易根本不進那個池子。
            </p>
            <p>
              攻擊沒有被禁止。攻擊變成虧本。同一套機器人，沒保護賺 329 USDC，有 Landfall 虧 59 USDC。重複三次，累積再虧 178 USDC。
            </p>
            <p>使用者多拿到 419 bps 的輸出。延遲是 0，因為保護用的是橋本來就要花的飛行時間。</p>
          </div>
          <aside className="bg-ink p-6 text-paper">
            <p className="font-cond text-[26px] font-semibold leading-tight">
              攻擊不是被嚇跑。是被做成賠錢生意。
            </p>
            <p className="mt-4 text-[15px] leading-7 text-paper/80">
              攔截之後，PoolManager 的成交量是 0。攻擊者手上是脫離市場的倉位，只能賣回一個需求沒變的池子，再付兩次手續費。
            </p>
          </aside>
        </div>
      </section>

      <section className="mx-auto mt-20 max-w-page px-4">
        <h2 className="font-cond text-[32px] font-bold">為什麼這題有機會得獎</h2>
        <div className="mt-6 max-w-prose space-y-4 text-[16px] leading-8">
          <p>
            這是 UHI10 Hookathon 的 Fair Flow Frontier，同時走 Across 贊助賽道。評審要看的不是又一個動態手續費 hook，是「流動本身公不公平」。
          </p>
          <p>
            跨鏈到達剛好踩在這個縫上：公告無法拿掉，延遲無法消滅，受害金額夠大。Landfall 沒有假裝能加密 Across message，而是把公告當成定價輸入。
          </p>
          <p>
            機制有一個容易做錯的細節：判斷「有沒有被搶跑」要比落地當下的 60 秒平均價，不能只比起飛時的鎖定價。市場自己走，和有人推池子，不是同一件事。弄混了，順風會把夾心掩蓋掉。
          </p>
          <p>
            證據也齊。比較測試、對抗測試、48 萬次不變量、穩定狀態 gas 44 477（低於 60k 預算）。測試裡的 PoolManager 是 Uniswap 真貨，倉庫裡沒有假的管理員。沒做完的事（測試網部署、覆蓋率）也寫在明處。
          </p>
        </div>
      </section>

      <section className="mx-auto mt-20 max-w-page px-4 pb-8">
        <h2 className="font-cond text-[32px] font-bold">這對誰有用</h2>
        <ul className="mt-6 grid gap-6 md:grid-cols-2">
          {[
            {
              who: '要跨鏈再換幣的人',
              how: '你不必自己懂 MEV。只要這筆到達有登記，落地時價錢被鎖住。被夾的時候，差價由金庫扛，不是由你扛。',
            },
            {
              who: 'Across relayer',
              how: '目的地執行不必再當三明治的夾心餡。registerFor 讓 relayer 代付保證金，使用者在 B 鏈可以完全不發交易。',
            },
            {
              who: '池子裡的 LP',
              how: '保費七成捐進池子。攻擊者若還硬做，手續費也落在 LP。金庫不是來跟 LP 搶流的。',
            },
            {
              who: '之後做類似保護的人',
              how: '公平價對鎖定價、放棄而不是把池子卡住、用債權而不是臨時轉帳，這些決定都寫在 DECISIONS.md。',
            },
          ].map((row) => (
            <li key={row.who} className="border-t hairline pt-4">
              <p className="font-medium">{row.who}</p>
              <p className="mt-2 text-[15px] leading-7 text-depth">{row.how}</p>
            </li>
          ))}
        </ul>
        <p className="mt-10 text-[15px] text-depth">
          下一頁用圖把飛行、選路、解鎖週期走一遍。要自己發交易，看
          <Link to="/fire" className="underline decoration-depth/40 underline-offset-4">
            上鏈
          </Link>
          。數學和程式各佔一頁。
        </p>
      </section>
    </main>
  )
}
