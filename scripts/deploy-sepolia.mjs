// Sepolia deployment: Panoptic V2 core + USDC/WETH market, then the router (a TransparentUpgradeableProxy whose
// parameters and ProxyAdmin are owned by two timelocks), then (optionally) seed seller liquidity. See contracts/script/sepolia/*.s.sol for what each step does and its env variables.
//
//   node scripts/deploy-sepolia.mjs [--dry-run] [--resume] [--steps panoptic,router,seed]
//   node scripts/deploy-sepolia.mjs [--dry-run] --steps upgrade            deploy a new release and schedule it
//   node scripts/deploy-sepolia.mjs [--dry-run] --steps upgrade-execute    upgrade the proxy once the delay has passed
//
//   --resume:  continue an interrupted broadcast of the first step listed (same nonces and addresses) instead of
//              starting it over; later steps run normally. Interrupted steps are also resumed automatically (3 tries).
//   default steps: panoptic,router (add `seed` to sell puts on the router's grid; needs some Sepolia ETH)
//   real run:  broadcasts to `sepolia` (SEPOLIA_RPC_URL) from the cast keystore DEPLOYER_ACCOUNT (default "deployer"),
//              verifies on Etherscan, records addresses in contracts/deployments/sepolia-*.json. The keystore password is
//              prompted for, or read from DEPLOYER_PASSWORD_FILE (keep that file outside the repo, mode 600, and delete
//              it afterwards).
//   --dry-run: runs against a local anvil fork of Sepolia (`pnpm anvil:fork:sepolia`, ANVIL_SEPOLIA_RPC_URL, default
//              http://127.0.0.1:8546) from anvil's first unlocked account; writes deployments/*.fork.json instead.
//              `upgrade-execute` skips the fork's clock ahead to the end of the timelock delay.
//   upgrade:   needs the deployer to be a proposer and executor of the upgrade timelock (the default, MULTISIG unset).
//              Run `pnpm check:layout` first.
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, renameSync, rmSync, statSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const contracts = join(root, 'contracts')
const args = process.argv.slice(2)
const dryRun = args.includes('--dry-run')
let resumeFirst = args.includes('--resume')
const stepsArg = args[args.indexOf('--steps') + 1]
const steps = args.includes('--steps') && stepsArg ? stepsArg.split(',') : ['panoptic', 'router']
const suffix = dryRun ? '.fork.json' : '.json'
const panopticFile = `deployments/sepolia-panoptic${suffix}`
const routerFile = `deployments/sepolia-router${suffix}`
const upgradeFile = `deployments/sepolia-upgrade${suffix}`

let rpcUrl = 'sepolia'
let sender = []
let rpc
if (dryRun) {
  rpcUrl = process.env.ANVIL_SEPOLIA_RPC_URL ?? 'http://127.0.0.1:8546'
  rpc = async (method, params = []) => {
    const res = await fetch(rpcUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
    }).catch(() => {
      console.error(`No anvil Sepolia fork at ${rpcUrl}. Start one with: pnpm anvil:fork:sepolia`)
      process.exit(1)
    })
    const body = await res.json()
    if (body.error) throw new Error(`${method}: ${body.error.message}`)
    return body.result
  }
  if (parseInt(await rpc('eth_chainId'), 16) !== 11155111) throw new Error(`${rpcUrl} is not a Sepolia fork`)
  const [account] = await rpc('eth_accounts')
  await rpc('anvil_setCode', [account, '0x']) // anvil's test accounts may carry EIP-7702 code on public chains
  sender = ['--unlocked', '--sender', account]
} else {
  sender = ['--account', process.env.DEPLOYER_ACCOUNT ?? 'deployer', '--verify']
  // Optional: unlock the keystore from a file (path only; the password is never printed or passed on a command line)
  if (process.env.DEPLOYER_PASSWORD_FILE) sender.push('--password-file', process.env.DEPLOYER_PASSWORD_FILE)
}

// Gas limits come from the network, not from Foundry's local simulation: Sepolia's current rules charge several times
// more for contract creation than Foundry's EVM models (a deploy that simulated at 577k gas needed 3.8M), so
// --skip-simulation makes forge ask the RPC node to estimate each transaction right before sending it. The 2x buffer
// covers Panoptic's time-dependent gas use (oracle epochs, interest accrual).
const common = ['--rpc-url', rpcUrl, '--broadcast', '--slow', '--skip-simulation', '--gas-estimate-multiplier', '200', ...sender]

/** Fail loudly if an address recorded by a step has no code on-chain (records are written before broadcasting). */
function assertDeployed(label, address) {
  const code = execFileSync('cast', ['code', address, '--rpc-url', rpcUrl], { cwd: contracts, encoding: 'utf8' }).trim()
  if (code === '0x' || code === '') throw new Error(`${label} ${address} has no code on-chain: the step did not complete`)
  console.log(`checked on-chain: ${label} ${address}`)
}
// dry runs keep their broadcast logs out of broadcast/ (real Sepolia records live there under the same chain id)
const broadcastDir = dryRun ? 'broadcast-fork' : 'broadcast'
const failedVerification = []

const broadcastFile = (script) => join(contracts, broadcastDir, script.split('/').pop(), '11155111', 'run-latest.json')

/** True when this attempt (started at `since`) left a broadcast record that can be resumed. */
function broadcastStarted(script, since) {
  const file = broadcastFile(script)
  return existsSync(file) && statSync(file).mtimeMs >= since
}

/** True when forge's broadcast record shows every transaction of `script` mined successfully. */
function broadcastComplete(script) {
  const file = broadcastFile(script)
  try {
    const run = JSON.parse(readFileSync(file, 'utf8'))
    return run.transactions.length > 0 && run.receipts.length === run.transactions.length &&
      run.receipts.every((r) => r.status === '0x1')
  } catch {
    return false
  }
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** Forge keeps per-transaction "sensitive" broadcast data in cache/<script>/<chain>/, which a fork dry run (same chain
 *  id) would overwrite, breaking a later --resume of a real run. Dry runs set the real files aside and restore them. */
function withRealCacheSetAside(script, fn) {
  if (!dryRun) return fn()
  const dir = join(contracts, 'cache', script.split('/').pop(), '11155111')
  const backup = `${dir}.real`
  if (existsSync(dir)) renameSync(dir, backup)
  const restore = () => {
    rmSync(dir, { recursive: true, force: true })
    if (existsSync(backup)) renameSync(backup, dir)
  }
  return fn().finally(restore)
}

async function run(script, env) {
  return withRealCacheSetAside(script, () => runForge(script, env))
}

async function runForge(script, env) {
  let resume = resumeFirst
  resumeFirst = false
  for (let attempt = 0; ; attempt++) {
    const started = Date.now()
    try {
      execFileSync('forge', ['script', script, ...common, ...(resume ? ['--resume'] : [])], {
        cwd: contracts,
        stdio: 'inherit',
        env: { ...process.env, FOUNDRY_BROADCAST: broadcastDir, ...env },
      })
      return
    } catch (e) {
      // With --verify, forge exits non-zero when Etherscan verification fails even though everything was deployed.
      // Carry on in that case; verification can be retried on its own.
      if (!dryRun && broadcastComplete(script)) {
        failedVerification.push(script)
        console.warn(`\n${script}: all transactions mined, but verification did not complete; continuing.\n`)
        return
      }
      // RPC nodes lagging behind (nonces, state) cut runs short. A broadcast that started is resumed where it stopped;
      // a run that failed before broadcasting anything is simply retried.
      if (attempt >= 3) throw e
      const partial = resume || broadcastStarted(script, started)
      console.warn(
        `\n${script} did not complete; ${partial ? 'resuming' : 'retrying'} in 20s (attempt ${attempt + 1}/3)\n`,
      )
      await sleep(20_000)
      resume = partial
    }
  }
}

const recorded = (file, key) => JSON.parse(readFileSync(join(contracts, file), 'utf8'))[key]
const cast = (...a) => execFileSync('cast', [...a, '--rpc-url', rpcUrl], { cwd: contracts, encoding: 'utf8' }).trim()
/** When the recorded upgrade becomes executable, from the timelock itself (forge's simulated timestamps lag a little). */
const upgradeReadyAt = () =>
  Number(cast('call', recorded(upgradeFile, 'upgrader'), 'getTimestamp(bytes32)(uint256)', recorded(upgradeFile, 'operationId')).split(' ')[0])

if (steps.includes('panoptic')) {
  await run('script/sepolia/DeployPanopticSepolia.s.sol', { DEPLOYMENTS_FILE: panopticFile })
  assertDeployed('PanopticPool', recorded(panopticFile, 'panopticPool'))
}
if (steps.includes('router')) {
  assertDeployed('PanopticPool', recorded(panopticFile, 'panopticPool'))
  await run('script/sepolia/DeployRouterSepolia.s.sol', { PANOPTIC_DEPLOYMENTS_FILE: panopticFile, DEPLOYMENTS_FILE: routerFile })
  assertDeployed('ProtectedBuyRouter (proxy)', recorded(routerFile, 'router'))
  assertDeployed('ProxyAdmin', recorded(routerFile, 'proxyAdmin'))
  assertDeployed('upgrade TimelockController', recorded(routerFile, 'upgradeTimelock'))
}
if (steps.includes('seed')) {
  const router = recorded(routerFile, 'router')
  assertDeployed('ProtectedBuyRouter', router)
  await run('script/sepolia/SeedSepolia.s.sol', { ROUTER: router })
}
if (steps.includes('upgrade')) {
  const router = recorded(routerFile, 'router')
  assertDeployed('ProtectedBuyRouter', router)
  await run('script/UpgradeRouter.s.sol', { ROUTER: router, SCHEDULE: 'true', UPGRADE_FILE: upgradeFile })
  assertDeployed('implementation (new)', recorded(upgradeFile, 'implementation'))
  const readyAt = upgradeReadyAt()
  console.log(`\nScheduled. Executable from ${new Date(readyAt * 1000).toISOString()}: --steps upgrade-execute`)
}
if (steps.includes('upgrade-execute')) {
  const readyAt = upgradeReadyAt()
  // TimelockController: 0 = unknown operation, 1 = already executed (ExecuteUpgrade then only checks and records)
  if (readyAt === 0) throw new Error('No pending upgrade in the timelock: run --steps upgrade first')
  const now = Number(cast('block', 'latest', '-f', 'timestamp'))
  if (now < readyAt && dryRun) {
    // the fork's clock does not run ahead by itself: jump to the end of the delay
    await rpc('evm_setNextBlockTimestamp', [readyAt + 1])
    await rpc('evm_mine')
    console.log(`fork clock moved ahead ${readyAt + 1 - now}s to the end of the timelock delay`)
  } else if (now < readyAt) {
    console.error(`The timelock delay has not passed: executable from ${new Date(readyAt * 1000).toISOString()}`)
    process.exit(1)
  }
  await run('script/ExecuteUpgrade.s.sol', { UPGRADE_FILE: upgradeFile, DEPLOYMENTS_FILE: routerFile })
}
console.log(`\nDone. Addresses: contracts/${panopticFile}, contracts/${routerFile}`)
for (const script of failedVerification) {
  const account = process.env.DEPLOYER_ACCOUNT ?? 'deployer'
  console.log(`Retry verification: cd contracts && forge script ${script} --rpc-url sepolia --resume --verify --account ${account}`)
}
console.log(`Point the frontend at it: pnpm frontend:env sepolia${dryRun ? ' --fork' : ''}`)
