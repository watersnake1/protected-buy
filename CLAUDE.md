# Protected Buy

Design spec: `protected-buy-router-spec.md`. Where the code differs (v3 venue, two-token reserve, optionRatio slots,
one router per market via a factory, ...) the reasons are in `docs/implementation-notes.md`; keep that file current
and flag new divergences rather than silently deviating.

- Monorepo: `contracts/` (Foundry) and `frontend/` (Vite/React/wagmi 3), pnpm workspace at the root.
- Run forge commands from `contracts/`. Fork tests need `MAINNET_RPC_URL`; they skip without it.
- Production code reaches Panoptic only through `src/interfaces/IPanoptic.sol` (Panoptic's contracts don't build under
  via-IR). Tests may import the real contracts (`panoptic/PanopticPool.sol` defines `PanopticPoolV2`).
- One router per Panoptic market (v3 pools only), deployed in stages by `src/ProtectedBuyFactory.sol` (approved
  creation-code hashes; `script/DeployLib.sol` does the stages). Production code says *asset* (the token bought and
  protected, ETH on USDC/WETH) and *quote* (the token paid, USDC); tests and scripts on the real USDC/WETH market keep
  ETH/USDC names. Native ETH is only a convenience for whichever side is WETH (`_pull`/`_send` in `RouterBase`).
- Router storage lives only in `src/router/RouterBase.sol`; the router and its modules (Buy/User/Keeper/View) share it
  via delegatecall. User and Keeper are ~1 KB under EIP-170: check `forge build --sizes` after changes.
- Each router is an OpenZeppelin `TransparentUpgradeableProxy` (ProxyAdmin owned by a 7-day timelock, the factory
  config's `upgrader`); the implementation forwards to four modules fixed at construction. Storage is append-only and
  set only in `initialize` or a `reinitializer`, never in constructors: `pnpm check:layout` must pass, and
  `pnpm layout:snapshot` records an append. A new router function goes in a module, in its `routedSelectors()`, in
  `ProtectedBuyRouter.moduleOf`, and in `IProtectedBuyRouter`. Changing a module or the implementation changes the
  factory's code hashes (`DeployLib.codeHashes`).
- Tests run with `isolate = true` (Panoptic tracks price impact per transaction). In tests, use
  `vm.getBlockTimestamp()` rather than `block.timestamp` (via-IR can cache it). `makeAddr` addresses may have mainnet
  code: fork tests `vm.etch` them empty.
- After changing contract ABIs: `pnpm build:contracts && pnpm codegen`. Add new contracts the frontend needs to the
  `include` list in `frontend/wagmi.config.ts`.
- Keep `contracts/src/libraries/MainnetAddresses.sol` and `frontend/src/config/addresses.ts` in sync, and
  `frontend/src/lib/math.ts` in step with `BucketLib` (its tests share expected values with `BucketLib.t.sol`).
- Frontend: chains 1, 11155111, 8453 and 31337 (`VITE_CHAIN_ID`; a 31337 fork is of mainnet unless
  `VITE_ANVIL_FORK=base`). Per-chain WETH and Uniswap quoter live in
  `frontend/src/config/addresses.ts`. Markets come from the factory (`VITE_FACTORY_ADDRESS`; or a single
  `VITE_ROUTER_ADDRESS`), and each market's tokens, pool and Panoptic contracts from its router (`config/market.tsx`,
  which only renders panels once the market has loaded). Amounts and prices use the market's tokens (`lib/tokens.ts`):
  never hardcode ETH/USDC or decimals. The ABIs are `IProtectedBuyRouter` and `ProtectedBuyFactory` (generated).
  Positions are found by scanning `ownerOf` over sequential ids. `useTx` simulates (to decode reverts) and adds a
  25% gas buffer: Panoptic's gas use varies with time.
- Local dev: `pnpm anvil:fork`, then `pnpm dev:setup`, then `pnpm dev` (see README).
- Base: `script/base/DeployBase.s.sol` needs `PANOPTIC_POOL` (Panoptic V2 is not on Base yet). Rehearse on
  `pnpm anvil:fork:base` with `DeployPanopticBaseFork.s.sol` (fork only: Panoptic is BUSL-1.1). Base fork tests need
  `BASE_RPC_URL`. Addresses: `src/libraries/BaseAddresses.sol` (WETH is token0 of WETH/USDC there).
- Sepolia: `pnpm deploy:sepolia` (rehearse with `--dry-run` on `pnpm anvil:fork:sepolia`). Scripts that deploy
  Panoptic must not import the router (Panoptic builds without via-IR, the router needs it). Panoptic's sources use
  OZ v5.0.2 (`lib/openzeppelin-contracts-panoptic`, context remapping); after remapping changes run `forge build --force`.
- Before finishing: `forge fmt`, `forge test`, `pnpm check:layout`, `pnpm --filter frontend lint typecheck test`.
