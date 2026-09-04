import type { Deployment } from './chain'

/** Canonical Uniswap v4 + Across installs from `Deploy.s.sol`, 2026-08-18. */
export const LIVE_DEPLOYMENTS: Deployment[] = [
  {
    chainId: 11155111,
    poolManager: '0xE03A1074c86CFeDd5C142C4F04F1a1536e203543',
    hook: '0x661f6b5638d6Df33f5D55Ac995fD5FAC304810cC',
    reserve: '0xdD80f2c5aB6cb373b097d084D2d08248A8ac4677',
    handler: '0x574D020B6e35fe0F4eBf44BcD857Ef54F2bF7229',
    spokePool: '0x5ef6C01E11889d86803e0B23e3cB3F9E9d97B662',
    token0: '0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238',
    token1: '0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14',
    fee: 500,
    tickSpacing: 10,
    poolId: '0x8aee260aa574eb30483fd4fd4f747077537dbf68c20ecc0f89d0dba9ab74e0e5',
    salt: '0x0000000000000000000000000000000000000000000000000000000000000492',
    token0Symbol: 'USDC',
    token1Symbol: 'WETH',
    token0Decimals: 6,
    token1Decimals: 18,
  },
  {
    chainId: 84532,
    poolManager: '0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408',
    hook: '0x000eA5253Dba2091C3bA1e9D13206Af7420DD0cc',
    reserve: '0xca5980AEFeA57317bdb0Eb19708e89ab405e753d',
    handler: '0xbC70687140F946f499Bc31EdFA276F085683f435',
    spokePool: '0x82B564983aE7274c86695917BBf8C99ECb6F0F8F',
    token0: '0x036CbD53842c5426634e7929541eC2318f3dCF7e',
    token1: '0x4200000000000000000000000000000000000006',
    fee: 500,
    tickSpacing: 10,
    poolId: '0xbcf303bc76746c5e63759623db3bedf28628a6bd94c16ebcacc4834a26a6c9df',
    salt: '0x0000000000000000000000000000000000000000000000000000000000002fb5',
    token0Symbol: 'USDC',
    token1Symbol: 'WETH',
    token0Decimals: 6,
    token1Decimals: 18,
  },
]

export const CHAIN_LABEL: Record<number, string> = {
  31337: 'Anvil',
  11155111: 'Ethereum Sepolia',
  84532: 'Base Sepolia',
  1301: 'Unichain Sepolia',
}

export function chainLabel(chainId: number): string {
  return CHAIN_LABEL[chainId] ?? `chain ${chainId}`
}
