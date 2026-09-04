import { decodeEventLog, parseAbiItem, type Address, type Hex } from 'viem'
import {
  ARRIVAL_REGISTERED,
  FILLED_V3_RELAY,
  INTERCEPTED,
  PATH_LABEL,
  PATH_SELECTED,
  SWAP,
  TRUE_UP,
  V3_FUNDS_DEPOSITED,
} from './chain'
import { truncHash } from './format'

const FRONTRUN = parseAbiItem('event Frontrun(uint256 amountIn, uint256 amountOut)')
const BACKRUN = parseAbiItem('event Backrun(uint256 amountIn, uint256 amountOut)')
const PREMIUM_ACCRUED = parseAbiItem('event PremiumAccrued(bytes32 indexed poolId, uint256 toReserve, uint256 toLps)')
const TRANSFER = parseAbiItem('event Transfer(address indexed from, address indexed to, uint256 value)')
const APPROVAL = parseAbiItem('event Approval(address indexed owner, address indexed spender, uint256 value)')

const EVENTS = [
  PATH_SELECTED,
  ARRIVAL_REGISTERED,
  INTERCEPTED,
  TRUE_UP,
  SWAP,
  FRONTRUN,
  BACKRUN,
  PREMIUM_ACCRUED,
  V3_FUNDS_DEPOSITED,
  FILLED_V3_RELAY,
  TRANSFER,
  APPROVAL,
] as const

export interface ReceiptLog {
  address?: Address
  data: Hex
  topics: Hex[]
}

export interface DecodedField {
  key: string
  value: string
  emphasis?: boolean
}

export interface DecodedEvent {
  name: string
  fields: DecodedField[]
}

function fmt(value: unknown): string {
  if (typeof value === 'bigint') return value.toString()
  if (typeof value === 'boolean') return value ? 'true' : 'false'
  if (typeof value === 'number') return String(value)
  if (typeof value === 'string') {
    if (value.startsWith('0x') && value.length > 24) return truncHash(value, 10, 6)
    return value
  }
  if (value && typeof value === 'object') return JSON.stringify(value, (_k, v) => (typeof v === 'bigint' ? v.toString() : v))
  return String(value)
}

export function decodeReceiptLogs(logs: readonly ReceiptLog[]): DecodedEvent[] {
  return logs.map((log) => {
    for (const event of EVENTS) {
      try {
        const decoded = decodeEventLog({
          abi: [event],
          data: log.data,
          topics: log.topics as [`0x${string}`, ...`0x${string}`[]],
        })
        const args = (decoded.args ?? {}) as Record<string, unknown>
        const fields: DecodedField[] = Object.entries(args).map(([key, value]) => {
          if (decoded.eventName === 'PathSelected' && key === 'path' && typeof value === 'number') {
            return { key, value: PATH_LABEL[value] ?? String(value), emphasis: true }
          }
          if (decoded.eventName === 'PathSelected' && key === 'deviationBps') {
            const n = typeof value === 'bigint' ? Number(value) : Number(value)
            const sign = n > 0 ? '+' : n < 0 ? '−' : ''
            return { key, value: `${sign}${Math.abs(n)} bps`, emphasis: true }
          }
          return { key, value: fmt(value) }
        })
        return { name: decoded.eventName, fields }
      } catch {
        /* try next */
      }
    }
    return {
      name: 'log',
      fields: [
        { key: 'address', value: log.address ? truncHash(log.address, 10, 6) : '—' },
        { key: 'topic0', value: log.topics[0] ? truncHash(log.topics[0], 10, 6) : '—' },
      ],
    }
  })
}


