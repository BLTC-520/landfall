import type { Hash } from 'viem'
import { truncHash } from '../lib/format'

const LINK =
  'tnum bg-transparent p-0 border-0 cursor-pointer font-inherit underline decoration-chart-depth/40 underline-offset-2 hover:decoration-chart-ink text-chart-ink'

export function HashLink({
  hash,
  head = 10,
  tail = 6,
  onOpen,
  className = '',
}: {
  hash: Hash | string
  head?: number
  tail?: number
  onOpen: (hash: Hash) => void
  className?: string
}) {
  return (
    <button
      type="button"
      className={`${LINK} ${className}`.trim()}
      onClick={() => onOpen(hash as Hash)}
    >
      {truncHash(hash, head, tail)}
    </button>
  )
}
