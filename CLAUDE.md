# Protected Buy

Design spec: `protected-buy-router-spec.md`. Where the code differs (v3 venue, two-token reserve, optionRatio slots, ...)
the reasons are in `docs/implementation-notes.md`; keep that file current and flag new divergences rather than silently
deviating.

- Monorepo: `contracts/` (Foundry) and `frontend/` (Vite/React/wagmi 3), pnpm workspace at the root.
- Run forge commands from `contracts/`. Fork tests need `MAINNET_RPC_URL`; they skip without it.
- Production code reaches Panoptic only through `src/interfaces/IPanoptic.sol` (Panoptic's contracts don't build under
  via-IR). Tests may import the real contracts (`panoptic/PanopticPool.sol` defines `PanopticPoolV2`).
- Router storage lives only in `src/router/RouterBase.sol`; the router and its modules (User/Keeper/View) share it via
  delegatecall. Each is ~1-2 KB under EIP-170: check `forge build --sizes` after changes.
- Tests run with `isolate = true` (Panoptic tracks price impact per transaction). In tests, use
  `vm.getBlockTimestamp()` rather than `block.timestamp` (via-IR can cache it). `makeAddr` addresses may have mainnet
  code: fork tests `vm.etch` them empty.
- After changing contract ABIs: `pnpm build:contracts && pnpm codegen`. Add new contracts the frontend needs to the
  `include` list in `frontend/wagmi.config.ts`.
- Keep `contracts/src/libraries/MainnetAddresses.sol` and `frontend/src/config/addresses.ts` in sync.
- Before finishing: `forge fmt`, `forge test`, `pnpm --filter frontend lint typecheck test`.
