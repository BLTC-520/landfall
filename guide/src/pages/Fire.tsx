import { Link } from 'react-router-dom'
import { FireActivity } from '../components/diagrams/FireActivity'
import { FireModes } from '../components/diagrams/FireModes'

export function FirePage() {
  return (
    <main className="mx-auto w-full max-w-page min-w-0 px-4 py-10 [overflow-wrap:break-word]">
      <header className="max-w-prose min-w-0">
        <h1 className="max-w-full font-cond text-[32px] font-bold leading-[1.18] break-words md:text-[48px]">
          你不是在發一筆跨鏈交易
        </h1>
        <p className="mt-4 text-[17px] leading-8">
          Landfall 自己不過橋。Across 搬錢。目的地的 hook 只負責鎖價和選路。真的開火是三個角色、兩條鏈、一次回呼。
        </p>
      </header>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">倉庫現在在發什麼</h2>
        <p>
          評審儀表按空白鍵，不會叫錢包。它只通知本機控制 API。scripts/demo.mjs 再對一個 RPC
          連續廣播八筆 Foundry script。預設是 Anvil 的 8545。
        </p>
        <p>
          那八筆是真的回執，飛行是假裝的。deposit() 和 land*() 共用同一個 MockSpokePool，destinationChainId
          就是 block.chainid。落地用的 relayHash 是 keccak(DEMO_SALT)，不是存款函式算出來的那一把。Mock
          對沒登記過的雜湊會放行，所以存款是給飛行追蹤器看的公告。
        </p>
      </section>

      <section className="mt-10">
        <FireActivity />
      </section>

      <section className="mt-12">
        <FireModes />
      </section>

      <section className="mt-12 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">兩把雜湊要對上</h2>
        <p>
          Across 有自己的存款身份。Landfall 有 relayHash。它們不會自動是同一件事。登記和 fill 之前，兩邊必須先講好：
        </p>
        <pre className="max-w-full overflow-x-auto bg-ink p-4 text-[12px] leading-6 text-paper">
          <code>{`relayHash = keccak256(abi.encode(
  originChainId,
  depositId,
  destHandler,
  destPoolKey,
  zeroForOne,
  notional
))`}</code>
        </pre>
        <p>
          同一把寫進 A 鏈 message 裡的 Instruction，同一把拿去 B 鏈 register，同一把在 fill 時原樣重放。今天 demo
          用 keccak(DEMO_SALT) 沒問題，因為只有一台機器。那不是跨鏈綁定。
        </p>
      </section>

      <section className="mt-12">
        <h2 className="font-cond text-[28px] font-bold">誰簽名</h2>
        <ul className="mt-6 grid gap-0 md:grid-cols-3">
          {[
            {
              t: '使用者',
              d: '只簽 A 鏈的 depositV3。B 鏈可以完全不發交易。收款人寫在 Across message 裡，不是寫在 register 裡。',
            },
            {
              t: '登記人',
              d: '任何人。使用者、relayer、或幫手。付保證金和保費，換到鎖定價。只能決定誰拿回保證金。',
            },
            {
              t: 'Relayer',
              d: 'Across 或你的 mock。在 B 鏈墊輸出幣、填單、拿回本金。Handler 換失敗時必須把幣轉給 fallback，不能卡住。',
            },
          ].map((item) => (
            <li key={item.t} className="border-t hairline py-5 md:border-l md:border-t-0 md:px-5 md:first:border-l-0">
              <p className="font-medium">{item.t}</p>
              <p className="mt-2 text-[15px] leading-7 text-depth">{item.d}</p>
            </li>
          ))}
        </ul>
      </section>

      <section className="mt-12 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">指令</h2>
        <p>一台 Anvil，現在就能跑：</p>
        <pre className="max-w-full overflow-x-auto bg-ink p-4 text-[12px] leading-6 text-paper">
          <code>{`cd frontend && npm install && npm run demo
# 瀏覽器按空白鍵
# 或不開畫面：node ../scripts/demo.mjs --no-serve`}</code>
        </pre>
        <p>測試網只負責把 hook 裝上去。它不會重跑那八步比較劇本：</p>
        <pre className="max-w-full overflow-x-auto bg-ink p-4 text-[12px] leading-6 text-paper">
          <code>{`cp .env.example .env
./scripts/deploy-testnet.sh`}</code>
        </pre>
        <p>
          裝好之後，起源鏈打 depositV3（recipient 是目的地 Handler），飛行中在目的地 register，再等 fill。選路的細節在
          <Link to="/flow" className="underline decoration-depth/40 underline-offset-4">
            流程
          </Link>
          。還缺的部署環境寫在
          <Link to="/next" className="underline decoration-depth/40 underline-offset-4">
            還差什麼
          </Link>
          。
        </p>
      </section>
    </main>
  )
}
