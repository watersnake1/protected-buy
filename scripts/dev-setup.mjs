// Local development on an anvil mainnet fork (`pnpm anvil:fork` must be running):
//  1. clears code on anvil's unlocked accounts and on DEV_USER. Anvil's well-known test accounts carry EIP-7702
//     delegations on mainnet (sweepers that forward incoming ETH), which a fork inherits.
//  2. gives DEV_USER 100 ETH (if set), then runs contracts/script/DevSetup.s.sol: deploys the factory with three
//     markets (USDC/WETH, WBTC/USDC, WBTC/WETH), sells puts on each router's grid and sends DEV_USER 50,000 USDC.
//  3. writes VITE_CHAIN_ID / VITE_FACTORY_ADDRESS to frontend/.env.local.
// Usage: pnpm dev:setup                  (dev user = anvil account #1)
//        DEV_USER=0xYourWallet pnpm dev:setup
import { execFileSync } from 'node:child_process'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const rpcUrl = process.env.ANVIL_RPC_URL ?? 'http://127.0.0.1:8545'

async function rpc(method, params = []) {
  const res = await fetch(rpcUrl, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  })
  const body = await res.json()
  if (body.error) throw new Error(`${method}: ${body.error.message}`)
  return body.result
}

const chainId = parseInt(await rpc('eth_chainId'), 16)
if (chainId !== 31337) throw new Error(`expected anvil (31337) at ${rpcUrl}, got chain ${chainId}`)

const accounts = await rpc('eth_accounts')
const devUser = process.env.DEV_USER ?? accounts[1]
for (const a of new Set([...accounts, devUser])) await rpc('anvil_setCode', [a, '0x'])
if (process.env.DEV_USER) await rpc('anvil_setBalance', [devUser, '0x56BC75E2D63100000']) // 100 ETH
console.log(`cleared delegated code on ${accounts.length} anvil accounts; dev user ${devUser}`)

execFileSync(
  'forge',
  ['script', 'script/DevSetup.s.sol', '--rpc-url', rpcUrl, '--broadcast', '--unlocked', '--sender', accounts[0]],
  { cwd: join(root, 'contracts'), stdio: 'inherit', env: { ...process.env, DEV_USER: devUser } },
)
execFileSync('node', [join(root, 'scripts/write-frontend-env.mjs'), 'anvil'], { stdio: 'inherit' })
