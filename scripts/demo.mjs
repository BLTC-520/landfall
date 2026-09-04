#!/usr/bin/env node
/**
 * `npm run demo` — one command, end to end.
 *
 * Runs against a local Anvil by default, or against any public chain via DEMO_RPC:
 *
 *   DEMO_RPC=https://sepolia.unichain.org PRIVATE_KEY=0x... RECIPIENT=0x... npm run demo
 *
 * The difference that matters is the clock. A dev chain is fast-forwarded with
 * `evm_increaseTime`; a public chain has no such RPC, so the pipeline waits real wall-clock
 * seconds instead. The 60-second TWAP is the whole mechanism and cannot be faked either way.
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
const ANVIL_KEY = '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'
const PK = process.env.PRIVATE_KEY ?? ANVIL_KEY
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

/**
 * Does this chain let us fast-forward? Anvil and Hardhat do; no public network does.
 * Probed once with a zero-second nudge, which is a no-op even where it succeeds.
 */
async function supportsTimeTravel() {
  try {
    await rpc('evm_increaseTime', [0])
    return true
  } catch {
    return false
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

/**
 * Advance the chain by `seconds`. On a dev chain that is instant. On a public chain it is a
 * real wait, reported as a countdown so a long run does not look like a hang.
 */
async function advance(seconds, devChain) {
  if (devChain) {
    await rpc('evm_increaseTime', [seconds])
    await rpc('evm_mine', [])
    return
  }
  const until = Date.now() + seconds * 1000
  for (;;) {
    const left = Math.ceil((until - Date.now()) / 1000)
    if (left <= 0) break
    process.stdout.write(`\r\x1b[36m[demo]\x1b[0m waiting ${left}s for the chain clock   `)
    await sleep(Math.min(1000, until - Date.now()))
  }
  process.stdout.write('\r\x1b[2K')
}

/**
 * On a dev chain simulation is pointless overhead and transactions can be fired in a batch.
 * On a public chain we want forge to estimate gas properly (`--skip-simulation` off) and to
 * send one transaction at a time, waiting for each receipt (`--slow`), so a re-ordered or
 * dropped nonce cannot corrupt the run.
 */
function forge(sig, args = [], devChain = true, scriptEnv = env) {
  const paceFlags = devChain ? ['--skip-simulation'] : ['--slow']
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
      ...paceFlags,
      '-q',
    ],
    { cwd: CONTRACTS, env: scriptEnv, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] },
  )
  if (r.status !== 0) {
    process.stderr.write(r.stdout ?? '')
    process.stderr.write(r.stderr ?? '')
    fail(`forge script ${sig} failed`)
  }
  return r.stdout ?? ''
}

const PATH_SELECTED_SIG = 'PathSelected(bytes32,uint8,uint8,uint160,uint160,uint160,int256)'
const PATH_LABEL = ['PASS-THROUGH', 'INTERCEPT', 'DECLINE']

/** Read a 32-byte word out of ABI-encoded log data as an unsigned bigint. */
function word(data, index) {
  const start = 2 + index * 64
  return BigInt('0x' + data.slice(start, start + 64))
}

/** Interpret a 256-bit word as a signed integer. */
function asInt256(value) {
  const limit = 1n << 255n
  return value >= limit ? value - (1n << 256n) : value
}

/**
 * Confirm the protected landing actually took Path B.
 *
 * A run where the arrival expired, or where the pool drifted back inside theta before the fill,
 * still produces eight valid transactions and a well-formed manifest — it just proves the
 * opposite of what the demo claims. The decision is in the `PathSelected` log, so read it.
 */
async function assertIntercepted(hashes) {
  const topic = keccak(PATH_SELECTED_SIG)
  for (const hash of hashes) {
    const receipt = await rpc('eth_getTransactionReceipt', [hash])
    const entry = (receipt?.logs ?? []).find((l) => l.topics?.[0] === topic)
    if (!entry) continue

    const path = Number(word(entry.data, 0))
    const deviation = asInt256(word(entry.data, 5))
    const label = PATH_LABEL[path] ?? `unknown(${path})`

    if (path !== 1) {
      fail(
        `the protected landing took ${label}, not INTERCEPT (deviation ${deviation} bps).\n` +
          '       The manifest would render a demo that contradicts the claim, so this run is\n' +
          '       being rejected rather than served. On a public network the usual cause is the\n' +
          '       arrival missing its landBy window — re-run, or raise LAND_BY_SECONDS.',
      )
    }
    log(`landing verified: ${label}, deviation ${deviation} bps`)
    return
  }
  fail('no PathSelected log in the protected landing — the hook did not run')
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
  const devChain = await supportsTimeTravel()

  // A public chain needs a funded key of your own. Refusing here costs a second; discovering it
  // after a failed broadcast costs the run.
  if (!devChain && PK === ANVIL_KEY) {
    fail(
      `chain ${chainId} is a real network and PRIVATE_KEY is still the public Anvil test key.\n` +
        '       Set PRIVATE_KEY to a funded testnet key, and RECIPIENT to an address you control.',
    )
  }

  // The flight window. LandfallHook.maxWindowSeconds caps this at 600; on a real network the
  // steps between register() and the landing cost wall-clock time, and an arrival that misses
  // landBy is treated as an ordinary late fill — the landing would route pass-through and the
  // demo would show the wrong path with no error anywhere.
  const landBySeconds = devChain ? 300 : 570
  const scriptEnv = { ...env, LAND_BY_SECONDS: String(landBySeconds) }

  log(
    devChain
      ? `chain ${chainId} supports evm_increaseTime — fast-forwarding the clock`
      : `chain ${chainId} is a real network — the clock advances in real time (about 4 minutes of waiting)`,
  )

  // --- 2. deploy --------------------------------------------------------------------------
  log('deploying Uniswap v4 + Landfall')
  forge('deployAll()', [], devChain, scriptEnv)
  const state = JSON.parse(readFileSync(resolve(CONTRACTS, 'demo-state.json'), 'utf8'))
  log(`hook ${state.hook} (low 14 bits 0x${(BigInt(state.hook) & 0x3fffn).toString(16)})`)

  // --- 3. warm the oracle ------------------------------------------------------------------
  log('warming the 60 s oracle window with heartbeat swaps')
  for (let i = 0; i < 8; i++) {
    await advance(15, devChain)
    forge('warm(uint256)', [String(i)], devChain, scriptEnv)
  }
  await advance(15, devChain)

  // --- 4. the scenario ----------------------------------------------------------------------
  const steps = []
  const hashesBySig = {}
  const run = async (sig, id, label, waitAfter = 0) => {
    forge(sig, [], devChain, scriptEnv)
    const name = sig.replace(/\(.*/, '')
    const hashes = broadcastHashes(name, chainId)
    const hash = hashes[hashes.length - 1]
    if (!hash) fail(`no transaction hash recorded for ${sig}`)
    hashesBySig[name] = hashes
    steps.push({ id, label, hash })
    log(`${label.padEnd(28)} ${hash}`)
    if (waitAfter) await advance(waitAfter, devChain)
  }

  await run('deposit()', 'deposit', 'origin deposit', 4)
  await run('register()', 'register', 'register()', 90)
  await run('frontrunControl()', 'frontrunControl', 'frontrun · unprotected')
  await run('frontrunProtected()', 'frontrunProtected', 'frontrun · Landfall')
  await run('landControl()', 'landControl', 'landing · unprotected')
  await run('landProtected()', 'landProtected', 'landing · Landfall')
  await run('backrunControl()', 'backrunControl', 'backrun · unprotected')
  await run('backrunProtected()', 'backrunProtected', 'backrun · Landfall')

  // --- 4b. verify the landing actually intercepted ------------------------------------------
  // The one failure this pipeline could otherwise hide: a landing that missed its window, or a
  // pool that drifted back inside theta, produces a perfectly valid run whose headline is wrong.
  // Read the decision back out of the chain rather than trusting that it went as planned.
  await assertIntercepted(hashesBySig.landProtected ?? [])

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
  const snapshot = await collectSnapshot(manifest, state)
  writeFileSync(resolve(FRONTEND, 'public/replay/snapshot.json'), JSON.stringify(snapshot, null, 2))
  log(`manifest written: ${steps.length} transactions`)
  log(`snapshot written: ${snapshot.steps.length} receipts + view calls`)

  // --- 6. serve --------------------------------------------------------------------------------
  if (!SERVE) {
    log('done (--no-serve)')
    if (anvil) anvil.kill()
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

function castCalldata(signature, ...args) {
  const r = spawnSync('cast', ['calldata', signature, ...args], { encoding: 'utf8' })
  if (r.status !== 0) fail(`cast calldata ${signature} failed: ${r.stderr}`)
  return r.stdout.trim()
}

/**
 * Archive the raw receipts and view-call return data so the frontend can decode offline.
 * Stores logs, not display numbers — same decoder as a live RPC read.
 */
async function collectSnapshot(manifest, state) {
  const snapSteps = []
  for (const s of manifest.steps) {
    const receipt = await rpc('eth_getTransactionReceipt', [s.hash])
    if (!receipt) fail(`no receipt for ${s.id} ${s.hash}`)
    const block = await rpc('eth_getBlockByNumber', [receipt.blockNumber, false])
    snapSteps.push({
      id: s.id,
      label: s.label,
      hash: s.hash,
      blockNumber: receipt.blockNumber,
      timestamp: Number(block.timestamp),
      logs: (receipt.logs ?? []).map((l) => ({
        address: l.address,
        topics: l.topics,
        data: l.data,
      })),
    })
  }

  const views = {
    poolState: await rpc('eth_call', [
      { to: state.hook, data: castCalldata('poolState(bytes32)', state.poolId) },
      'latest',
    ]),
    solvency0: await rpc('eth_call', [
      { to: state.hook, data: castCalldata('solvency(address)', state.token0) },
      'latest',
    ]),
    solvency1: await rpc('eth_call', [
      { to: state.hook, data: castCalldata('solvency(address)', state.token1) },
      'latest',
    ]),
  }

  return {
    format: 'landfall-snapshot-v1',
    label: 'Demo Day run',
    recordedAt: manifest.recordedAt,
    chainId: manifest.chainId,
    deployment: manifest.deployment,
    relayHash: manifest.relayHash,
    steps: snapSteps,
    views,
  }
}

main().catch((e) => fail(e.message ?? String(e)))
