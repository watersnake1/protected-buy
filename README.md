# Protected Buy

Buy spot ETH with USDC and get downside protection in the same transaction. The router swaps on the Uniswap v3
USDC/WETH 5 bps pool and opens a long put on the Panoptic V2 market on that pool, sized to cover the ETH bought.

- Design: [protected-buy-router-spec.md](protected-buy-router-spec.md)
- What was built, M0 findings and differences from the spec: [docs/implementation-notes.md](docs/implementation-notes.md)

## Layout

```
contracts/          Foundry project (Solidity 0.8.26, Cancun, via-IR)
  src/              ProtectedBuyRouter + router/ modules, adapters/, libraries/, interfaces/
  test/unit/        library unit tests
  test/fork/        mainnet-fork tests against the live Panoptic market (skip when MAINNET_RPC_URL is unset)
  script/           Deploy.s.sol (router behind a 48 h TimelockController), DeployLib.sol
  lib/              git submodules (see below)
frontend/           Vite + React 19 + TypeScript, wagmi 3 / viem, Tailwind 4
  src/generated/    typed ABIs and hooks from the Foundry build (git-ignored; `pnpm codegen`)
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

## Commands

| Command | What it does |
| --- | --- |
| `pnpm build:contracts` | `forge build` |
| `pnpm test:contracts` | All Foundry tests (fork tests skip without an RPC) |
| `pnpm test:fork` | Only `test/fork/**`, verbose |
| `FOUNDRY_PROFILE=ci forge test` | Deeper fuzz and invariant runs (from `contracts/`) |
| `pnpm codegen` | Regenerate `frontend/src/generated/contracts.ts` from `contracts/out` |
| `pnpm dev` | Frontend dev server |
| `pnpm anvil:fork` | Local anvil forked from mainnet (chain id 31337, the frontend's "Foundry" chain) |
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
| v3-core | Panoptic's pinned commit | Pool interface for the swap adapter; Panoptic import |
| solady, solmate, clones-with-immutable-args | Panoptic's pinned commits | Panoptic's transitive imports |

Panoptic's contracts don't compile under via-IR, so `foundry.toml` builds them with the legacy pipeline
(`compilation_restrictions`). Production code talks to Panoptic through `src/interfaces/IPanoptic.sol` and imports only
Panoptic's types and libraries (`panoptic/types/...`); tests may import the real contracts (`panoptic/PanopticPool.sol`).
Panoptic's internal `@types/`, `@libraries/`, ... aliases are scoped to its own folder in `remappings.txt`.

Mainnet addresses live in `contracts/src/libraries/MainnetAddresses.sol`, mirrored in `frontend/src/config/addresses.ts`.

## Deploying

`script/Deploy.s.sol` deploys the swap adapter, the three modules and the router, owned by a 48-hour
`TimelockController`. `MULTISIG` (required) is the timelock's proposer, executor and canceller; `GUARDIAN` (optional,
defaults to `MULTISIG`) can pause new entries. Use an encrypted keystore, not a private key in `.env`:

```sh
cast wallet import deployer --interactive
cd contracts && MULTISIG=0x... forge script script/Deploy.s.sol --rpc-url mainnet --account deployer --broadcast --verify
```
