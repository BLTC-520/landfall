import { Link } from 'react-router-dom'
import { FlightFlow } from '../components/diagrams/FlightFlow'
import { PathDecision } from '../components/diagrams/PathDecision'
import { UnlockCycle } from '../components/diagrams/UnlockCycle'

export function FlowPage() {
  return (
    <main className="mx-auto max-w-page px-4 py-10">
      <header className="max-w-prose">
        <h1 className="font-cond text-[40px] font-bold leading-[1.12] md:text-[48px]">系統怎麼走完一趟</h1>
        <p className="mt-4 text-[17px] leading-8">
          先不要看函式名稱。把它想成一架飛機：起飛前公開航班表，飛行途中鎖定降落跑道，落地時看跑道有沒有被臨時改過。
        </p>
      </header>

      <section className="mt-10">
        <FlightFlow />
      </section>

      <section className="mt-8 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">三個合約，三件不同的事</h2>
        <p>
          <strong>Hook</strong> 掛在 Uniswap 池子上。每次有人 swap，管理員都會先問它。它記得哪些跨鏈單還在飛、現在該不該保護、金庫已經答應了多少。
        </p>
        <p>
          <strong>Reserve</strong> 是金庫。真正拿得出手的庫存，是 PoolManager 帳本上的 ERC-6909 債權，不是隨便放在合約裡的 ERC20。Hook 可以搬這些債權，但不能把它們提到任意地址。
        </p>
        <p>
          <strong>Handler</strong> 是 Across 在 B 鏈的落點。它負責真正下單，並把幣轉給 message 裡解出來的收款人。它碰不到金庫。
        </p>
        <p>這三個角色互相看緊：能觸發落地的人，領不走金庫；能搬金庫債權的人，指定不了收款人。</p>
      </section>

      <section className="mt-12">
        <PathDecision />
      </section>

      <section className="mt-12">
        <UnlockCycle />
      </section>

      <section className="mt-12 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">失敗時怎麼收場</h2>
        <p>設計原則只有一句：可以少保護，不能把池子弄壞。所以熱路徑上幾乎不 revert，而是改走普通 v4 swap，並在事件裡寫原因。</p>
        <ul className="space-y-3">
          <li>金庫連 band 都付不起，或付不起整筆攔截：放棄。</li>
          <li>現價比鎖定價好超過 3 倍 band：當成鎖定過期，放棄，好處留給使用者。</li>
          <li>60 秒平均算不出來：放棄。沒有訊號就不要猜。</li>
          <li>超過 landBy 才到：不當作成為落地，單會過期，保證金罰沒。</li>
          <li>不信任的合約拿別人的 relayHash 來 swap：當成普通交易，金庫一毛都不出。</li>
        </ul>
      </section>

      <section className="mt-12 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">真的要發交易的時候</h2>
        <p>
          上面是合約裡的路徑。按空白鍵實際廣播什麼、為什麼一台 Anvil 不算跨鏈、測試網該打哪幾筆，寫在
          <Link to="/fire" className="underline decoration-depth/40 underline-offset-4">
            上鏈
          </Link>
          。
        </p>
      </section>
    </main>
  )
}
