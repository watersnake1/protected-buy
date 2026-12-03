// Writes the router address from the latest DevSetup broadcast into frontend/.env.local (keeping other keys).
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const broadcast = join(root, 'contracts/broadcast/DevSetup.s.sol/31337/run-latest.json')
const run = JSON.parse(readFileSync(broadcast, 'utf8'))
const router = run.returns?.router?.value
if (!router) throw new Error(`no router address in ${broadcast}`)

const envPath = join(root, 'frontend/.env.local')
const env = new Map()
if (existsSync(envPath)) {
  for (const line of readFileSync(envPath, 'utf8').split('\n')) {
    const m = line.match(/^([A-Z0-9_]+)=(.*)$/)
    if (m) env.set(m[1], m[2])
  }
}
env.set('VITE_CHAIN_ID', '31337')
env.set('VITE_ROUTER_ADDRESS', router)
if (!env.get('VITE_ANVIL_RPC_URL')) env.set('VITE_ANVIL_RPC_URL', 'http://127.0.0.1:8545')
writeFileSync(envPath, [...env].map(([k, v]) => `${k}=${v}`).join('\n') + '\n')
console.log(`frontend/.env.local: VITE_ROUTER_ADDRESS=${router} (chain 31337)`)
