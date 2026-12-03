// Sepolia deployment: Panoptic V2 core + USDC/WETH market, then the router behind a timelock, then (optionally) seed
// seller liquidity. See contracts/script/sepolia/*.s.sol for what each step does and its env variables.
//
//   node scripts/deploy-sepolia.mjs [--dry-run] [--steps panoptic,router,seed]
//
//   default steps: panoptic,router (add `seed` to sell puts on the router's grid; needs some Sepolia ETH)
//   real run:  broadcasts to `sepolia` (SEPOLIA_RPC_URL) from the cast keystore DEPLOYER_ACCOUNT (default "deployer"),
//              verifies on Etherscan, records addresses in contracts/deployments/sepolia-*.json
//   --dry-run: runs against a local anvil fork of Sepolia (`pnpm anvil:fork:sepolia`, ANVIL_SEPOLIA_RPC_URL, default
//              http://127.0.0.1:8546) from anvil's first unlocked account; writes deployments/*.fork.json instead
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const contracts = join(root, 'contracts')
const args = process.argv.slice(2)
const dryRun = args.includes('--dry-run')
const stepsArg = args[args.indexOf('--steps') + 1]
const steps = args.includes('--steps') && stepsArg ? stepsArg.split(',') : ['panoptic', 'router']
const suffix = dryRun ? '.fork.json' : '.json'
const panopticFile = `deployments/sepolia-panoptic${suffix}`
const routerFile = `deployments/sepolia-router${suffix}`

let rpcUrl = 'sepolia'
let sender = []
if (dryRun) {
  rpcUrl = process.env.ANVIL_SEPOLIA_RPC_URL ?? 'http://127.0.0.1:8546'
  const rpc = async (method, params = []) => {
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
}

// Panoptic's gas use depends on block time (oracle epochs, interest), so estimates need generous headroom.
const common = ['--rpc-url', rpcUrl, '--broadcast', '--slow', '--gas-estimate-multiplier', '200', ...sender]
// dry runs keep their broadcast logs out of broadcast/ (real Sepolia records live there under the same chain id)
const broadcastDir = dryRun ? { FOUNDRY_BROADCAST: 'broadcast-fork' } : {}
const run = (script, env) =>
  execFileSync('forge', ['script', script, ...common], {
    cwd: contracts,
    stdio: 'inherit',
    env: { ...process.env, ...broadcastDir, ...env },
  })

if (steps.includes('panoptic')) {
  run('script/sepolia/DeployPanopticSepolia.s.sol', { DEPLOYMENTS_FILE: panopticFile })
}
if (steps.includes('router')) {
  run('script/sepolia/DeployRouterSepolia.s.sol', { PANOPTIC_DEPLOYMENTS_FILE: panopticFile, DEPLOYMENTS_FILE: routerFile })
}
if (steps.includes('seed')) {
  const router = JSON.parse(readFileSync(join(contracts, routerFile), 'utf8')).router
  run('script/sepolia/SeedSepolia.s.sol', { ROUTER: router })
}
console.log(`\nDone. Addresses: contracts/${panopticFile}, contracts/${routerFile}`)
