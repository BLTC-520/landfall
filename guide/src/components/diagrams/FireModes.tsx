import { useState } from 'react'

const MODES = [
  {
    id: 'one',
    title: '一台 Anvil',
    chains: '一條 EVM',
    across: 'MockSpokePool，存款和填單同一個合約',
    time: 'evm_increaseTime 假裝在飛',
    exists: '已經有。frontend 裡 npm run demo。',
    body: '八筆真實廣播，一個 RPC。瀏覽器不簽名。不要把 DEMO_RPC 指到公共 Sepolia：腳本會呼叫 evm_increaseTime，公共節點沒有這個作弊碼。Demo.s.sol 還會自己再部署一套 PoolManager 和假代幣，那不是 live Uniswap。',
  },
  {
    id: 'two',
    title: '兩台 Anvil',
    chains: '兩條本地 EVM',
    across: '兩邊各一個 mock，中間是你的轉發腳本',
    time: '真的等，或只在 B 鏈快轉',
    exists: '倉庫還沒寫這個啟動器。',
    body: '這才是「Anvil 可是要跨鏈」的意思。A 鏈只負責 deposit。B 鏈裝完整的 Landfall。腳本聽到 V3FundsDeposited，把同一段 message 拿到 B 鏈 fillRelay。register 必須是 B 鏈上的交易。',
  },
  {
    id: 'live',
    title: '測試網',
    chains: 'Sepolia 對 Base Sepolia，或反過來',
    across: '真的 SpokePool，加上公共 relayer 或自己填',
    time: '牆上的 60 到 180 秒',
    exists: 'Deploy.s.sol 在。八步劇本不在。',
    body: '先在目的地跑 ./scripts/deploy-testnet.sh，hook 低 14 位必須是 0x10CC。起源鏈打真的 depositV3。飛行中在目的地 register。然後等 relayer，或把自己設成 exclusiveRelayer 自己填。不要用 Demo.s.sol。',
  },
] as const

export function FireModes() {
  const [i, setI] = useState(0)
  const mode = MODES[i]

  return (
    <figure className="min-w-0 border hairline">
      <div className="border-b hairline px-4 py-3">
        <figcaption className="font-cond text-[20px] font-semibold">三種開火方式</figcaption>
        <p className="mt-1 text-[14px] text-depth">機制不變。變的是誰扮演 Across，還有時間是不是真的。</p>
      </div>

      <svg viewBox="0 0 760 200" className="hidden w-full bg-paper md:block" role="img" aria-label="三種開火拓撲">
        {i === 0 && <OneAnvil />}
        {i === 1 && <TwoAnvil />}
        {i === 2 && <LiveNets />}
      </svg>

      <div className="grid gap-4 border-t hairline px-4 py-4 md:grid-cols-[220px_minmax(0,1fr)]">
        <ol className="flex flex-wrap gap-2 md:flex-col md:gap-0">
          {MODES.map((m, idx) => (
            <li key={m.id} className="md:border-t md:hairline md:first:border-t-0">
              <button
                type="button"
                onClick={() => setI(idx)}
                className={`px-3 py-1 text-[13px] md:w-full md:px-0 md:py-2.5 md:text-left md:text-[14px] ${
                  i === idx ? 'bg-ink text-paper md:bg-transparent md:font-medium md:text-ink' : 'border hairline text-depth md:border-0'
                }`}
              >
                {m.title}
              </button>
            </li>
          ))}
        </ol>
        <div>
          <p className="font-cond text-[26px] font-semibold leading-tight">{mode.title}</p>
          <dl className="mt-4 grid gap-3 sm:grid-cols-2">
            <div>
              <dt className="text-[13px] text-depth">鏈</dt>
              <dd className="mt-1 text-[15px] leading-6">{mode.chains}</dd>
            </div>
            <div>
              <dt className="text-[13px] text-depth">Across 是誰</dt>
              <dd className="mt-1 text-[15px] leading-6">{mode.across}</dd>
            </div>
            <div>
              <dt className="text-[13px] text-depth">飛行時間</dt>
              <dd className="mt-1 text-[15px] leading-6">{mode.time}</dd>
            </div>
            <div>
              <dt className="text-[13px] text-depth">倉庫裡有沒有</dt>
              <dd className="mt-1 text-[15px] leading-6">{mode.exists}</dd>
            </div>
          </dl>
          <p className="mt-4 max-w-prose text-[15px] leading-7">{mode.body}</p>
        </div>
      </div>
    </figure>
  )
}

function OneAnvil() {
  return (
    <g>
      <rect x="180" y="40" width="400" height="120" fill="#d8e6ee" stroke="#13323f" />
      <text x="380" y="78" textAnchor="middle" fontSize="16" fill="#13323f" fontFamily="IBM Plex Sans Condensed">
        Anvil :8545
      </text>
      <text x="380" y="104" textAnchor="middle" fontSize="13" fill="#13323f" fontFamily="IBM Plex Sans">
        deposit · register · fill 都在這裡
      </text>
      <text x="380" y="128" textAnchor="middle" fontSize="12" fill="#3e7a8c" fontFamily="IBM Plex Sans">
        時鐘作弊就是橋
      </text>
    </g>
  )
}

function TwoAnvil() {
  return (
    <g>
      <rect x="48" y="44" width="250" height="112" fill="#d8e6ee" stroke="#13323f" />
      <text x="173" y="90" textAnchor="middle" fontSize="15" fill="#13323f" fontFamily="IBM Plex Sans Condensed">
        Anvil A :8545
      </text>
      <text x="173" y="114" textAnchor="middle" fontSize="12" fill="#13323f" fontFamily="IBM Plex Sans">
        只做 deposit
      </text>

      <line x1="298" y1="100" x2="462" y2="100" stroke="#c8462f" strokeDasharray="5 4" strokeWidth="1.5" />
      <text x="380" y="88" textAnchor="middle" fontSize="11" fill="#c8462f" fontFamily="IBM Plex Sans">
        你的轉發腳本
      </text>

      <rect x="462" y="44" width="250" height="112" fill="#d8e6ee" stroke="#13323f" />
      <text x="587" y="90" textAnchor="middle" fontSize="15" fill="#13323f" fontFamily="IBM Plex Sans Condensed">
        Anvil B :8546
      </text>
      <text x="587" y="114" textAnchor="middle" fontSize="12" fill="#13323f" fontFamily="IBM Plex Sans">
        register · fill · hook
      </text>
    </g>
  )
}

function LiveNets() {
  return (
    <g>
      <rect x="48" y="44" width="250" height="112" fill="#d8e6ee" stroke="#13323f" />
      <text x="173" y="90" textAnchor="middle" fontSize="15" fill="#13323f" fontFamily="IBM Plex Sans Condensed">
        Sepolia
      </text>
      <text x="173" y="114" textAnchor="middle" fontSize="12" fill="#13323f" fontFamily="IBM Plex Sans">
        真的 SpokePool.depositV3
      </text>

      <line x1="298" y1="100" x2="462" y2="100" stroke="#13323f" strokeWidth="1.5" />
      <text x="380" y="88" textAnchor="middle" fontSize="11" fill="#13323f" fontFamily="IBM Plex Sans">
        Across relayer
      </text>

      <rect x="462" y="44" width="250" height="112" fill="#d8e6ee" stroke="#13323f" />
      <text x="587" y="90" textAnchor="middle" fontSize="15" fill="#13323f" fontFamily="IBM Plex Sans Condensed">
        Base Sepolia
      </text>
      <text x="587" y="114" textAnchor="middle" fontSize="12" fill="#13323f" fontFamily="IBM Plex Sans">
        真的 PoolManager + Landfall
      </text>
    </g>
  )
}
