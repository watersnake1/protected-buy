# Protected Buy

Buy a token and get downside protection in the same transaction. A router swaps on a Uniswap v3 pool and opens a
long put on the Panoptic V2 market on that pool, sized to cover what was bought. The main market is ETH bought with
USDC (the v3 USDC/WETH 5 bps pool); a factory deploys one router per Panoptic market, so other pairs (WBTC/USDC,
WBTC/WETH, …) work the same way once someone sells puts there.

- Design: [protected-buy-router-spec.md](protected-buy-router-spec.md)
- What was built, M0 findings and differences from the spec: [docs/implementation-notes.md](docs/implementation-notes.md)

## Layout

```
contracts/          Foundry project (Solidity 0.8.26, Cancun, via-IR)
  src/              ProtectedBuyFactory, ProtectedBuyRouter + router/ modules, adapters/, libraries/, interfaces/
  test/unit/        library unit tests
  test/fork/        mainnet-fork tests against live Panoptic markets (skip when MAINNET_RPC_URL is unset)
  script/           Deploy.s.sol (mainnet: factory + USDC/WETH router, 48 h params timelock, 7 d upgrade timelock),
                    DeployLib.sol, UpgradeRouter.s.sol + ExecuteUpgrade.s.sol (proxy upgrades), SeedLib.sol,
                    DevSetup.s.sol (anvil fork), sepolia/ (Panoptic + router + seeding)
  deployments/      deployed addresses per network
  lib/              git submodules (see below)
frontend/           Vite + React 19 + TypeScript, wagmi 3 / viem, Tailwind 4
  src/components/   BuyPanel, PositionsPanel (unwind, optionally selling the asset / claim / top up), PnlChart,
                    MarketPicker, MarketStrip, ConnectButton
  src/config/       chains, ABIs, market.tsx (market list from the factory; the selected market's tokens and pool)
  src/hooks/        market data, buy quote, position discovery, transactions
  src/lib/math.ts   strike and price math for either token order (mirrors contracts/src/libraries/BucketLib.sol)
  src/generated/    typed ABIs and hooks from the Foundry build (git-ignored; `pnpm codegen`)
scripts/            dev-setup.mjs, deploy-sepolia.mjs, write-frontend-env.mjs
```

## Setup

Needs [Foundry](https://getfoundry.sh), Node 22+ and pnpm 9.

```sh
git submodule update --init          # not --recursive: Panoptic's own submodules aren't needed
pnpm install
cp .env.example .env                 # set MAINNET_RPC_URL for fork tests
cp frontend/.env.example frontend/.env.local
pnpm build                           # forge build → wagmi codegen → vite build
```

## Local development (anvil mainnet fork)

The router isn't on mainnet yet, so the frontend runs against a local fork:

```sh
pnpm anvil:fork                      # terminal 1: needs MAINNET_RPC_URL in your environment
pnpm dev:setup                       # terminal 2: deploy the factory and 3 markets, sell puts, fund a dev wallet
pnpm dev                             # terminal 2: http://localhost:5173
```

`dev:setup` deploys the factory to the fork with three markets (USDC/WETH, WBTC/USDC and WBTC/WETH; pick one in the
header), sells puts on each router's strike grid (85–95% floors) so buys have seller liquidity, sends 50,000 USDC to
the dev wallet and writes `frontend/.env.local`. The dev wallet is anvil's
account #1 by default. To use your own wallet instead, run `DEV_USER=0xYourAddress pnpm dev:setup` (it also gets
100 ETH). In your wallet, add the network *Anvil fork*: RPC `http://127.0.0.1:8545`, chain id `31337`. Restart anvil
before re-running `dev:setup`.

Anvil's well-known test accounts have EIP-7702 delegations on mainnet (sweepers that forward incoming ETH), and a fork
inherits them; `dev:setup` clears that code on the fork.

## Deploying to Sepolia

Panoptic has no usable Uniswap v3 market on Sepolia, so the Sepolia deployment brings its own. It runs in three steps:

1. Deploy Panoptic V2 core for v3 pools, with mainnet's live risk parameters, and a market on Sepolia's Uniswap v3
   USDC/WETH 5 bps pool (Circle test USDC).
2. Deploy the factory and, through it, the USDC/WETH router (a `TransparentUpgradeableProxy`) owned by a
   `TimelockController`, with a second one owning its `ProxyAdmin` (upgrades).
3. Optionally, seed seller liquidity: swap some Sepolia ETH for test USDC and sell puts on the router's grid strikes.

Needs `SEPOLIA_RPC_URL` and `ETHERSCAN_API_KEY` in `.env`, and a keystore for the deployer.

```sh
cast wallet import deployer --interactive    # once; or set DEPLOYER_ACCOUNT to an existing keystore name

# rehearse on a local fork first
pnpm anvil:fork:sepolia                                       # terminal 1
pnpm deploy:sepolia --dry-run --steps panoptic,router,seed    # terminal 2

# then for real (broadcasts, verifies on Etherscan)
pnpm deploy:sepolia                       # steps 1 and 2
pnpm deploy:sepolia --steps seed          # step 3: spends SEED_ETH (default 1) Sepolia ETH

# upgrade the router (after `pnpm check:layout`): deploy a release and schedule it, then execute after UPGRADE_DELAY
pnpm deploy:sepolia --steps upgrade
pnpm deploy:sepolia --steps upgrade-execute   # dry runs skip the fork's clock ahead
```

The upgrade steps need the deployer to be the upgrade timelock's proposer and executor, which it is unless `MULTISIG`
was set. The pending upgrade is recorded in `contracts/deployments/sepolia-upgrade.json`; `upgrade-execute` writes the
new implementation and module addresses into `sepolia-router.json`.

Addresses are recorded in `contracts/deployments/sepolia-panoptic.json` and `sepolia-router.json`; dry runs write
`*.fork.json` files and `contracts/broadcast-fork/` instead (both git-ignored). The script for each step documents its
variables:

| Variable | Default | Used by |
| --- | --- | --- |
| `PANOPTIC_ADMIN` | deployer | step 1: Panoptic guardian admin, treasurer, risk-engine proxy owner |
| `MULTISIG` | deployer | step 2: proposer, executor and canceller of both timelocks |
| `GUARDIAN` | `MULTISIG` | step 2: may pause new entries |
| `TIMELOCK_DELAY` | 3600 (1 hour) | step 2 (mainnet uses 48 hours) |
| `UPGRADE_DELAY` | 7200 (2 hours) | step 2: upgrade timelock, owner of the `ProxyAdmin` (mainnet uses 7 days) |
| `SEED_ETH` | 1 ether | step 3: Sepolia ETH swapped for the seller's USDC |
| `SELL_ETH_PER_STRIKE` | sized from collateral | step 3 |
| `TEST_WALLET`, `TEST_WALLET_USDC` | none | step 3: send test USDC (6 decimals) to a wallet for trying buys |

To use the frontend with it, run `pnpm frontend:env sepolia` (after a dry run: `pnpm frontend:env sepolia --fork`),
then `pnpm dev` and switch your wallet to Sepolia. Buyers need test USDC: seed with `TEST_WALLET` /
`TEST_WALLET_USDC`, or use Circle's faucet. The app reads Sepolia through a public RPC unless
`VITE_SEPOLIA_RPC_URL` is set in `frontend/.env.local`; a URL with an API key in it is visible to anyone who loads the
app.

Test-token prices on that pool are arbitrary (ETH traded near $47k when checked). Seeding must run from an account
with no positions in the new market. Panoptic V2 is BUSL-1.1; this deploys it on a testnet for testing only.

## Commands

| Command | What it does |
| --- | --- |
| `pnpm build:contracts` | `forge build` |
| `pnpm test:contracts` | All Foundry tests (fork tests skip without an RPC) |
| `pnpm test:fork` | Only `test/fork/**`, verbose |
| `FOUNDRY_PROFILE=ci forge test` | Deeper fuzz and invariant runs (from `contracts/`) |
| `pnpm codegen` | Regenerate `frontend/src/generated/contracts.ts` from `contracts/out` |
| `pnpm dev` | Frontend dev server |
| `pnpm dev:setup` | Deploy and seed the router on a running `anvil:fork` (see above) |
| `pnpm deploy:sepolia` | Sepolia deployment (see above); `--dry-run` against `pnpm anvil:fork:sepolia` |
| `pnpm frontend:env <anvil\|sepolia\|base> [--fork]` | Point the frontend at a deployment (writes `frontend/.env.local`) |
| `pnpm anvil:fork` | Local anvil forked from mainnet (chain id 31337, the frontend's "Foundry" chain) |
| `pnpm anvil:fork:base` | Local anvil forked from Base (`BASE_RPC_URL` or the public RPC; chain id 31337, port 8547) |
| `pnpm dev:setup:base` | Deploy Panoptic (fork only), the router and sellers on a running `anvil:fork:base`; fund a dev wallet |
| `pnpm test` | Contract and frontend tests |
| `pnpm fmt` | `forge fmt` and Prettier |

## Dependencies (contracts/lib)

| Submodule | Ref | Why |
| --- | --- | --- |
| forge-std | v1.17.0 | Testing |
| v4-core | v4.0.0 | TickMath; PoolManager types (Panoptic pins the same commit) |
| v4-periphery | main | Periphery helpers for a future v4 swap adapter |
| permit2 | main | USDC pulls via Permit2 |
| openzeppelin-contracts | v5.7.0 | ERC-6909 receipts, transient reentrancy guard, timelock |
| panoptic-v2-core | main @ 7db40a3 | PanopticPool, CollateralTracker, TokenId and friends |
| openzeppelin-contracts-panoptic | v5.0.2 | The OpenZeppelin version Panoptic pins; remapped for Panoptic's sources only |
| v3-core | Panoptic's pinned commit | Pool interface for the swap adapter; Panoptic import |
| solady, solmate, clones-with-immutable-args | Panoptic's pinned commits | Panoptic's transitive imports |

Panoptic's contracts don't compile under via-IR, so `foundry.toml` builds them with the legacy pipeline
(`compilation_restrictions`). Production code talks to Panoptic through `src/interfaces/IPanoptic.sol` and imports only
Panoptic's types and libraries (`panoptic/types/...`); tests may import the real contracts (`panoptic/PanopticPool.sol`).
Panoptic's internal `@types/`, `@libraries/`, ... aliases are scoped to its own folder in `remappings.txt`.

Mainnet addresses live in `contracts/src/libraries/MainnetAddresses.sol`, mirrored in `frontend/src/config/addresses.ts`.

## Deploying

`script/Deploy.s.sol` deploys the factory and, through it, the USDC/WETH market: swap adapter, four modules, the
router implementation and the router itself, an OpenZeppelin `TransparentUpgradeableProxy`. Parameters are owned by a
48-hour `TimelockController`, which also gets the factory, and the proxy's `ProxyAdmin` (upgrades) by a separate 7-day
one. `MULTISIG` (required) is the proposer, executor and canceller of both, and must be a contract such as a Safe
(`ALLOW_EOA_MULTISIG=true` overrides that, for rehearsals). `GUARDIAN` (optional, defaults to `MULTISIG`) can pause
new entries. The script checks the wiring after deploying and records the addresses in
`contracts/deployments/mainnet.json`. Use an encrypted keystore, not a private key in `.env`:

```sh
cast wallet import deployer --interactive
cd contracts
MULTISIG=0xSafe... forge script script/Deploy.s.sol --rpc-url mainnet                  # rehearse (simulation only)
MULTISIG=0xSafe... forge script script/Deploy.s.sol --rpc-url mainnet --account deployer --broadcast --verify
```

Simulations, and runs against anvil, record to `deployments/*.fork.json` (git-ignored), never to the real record. To
rehearse the whole thing with transactions, broadcast to `pnpm anvil:fork` (`--rpc-url anvil --unlocked --sender
<anvil account>`, `MULTISIG=<that account> ALLOW_EOA_MULTISIG=true`).

### Deploying to Base

`script/base/DeployBase.s.sol` deploys the factory and the WETH/USDC router on Base, with the same governance as
mainnet (48-hour parameter timelock, which also gets the factory; 7-day upgrade timelock owning the `ProxyAdmin`).
**Panoptic V2 is not deployed on Base yet**, so the router has no market to hedge on: the script needs `PANOPTIC_POOL`,
a Panoptic V2 market on Base's v3 WETH/USDC 5 bps pool, and refuses anything else. On Base WETH is token0 (the
reverse of mainnet). Addresses live in `contracts/src/libraries/BaseAddresses.sol`.

```sh
# rehearse on a local fork (BASE_RPC_URL, or Base's public RPC): Panoptic is deployed on the fork only
pnpm anvil:fork:base                                                        # terminal 1 (port 8547, chain id 31337)
cd contracts
forge script script/base/DeployPanopticBaseFork.s.sol --rpc-url http://127.0.0.1:8547 --broadcast \
  --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
PANOPTIC_DEPLOYMENTS_FILE=deployments/base-panoptic.fork.json MULTISIG=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 \
  ALLOW_EOA_MULTISIG=true forge script script/base/DeployBase.s.sol --rpc-url http://127.0.0.1:8547 --broadcast \
  --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266

# for real, once Panoptic has a market on Base
PANOPTIC_POOL=0x... MULTISIG=0xSafe... forge script script/base/DeployBase.s.sol --rpc-url base --account deployer \
  --broadcast --verify
```

To try the app on a Base fork: `pnpm anvil:fork:base`, then `pnpm dev:setup:base` (deploys Panoptic on the fork,
the router, put sellers on its grid, and 20,000 USDC for anvil account #1 or `DEV_USER`; writes `frontend/.env.local`
with `VITE_ANVIL_FORK=base`), then `pnpm dev`. Against Base itself the app uses `VITE_CHAIN_ID=8453` and
`VITE_BASE_RPC_URL` (empty: Base's public RPC); `pnpm frontend:env base` sets it up from `deployments/base.json`.

`test/fork/Base.fork.t.sol` runs the same deployment and a buy and two unwinds on a Base fork (needs `BASE_RPC_URL`;
`BASE_FORK_BLOCK` pins a block). The deployment is ten transactions, about 26.1M gas: roughly 0.00016 ETH at Base's
0.006 gwei (December 2026), almost all of it L2 execution; see `docs/implementation-notes.md` §7. Upgrades work as on
mainnet (`UpgradeRouter` / `ExecuteUpgrade` with `--rpc-url base`).

### Upgrading the router

Each market's router is its own proxy, and its address never changes. A release, a new implementation with its four
modules (buy, user, keeper, view) built for that market, replaces the code through the router's `ProxyAdmin`, owned by
the 7-day upgrade timelock, and the router keeps its positions, collateral and receipts. Upgrades do not go through the
factory, so upgrade each market separately (one `ROUTER` at a time). See `docs/implementation-notes.md` §5 for the
rules.

```sh
pnpm check:layout        # first: storage must only grow (CI runs this too)
cd contracts
ROUTER=0x... SALT=0x...01 forge script script/UpgradeRouter.s.sol --rpc-url mainnet --account deployer --broadcast --verify
```

This deploys the release and writes `deployments/mainnet-upgrade.json`. That file has:
- `scheduleCalldata`: the Safe sends it to the upgrade timelock (`upgrader`); it calls `ProxyAdmin.upgradeAndCall`.
- `executeCalldata`: the Safe sends it there once the 7 days are up.
- `operationId`: to track the proposal.

Use a new `SALT` for each upgrade. Holders can see the scheduled operation and leave during the delay. After the
Safe has executed the upgrade, check it and record the new release:

```sh
DEPLOYMENTS_FILE=deployments/mainnet.json forge script script/ExecuteUpgrade.s.sol --rpc-url mainnet
```

When the broadcaster can propose and execute itself (Sepolia, or a rehearsal on anvil), `SCHEDULE=true` makes
`UpgradeRouter` schedule the upgrade, and `ExecuteUpgrade` with `--broadcast` executes it. When the broadcaster owns
the `ProxyAdmin` itself (`pnpm dev:setup` routers), `UpgradeRouter` upgrades at once:

```sh
cd contracts && ROUTER=<router from frontend/.env.local> forge script script/UpgradeRouter.s.sol --rpc-url anvil \
  --broadcast --unlocked --sender 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
```

### Adding a market

A market is a Panoptic V2 market on a Uniswap v3 pool plus the token to protect on it. The factory owner calls
`createMarket(panopticPool, asset, config)`; then anyone calls `deployNext(key, creationCode)` five times with the
keeper, buy, user and view module and router implementation creation code; the last call also deploys the market's
proxy, with its `ProxyAdmin` owned by `config.upgrader` (`DeployLib.addMarket` does all six). Choose
`config.params` for the pool: `gridSpacing` must be a multiple of its tick spacing (60 on 0.3% pools), and the
bounties and `maxBounty` are in the asset's units. See `docs/implementation-notes.md` §6.
