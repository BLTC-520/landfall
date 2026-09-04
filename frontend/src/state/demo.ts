import type { Address, Hash, Hex } from 'viem'
import type { Deployment } from '../lib/chain'

/** Frontend PRD 5. Phase drives which panels are live and what the presenter's next key does. */
export type DemoPhase =
  | 'idle'
  | 'deposited' // origin V3FundsDeposited seen
  | 'registered' // ArrivalRegistered seen, snapshot locked
  | 'attacked' // SandwichBot frontrun mined
  | 'landing' // fill in flight
  | 'settled' // PathSelected + Swap seen
  | 'complete' // attacker unwind resolved, P&L final

export type PathTaken = 'passthrough' | 'intercept' | 'decline' | null

export interface StepReceipt {
  id: string
  label: string
  hash: Hash | null
  blockNumber?: bigint
  /** Only ever null when the step did not happen - never a placeholder. */
  note?: string
}

/** Archived tx, enough to open a receipt without an explorer. */
export interface ReceiptRecord {
  id: string
  label: string
  hash: Hash
  blockNumber?: bigint
  timestamp?: number
  logs: { address?: Address; data: Hex; topics: Hex[] }[]
}

export interface LaneState {
  label: string
  poolId: Hash | null
  frontrun: StepReceipt | null
  execution: StepReceipt | null
  backrun: StepReceipt | null
  /** Output-token units the user actually received, from the transfer/Swap logs. */
  userOut?: bigint
  /** Signed, input-token units. Negative on the protected lane is the whole point. */
  attackerPnl?: bigint
  lpEarned?: bigint
}

export interface ArrivalView {
  relayHash: Hash
  registrant: Address
  zeroForOne: boolean
  notional: bigint
  lockedSqrtPriceX96: bigint
  lockedFromTwap: boolean
  premium: bigint
  bond: bigint
  bandBps: number
  thetaBps: number
  landBy: number
}

export interface DecisionView {
  path: 0 | 1 | 2
  reason: number
  lockedSqrtPriceX96: bigint
  fairSqrtPriceX96: bigint
  spotSqrtPriceX96: bigint
  deviationBps: number
  txHash: Hash
}

export interface FlightView {
  originTx: Hash | null
  registerTx: Hash | null
  fillTx: Hash | null
  depositAt?: number
  registerAt?: number
  fillAt?: number
  /** The decoded Across message - the argument for the whole project. */
  targetPool?: Hash
  direction?: string
  size?: bigint
  fillWindow?: [number, number]
}

export interface PoolStateView {
  spotSqrtPriceX96: bigint
  twapSqrtPriceX96: bigint
  twapWindow: number
  fresh: boolean
  sigmaWad: bigint
  bandBps: number
  thetaBps: number
}

export interface SolvencyView {
  committed0: bigint
  held0: bigint
  committed1: bigint
  held1: bigint
}

export interface RaceState {
  phase: DemoPhase
  /** null until a run has been loaded. Nothing renders a number before then. */
  deployment: Deployment | null
  unprotected: LaneState
  landfall: LaneState
  arrival: ArrivalView | null
  decision: DecisionView | null
  flight: FlightView
  poolState: PoolStateView | null
  solvency: SolvencyView | null
  /** Live pool price relative to the lock, in bps. Drives the plate marker. */
  poolPriceBps: number
  pathTaken: PathTaken
  replay: { active: boolean; label: string } | null
  chainStatus: 'unknown' | 'connected' | 'unavailable' | 'snapshot'
  error: string | null
  playing: boolean
  receipts: ReceiptRecord[]
}

export const emptyLane = (label: string): LaneState => ({
  label,
  poolId: null,
  frontrun: null,
  execution: null,
  backrun: null,
})

export const initialState: RaceState = {
  phase: 'idle',
  deployment: null,
  unprotected: emptyLane('Unprotected pool'),
  landfall: emptyLane('Landfall pool'),
  arrival: null,
  decision: null,
  flight: { originTx: null, registerTx: null, fillTx: null },
  poolState: null,
  solvency: null,
  poolPriceBps: 0,
  pathTaken: null,
  replay: null,
  chainStatus: 'unknown',
  error: null,
  playing: false,
  receipts: [],
}

export type Action =
  | { type: 'chain'; status: RaceState['chainStatus'] }
  | { type: 'deployment'; deployment: Deployment }
  | { type: 'phase'; phase: DemoPhase }
  | { type: 'arrival'; arrival: ArrivalView }
  | { type: 'decision'; decision: DecisionView }
  | { type: 'flight'; flight: Partial<FlightView> }
  | { type: 'lane'; which: 'unprotected' | 'landfall'; patch: Partial<LaneState> }
  | { type: 'poolState'; poolState: PoolStateView }
  | { type: 'solvency'; solvency: SolvencyView }
  | { type: 'priceBps'; bps: number }
  | { type: 'replay'; replay: RaceState['replay'] }
  | { type: 'error'; error: string | null }
  | { type: 'playing'; playing: boolean }
  | { type: 'receipts'; receipts: ReceiptRecord[] }
  | { type: 'reset' }

export function reducer(state: RaceState, action: Action): RaceState {
  switch (action.type) {
    case 'chain':
      return { ...state, chainStatus: action.status }
    case 'deployment':
      return { ...state, deployment: action.deployment }
    case 'phase':
      return { ...state, phase: action.phase }
    case 'arrival':
      return { ...state, arrival: action.arrival, phase: maxPhase(state.phase, 'registered') }
    case 'decision': {
      const pathTaken: PathTaken =
        action.decision.path === 0 ? 'passthrough' : action.decision.path === 1 ? 'intercept' : 'decline'
      return {
        ...state,
        decision: action.decision,
        pathTaken,
        phase: maxPhase(state.phase, 'settled'),
      }
    }
    case 'flight':
      return { ...state, flight: { ...state.flight, ...action.flight } }
    case 'lane':
      return { ...state, [action.which]: { ...state[action.which], ...action.patch } }
    case 'poolState':
      return { ...state, poolState: action.poolState }
    case 'solvency':
      return { ...state, solvency: action.solvency }
    case 'priceBps':
      return { ...state, poolPriceBps: action.bps }
    case 'replay':
      return { ...state, replay: action.replay }
    case 'error':
      return { ...state, error: action.error }
    case 'playing':
      return { ...state, playing: action.playing }
    case 'receipts':
      return { ...state, receipts: action.receipts }
    case 'reset':
      return {
        ...initialState,
        deployment: state.deployment,
        replay: state.replay,
        chainStatus: state.chainStatus,
        receipts: state.receipts,
      }
  }
}

const ORDER: DemoPhase[] = ['idle', 'deposited', 'registered', 'attacked', 'landing', 'settled', 'complete']

function maxPhase(a: DemoPhase, b: DemoPhase): DemoPhase {
  return ORDER.indexOf(a) >= ORDER.indexOf(b) ? a : b
}
