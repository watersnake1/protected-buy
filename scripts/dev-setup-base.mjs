// Local development on an anvil fork of Base (`pnpm anvil:fork:base` must be running, chain id 31337, port 8547).
// Panoptic V2 is not on Base, so this deploys it on the fork first (fork only: Panoptic is BUSL-1.1).
//  1. clears code on anvil's unlocked accounts and on DEV_USER (anvil's test accounts may carry EIP-7702 delegations
//     inherited from the forked chain) and gives DEV_USER 100 ETH if set.
//  2. contracts/script/base/DeployPanopticBaseFork.s.sol: Panoptic V2 core and a WETH/USDC market.
//  3. contracts/script/base/DeployBase.s.sol: the factory and the WETH/USDC router (timelocks with the deployer as
//     multisig).
//  4. contracts/script/base/SeedBaseFork.s.sol: put sellers on the router's grid, 20,000 USDC to DEV_USER.
//  5. writes frontend/.env.local (pnpm frontend:env base --fork).
// Usage: pnpm dev:setup:base                  (dev user = anvil account #1)
//        DEV_USER=0xYourWallet pnpm dev:setup:base
import { execFileSync } from 'node:child_process'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const contracts = join(root, 'contracts')
const rpcUrl = process.env.ANVIL_BASE_RPC_URL ?? 'http://127.0.0.1:8547'
const BASE_WETH = '0x4200000000000000000000000000000000000006'

async function rpc(method, params = []) {
  const res = await fetch(rpcUrl, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  }).catch(() => {
    console.error(`No anvil Base fork at ${rpcUrl}. Start one with: pnpm anvil:fork:base`)
    process.exit(1)
  })
  const body = await res.json()
  if (body.error) throw new Error(`${method}: ${body.error.message}`)
  return body.result
}

const chainId = parseInt(await rpc('eth_chainId'), 16)
if (chainId !== 31337) throw new Error(`expected anvil (31337) at ${rpcUrl}, got chain ${chainId}`)
if ((await rpc('eth_getCode', [BASE_WETH, 'latest'])) === '0x') throw new Error(`${rpcUrl} is not a fork of Base`)

const accounts = await rpc('eth_accounts')
const deployer = accounts[0]
const devUser = process.env.DEV_USER ?? accounts[1]
for (const a of new Set([...accounts, devUser])) await rpc('anvil_setCode', [a, '0x'])
if (process.env.DEV_USER) await rpc('anvil_setBalance', [devUser, '0x56BC75E2D63100000']) // 100 ETH
console.log(`cleared delegated code on ${accounts.length} anvil accounts; dev user ${devUser}`)

const forge = (script, env = {}) =>
  execFileSync('forge', ['script', script, '--rpc-url', rpcUrl, '--broadcast', '--unlocked', '--sender', deployer], {
    cwd: contracts,
    stdio: 'inherit',
    env: { ...process.env, ...env },
  })
forge('script/base/DeployPanopticBaseFork.s.sol', { DEPLOYMENTS_FILE: 'deployments/base-panoptic.fork.json' })
forge('script/base/DeployBase.s.sol', {
  PANOPTIC_POOL: '',
  PANOPTIC_DEPLOYMENTS_FILE: 'deployments/base-panoptic.fork.json',
  MULTISIG: deployer,
  ALLOW_EOA_MULTISIG: 'true',
  DEPLOYMENTS_FILE: 'deployments/base.fork.json',
})
forge('script/base/SeedBaseFork.s.sol', { ROUTER: '', DEV_USER: devUser })
execFileSync('node', [join(root, 'scripts/write-frontend-env.mjs'), 'base', '--fork'], { stdio: 'inherit' })
