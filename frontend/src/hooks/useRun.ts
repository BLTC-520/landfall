import { useCallback, useEffect, useReducer, useRef } from 'react'
import { decodeEventLog, parseAbiItem, type Hash, type PublicClient } from 'viem'
import {
  ARRIVAL_REGISTERED,
  INTERCEPTED,
  PATH_SELECTED,
  SWAP,
  TRUE_UP,
  hookAbi,
  makeClient,
  type Deployment,
} from '../lib/chain'
import { deviationBps } from '../lib/format'
import {
  SNAPSHOT_URL,
  decodeViews,
  isSnapshot,
  snapshotToEntries,
  type LogEntry,
  type Snapshot,
} from '../lib/snapshot'
import {
  emptyLane,
  initialState,
  reducer,
  type ArrivalView,
  type DecisionView,
  type FlightView,
  type LaneState,
  type PoolStateView,
  type RaceState,
  type ReceiptRecord,
  type SolvencyView,
  type StepReceipt,
} from '../state/demo'

const FRONTRUN = parseAbiItem('event Frontrun(uint256 amountIn, uint256 amountOut)')
const BACKRUN = parseAbiItem('event Backrun(uint256 amountIn, uint256 amountOut)')
const PREMIUM_ACCRUED = parseAbiItem('event PremiumAccrued(bytes32 indexed poolId, uint256 toReserve, uint256 toLps)')

export interface RunManifest {
  label: string
  recordedAt: string
  chainId: number
  rpcUrl?: string
  deployment: Deployment
  relayHash: Hash
  controlRelayHash?: Hash
  steps: { id: string; label: string; hash: Hash }[]
}

export interface Recording {
  label: string
  fromSnapshot: boolean
  deployment: Deployment
  arrival: ArrivalView | null
  decision: DecisionView | null
  flight: FlightView
  unprotected: LaneState
  landfall: LaneState
  poolState: PoolStateView | null
  solvency: SolvencyView | null
  poolPriceBps: number
  receipts: ReceiptRecord[]
}

const PLAY_MS = {
  flight: 400,
  frontrun: 1200,
  landControl: 2400,
  landProtected: 3400,
  backrun: 4400,
  pnl: 5400,
  done: 6200,
} as const

/**
 * One decoder for live RPC and archived receipts.
 *
 * A snapshot stores raw logs, not display numbers. hydrateFromLogs is the only way a figure
 * reaches the screen — whether those logs came off an RPC just now or out of snapshot.json.
 */
export function useRun() {
  const [state, dispatch] = useReducer(reducer, initialState)
  const clientRef = useRef<PublicClient | null>(null)
  const recordingRef = useRef<Recording | null>(null)
  const playGen = useRef(0)
  const timersRef = useRef<number[]>([])
  const loadGen = useRef(0)

  const abortPlay = useCallback(() => {
    playGen.current += 1
    for (const id of timersRef.current) window.clearTimeout(id)
    timersRef.current = []
    dispatch({ type: 'playing', playing: false })
  }, [])

  const applyComplete = useCallback((rec: Recording) => {
    dispatch({ type: 'reset' })
    dispatch({ type: 'deployment', deployment: rec.deployment })
    dispatch({
      type: 'replay',
      replay: rec.fromSnapshot ? { active: true, label: rec.label } : null,
    })
    dispatch({ type: 'chain', status: rec.fromSnapshot ? 'snapshot' : 'connected' })
    if (rec.arrival) dispatch({ type: 'arrival', arrival: rec.arrival })
    if (rec.decision) dispatch({ type: 'decision', decision: rec.decision })
    dispatch({ type: 'flight', flight: rec.flight })
    dispatch({ type: 'lane', which: 'unprotected', patch: rec.unprotected })
    dispatch({ type: 'lane', which: 'landfall', patch: rec.landfall })
    if (rec.poolState) dispatch({ type: 'poolState', poolState: rec.poolState })
    if (rec.solvency) dispatch({ type: 'solvency', solvency: rec.solvency })
    dispatch({ type: 'priceBps', bps: rec.poolPriceBps })
    dispatch({ type: 'receipts', receipts: rec.receipts })
    dispatch({ type: 'phase', phase: 'complete' })
    dispatch({ type: 'playing', playing: false })
    dispatch({ type: 'error', error: null })
  }, [])

  const skip = useCallback(() => {
    abortPlay()
    const rec = recordingRef.current
    if (rec) applyComplete(rec)
  }, [abortPlay, applyComplete])

  const play = useCallback(() => {
    const rec = recordingRef.current
    if (!rec) return
    abortPlay()

    const reduced =
      typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches
    if (reduced) {
      applyComplete(rec)
      return
    }

    const gen = playGen.current
    const at = (ms: number, fn: () => void) => {
      const id = window.setTimeout(() => {
        if (playGen.current !== gen) return
        fn()
      }, ms)
      timersRef.current.push(id)
    }

    dispatch({ type: 'reset' })
    dispatch({ type: 'deployment', deployment: rec.deployment })
    dispatch({ type: 'replay', replay: { active: true, label: rec.label } })
    dispatch({ type: 'chain', status: rec.fromSnapshot ? 'snapshot' : 'connected' })
    dispatch({ type: 'playing', playing: true })
    if (rec.arrival) dispatch({ type: 'arrival', arrival: rec.arrival })

    at(PLAY_MS.flight, () => {
      dispatch({
        type: 'flight',
        flight: {
          originTx: rec.flight.originTx,
          registerTx: rec.flight.registerTx,
          fillTx: null,
          depositAt: rec.flight.depositAt,
          registerAt: rec.flight.registerAt,
          targetPool: rec.flight.targetPool,
          direction: rec.flight.direction,
          size: rec.flight.size,
          fillWindow: rec.flight.fillWindow,
        },
      })
    })

    at(PLAY_MS.frontrun, () => {
      dispatch({
        type: 'lane',
        which: 'unprotected',
        patch: { poolId: rec.unprotected.poolId, frontrun: rec.unprotected.frontrun },
      })
      dispatch({
        type: 'lane',
        which: 'landfall',
        patch: { poolId: rec.landfall.poolId, frontrun: rec.landfall.frontrun },
      })
      dispatch({ type: 'phase', phase: 'attacked' })
    })

    at(PLAY_MS.landControl, () => {
      dispatch({
        type: 'lane',
        which: 'unprotected',
        patch: { execution: rec.unprotected.execution, userOut: rec.unprotected.userOut },
      })
    })

    at(PLAY_MS.landProtected, () => {
      dispatch({
        type: 'lane',
        which: 'landfall',
        patch: { execution: rec.landfall.execution, userOut: rec.landfall.userOut },
      })
      dispatch({
        type: 'flight',
        flight: { fillTx: rec.flight.fillTx, fillAt: rec.flight.fillAt },
      })
      if (rec.decision) dispatch({ type: 'decision', decision: rec.decision })
      if (rec.poolState) dispatch({ type: 'poolState', poolState: rec.poolState })
      dispatch({ type: 'priceBps', bps: rec.poolPriceBps })
    })

    at(PLAY_MS.backrun, () => {
      dispatch({ type: 'lane', which: 'unprotected', patch: { backrun: rec.unprotected.backrun } })
      dispatch({ type: 'lane', which: 'landfall', patch: { backrun: rec.landfall.backrun } })
    })

    at(PLAY_MS.pnl, () => {
      dispatch({
        type: 'lane',
        which: 'unprotected',
        patch: { attackerPnl: rec.unprotected.attackerPnl, lpEarned: rec.unprotected.lpEarned },
      })
      dispatch({
        type: 'lane',
        which: 'landfall',
        patch: { attackerPnl: rec.landfall.attackerPnl, lpEarned: rec.landfall.lpEarned },
      })
    })

    at(PLAY_MS.done, () => {
      if (rec.solvency) dispatch({ type: 'solvency', solvency: rec.solvency })
      dispatch({ type: 'phase', phase: 'complete' })
      dispatch({ type: 'playing', playing: false })
      if (!rec.fromSnapshot) dispatch({ type: 'replay', replay: null })
    })
  }, [abortPlay, applyComplete])

  const loadSnapshot = useCallback(
    (snap: Snapshot, label?: string) => {
      const { poolState, solvency } = decodeViews(snap.views)
      const rec = assembleRecording({
        label: label ?? snap.label,
        fromSnapshot: true,
        deployment: snap.deployment,
        relayHash: snap.relayHash,
        entries: snapshotToEntries(snap),
        steps: snap.steps.map((s) => ({
          id: s.id,
          label: s.label,
          hash: s.hash,
          blockNumber: BigInt(s.blockNumber),
        })),
        poolState,
        solvency,
      })
      recordingRef.current = rec
      applyComplete(rec)
    },
    [applyComplete],
  )

  const load = useCallback(
    async (manifestUrl: string, isReplay: boolean, label?: string) => {
      const gen = ++loadGen.current
      abortPlay()
      dispatch({ type: 'reset' })
      dispatch({ type: 'receipts', receipts: [] })
      dispatch({ type: 'error', error: null })

      const fallbackSnapshot = async () => {
        try {
          const res = await fetch(SNAPSHOT_URL, { cache: 'no-store' })
          if (!res.ok) return false
          const snap = (await res.json()) as unknown
          if (!isSnapshot(snap)) return false
          if (loadGen.current !== gen) return true
          loadSnapshot(snap, label ?? snap.label)
          return true
        } catch {
          return false
        }
      }

      let payload: unknown
      try {
        const res = await fetch(manifestUrl, { cache: 'no-store' })
        if (!res.ok) throw new Error(`${res.status}`)
        payload = await res.json()
      } catch {
        if (await fallbackSnapshot()) return
        if (loadGen.current !== gen) return
        dispatch({ type: 'chain', status: 'unavailable' })
        dispatch({
          type: 'error',
          error: `No run manifest at ${manifestUrl}. Start a chain and run \`npm run demo\`.`,
        })
        return
      }

      if (loadGen.current !== gen) return

      if (isSnapshot(payload)) {
        clientRef.current = null
        loadSnapshot(payload, label ?? payload.label)
        return
      }

      const manifest = payload as RunManifest
      dispatch({ type: 'deployment', deployment: manifest.deployment })
      dispatch({
        type: 'replay',
        replay: isReplay ? { active: true, label: label ?? manifest.label } : null,
      })

      const client = makeClient(manifest.rpcUrl)
      clientRef.current = client

      try {
        await client.getChainId()
        if (loadGen.current !== gen) return
        dispatch({ type: 'chain', status: 'connected' })
      } catch {
        clientRef.current = null
        if (await fallbackSnapshot()) return
        if (loadGen.current !== gen) return
        dispatch({ type: 'chain', status: 'unavailable' })
        dispatch({
          type: 'error',
          error: 'RPC unreachable. Loaded nothing — add frontend/public/replay/snapshot.json or start a chain.',
        })
        return
      }

      const { entries, steps } = await receiptsToEntries(client, manifest)
      if (loadGen.current !== gen) return

      const views = await readViews(client, manifest.deployment)
      const rec = assembleRecording({
        label: label ?? manifest.label,
        fromSnapshot: false,
        deployment: manifest.deployment,
        relayHash: manifest.relayHash,
        entries,
        steps,
        poolState: views.poolState,
        solvency: views.solvency,
      })
      recordingRef.current = rec
      applyComplete(rec)
    },
    [abortPlay, applyComplete, loadSnapshot],
  )

  useEffect(() => {
    const client = clientRef.current
    const d = state.deployment
    if (!client || !d || state.chainStatus !== 'connected') return
    let cancelled = false
    const tick = async () => {
      try {
        const views = await readViews(client, d)
        if (cancelled) return
        if (views.poolState) dispatch({ type: 'poolState', poolState: views.poolState })
        if (views.solvency) dispatch({ type: 'solvency', solvency: views.solvency })
      } catch {
        /* leave the last good values on screen rather than blanking them */
      }
    }
    void tick()
    const id = setInterval(tick, 2000)
    return () => {
      cancelled = true
      clearInterval(id)
    }
  }, [state.deployment, state.chainStatus])

  useEffect(() => () => abortPlay(), [abortPlay])

  return { state, load, play, skip, dispatch }
}

async function receiptsToEntries(
  client: PublicClient,
  m: RunManifest,
): Promise<{ entries: LogEntry[]; steps: StepReceipt[] }> {
  const steps: StepReceipt[] = []
  const entries: LogEntry[] = []

  for (const s of m.steps) {
    try {
      const receipt = await client.getTransactionReceipt({ hash: s.hash })
      const block = await client.getBlock({ blockNumber: receipt.blockNumber })
      steps.push({
        id: s.id,
        label: s.label,
        hash: s.hash,
        blockNumber: receipt.blockNumber,
      })
      entries.push({
        step: s.id,
        logs: receipt.logs.map((l) => ({
          address: l.address,
          data: l.data,
          topics: l.topics as unknown as LogEntry['logs'][number]['topics'],
        })),
        hash: s.hash,
        ts: Number(block.timestamp),
        blockNumber: receipt.blockNumber,
      })
    } catch {
      steps.push({ id: s.id, label: s.label, hash: null, note: 'not in this run' })
    }
  }

  return { entries, steps }
}

async function readViews(
  client: PublicClient,
  d: Deployment,
): Promise<{ poolState: PoolStateView | null; solvency: SolvencyView | null }> {
  try {
    const ps = (await client.readContract({
      address: d.hook,
      abi: hookAbi,
      functionName: 'poolState',
      args: [d.poolId],
    })) as readonly [bigint, bigint, number, boolean, bigint, number, number]
    const [c0, c1] = await Promise.all([
      client.readContract({ address: d.hook, abi: hookAbi, functionName: 'solvency', args: [d.token0] }),
      client.readContract({ address: d.hook, abi: hookAbi, functionName: 'solvency', args: [d.token1] }),
    ])
    const a = c0 as readonly [bigint, bigint]
    const b = c1 as readonly [bigint, bigint]
    return {
      poolState: {
        spotSqrtPriceX96: ps[0],
        twapSqrtPriceX96: ps[1],
        twapWindow: Number(ps[2]),
        fresh: ps[3],
        sigmaWad: ps[4],
        bandBps: Number(ps[5]),
        thetaBps: Number(ps[6]),
      },
      solvency: { committed0: a[0], held0: a[1], committed1: b[0], held1: b[1] },
    }
  } catch {
    return { poolState: null, solvency: null }
  }
}

function assembleRecording(input: {
  label: string
  fromSnapshot: boolean
  deployment: Deployment
  relayHash: Hash
  entries: LogEntry[]
  steps: StepReceipt[]
  poolState: PoolStateView | null
  solvency: SolvencyView | null
}): Recording {
  const { deployment: mdep, relayHash, entries, steps, poolState, solvency } = input
  const stepById = new Map(steps.map((s) => [s.id, s]))

  const find = <T,>(event: Parameters<typeof decodeEventLog>[0]['abi'][number], stepId?: string) => {
    const out: { args: T; hash: Hash; ts?: number }[] = []
    for (const entry of entries) {
      if (stepId && entry.step !== stepId) continue
      for (const log of entry.logs) {
        try {
          const decoded = decodeEventLog({
            abi: [event],
            data: log.data,
            topics: log.topics as [`0x${string}`, ...`0x${string}`[]],
          })
          out.push({ args: decoded.args as T, hash: entry.hash, ts: entry.ts })
        } catch {
          /* not this event */
        }
      }
    }
    return out
  }

  const reg = find<{
    relayHash: Hash
    registrant: `0x${string}`
    zeroForOne: boolean
    notional: bigint
    lockedSqrtPriceX96: bigint
    lockedFromTwap: boolean
    premium: bigint
    bond: bigint
    bandBps: number
    thetaBps: number
    landBy: number
  }>(ARRIVAL_REGISTERED)[0]

  const arrival: ArrivalView | null = reg
    ? {
        relayHash: reg.args.relayHash,
        registrant: reg.args.registrant,
        zeroForOne: reg.args.zeroForOne,
        notional: reg.args.notional,
        lockedSqrtPriceX96: reg.args.lockedSqrtPriceX96,
        lockedFromTwap: reg.args.lockedFromTwap,
        premium: reg.args.premium,
        bond: reg.args.bond,
        bandBps: Number(reg.args.bandBps),
        thetaBps: Number(reg.args.thetaBps),
        landBy: Number(reg.args.landBy),
      }
    : null

  const decisions = find<{
    relayHash: Hash
    path: number
    reason: number
    lockedSqrtPriceX96: bigint
    fairSqrtPriceX96: bigint
    spotSqrtPriceX96: bigint
    deviationBps: bigint
  }>(PATH_SELECTED)
  const dec =
    decisions.find((d) => d.args.relayHash.toLowerCase() === relayHash.toLowerCase()) ?? decisions[0]

  const decision: DecisionView | null = dec
    ? {
        path: dec.args.path as 0 | 1 | 2,
        reason: Number(dec.args.reason),
        lockedSqrtPriceX96: dec.args.lockedSqrtPriceX96,
        fairSqrtPriceX96: dec.args.fairSqrtPriceX96,
        spotSqrtPriceX96: dec.args.spotSqrtPriceX96,
        deviationBps: Number(dec.args.deviationBps),
        txHash: dec.hash,
      }
    : null

  const deposit = stepById.get('deposit')
  const fillP = stepById.get('landProtected')
  const flight: FlightView = {
    originTx: deposit?.hash ?? null,
    registerTx: reg?.hash ?? null,
    fillTx: fillP?.hash ?? null,
    depositAt: entries.find((l) => l.step === 'deposit')?.ts,
    registerAt: reg?.ts,
    fillAt: entries.find((l) => l.step === 'landProtected')?.ts,
    targetPool: mdep.poolId,
    direction: `${mdep.token0Symbol ?? 'token0'} → ${mdep.token1Symbol ?? 'token1'}`,
    size: reg?.args.notional,
    fillWindow: [30, 300],
  }

  const feePips = BigInt(mdep.fee)
  const feeInToken0 = (amount0: bigint, amount1: bigint) => {
    // Swap amounts are swapper-signed: negative is what they paid (the fee token).
    // LP earned is displayed in token0, so a token1-input swap is converted at this swap's price.
    if (amount0 < 0n) return ((-amount0) * feePips) / 1_000_000n
    if (amount1 < 0n && amount0 > 0n) {
      const fee1 = ((-amount1) * feePips) / 1_000_000n
      return (fee1 * amount0) / -amount1
    }
    return 0n
  }
  const laneFees = (stepIds: string[], poolId: Hash) => {
    let fees = 0n
    for (const id of stepIds) {
      for (const sw of find<{ id: Hash; amount0: bigint; amount1: bigint }>(SWAP, id)) {
        if (sw.args.id.toLowerCase() !== poolId.toLowerCase()) continue
        fees += feeInToken0(sw.args.amount0, sw.args.amount1)
      }
    }
    return fees
  }

  const pnl = (frontStep: string, backStep: string) => {
    const f = find<{ amountIn: bigint; amountOut: bigint }>(FRONTRUN, frontStep)[0]
    const b = find<{ amountIn: bigint; amountOut: bigint }>(BACKRUN, backStep)[0]
    if (!f) return undefined
    return (b?.args.amountOut ?? 0n) - f.args.amountIn
  }

  const swapOut = (stepId: string, poolId: Hash) => {
    for (const sw of find<{ id: Hash; amount0: bigint; amount1: bigint }>(SWAP, stepId)) {
      if (sw.args.id.toLowerCase() !== poolId.toLowerCase()) continue
      if (sw.args.amount1 > 0n) return sw.args.amount1
      if (sw.args.amount0 > 0n) return sw.args.amount0
    }
    return undefined
  }

  const intercepted = find<{ relayHash: Hash; amountIn: bigint; amountOut: bigint }>(INTERCEPTED)[0]
  const trueUp = find<{ relayHash: Hash; amount: bigint; lockedOut: bigint; realisedOut: bigint }>(TRUE_UP)[0]
  const protectedOut =
    intercepted?.args.amountOut ??
    (trueUp ? trueUp.args.realisedOut + trueUp.args.amount : swapOut('landProtected', mdep.poolId))
  const premium = find<{ toLps: bigint }>(PREMIUM_ACCRUED)[0]

  const plainPoolId = mdep.plainPoolId ?? mdep.poolId
  const unprotected: LaneState = {
    ...emptyLane('Unprotected pool'),
    poolId: plainPoolId,
    frontrun: stepById.get('frontrunControl') ?? null,
    execution: stepById.get('landControl') ?? null,
    backrun: stepById.get('backrunControl') ?? null,
    userOut: swapOut('landControl', plainPoolId),
    attackerPnl: pnl('frontrunControl', 'backrunControl'),
    lpEarned: laneFees(['frontrunControl', 'landControl', 'backrunControl'], plainPoolId),
  }

  const landfall: LaneState = {
    ...emptyLane('Landfall pool'),
    poolId: mdep.poolId,
    frontrun: stepById.get('frontrunProtected') ?? null,
    execution: stepById.get('landProtected') ?? null,
    backrun: stepById.get('backrunProtected') ?? null,
    userOut: protectedOut,
    attackerPnl: pnl('frontrunProtected', 'backrunProtected'),
    lpEarned:
      laneFees(['frontrunProtected', 'landProtected', 'backrunProtected'], mdep.poolId) + (premium?.args.toLps ?? 0n),
  }

  const lock = decision?.lockedSqrtPriceX96 ?? arrival?.lockedSqrtPriceX96
  const spot = decision?.spotSqrtPriceX96 ?? poolState?.spotSqrtPriceX96
  const poolPriceBps = deviationBps(spot, lock)

  return {
    label: input.label,
    fromSnapshot: input.fromSnapshot,
    deployment: mdep,
    arrival,
    decision,
    flight,
    unprotected,
    landfall,
    poolState,
    solvency,
    poolPriceBps,
    receipts: steps.flatMap((s) => {
      if (!s.hash) return []
      const entry = entries.find((e) => e.step === s.id)
      return [
        {
          id: s.id,
          label: s.label,
          hash: s.hash,
          blockNumber: s.blockNumber ?? entry?.blockNumber,
          timestamp: entry?.ts,
          logs: (entry?.logs ?? []).map((l) => ({
            address: l.address,
            data: l.data,
            topics: l.topics,
          })),
        },
      ]
    }),
  }
}

export type { RaceState }
