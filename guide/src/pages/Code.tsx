import { useState } from 'react'

const STEPS = [
  {
    file: '先看地圖',
    title: '倉庫裡誰是主角',
    speak: '不要從第 1 行開始往下讀。先知道哪些檔案是你們寫的，哪些是 Uniswap 借來的。',
    detail:
      'contracts/src 底下，真正的產品是七個檔案：ILandfall（名詞）、PriceMath、PremiumMath、VolEMA、LandfallReserve、LandfallHandler、LandfallHook。libraries/BaseHook 只是為了不要把整個 v4-periphery 拖進來。frontend 是給評審看的儀表，不是產品本身。',
    code: `landfall/
  contracts/src/
    interfaces/ILandfall.sol     名詞：路徑、狀態、事件
    libraries/PriceMath.sol      報價、偏差、鎖定用哪側
    PremiumMath.sol              保費、θ、整數平方根
    VolEMA.sol                   60 秒平均 + 波動
    LandfallReserve.sol          金庫（債權）
    LandfallHandler.sol          Across 落地入口
    LandfallHook.sol             登記、選路、攔截、補差
  contracts/test/                單元 / 整合 / 對抗 / 不變量 / 比較
  frontend/                      評審儀表，讀真實交易回執`,
  },
  {
    file: 'ILandfall.sol',
    title: '先把名詞釘死',
    speak: '一筆跨鏈單在合約裡叫 Arrival。它只有四種狀態：沒有、已登記、已落地、已過期。不能跳著走。',
    detail:
      'Path 只有直通、攔截、放棄。DeclineReason 多了一個 StaleOracle，因為「算不出 60 秒平均」跟「管理者關掉」不是同一件事。Arrival 故意沒有收款人欄位。誰能領錢，由 Across message 決定。',
    code: `enum Path { PassThrough, Intercept, Decline }
enum Status { None, Registered, Landed, Expired }

struct Arrival {
    PoolId poolId;
    address registrant;   // 只決定誰拿回保證金
    bool zeroForOne;
    uint16 bandBps;
    Status status;
    uint32 landBy;
    uint128 notional;     // 預期輸入
    uint128 exposure;     // 對金庫的承諾，輸出幣單位
    uint160 lockedSqrtPriceX96;
    uint96 bond;
    uint128 premium;
    uint16 thetaBps;
}`,
  },
  {
    file: 'PriceMath.sol',
    title: '價格怎麼加減',
    speak: '這裡沒有池子、沒有手續費。只回答：在這個平方根價格下，這麼多輸入能換成多少輸出。以及兩個價格差了多少 bps。',
    detail:
      'quote 拆成兩次 mulDiv，避免先平方爆掉。adverseBps 會看方向：賣 token0 時價格變低才是壞事。favourableSnapshot 在登記時選 spot 和 TWAP 裡對使用者比較好的那邊。有人想在登記前先推池子，只會把鎖定價推得對使用者更好。',
    code: `function quote(uint256 amountIn, uint160 sqrtPriceX96, bool zeroForOne)
    internal pure returns (uint256 amountOut)
{
    if (zeroForOne) {
        uint256 t = FullMath.mulDiv(amountIn, uint256(sqrtPriceX96), Q96);
        amountOut = FullMath.mulDiv(t, uint256(sqrtPriceX96), Q96);
    } else {
        uint256 t = FullMath.mulDiv(amountIn, Q96, uint256(sqrtPriceX96));
        amountOut = FullMath.mulDiv(t, Q96, uint256(sqrtPriceX96));
    }
}`,
  },
  {
    file: 'PremiumMath.sol',
    title: '保費與 θ',
    speak: '純算術，不碰儲存。保費是 max(保底, 本金 × k × σ × √T)。平方根用巴比倫法，結果是向下取整的整數。',
    detail:
      'θ 的上限是 band 的 4/5，而且最後才夾上限。這樣即使有人把最小 θ 設太大，也不會出現「門比走廊寬」。MVP 用固定 15 bps，同一個夾法仍然生效。',
    code: `function premium(...) internal pure returns (uint256) {
    uint256 floor_ = (notional * minPremiumBps) / BPS;
    uint256 p = (notional * kWad) / WAD;
    p = (p * sigmaWad) / WAD;
    p = (p * sqrtTimeWad(tSeconds)) / WAD;
    return p > floor_ ? p : floor_;
}`,
  },
  {
    file: 'VolEMA.sol',
    title: '自己養一本行情筆記',
    speak: 'v4 池子不送 oracle。Hook 每次 swap 前寫一筆 tick。之後用這本筆記算 60 秒平均，也算波動。',
    detail:
      'consult 不會因為 256 格在 60 秒內被填滿就炸掉，它改用實際覆蓋到的窗口。真正太薄（少於 20 秒）才回傳不新鮮，落地時放棄。_binarySearch 在環上找目標時間，覆蓋率報告說這一段是最該補測試的地方。',
    code: `function write(State storage self, int24 tick, uint32 nowTs) internal {
    if (last.blockTimestamp == nowTs) return; // 同一格不重寫
    next.tickCumulative = last.tickCumulative
        + int56(tick) * int56(uint56(delta));
}

function consult(...) returns (int24 meanTick, uint32 actualWindow) {
    actualWindow = desiredWindow < available ? desiredWindow : available;
    meanTick = int24((cumNow - cumThen) / actualWindow);
}`,
  },
  {
    file: 'LandfallReserve.sol',
    title: '金庫只認債權',
    speak: '能用來保護的錢，是 PoolManager 裡的 ERC-6909 債權。外面多出來的 ERC20 叫閒置，要 convertToClaims 才算數。',
    detail:
      '早先用 ERC20 補差，Path A 多花 168k gas。改成 burn 一筆債權之後，穩定狀態開銷掉到 44k。withdraw 和 swapOnPool 都會先問 hook：抽走之後，剩下的還夠不夠覆蓋已承諾的 band。不夠就 WouldBreakSolvency。',
    code: `function inventory(Currency currency) public view returns (uint256) {
    return poolManager.balanceOf(address(this), currency.toId());
}

function _assertRemainsSolvent(Currency currency, uint256 leaving) {
    if (held - leaving < committed) revert WouldBreakSolvency(...);
}`,
  },
  {
    file: 'LandfallHandler.sol',
    title: 'Across 敲的那扇門',
    speak: 'SpokePool 填完單，會呼叫 handleV3AcrossMessage。這裡解出 Instruction，自己再叫 executeSwap。',
    detail:
      '用 try/catch 包住目的地動作。換失敗不能把錢卡在 Handler 裡，否則 relayer 也拿不回墊款。失敗就轉給 fallbackRecipient。unlockCallback 裡才真正 swap，hookData 只帶 relayHash。最後轉帳給 ix.recipient，不是登記人。',
    code: `function handleV3AcrossMessage(...) external {
    if (msg.sender != spokePool) revert NotSpokePool();
    Instruction memory ix = abi.decode(message, (Instruction));
    try this.executeSwap(tokenSent, amount, ix) returns (uint256 amountOut) {
        emit Landed(ix.relayHash, ix.recipient, amount, amountOut);
    } catch (bytes memory reason) {
        IERC20Minimal(tokenSent).transfer(to, amount);
        emit FellBack(...);
    }
}`,
  },
  {
    file: 'LandfallHook.sol · register',
    title: '飛行途中鎖價',
    speak: '任何人都能登記。付保證金（ETH）和保費（輸入幣）。做的事情：算鎖定價、算 θ、算對金庫的承諾、寫下 Arrival。',
    detail:
      '鎖定價用 favourableSnapshot。承諾用「扣過 LP 費之後的鎖定輸出 × band」。金庫存量不夠就整筆 revert，這是登記路徑，revert 是對的。每個區塊同一個人最多登 8 筆，防止有人灌爆承諾。registerFor 只是同函式的別名，方便 relayer 閱讀。',
    code: `function register(bytes32 relayHash, RegisterParams calldata p) public payable {
    if (arrivals[relayHash].status != Status.None) revert AlreadyRegistered();
    Quote memory q = _quote(id, p);
    if (committed + q.exposure > reserve.inventory(outC))
        revert InsufficientReserveCapacity();
    arrivals[relayHash] = Arrival({ ..., lockedSqrtPriceX96: q.locked, ... });
}`,
  },
  {
    file: 'LandfallHook.sol · beforeSwap',
    title: '每一次 swap 都會經過這裡',
    speak: '管理員保證只有自己叫得動。先寫 oracle，再問：這是不是一筆受信任 Handler 帶來的落地單？',
    detail:
      '不是，就回 ZERO_DELTA，池子當普通交易做。是，才進 _land。熱路徑不 revert。emergencyDisabled、oracle 不新鮮、對不上 pool 或方向、過了 landBy，都當普通交易。',
    code: `function beforeSwap(...) external onlyPoolManager {
    _oracle[id].write(tick, uint32(block.timestamp));
    bytes32 relayHash = _identifyLanding(sender, id, params, hookData);
    if (relayHash == bytes32(0)) {
        return (selector, ZERO_DELTA, 0);
    }
    return _land(relayHash, key, id, params, spot, tick, lpFee);
}`,
  },
  {
    file: 'LandfallHook.sol · _resolve',
    title: '四道門，固定順序',
    speak: '先問直通的錢夠不夠，再問鎖定價是不是荒唐，再量現價對公平價壞了多少，最後才問攔截的錢夠不夠。',
    detail:
      '如果先用攔截所需的整筆庫存當門檻，乾淨的池子也會被放棄，明明補一點 band 就好。available 是「庫存減去別人的承諾」，不是整鍋庫存。這樣攔截抽走一大筆之後，其他還在飛的單仍然有 band 可領。',
    code: `if (available < band) return Decline / InsufficientReserve;
if (favourable > 3 * band) return Decline / FavourablePriceMove;
if (adverse <= theta) return PassThrough;
if (lockedOut > available) return Decline / InsufficientReserve;
return Intercept;`,
  },
  {
    file: 'LandfallHook.sol · _intercept',
    title: '攔截：池子成交量變成 0',
    speak: '這是 Uniswap v4 的自訂曲線寫法。Hook 回報「我已經把這筆輸入吃下、也會把輸出給出去」，管理員就把 amountToSwap 設成 0。',
    detail:
      '實作是：燒掉金庫的輸出債權（使用者要拿走的幣），鑄入金庫的輸入債權（使用者付進來的幣）。兩邊都在管理員帳本裡完成，不依賴管理員口袋裡剛好有沒有輸入幣。然後發出 Intercepted。',
    code: `poolManager.burn(address(reserve), outC.toId(), amountOut);
poolManager.mint(address(reserve), inC.toId(), amountIn);
return toBeforeSwapDelta(+amountIn, -amountOut);`,
  },
  {
    file: 'LandfallHook.sol · afterSwap',
    title: '直通之後補差',
    speak: '只有 Path A 會在 beforeSwap 把 relayHash 寫進暫存。afterSwap 讀出來，比較實際輸出和鎖定輸出。',
    detail:
      '少了就 burn 金庫債權補給使用者，多了就 mint 收回。兩邊都切在 band，再切在 available。保證金不在這裡退，claimBond 另外拉，省下熱路徑一次昂貴的空白寫入。',
    code: `if (realisedOut < lockedOut) {
    shortfall = min(lockedOut - realisedOut, band, available);
    poolManager.burn(address(reserve), outC.toId(), shortfall);
} else if (realisedOut > lockedOut) {
    surplus = min(realisedOut - lockedOut, band);
    poolManager.mint(address(reserve), outC.toId(), surplus);
}`,
  },
  {
    file: '比較測試與 Demo',
    title: '怎麼證明這不是故事',
    speak: 'test_Comparative 建兩個池，差別只有有沒有裝 hook。同一隻 SandwichBot、同一格、同一筆 10 000 USDC。',
    detail:
      '機器人先買 60 000 USDC 的 WETH，等兩筆單都落地，再全部賣回。盈虧只看它的 USDC 餘額變化。沒保護必須賺錢（證明機器人沒壞），有保護必須虧錢，使用者至少好 30 bps。npm run demo 則是在真的 Anvil 鏈上重放同一套，前端讀交易雜湊，畫面上沒有寫死的數字。',
    code: `assertGt(attackerPnL_unprotected, 0);   // 對照組：夾心真的賺
assertLt(attackerPnL_protected, 0);     // 標題：現在虧
assertGe(improvementBps, 30);           // 使用者至少好 30 bps
assertEq(path, Path.Intercept);         // 而且是因為攔截`,
  },
] as const

export function CodePage() {
  const [i, setI] = useState(0)
  const step = STEPS[i]

  return (
    <main className="mx-auto max-w-page px-4 py-10">
      <header className="max-w-prose">
        <h1 className="font-cond text-[40px] font-bold leading-[1.12] md:text-[48px]">程式從頭走到尾</h1>
        <p className="mt-4 text-[17px] leading-8">
          下面 13 步按「一筆單真正經過的順序」排，不是按檔案名稱字母順序。現有原始碼沒有被改過。
        </p>
      </header>

      <div className="mt-8 grid gap-8 lg:grid-cols-[240px_minmax(0,1fr)]">
        <ol className="lg:sticky lg:top-20 lg:self-start">
          {STEPS.map((s, idx) => (
            <li key={s.title} className="border-t hairline">
              <button
                type="button"
                onClick={() => setI(idx)}
                className={`w-full py-2.5 text-left text-[14px] ${i === idx ? 'text-ink font-medium' : 'text-depth'}`}
              >
                <span className="tnum mr-2 text-[12px]">{String(idx + 1).padStart(2, '0')}</span>
                {s.title}
              </button>
            </li>
          ))}
        </ol>

        <article>
          <p className="font-mono text-[12px] text-depth">{step.file}</p>
          <h2 className="mt-1 font-cond text-[32px] font-bold">{step.title}</h2>
          <p className="mt-4 max-w-prose text-[17px] leading-8">{step.speak}</p>
          <p className="mt-3 max-w-prose text-[15px] leading-7 text-depth">{step.detail}</p>
          <pre className="mt-6 overflow-x-auto bg-ink p-4 text-[12px] leading-6 text-paper">
            <code>{step.code}</code>
          </pre>
          <div className="mt-6 flex gap-2">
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
              onClick={() => setI((n) => Math.min(STEPS.length - 1, n + 1))}
            >
              下一步
            </button>
          </div>
        </article>
      </div>
    </main>
  )
}
