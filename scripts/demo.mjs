#!/usr/bin/env node
/**
 * `npm run demo` — one command, end to end.
 *
 *   1. start a local chain
 *   2. deploy Uniswap v4 + Landfall onto it (real PoolManager, CREATE2-mined hook)
 *   3. warm the oracle with heartbeat swaps, advancing the chain clock between each
 *   4. serve the frontend + a tiny control API
 *   5. wait for the presenter to press space / "Run live", then broadcast the eight
 *      Demo Day transactions one by one and write their hashes
 *
 * `--no-serve` still fires the scenario immediately and exits (for scripts).
 *
 * Nothing in the manifest is a value. It is a list of transaction hashes; the frontend decodes
 * the logs itself.
 */
import { spawn, spawnSync } from 'node:child_process'
import { createServer } from 'node:http'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = resolve(HERE, '..')
const CONTRACTS = resolve(ROOT, 'contracts')
const FRONTEND = resolve(ROOT, 'frontend')

const RPC = process.env.DEMO_RPC ?? 'http://127.0.0.1:8545'
const PORT = Number(new URL(RPC).port || 8545)
const CONTROL_PORT = Number(process.env.DEMO_CONTROL_PORT ?? 8787)
// PUBLIC, WELL-KNOWN ANVIL TEST KEY. This is account #0 of Foundry's default mnemonic
// ("test test test ... junk"); the same literal appears in forge-std's own test suite. It exists
// only so `npm run demo` works with zero setup on a throwaway local chain. It holds nothing on
// any real network, and NOTHING in this repository ever needs a funded key.
const PK = process.env.PRIVATE_KEY ?? '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'
const RECIPIENT = process.env.RECIPIENT ?? '0x70997970C51812dc3A010C7d01b50e0d17dc79C8'
const SERVE = !process.argv.includes('--no-serve')

const env = { ...process.env, PRIVATE_KEY: PK, RECIPIENT, FOUNDRY_DISABLE_NIGHTLY_WARNING: '1' }

let anvil = null
let chainId = 0
let deployment = null
let runCount = 0

const status = {
  ready: false,
  running: false,
  phase: 'booting',
  message: 'starting chain',
  steps: [],
  relayHash: null,
  error: null,
  recordedAt: null,
}

function log(msg) {
  process.stdout.write(`\x1b[36m[demo]\x1b[0m ${msg}\n`)
}
function fail(msg) {
  process.stderr.write(`\x1b[31m[demo] ${msg}\x1b[0m\n`)
  if (anvil) anvil.kill()
  process.exit(1)
}

function publicStatus() {
  return {
    ready: status.ready,
    running: status.running,
    phase: status.phase,
    message: status.message,
    steps: status.steps,
    relayHash: status.relayHash,
    error: status.error,
    recordedAt: status.recordedAt,
    chainId,
    rpcUrl: RPC,
    deployment,
  }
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
    throw new Error(`forge script ${sig} failed`)
  }
  return r.stdout ?? ''
}

function broadcastHashes(sigName) {
  const path = resolve(CONTRACTS, `broadcast/Demo.s.sol/${chainId}/${sigName}-latest.json`)
  if (!existsSync(path)) return []
  const j = JSON.parse(readFileSync(path, 'utf8'))
  return (j.transactions ?? []).map((t) => t.hash).filter(Boolean)
}

function keccak(s) {
  const r = spawnSync('cast', ['keccak', s], { encoding: 'utf8' })
  if (r.status !== 0) throw new Error('cast keccak failed')
  return r.stdout.trim()
}

function writeManifest() {
  const manifest = {
    label: 'live',
    recordedAt: status.recordedAt ?? new Date().toISOString(),
    chainId,
    rpcUrl: RPC,
    deployment,
    relayHash: status.relayHash,
    steps: status.steps,
  }
  mkdirSync(resolve(FRONTEND, 'public/run'), { recursive: true })
  mkdirSync(resolve(FRONTEND, 'public/replay'), { recursive: true })
  mkdirSync(resolve(FRONTEND, 'public/deployments'), { recursive: true })
  writeFileSync(resolve(FRONTEND, 'public/run/live.json'), JSON.stringify(manifest, null, 2))
  writeFileSync(resolve(FRONTEND, `public/deployments/${chainId}.json`), JSON.stringify(deployment, null, 2))
  return manifest
}

async function runScenario() {
  if (status.running) throw new Error('already running')
  status.running = true
  status.error = null
  status.steps = []
  status.recordedAt = new Date().toISOString()
  runCount += 1
  const salt = `landfall-demo-arrival-${runCount}-${Date.now()}`
  env.DEMO_SALT = salt
  status.relayHash = keccak(salt)
  status.phase = 'firing'
  status.message = 'origin deposit'
  writeManifest()

  const run = async (sig, id, label, waitAfter = 0) => {
    status.message = label
    forge(sig)
    const name = sig.replace(/\(.*/, '')
    const hashes = broadcastHashes(name)
    const hash = hashes[hashes.length - 1]
    if (!hash) throw new Error(`no transaction hash recorded for ${sig}`)
    status.steps.push({ id, label, hash })
    log(`${label.padEnd(28)} ${hash}`)
    writeManifest()
    if (waitAfter) await advance(waitAfter)
  }

  try {
    await run('deposit()', 'deposit', 'origin deposit', 4)
    status.phase = 'deposited'
    await run('register()', 'register', 'register()', 90)
    status.phase = 'registered'
    await run('frontrunControl()', 'frontrunControl', 'frontrun · unprotected')
    await run('frontrunProtected()', 'frontrunProtected', 'frontrun · Landfall')
    status.phase = 'attacked'
    await run('landControl()', 'landControl', 'landing · unprotected')
    await run('landProtected()', 'landProtected', 'landing · Landfall')
    status.phase = 'settled'
    await run('backrunControl()', 'backrunControl', 'backrun · unprotected')
    await run('backrunProtected()', 'backrunProtected', 'backrun · Landfall')
    status.phase = 'complete'
    status.message = 'done'
    const manifest = writeManifest()
    const archived = resolve(FRONTEND, 'public/replay/archived-run.json')
    if (!existsSync(archived) || process.argv.includes('--archive')) {
      writeFileSync(
        archived,
        JSON.stringify({ ...manifest, label: `run of ${new Date().toUTCString()}` }, null, 2),
      )
    }
    log(`manifest written: ${status.steps.length} transactions`)
  } catch (e) {
    status.error = e.message ?? String(e)
    status.phase = 'error'
    status.message = status.error
    log(`run failed: ${status.error}`)
    throw e
  } finally {
    status.running = false
  }
}

function startControlServer() {
  const server = createServer((req, res) => {
    const url = new URL(req.url ?? '/', `http://127.0.0.1:${CONTROL_PORT}`)
    res.setHeader('Access-Control-Allow-Origin', '*')
    res.setHeader('Access-Control-Allow-Methods', 'GET,POST,OPTIONS')
    res.setHeader('Access-Control-Allow-Headers', 'content-type')
    if (req.method === 'OPTIONS') {
      res.writeHead(204)
      res.end()
      return
    }
    if (url.pathname === '/api/status' && req.method === 'GET') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify(publicStatus()))
      return
    }
    if (url.pathname === '/api/run' && req.method === 'POST') {
      if (!status.ready) {
        res.writeHead(503, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ error: 'chain not ready', ...publicStatus() }))
        return
      }
      if (status.running) {
        res.writeHead(409, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ error: 'already running', ...publicStatus() }))
        return
      }
      res.writeHead(202, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: true, ...publicStatus() }))
      runScenario().catch(() => {
        /* status.error already set */
      })
      return
    }
    res.writeHead(404)
    res.end()
  })
  server.listen(CONTROL_PORT, '127.0.0.1', () => {
    log(`control API on http://127.0.0.1:${CONTROL_PORT}  (POST /api/run)`)
  })
  return server
}

async function main() {
  status.message = 'starting chain'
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
  chainId = Number(await rpc('eth_chainId'))

  status.message = 'deploying'
  log('deploying Uniswap v4 + Landfall')
  try {
    forge('deployAll()')
  } catch (e) {
    fail(e.message)
  }
  const state = JSON.parse(readFileSync(resolve(CONTRACTS, 'demo-state.json'), 'utf8'))
  deployment = { ...state, chainId }
  log(`hook ${state.hook} (low 14 bits 0x${(BigInt(state.hook) & 0x3fffn).toString(16)})`)

  status.message = 'warming oracle'
  log('warming the 60 s oracle window with heartbeat swaps')
  for (let i = 0; i < 8; i++) {
    await advance(15)
    try {
      forge('warm(uint256)', [String(i)])
    } catch (e) {
      fail(e.message)
    }
  }
  await advance(15)

  status.ready = true
  status.phase = 'armed'
  status.message = 'press space to fire'
  writeManifest()

  if (!SERVE) {
    try {
      await runScenario()
    } catch (e) {
      fail(e.message)
    }
    log('done (--no-serve)')
    if (!external && anvil) log('anvil is still running; the frontend needs it for replay reads')
    return
  }

  startControlServer()
  log('starting the frontend on http://localhost:5173')
  log('armed — press space in the browser to fire both lanes')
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

main().catch((e) => fail(e.message ?? String(e)))
