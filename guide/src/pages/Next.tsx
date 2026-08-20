import { Link } from 'react-router-dom'

export function NextPage() {
  return (
    <main className="mx-auto max-w-page px-4 py-10">
      <header className="max-w-prose">
        <h1 className="font-cond text-[40px] font-bold leading-[1.12] md:text-[48px]">現在還差什麼</h1>
        <p className="mt-4 text-[17px] leading-8">
          合約、測試、本地 demo、前端儀表都在。卡住的兩件事是環境，不是設計還沒想完。下面按「該先做誰」排。
        </p>
      </header>

      <section className="mt-10 border hairline p-5">
        <h2 className="font-cond text-[28px] font-bold">測試網還沒部署</h2>
        <p className="mt-3 max-w-prose text-[16px] leading-8">
          建構環境出不去 JSON-RPC，公共 Sepolia / Base Sepolia 會 403，也沒有已儲值的部署鑰匙。所以沒有驗證過的鏈上合約，也沒有測試網回執。Fork 測試已經寫好，沒有 RPC 時會顯示 SKIP，不會假裝通過。
        </p>
        <p className="mt-3 max-w-prose text-[16px] leading-8">
          倉庫根目錄已有 scripts/deploy-testnet.sh。它會先跑完整測試、檢查兩條鏈的 RPC 與餘額、打開 fork 層，再廣播。底層仍是 script/Deploy.s.sol：挖 CREATE2 salt、兩條鏈同一個 hook 地址、預熱 oracle、注資金庫、寫出前端要讀的 JSON。
        </p>
        <pre className="mt-5 overflow-x-auto bg-ink p-4 text-[12px] leading-6 text-paper">
          <code>{`cp .env.example .env    # 填 RPC、鑰匙、Etherscan key
./scripts/deploy-testnet.sh`}</code>
        </pre>
      </section>

      <section className="mt-8 border hairline p-5">
        <h2 className="font-cond text-[28px] font-bold">覆蓋率還沒到 95%</h2>
        <p className="mt-3 max-w-prose text-[16px] leading-8">
          Hook 行覆蓋 79.7%。函數覆蓋其實已經 93%。真正有正確性風險的缺口在 VolEMA._binarySearch 的環繞與內插。公平價從這裡來，搶跑訊號也從這裡來。
        </p>
        <p className="mt-3 max-w-prose text-[16px] leading-8">
          該做的是：對參考 TWAP 做差分 fuzz，把環形緩衝逼過 256 格，亂時間戳、亂 tick。大概半天。Handler 各錯誤選擇子、Reserve 直接打 unlockCallback，是次要的。
        </p>
      </section>

      <section className="mt-8 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">做了會更好，但刻意沒做</h2>
        <p>這些是範圍邊界，不是爛尾。README 的 Out of scope 寫過。</p>
        <ul className="space-y-3">
          <li>
            <strong>LandfallRebalancer。</strong>跨鏈再平衡金庫。會讓 Landfall 不但消費 Across 訊息，也生產 Across 訊息。是 Across 賽道上最強的延伸故事。現在 unwind 是人工、同步的 swapOnPool。
          </li>
          <li>
            <strong>鏈上驗證 A 鏈存款真的存在。</strong>現在用保證金當經濟替代。假的 relayHash 付了保證金也能登記，過期會被罰沒。有測試明確主張這個限制。
          </li>
          <li>
            <strong>LP 出資的 ERC-4626 金庫。</strong>現在是部署時灌錢。沒有份額、沒有排隊。
          </li>
          <li>
            <strong>exactOutput 攔截、多跳路徑、原生 ETH 池。</strong>原生幣直接拒絕，避免做一半。
          </li>
          <li>
            <strong>依實際結果調整 k 和 θ。</strong>變數 θ 的支架在，預設關。
          </li>
        </ul>
      </section>

      <section className="mt-10 max-w-prose space-y-4 text-[16px] leading-8">
        <h2 className="font-cond text-[28px] font-bold">你現在就能做的事</h2>
        <ol className="space-y-3">
          <li>在 contracts 跑 forge test --match-test test_Comparative -vv，自己看四個標題數字。</li>
          <li>
            在 frontend 跑 npm install && npm run demo，用本機鏈看儀表。空白鍵實際廣播什麼，看
            <Link to="/fire" className="underline decoration-depth/40 underline-offset-4">
              上鏈
            </Link>
            。
          </li>
          <li>準備一組 Sepolia RPC 和有錢的鑰匙，按上面的腳本部署。</li>
          <li>若要補正確性，先寫 VolEMA 的差分 fuzz，再談別的功能。</li>
        </ol>
        <p className="text-depth">
          環境備註：這個箱子沒有預裝 Foundry，soliditylang 的二進位清單也被擋。solc 是從 GitHub releases 放進 ~/.svm 的。不要把 foundry.toml 的兩個編譯設定合併，hook 會超過 24 576 位元組。
        </p>
      </section>
    </main>
  )
}
