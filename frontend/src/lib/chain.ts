import {
  createPublicClient,
  http,
  parseAbi,
  parseAbiItem,
  type Address,
  type Hash,
  type PublicClient,
} from 'viem'

/**
 * Frontend PRD 6: no backend. Read directly from RPC with viem, decode logs, derive state.
 *
 * The RPC endpoint is configurable so the same build serves a local Anvil chain (the default,
 * used by `npm run demo`) and a public testnet. Nothing here fabricates a value: if the chain
 * is unreachable the panels render `awaiting chain`, per frontend PRD 10.
 */
export const RPC_URL: string =
  (import.meta.env.VITE_RPC_URL as string | undefined) ?? 'http://127.0.0.1:8545'

export const EXPLORER_BASE: Record<number, string> = {
  11155111: 'https://sepolia.etherscan.io',
  84532: 'https://sepolia.basescan.org',
  1301: 'https://sepolia.uniscan.xyz',
}

export interface Deployment {
  chainId: number
  poolManager: Address
  hook: Address
  reserve: Address
  handler: Address
  spokePool: Address
  token0: Address
  token1: Address
  fee: number
  tickSpacing: number
  poolId: Hash
  salt?: Hash
  /** Present for the plainly-hookless control pool used by the Race section. */
  plainPoolId?: Hash
  /** Human labels so the UI does not have to guess. */
  token0Symbol?: string
  token1Symbol?: string
  token0Decimals?: number
  token1Decimals?: number
}

export function makeClient(url: string = RPC_URL): PublicClient {
  return createPublicClient({ transport: http(url, { retryCount: 1, timeout: 8_000 }) })
}

export function explorerTx(chainId: number, hash: Hash): string | null {
  const base = EXPLORER_BASE[chainId]
  return base ? `${base}/tx/${hash}` : null
}

export function explorerAddress(chainId: number, address: Address): string | null {
  const base = EXPLORER_BASE[chainId]
  return base ? `${base}/address/${address}` : null
}

// ---------------------------------------------------------------------------------------
// Events. Frontend PRD 6 - one event carries the whole decision.
// ---------------------------------------------------------------------------------------

export const PATH_SELECTED = parseAbiItem(
  'event PathSelected(bytes32 indexed relayHash, uint8 path, uint8 reason, uint160 lockedSqrtPriceX96, uint160 fairSqrtPriceX96, uint160 spotSqrtPriceX96, int256 deviationBps)',
)

export const ARRIVAL_REGISTERED = parseAbiItem(
  'event ArrivalRegistered(bytes32 indexed relayHash, bytes32 indexed poolId, address indexed registrant, bool zeroForOne, uint128 notional, uint160 lockedSqrtPriceX96, bool lockedFromTwap, uint128 premium, uint96 bond, uint16 bandBps, uint16 thetaBps, uint32 landBy)',
)

export const TRUE_UP = parseAbiItem(
  'event TrueUp(bytes32 indexed relayHash, int256 amount, uint256 lockedOut, uint256 realisedOut, bool cappedAtBand)',
)

export const INTERCEPTED = parseAbiItem(
  'event Intercepted(bytes32 indexed relayHash, uint256 amountIn, uint256 amountOut)',
)

export const SWAP = parseAbiItem(
  'event Swap(bytes32 indexed id, address indexed sender, int128 amount0, int128 amount1, uint160 sqrtPriceX96, uint128 liquidity, int24 tick, uint24 fee)',
)

export const V3_FUNDS_DEPOSITED = parseAbiItem(
  'event V3FundsDeposited(address indexed inputToken, address indexed outputToken, uint256 inputAmount, uint256 outputAmount, uint256 indexed destinationChainId, uint32 depositId, uint32 quoteTimestamp, uint32 fillDeadline, uint32 exclusivityDeadline, address depositor, address recipient, address exclusiveRelayer, bytes message)',
)

export const FILLED_V3_RELAY = parseAbiItem(
  'event FilledV3Relay(bytes32 indexed relayHash, address indexed relayer, address recipient, uint256 outputAmount)',
)

export const hookAbi = parseAbi([
  'function poolState(bytes32 id) view returns (uint160 spotSqrtPriceX96, uint160 twapSqrtPriceX96, uint32 twapWindow, bool fresh, uint256 sigmaWad, uint16 bandBps, uint16 thetaBps)',
  'function solvency(address currency) view returns (uint256 committed, uint256 held)',
  'function getArrival(bytes32 relayHash) view returns ((bytes32 poolId, address registrant, bool zeroForOne, uint16 bandBps, uint8 status, uint32 registeredAt, uint32 landBy, uint128 notional, uint128 exposure, uint160 lockedSqrtPriceX96, uint96 bond, uint128 premium, uint16 thetaBps))',
  'function emergencyDisabled() view returns (bool)',
  'function defaultBandBps() view returns (uint16)',
  'function interceptThresholdBps() view returns (uint16)',
])

export const PATH_LABEL = ['PASS-THROUGH', 'INTERCEPT', 'DECLINE'] as const
export const DECLINE_LABEL = [
  '—',
  'insufficient reserve',
  'favourable price move',
  'hook disabled',
  'stale oracle',
] as const

export type PathIndex = 0 | 1 | 2
