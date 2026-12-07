#!/usr/bin/env node
// Storage layout guard for the upgradable router.
//
// The router is an OpenZeppelin TransparentUpgradeableProxy; its implementation forwards most functions to modules,
// which run on the proxy's storage too. So:
//   1. every module must have exactly the implementation's storage layout (state is declared only in RouterBase);
//   2. the layout may only grow compatibly with the committed snapshot (contracts/storage-layout.json), since a new
//      implementation takes over the live proxy's storage: existing variables keep their slot, offset and type; new
//      variables come after them; structs may gain fields at the end only where they are mapping values (Leg,
//      Position), never where they sit in arrays or directly in a slot (Bucket, Params), since that would move the
//      data after them.
//
//   node scripts/check-storage-layout.mjs           check (CI)
//   node scripts/check-storage-layout.mjs --write   check modules against the router, then update the snapshot
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const CONTRACTS = join(dirname(fileURLToPath(import.meta.url)), '..', 'contracts')
const SNAPSHOT = join(CONTRACTS, 'storage-layout.json')
const ROUTER = 'ProtectedBuyRouter'
const MODULES = ['KeeperModule', 'BuyModule', 'UserModule', 'ViewModule']

// AST ids in type names change with every edit: t_struct(Bucket)20516_storage -> t_struct(Bucket)_storage
const norm = (t) => t?.replace(/(t_(?:struct|enum|contract|userDefinedValueType)\([^)]*\))\d+/g, '$1')
const slotVar = (v) => ({ label: v.label, slot: Number(v.slot), offset: v.offset, type: norm(v.type) })

function inspect(name) {
  try {
    return execFileSync('forge', ['inspect', name, 'storageLayout', '--json'], {
      cwd: CONTRACTS,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
    })
  } catch (e) {
    console.error(`forge inspect ${name} failed:\n${e.stderr || e.message}`)
    console.error('If the layout is missing from a cached artifact, run `forge build --force` in contracts/.')
    process.exit(1)
  }
}

// ERC-7201 namespaced variables (newer forge versions list them, e.g. OpenZeppelin Initializable's on the router) live
// in a hashed slot of their own, so they cannot collide with the sequential layout and are left out of both checks.
// That also keeps the snapshot the same whichever forge version writes it.
const namespaced = (id) => id.startsWith('erc7201(')

function layoutOf(name) {
  const raw = JSON.parse(inspect(name))
  const types = {}
  for (const [id, t] of Object.entries(raw.types ?? {})) {
    if (namespaced(id)) continue
    types[norm(id)] = {
      label: t.label,
      encoding: t.encoding,
      numberOfBytes: Number(t.numberOfBytes),
      ...(t.base && { base: norm(t.base) }),
      ...(t.key && { key: norm(t.key) }),
      ...(t.value && { value: norm(t.value) }),
      ...(t.members && { members: t.members.map(slotVar) }),
    }
  }
  return { storage: raw.storage.filter((v) => !namespaced(v.type)).map(slotVar), types }
}

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b)
const show = (v) => `${v.label} (slot ${v.slot}, offset ${v.offset}, ${v.type})`
const errors = []

// 1. modules share the router's layout
const router = layoutOf(ROUTER)
for (const m of MODULES) {
  const l = layoutOf(m)
  if (!same(l.storage, router.storage)) {
    errors.push(`${m}: storage differs from ${ROUTER}. Declare state only in RouterBase.`)
  }
}

if (process.argv.includes('--write')) {
  if (errors.length) {
    console.error(errors.join('\n'))
    process.exit(1)
  }
  writeFileSync(SNAPSHOT, JSON.stringify(router, null, 2) + '\n')
  console.log(`wrote ${SNAPSHOT}`)
  process.exit(0)
}

// 2. the router's layout extends the snapshot
const snap = JSON.parse(readFileSync(SNAPSHOT, 'utf8'))
snap.storage.forEach((v, i) => {
  const cur = router.storage[i]
  if (!cur || !same(cur, v)) errors.push(`variable ${i}: was ${show(v)}, now ${cur ? show(cur) : 'missing'}`)
})

// structs may grow only if they are never laid out inline (in a slot, an array or another struct)
const inline = new Set()
const asValue = new Set()
for (const l of [snap, router]) {
  for (const v of l.storage) inline.add(v.type)
  for (const t of Object.values(l.types)) {
    if (t.base) inline.add(t.base)
    if (t.key) inline.add(t.key)
    if (t.value) asValue.add(t.value)
    for (const m of t.members ?? []) inline.add(m.type)
  }
}
for (const [id, t] of Object.entries(snap.types)) {
  const cur = router.types[id]
  if (!cur) {
    if (snap.storage.some((v) => v.type === id)) errors.push(`type ${id} is gone`)
    continue
  }
  if (cur.encoding !== t.encoding || cur.label !== t.label) errors.push(`type ${id}: now ${cur.label} (${cur.encoding})`)
  const growable = asValue.has(id) && !inline.has(id)
  if (cur.numberOfBytes !== t.numberOfBytes && !(growable && cur.numberOfBytes > t.numberOfBytes)) {
    errors.push(`type ${t.label}: size ${t.numberOfBytes} -> ${cur.numberOfBytes} bytes${growable ? '' : ' (laid out inline: it may not change size)'}`)
  }
  ;(t.members ?? []).forEach((m, i) => {
    const c = cur.members?.[i]
    if (!c || !same(c, m)) errors.push(`${t.label}.${m.label}: was ${show(m)}, now ${c ? show(c) : 'missing'}`)
  })
}

if (errors.length) {
  console.error(`Storage layout is not upgrade-compatible:\n  ${errors.join('\n  ')}`)
  console.error('A live router cannot be upgraded to code built on this layout. See RouterBase for the rules.')
  process.exit(1)
}
const added = router.storage.slice(snap.storage.length)
console.log(
  `storage layout OK: modules match the router; ${added.length ? `appended ${added.map((v) => v.label).join(', ')} (run with --write to record)` : 'unchanged from the snapshot'}`,
)
