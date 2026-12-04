// Points the frontend at a deployment by writing frontend/.env.local (other keys are kept).
//
//   node scripts/write-frontend-env.mjs anvil            router from the latest DevSetup broadcast (pnpm dev:setup)
//   node scripts/write-frontend-env.mjs sepolia          router from contracts/deployments/sepolia-router.json
//   node scripts/write-frontend-env.mjs sepolia --fork   router from the dry-run record; reads from the local
//                                                        Sepolia fork (pnpm anvil:fork:sepolia)
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const [target = 'anvil', ...flags] = process.argv.slice(2)
const fork = flags.includes('--fork')
const readJson = (path) => {
  if (!existsSync(path)) throw new Error(`${path} not found: deploy first`)
  return JSON.parse(readFileSync(path, 'utf8'))
}

const envPath = join(root, 'frontend/.env.local')
const env = new Map()
if (existsSync(envPath)) {
  for (const line of readFileSync(envPath, 'utf8').split('\n')) {
    const m = line.match(/^([A-Z0-9_]+)=(.*)$/)
    if (m) env.set(m[1], m[2])
  }
}

let router
if (target === 'anvil') {
  const run = readJson(join(root, 'contracts/broadcast/DevSetup.s.sol/31337/run-latest.json'))
  router = run.returns?.router?.value
  env.set('VITE_CHAIN_ID', '31337')
  if (!env.get('VITE_ANVIL_RPC_URL')) env.set('VITE_ANVIL_RPC_URL', 'http://127.0.0.1:8545')
  if (env.get('VITE_SEPOLIA_RPC_URL')?.includes('127.0.0.1')) env.delete('VITE_SEPOLIA_RPC_URL') // stale fork URL
} else if (target === 'sepolia') {
  router = readJson(join(root, `contracts/deployments/sepolia-router${fork ? '.fork' : ''}.json`)).router
  env.set('VITE_CHAIN_ID', '11155111')
  if (fork) env.set('VITE_SEPOLIA_RPC_URL', process.env.ANVIL_SEPOLIA_RPC_URL ?? 'http://127.0.0.1:8546')
  else if (env.get('VITE_SEPOLIA_RPC_URL')?.includes('127.0.0.1')) env.delete('VITE_SEPOLIA_RPC_URL') // stale fork URL
} else {
  throw new Error(`unknown target "${target}" (use anvil or sepolia)`)
}
if (!router) throw new Error('no router address found')
env.set('VITE_ROUTER_ADDRESS', router)

writeFileSync(envPath, [...env].map(([k, v]) => `${k}=${v}`).join('\n') + '\n')
console.log(`frontend/.env.local: chain ${env.get('VITE_CHAIN_ID')}, router ${router}${fork ? ' (local fork)' : ''}`)
console.log('Restart `pnpm dev` to pick it up.')
