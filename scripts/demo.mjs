#!/usr/bin/env node
/**
 * `npm run demo` — one command, end to end.
 *
 *   1. start a local chain
 *   2. deploy Uniswap v4 + Landfall onto it (real PoolManager, CREATE2-mined hook)
 *   3. warm the oracle with heartbeat swaps, advancing the chain clock between each
 *   4. run the Demo Day scenario one broadcast transaction per step
 *   5. write a run manifest of the resulting transaction hashes
 *   6. serve the frontend, which re-reads every number out of those transactions
 *
 * Nothing in the manifest is a value. It is a list of transaction hashes; the frontend decodes
 * the logs itself. That is what makes "no simulated numbers" true rather than aspirational.
 */
import { spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = resolve(HERE, '..')
const CONTRACTS = resolve(ROOT, 'contracts')
const FRONTEND = resolve(ROOT, 'frontend')

const RPC = process.env.DEMO_RPC ?? 'http://127.0.0.1:8545'
const PORT = Number(new URL(RPC).port || 8545)
// PUBLIC, WELL-KNOWN ANVIL TEST KEY. This is account #0 of Foundry's default mnemonic
// ("test test test ... junk"); the same literal appears in forge-std's own test suite. It exists
// only so `npm run demo` works with zero setup on a throwaway local chain. It holds nothing on
// any real network, and NOTHING in this repository ever needs a funded key.
const PK = process.env.PRIVATE_KEY ?? '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'
const RECIPIENT = process.env.RECIPIENT ?? '0x70997970C51812dc3A010C7d01b50e0d17dc79C8'
const SERVE = !process.argv.includes('--no-serve')

const env = { ...process.env, PRIVATE_KEY: PK, RECIPIENT, FOUNDRY_DISABLE_NIGHTLY_WARNING: '1' }

let anvil = null

function log(msg) {
  process.stdout.write(`\x1b[36m[demo]\x1b[0m ${msg}\n`)
}
function fail(msg) {
  process.stderr.write(`\x1b[31m[demo] ${msg}\x1b[0m\n`)
  if (anvil) anvil.kill()
  process.exit(1)
}

async function rpc(method, params = []) {
  const res = await fetch(RPC, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  })
  const json = await res.json()
  if (json.error) throw new Error(`${method}: ${json.error.message}`)
  return json.result
}

async function waitForChain(timeoutMs = 20_000) {
  const started = Date.now()
  for (;;) {
    try {
      await rpc('eth_chainId')
      return
    } catch {
      if (Date.now() - started > timeoutMs) fail(`no chain at ${RPC}`)
      await new Promise((r) => setTimeout(r, 250))
    }
  }
}

async function advance(seconds) {
  await rpc('evm_increaseTime', [seconds])
  await rpc('evm_mine', [])
}

function forge(sig, args = []) {
  const r = spawnSync(
    'forge',
    [
      'script',
      'script/Demo.s.sol:Demo',
      '--sig',
      sig,
      ...args,
      '--rpc-url',
      RPC,
      '--broadcast',
      '--skip-simulation',
      '-q',
    ],
    { cwd: CONTRACTS, env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  )
  if (r.status !== 0) {
    process.stderr.write(r.stdout ?? '')
    process.stderr.write(r.stderr ?? '')
    fail(`forge script ${sig} failed`)
  }
  return r.stdout ?? ''
}

/** Pull the transaction hashes forge recorded for the most recent run of `sig`. */
function broadcastHashes(sigName, chainId) {
  const path = resolve(CONTRACTS, `broadcast/Demo.s.sol/${chainId}/${sigName}-latest.json`)
  if (!existsSync(path)) return []
  const j = JSON.parse(readFileSync(path, 'utf8'))
  return (j.transactions ?? []).map((t) => t.hash).filter(Boolean)
}

async function main() {
  // --- 1. chain ---------------------------------------------------------------------------
  let external = true
  try {
    await rpc('eth_chainId')
    log(`using the chain already listening on ${RPC}`)
  } catch {
    external = false
    log(`starting anvil on port ${PORT}`)
    anvil = spawn('anvil', ['--port', String(PORT), '--silent', '--block-time', '1'], {
      stdio: 'ignore',
      detached: false,
    })
    anvil.on('exit', (code) => {
      if (code !== 0 && code !== null) fail(`anvil exited with ${code}`)
    })
    await waitForChain()
  }
  const chainId = Number(await rpc('eth_chainId'))

  // --- 2. deploy --------------------------------------------------------------------------
  log('deploying Uniswap v4 + Landfall')
  forge('deployAll()')
  const state = JSON.parse(readFileSync(resolve(CONTRACTS, 'demo-state.json'), 'utf8'))
  log(`hook ${state.hook} (low 14 bits 0x${(BigInt(state.hook) & 0x3fffn).toString(16)})`)

  // --- 3. warm the oracle ------------------------------------------------------------------
  log('warming the 60 s oracle window with heartbeat swaps')
  for (let i = 0; i < 8; i++) {
    await advance(15)
    forge('warm(uint256)', [String(i)])
  }
  await advance(15)

  // --- 4. the scenario ----------------------------------------------------------------------
  const steps = []
  const run = async (sig, id, label, waitAfter = 0) => {
    forge(sig)
    const name = sig.replace(/\(.*/, '')
    const hashes = broadcastHashes(name, chainId)
    const hash = hashes[hashes.length - 1]
    if (!hash) fail(`no transaction hash recorded for ${sig}`)
    steps.push({ id, label, hash })
    log(`${label.padEnd(28)} ${hash}`)
    if (waitAfter) await advance(waitAfter)
  }

  await run('deposit()', 'deposit', 'origin deposit', 4)
  await run('register()', 'register', 'register()', 90)
  await run('frontrunControl()', 'frontrunControl', 'frontrun · unprotected')
  await run('frontrunProtected()', 'frontrunProtected', 'frontrun · Landfall')
  await run('landControl()', 'landControl', 'landing · unprotected')
  await run('landProtected()', 'landProtected', 'landing · Landfall')
  await run('backrunControl()', 'backrunControl', 'backrun · unprotected')
  await run('backrunProtected()', 'backrunProtected', 'backrun · Landfall')

  // --- 5. manifest ---------------------------------------------------------------------------
  const manifest = {
    label: 'live',
    recordedAt: new Date().toISOString(),
    chainId,
    rpcUrl: RPC,
    deployment: { ...state, chainId },
    relayHash: '0x' + Buffer.from([]).toString('hex'),
    steps,
  }
  // keccak256("landfall-demo-arrival"), matching Demo.s.sol._relayHash()
  manifest.relayHash = keccak('landfall-demo-arrival')

  mkdirSync(resolve(FRONTEND, 'public/run'), { recursive: true })
  mkdirSync(resolve(FRONTEND, 'public/replay'), { recursive: true })
  mkdirSync(resolve(FRONTEND, 'public/deployments'), { recursive: true })
  writeFileSync(resolve(FRONTEND, 'public/run/live.json'), JSON.stringify(manifest, null, 2))
  writeFileSync(
    resolve(FRONTEND, `public/deployments/${chainId}.json`),
    JSON.stringify(manifest.deployment, null, 2),
  )
  const archived = resolve(FRONTEND, 'public/replay/archived-run.json')
  if (!existsSync(archived) || process.argv.includes('--archive')) {
    writeFileSync(
      archived,
      JSON.stringify({ ...manifest, label: `run of ${new Date().toUTCString()}` }, null, 2),
    )
  }
  log(`manifest written: ${steps.length} transactions`)

  // --- 6. serve --------------------------------------------------------------------------------
  if (!SERVE) {
    log('done (--no-serve)')
    if (!external && anvil) log('anvil is still running; the frontend needs it for replay reads')
    return
  }
  log('starting the frontend on http://localhost:5173')
  const vite = spawn('npm', ['run', 'dev'], {
    cwd: FRONTEND,
    stdio: 'inherit',
    env: { ...process.env, VITE_RPC_URL: RPC },
  })
  const shutdown = () => {
    vite.kill()
    if (anvil) anvil.kill()
    process.exit(0)
  }
  process.on('SIGINT', shutdown)
  process.on('SIGTERM', shutdown)
}

/** keccak256 of a UTF-8 string, via the chain we already have running. */
function keccak(s) {
  const r = spawnSync('cast', ['keccak', s], { encoding: 'utf8' })
  if (r.status !== 0) fail('cast keccak failed')
  return r.stdout.trim()
}

main().catch((e) => fail(e.message ?? String(e)))
