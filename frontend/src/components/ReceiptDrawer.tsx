import { useState } from 'react'
import type { Hash } from 'viem'
import { explorerTx } from '../lib/chain'
import { decodeReceiptLogs } from '../lib/decodeReceipt'
import type { ReceiptRecord } from '../state/demo'

export function ReceiptDrawer({
  receipt,
  chainId,
  onClose,
}: {
  receipt: ReceiptRecord
  chainId: number
  onClose: () => void
}) {
  const [copied, setCopied] = useState(false)
  const events = decodeReceiptLogs(receipt.logs)
  const href = explorerTx(chainId, receipt.hash)
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(receipt.hash)
      setCopied(true)
      window.setTimeout(() => setCopied(false), 1200)
    } catch {
      /* clipboard can be denied; the full hash is already on screen */
    }
  }

  return (
    <div
      className="fixed inset-0 z-50 flex items-end sm:items-center justify-center p-0 sm:p-6"
      style={{ background: 'color-mix(in srgb, var(--chart-ink) 55%, transparent)' }}
      onClick={onClose}
      role="dialog"
      aria-modal="true"
      aria-label={`Receipt ${receipt.label}`}
    >
      <div
        className="bg-chart-shoal border-t-2 sm:border-2 border-chart-ink p-5 sm:p-6 w-full max-w-lg max-h-[85vh] overflow-y-auto"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="flex items-baseline justify-between gap-3 mb-4">
          <h3 className="font-display text-h2">{receipt.label}</h3>
          <button
            className="text-caption px-3 py-1.5 border border-chart-ink hover:bg-chart-water"
            onClick={onClose}
          >
            Close
          </button>
        </div>

        <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1.5 text-caption mb-5">
          <dt className="text-chart-depth">hash</dt>
          <dd className="tnum break-all text-right">{receipt.hash}</dd>
          {receipt.blockNumber !== undefined && (
            <>
              <dt className="text-chart-depth">block</dt>
              <dd className="tnum text-right">{receipt.blockNumber.toString()}</dd>
            </>
          )}
          {receipt.timestamp !== undefined && (
            <>
              <dt className="text-chart-depth">time</dt>
              <dd className="tnum text-right">{receipt.timestamp}</dd>
            </>
          )}
          <dt className="text-chart-depth">logs</dt>
          <dd className="tnum text-right">{receipt.logs.length}</dd>
        </dl>

        <div className="flex flex-wrap gap-2 mb-5">
          <button
            className="text-caption px-3 py-1.5 border border-chart-ink hover:bg-chart-water"
            onClick={() => void copy()}
          >
            {copied ? 'Copied' : 'Copy hash'}
          </button>
          {href ? (
            <a
              className="text-caption px-3 py-1.5 border border-chart-ink hover:bg-chart-water"
              href={href}
              target="_blank"
              rel="noreferrer"
            >
              Open explorer
            </a>
          ) : (
            <span className="text-caption text-chart-depth self-center">
              no public explorer on chain {chainId} — this is the archived receipt
            </span>
          )}
        </div>

        <ol className="flex flex-col gap-3">
          {events.map((ev, i) => (
            <li key={`${ev.name}-${i}`} className="border border-chart-depth/20 p-3">
              <div className="text-eyebrow uppercase tracking-widest text-chart-depth mb-2">
                {ev.name}
              </div>
              <dl className="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 tnum text-caption">
                {ev.fields.map((f) => (
                  <span key={f.key} className="contents">
                    <dt className="text-chart-depth">{f.key}</dt>
                    <dd className={`text-right break-all ${f.emphasis ? 'font-bold' : ''}`}>{f.value}</dd>
                  </span>
                ))}
              </dl>
            </li>
          ))}
        </ol>
      </div>
    </div>
  )
}

export function findReceipt(receipts: ReceiptRecord[], hash: Hash | null): ReceiptRecord | null {
  if (!hash) return null
  const needle = hash.toLowerCase()
  return receipts.find((r) => r.hash.toLowerCase() === needle) ?? null
}