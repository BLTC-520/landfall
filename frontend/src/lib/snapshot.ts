import { decodeFunctionResult, type Address, type Hash, type Hex } from 'viem'
import { hookAbi, type Deployment } from './chain'
import type { PoolStateView, SolvencyView } from '../state/demo'

/** Archived receipts. Same decoder as live RPC; no display literals. */
export const SNAPSHOT_FORMAT = 'landfall-snapshot-v1' as const
export const SNAPSHOT_URL = '/replay/snapshot.json'

export interface SnapshotLog {
  address: Address
  topics: Hex[]
  data: Hex
}

export interface SnapshotStep {
  id: string
  label: string
  hash: Hash
  blockNumber: Hex | string
  timestamp: number
  logs: SnapshotLog[]
}

export interface SnapshotViews {
  /** Raw `eth_call` return data for `LandfallHook.poolState(poolId)`. */
  poolState?: Hex
  /** Raw `eth_call` return data for `LandfallHook.solvency(token0)`. */
  solvency0?: Hex
  /** Raw `eth_call` return data for `LandfallHook.solvency(token1)`. */
  solvency1?: Hex
}

export interface Snapshot {
  format: typeof SNAPSHOT_FORMAT
  label: string
  recordedAt: string
  chainId: number
  deployment: Deployment
  relayHash: Hash
  steps: SnapshotStep[]
  views?: SnapshotViews
}

export function isSnapshot(value: unknown): value is Snapshot {
  if (!value || typeof value !== 'object') return false
  const v = value as { format?: unknown; steps?: unknown }
  return v.format === SNAPSHOT_FORMAT && Array.isArray(v.steps)
}

export interface NormalizedLog {
  address?: Address
  data: Hex
  topics: Hex[]
}

export interface LogEntry {
  step: string
  logs: readonly NormalizedLog[]
  hash: Hash
  ts?: number
  blockNumber?: bigint
}

export function snapshotToEntries(snapshot: Snapshot): LogEntry[] {
  return snapshot.steps.map((s) => ({
    step: s.id,
    hash: s.hash,
    ts: s.timestamp,
    blockNumber: BigInt(s.blockNumber),
    logs: s.logs.map((l) => ({ address: l.address, data: l.data, topics: l.topics })),
  }))
}

export function decodeViews(views: SnapshotViews | undefined): {
  poolState: PoolStateView | null
  solvency: SolvencyView | null
} {
  if (!views) return { poolState: null, solvency: null }

  let poolState: PoolStateView | null = null
  if (views.poolState && views.poolState !== '0x') {
    const ps = decodeFunctionResult({
      abi: hookAbi,
      functionName: 'poolState',
      data: views.poolState,
    }) as readonly [bigint, bigint, number, boolean, bigint, number, number]
    poolState = {
      spotSqrtPriceX96: ps[0],
      twapSqrtPriceX96: ps[1],
      twapWindow: Number(ps[2]),
      fresh: ps[3],
      sigmaWad: ps[4],
      bandBps: Number(ps[5]),
      thetaBps: Number(ps[6]),
    }
  }

  let solvency: SolvencyView | null = null
  if (views.solvency0 && views.solvency1 && views.solvency0 !== '0x' && views.solvency1 !== '0x') {
    const a = decodeFunctionResult({
      abi: hookAbi,
      functionName: 'solvency',
      data: views.solvency0,
    }) as readonly [bigint, bigint]
    const b = decodeFunctionResult({
      abi: hookAbi,
      functionName: 'solvency',
      data: views.solvency1,
    }) as readonly [bigint, bigint]
    solvency = { committed0: a[0], held0: a[1], committed1: b[0], held1: b[1] }
  }

  return { poolState, solvency }
}
