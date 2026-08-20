import { useCallback, useEffect, useReducer, useRef } from 'react'
import { decodeEventLog, parseAbiItem, type Hash, type Log, type PublicClient } from 'viem'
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
import { initialState, reducer, type RaceState, type StepReceipt } from '../state/demo'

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

/**
 * One loader for both live and replay.
 *
 * Frontend PRD 9: replay "replays a stored run from archived tx hashes, re-reading them live from
 * the explorer - NOT hardcoded numbers". Live mode is the same code path against a manifest that
 * was written seconds ago instead of days ago, so there is exactly one way a number can reach the
 * screen: it was decoded out of a log the chain still holds.
 */
export interface DemoStatus {
  ready: boolean
  running: boolean
  phase: string
  message: string
  steps: { id: string; label: string; hash: Hash }[]
  relayHash: Hash | null
  error: string | null
  recordedAt: string | null
  chainId: number
  rpcUrl?: string
  deployment: Deployment | null
}

export function useRun() {
  const [state, dispatch] = useReducer(reducer, initialState)
  const clientRef = useRef<PublicClient | null>(null)
  const fireLock = useRef(false)

  const applyManifest = useCallback(async (manifest: RunManifest, isReplay: boolean, label?: string) => {
    dispatch({ type: 'deployment', deployment: manifest.deployment })
    dispatch({
      type: 'replay',
      replay: isReplay ? { active: true, label: label ?? manifest.label } : null,
    })

    const client = makeClient(manifest.rpcUrl)
    clientRef.current = client

    try {
      await client.getChainId()
      dispatch({ type: 'chain', status: 'connected' })
    } catch {
      dispatch({ type: 'chain', status: 'unavailable' })
      dispatch({
        type: 'error',
        error: 'RPC unreachable. The static explanation stays readable; live panels show "awaiting chain".',
      })
      return
    }

    if (manifest.steps.length) await hydrate(client, manifest, dispatch)
  }, [])

  const load = useCallback(
    async (manifestUrl: string, isReplay: boolean, label?: string) => {
      dispatch({ type: 'reset' })
      dispatch({ type: 'error', error: null })
      let manifest: RunManifest
      try {
        const res = await fetch(manifestUrl, { cache: 'no-store' })
        if (!res.ok) throw new Error(`${res.status}`)
        manifest = (await res.json()) as RunManifest
      } catch {
        dispatch({ type: 'chain', status: 'unavailable' })
        dispatch({
          type: 'error',
          error: `No run manifest at ${manifestUrl}. Start a chain and run \`npm run demo\`.`,
        })
        return
      }
      await applyManifest(manifest, isReplay, label)
    },
    [applyManifest],
  )

  const pullStatus = useCallback(async (): Promise<DemoStatus | null> => {
    try {
      const res = await fetch('/api/status', { cache: 'no-store' })
      if (!res.ok) return null
      return (await res.json()) as DemoStatus
    } catch {
      return null
    }
  }, [])

  const attachStatus = useCallback(
    async (s: DemoStatus) => {
      if (!s.deployment) return
      const manifest: RunManifest = {
        label: 'live',
        recordedAt: s.recordedAt ?? new Date().toISOString(),
        chainId: s.chainId,
        rpcUrl: s.rpcUrl,
        deployment: s.deployment,
        relayHash: (s.relayHash ?? `0x${'00'.repeat(32)}`) as Hash,
        steps: s.steps,
      }
      await applyManifest(manifest, false)
      dispatch({ type: 'busy', busy: s.running, message: s.message })
      if (s.error) dispatch({ type: 'error', error: s.error })
    },
    [applyManifest],
  )

  const fire = useCallback(async () => {
    if (fireLock.current) return
    const ready = await pullStatus()
    if (!ready) {
      await load('/run/live.json', false)
      return
    }
    if (!ready.ready) {
      dispatch({ type: 'error', error: ready.message || 'demo server is still booting' })
      return
    }
    if (ready.running) {
      await attachStatus(ready)
      return
    }

    fireLock.current = true
    dispatch({ type: 'reset' })
    dispatch({ type: 'error', error: null })
    dispatch({ type: 'busy', busy: true, message: 'firing' })
    try {
      const kicked = await fetch('/api/run', { method: 'POST' })
      if (kicked.status !== 202 && kicked.status !== 409) {
        throw new Error(`demo server returned ${kicked.status}`)
      }
      for (;;) {
        const s = await pullStatus()
        if (!s) break
        await attachStatus(s)
        if (!s.running) break
        await new Promise((r) => setTimeout(r, 400))
      }
    } catch (e) {
      dispatch({
        type: 'error',
        error: e instanceof Error ? e.message : 'could not reach the demo server',
      })
      await load('/run/live.json', false)
    } finally {
      dispatch({ type: 'busy', busy: false })
      fireLock.current = false
    }
  }, [attachStatus, load, pullStatus])

  // Live plate marker: poll slot0 every 2s (frontend PRD 6).
  useEffect(() => {
    const client = clientRef.current
    const d = state.deployment
    if (!client || !d) return
    let cancelled = false
    const tick = async () => {
      try {
        const ps = (await client.readContract({
          address: d.hook,
          abi: hookAbi,
          functionName: 'poolState',
          args: [d.poolId],
        })) as readonly [bigint, bigint, number, boolean, bigint, number, number]
        if (cancelled) return
        dispatch({
          type: 'poolState',
          poolState: {
            spotSqrtPriceX96: ps[0],
            twapSqrtPriceX96: ps[1],
            twapWindow: Number(ps[2]),
            fresh: ps[3],
            sigmaWad: ps[4],
            bandBps: Number(ps[5]),
            thetaBps: Number(ps[6]),
          },
        })
        const [c0, c1] = await Promise.all([
          client.readContract({ address: d.hook, abi: hookAbi, functionName: 'solvency', args: [d.token0] }),
          client.readContract({ address: d.hook, abi: hookAbi, functionName: 'solvency', args: [d.token1] }),
        ])
        if (cancelled) return
        const a = c0 as readonly [bigint, bigint]
        const b = c1 as readonly [bigint, bigint]
        dispatch({
          type: 'solvency',
          solvency: { committed0: a[0], held0: a[1], committed1: b[0], held1: b[1] },
        })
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
  }, [state.deployment])

  return { state, load, fire, pullStatus, attachStatus, dispatch }
}

type Dispatch = (a: Parameters<typeof reducer>[1]) => void

async function hydrate(client: PublicClient, m: RunManifest, dispatch: Dispatch) {
  const stepById = new Map<string, StepReceipt>()
  const allLogs: { step: string; logs: readonly Log[]; hash: Hash; ts?: number }[] = []

  for (const s of m.steps) {
    try {
      const receipt = await client.getTransactionReceipt({ hash: s.hash })
      const block = await client.getBlock({ blockNumber: receipt.blockNumber })
      stepById.set(s.id, {
        id: s.id,
        label: s.label,
        hash: s.hash,
        blockNumber: receipt.blockNumber,
      })
      allLogs.push({ step: s.id, logs: receipt.logs, hash: s.hash, ts: Number(block.timestamp) })
    } catch {
      stepById.set(s.id, { id: s.id, label: s.label, hash: null, note: 'not in this run' })
    }
  }

  const find = <T,>(event: Parameters<typeof decodeEventLog>[0]['abi'][number], stepId?: string) => {
    const out: { args: T; hash: Hash; ts?: number }[] = []
    for (const entry of allLogs) {
      if (stepId && entry.step !== stepId) continue
      for (const log of entry.logs) {
        try {
          const decoded = decodeEventLog({ abi: [event], data: log.data, topics: log.topics })
          out.push({ args: decoded.args as T, hash: entry.hash, ts: entry.ts })
        } catch {
          /* not this event */
        }
      }
    }
    return out
  }

  // --- registration -----------------------------------------------------------------------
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

  if (reg) {
    dispatch({
      type: 'arrival',
      arrival: {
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
      },
    })
    dispatch({ type: 'flight', flight: { registerTx: reg.hash, registerAt: reg.ts } })
  }

  // --- the decision -----------------------------------------------------------------------
  const decisions = find<{
    relayHash: Hash
    path: number
    reason: number
    lockedSqrtPriceX96: bigint
    fairSqrtPriceX96: bigint
    spotSqrtPriceX96: bigint
    deviationBps: bigint
  }>(PATH_SELECTED)
  const dec = decisions.find((d) => d.args.relayHash.toLowerCase() === m.relayHash.toLowerCase()) ?? decisions[0]
  if (dec) {
    dispatch({
      type: 'decision',
      decision: {
        path: dec.args.path as 0 | 1 | 2,
        reason: Number(dec.args.reason),
        lockedSqrtPriceX96: dec.args.lockedSqrtPriceX96,
        fairSqrtPriceX96: dec.args.fairSqrtPriceX96,
        spotSqrtPriceX96: dec.args.spotSqrtPriceX96,
        deviationBps: Number(dec.args.deviationBps),
        txHash: dec.hash,
      },
    })
    dispatch({
      type: 'priceBps',
      bps: deviationBps(dec.args.spotSqrtPriceX96, dec.args.lockedSqrtPriceX96),
    })
  }

  // --- flight -----------------------------------------------------------------------------
  const deposit = stepById.get('deposit')
  const fillP = stepById.get('landProtected')
  if (deposit?.hash) {
    const ts = allLogs.find((l) => l.step === 'deposit')?.ts
    dispatch({
      type: 'flight',
      flight: {
        originTx: deposit.hash,
        depositAt: ts,
        targetPool: m.deployment.poolId,
        size: reg?.args.notional,
        direction: `${m.deployment.token0Symbol ?? 'token0'} → ${m.deployment.token1Symbol ?? 'token1'}`,
        fillWindow: [30, 300],
      },
    })
  }
  if (fillP?.hash) {
    const ts = allLogs.find((l) => l.step === 'landProtected')?.ts
    dispatch({ type: 'flight', flight: { fillTx: fillP.hash, fillAt: ts } })
  }

  // --- lanes ------------------------------------------------------------------------------
  const feePips = BigInt(m.deployment.fee)
  const laneFees = (stepIds: string[], poolId: Hash) => {
    let fees = 0n
    for (const id of stepIds) {
      for (const sw of find<{ id: Hash; amount0: bigint; amount1: bigint }>(SWAP, id)) {
        if (sw.args.id.toLowerCase() !== poolId.toLowerCase()) continue
        const inAmt = sw.args.amount0 < 0n ? -sw.args.amount0 : sw.args.amount1 < 0n ? -sw.args.amount1 : 0n
        fees += (inAmt * feePips) / 1_000_000n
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

  const plainPoolId = m.deployment.plainPoolId ?? m.deployment.poolId
  dispatch({
    type: 'lane',
    which: 'unprotected',
    patch: {
      poolId: plainPoolId,
      frontrun: stepById.get('frontrunControl') ?? null,
      execution: stepById.get('landControl') ?? null,
      backrun: stepById.get('backrunControl') ?? null,
      userOut: swapOut('landControl', plainPoolId),
      attackerPnl: pnl('frontrunControl', 'backrunControl'),
      lpEarned: laneFees(['frontrunControl', 'landControl', 'backrunControl'], plainPoolId),
    },
  })

  // Protected lane: Path B pays from the reserve, so the output is in Intercepted, not Swap.
  const intercepted = find<{ relayHash: Hash; amountIn: bigint; amountOut: bigint }>(INTERCEPTED)[0]
  const trueUp = find<{ relayHash: Hash; amount: bigint; lockedOut: bigint; realisedOut: bigint }>(TRUE_UP)[0]
  const protectedOut =
    intercepted?.args.amountOut ??
    (trueUp ? trueUp.args.realisedOut + trueUp.args.amount : swapOut('landProtected', m.deployment.poolId))

  const premium = find<{ toLps: bigint }>(PREMIUM_ACCRUED)[0]
  dispatch({
    type: 'lane',
    which: 'landfall',
    patch: {
      poolId: m.deployment.poolId,
      frontrun: stepById.get('frontrunProtected') ?? null,
      execution: stepById.get('landProtected') ?? null,
      backrun: stepById.get('backrunProtected') ?? null,
      userOut: protectedOut,
      attackerPnl: pnl('frontrunProtected', 'backrunProtected'),
      lpEarned:
        laneFees(['frontrunProtected', 'landProtected', 'backrunProtected'], m.deployment.poolId) +
        (premium?.args.toLps ?? 0n),
    },
  })

  const landed = Boolean(stepById.get('landProtected')?.hash || stepById.get('landControl')?.hash)
  const finished = Boolean(stepById.get('backrunProtected')?.hash || stepById.get('backrunControl')?.hash)
  dispatch({ type: 'phase', phase: finished ? 'complete' : landed ? 'settled' : 'landing' })
}

export type { RaceState }
