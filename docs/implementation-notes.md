# Protected Buy Router: implementation notes

**Status:** first implementation, 2026-12-03. Companion to [protected-buy-router-spec.md](../protected-buy-router-spec.md) (draft v0.1).

This note records what the M0 fork work found, where the code differs from the spec and why, and what is still open. Read it before reviewing `contracts/src/`.

---

## 1. Venue: Uniswap v3, not v4

The spec assumes an existing Panoptic V2 market on the Uniswap v4 ETH/USDC 5 bps pool. When this was written there was none. By December 2026 Panoptic's v4 factories had created four ETH/USDC markets, but all four together hold under 0.3 ETH and $350 of collateral (§6 lists every market).

The live Panoptic V2 ETH market is on the **Uniswap v3 USDC/WETH 5 bps pool** (`0x88e6…5640`):

| | Address | Notes |
|---|---|---|
| PanopticPool | `0x00000000000E98f6c5aE16835bAdF2f7cC0d49D7` | Blue-chip risk engine (proxy `0x…ffE5`) |
| CollateralTracker (USDC) | `0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482` | ~$967k deposited at the time of writing |
| CollateralTracker (WETH) | `0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039` | ~144 WETH |
| SFPM (v3) | `0x00000000000005E4693aDc8Ec0f12D686f728198` | |

The router hedges on this market and swaps on the **same v3 pool** (`SwapAdapterV3Direct`), so strikes are priced on the pool the user traded, which is what the spec intended. In this pool USDC is token0 and WETH is token1, so **a lower ETH price is a higher tick**. All strike math takes the orientation as a parameter (`BucketLib`), so a future v4 market with ETH as token0 needs no changes there. The swap stays behind `ISwapAdapter` and can be replaced through the timelock.

## 2. M0 answers (from Panoptic's source and `test/fork/PanopticMechanics.fork.t.sol`)

| # | Question | Answer |
|---|---|---|
| Q1 | Native ETH collateral? | Not on the v3 market: the CollateralTracker takes **WETH** via `transferFrom`. The router wraps and unwraps. (v4 trackers accept native ETH via `payable deposit`, and their deposit calls `PoolManager.unlock`.) |
| Q2 | TokenId for a long ETH put | `poolId` (64 bits, read from `PanopticPool.poolId()`), one leg: `asset` = ETH's token index (size in ETH), `tokenType` = USDC's index, `isLong` = 1, `riskPartner` = 0, `optionRatio` ≥ 1, `strike` and `width` in ticks / tick-spacing units. See `BucketLib.putTokenId`. |
| Q3 | Resize a held tokenId? | Panoptic burns are always full. One `dispatch` can burn a tokenId and mint it again at a new size (same id twice in the list). That re-mint pays commission on the whole new size, so slots are still worth having. |
| Q4 | How does a force exercise pay? | Physically, with Panoptic's refund mechanism: the holder's shares change in **both** tokens. A deep ITM put on 10 ETH paid about +1,737 USDC and −0.24 WETH. The exercisor covers the holder's WETH shortfall in exchange for its USDC surplus. |
| Q5 | Owed premium per leg | `PanopticPool.getFullPositionsData(account, true, list)` → `netPremiaPerPosition` (owed and unsettled). For accrual the router reads the SFPM long-premium accumulators directly (`getAccountPremium(..., isLong = 1, ...)`), which are monotonic and unaffected by who settles. |
| Q6 | Margin requirement | `getFullPositionsData(...).collateralRequirements` per position (both tokens). `accountHealthBps()` compares it with the router's collateral at the oracle tick. |
| Q7 | In-range streamia rate | **Not measured yet.** Needs an archive RPC and historical blocks; the public RPC used so far serves recent state only. Default X stays 5%. |
| Q8 | Gas | `protectedBuy` uses 1.0–1.6M gas with 1–4 legs in the account. Scaling to 24 legs is not measured yet. |

Other facts that shaped the design:

- **A long leg needs a seller on the exact chunk** (same strike, width, token type). Otherwise Panoptic reverts with `NetLiquidityZero`, and a buyer can take at most `maxSpread` × the seller's liquidity. The router can only buy chunks that sellers have sold.
- **Commission is charged in the option's token type (USDC)**, and premium accrues in **both** tokens. A WETH-only reserve cannot even open the put (`NotEnoughTokens` on the USDC tracker).
- **Panoptic tracks price impact per transaction** in transient storage (`PriceImpactTooLarge` across dispatches in one tx). Foundry runs tests with `isolate = true` so each call is its own transaction.
- **After sharp moves Panoptic enters safe mode** and drops the in-the-money swap, so a burn settles physically: the holder must deliver ETH. `dispatchFrom` also refuses force exercises while its TWAP lags the spot price (`StaleOracle`).

## 3. Where the code differs from the spec

| Spec | Implementation | Why |
|---|---|---|
| v4 pool + v4 Panoptic market | v3 USDC/WETH pool + its Panoptic market | §1 |
| Reserve all in ETH | Reserve split: `quoteReserveShareBps` (default 50%) of it stays in USDC, deposited to the USDC tracker before the swap | Commission and part of the premium are charged in USDC |
| Slots = tokenIds at `strike + k·tickSpacing` | Slots = same chunk, `optionRatio` 2, 3, 4 (leg `i` holds `size · (i+1)` notional) | A different strike is a different chunk with no seller |
| Strike grid every 2.5% | Absolute grid of `gridSpacing` = 250 ticks (≈2.53%) | Shared buckets need fixed, absolute strikes; sellers can target the router's grid |
| Floor 75–100% | Floor bounds kept, but the chunk must be **fully out of the money** at entry (`StrikeInRange`); with the default ±4.8% width that means floors up to ≈95% | An in-the-money mint pays the intrinsic value up front in USDC |
| `setRehedgeMode(id, mode, fixedFloorTick)` | `setRehedgeMode(id, mode)`; FIXED_FLOOR re-hedges at the bucket's original strike once it is out of the money again | A per-user floor tick cannot be shared in a bucket |
| `unwind(id, amount, mode, limits)` | `unwind(UnwindParams)`, adding `minQuoteOut` and `deadline` | Slippage protection for SELL_AND_CLOSE |
| SELL_AND_CLOSE swaps the user's ETH | The user's ETH is deposited as collateral **before** the burn, then everything is closed into USDC | In safe mode the burn settles physically and needs that ETH (tested after a crash) |
| Per-token premium/payout accumulators, uint | Signed accumulators of **CollateralTracker shares** per 1e18 notional, crystallized into each position on every touch | Lending yield flows through share prices; costs can be negative payouts |
| Equity in ETH, oracle price | Same, at Panoptic's TWAP (`getTWAP`) | |
| `liquidateUser` returns ETH | Returns **WETH** (and USDC) | A holder's `receive` can never block liquidation |
| One contract | Router + `BuyModule` + `UserModule` + `KeeperModule` + `ViewModule` (delegatecall, shared `RouterBase` storage) | EIP-170: one contract was 42 KB |
| Core logic is not upgradeable | The router is an OpenZeppelin **`TransparentUpgradeableProxy`**; its `ProxyAdmin` is owned by a separate **7-day timelock**, which can also freeze it for good (renounce ownership) | A bug in a module would otherwise mean closing every position and redeploying: the router's address owns the Panoptic account, positions and collateral, which cannot move. See §5 *Upgrades* |
| `claim` = pending payouts | `claim` pays realized payouts (net of costs), only while the position stays above maintenance | |
| One router, ETH/USDC | One router per Panoptic market, deployed by `ProtectedBuyFactory`; ETH/USDC are generalized to asset/quote | §6 |
| `topUp(id)` payable | `topUp(id, amount)`: ETH when the asset is WETH, else an approved ERC-20 | Non-ETH assets |

## 4. Accounting model

All value the router holds in Panoptic is CollateralTracker shares in two tokens. Each position holds a signed share claim per token.

- **Premium** is charged as it accrues. `checkpoint(bucket)` reads each leg's SFPM accumulators, multiplies the owed amount by (1 + Panoptic's premium commission), and adds it to the bucket's premium accumulator. When Panoptic actually takes the premium (a router burn, the router's settle, or a seller's `dispatchFrom` settlement), holders are unaffected.
- **Router-initiated dispatches** are attributed by measuring the router's share balance before and after, with the burned legs' pending premium added back:
  - the entry commission goes to the buyer;
  - an unwind (burn, and re-mint of what stays) goes to the unwinding holder;
  - consolidate and rehedge costs go to the bucket;
  - rehedge opening costs go only to the migrating group, encoded in their entry snapshot.
- **Third-party changes** (force exercise, liquidation) are found by `reconcile`. It compares the share balance with the snapshot taken at the end of the last router action, adds back an estimate of the premium the closed legs paid, and credits the rest to the affected buckets, split by intrinsic value at the TWAP.
- **The insurance fund** is a signed share balance per token. It:
  - collects the 5 bps entry fee;
  - pays keeper bounties (capped by what the router actually holds);
  - absorbs deficits at exit;
  - is the counterparty when a holder's negative claim in one token is settled from the other token, or when the router is short of a token and pays in the other at the TWAP.

**Tested invariant** (every fork scenario): after checkpointing all buckets, router shares = Σ position claims + insurance fund + premium Panoptic has not collected yet. This holds per token within 0.001%. The residual is a small surplus: accrual reads accumulators at the current tick, while Panoptic settles burns at the last on-chain value.

**Known approximation:** `reconcile` cannot see premium that sellers settled on *other* legs between the last snapshot and a force exercise. That amount is credited to (or taken from) the exercised bucket. A keeper backrunning `ForcedExercised` in the same block, as the spec plans, keeps it negligible.

## 5. Contracts

| Contract | Role |
|---|---|
| `ProtectedBuyFactory` | Creates one router per market in stages (§6) and lists the markets |
| `ProtectedBuyRouter` | The implementation behind an OpenZeppelin `TransparentUpgradeableProxy` (the proxy is "the router"). Serves `initialize`, admin and ERC-6909 receipts itself and forwards every other function via `fallback` to one of its four modules, fixed at construction (`moduleOf`). |
| `router/RouterBase` | Storage layout, immutables and all shared internal logic. **Add state only here, and only at the end** (see *Upgrades*). |
| `router/BuyModule` | `protectedBuy` |
| `router/UserModule` | `unwind`, `claim`, `topUp`, `setRehedgeMode`, `liquidateUser` |
| `router/KeeperModule` | `reconcile` (and the internal reconcile hook), `rehedge`, `consolidate`, `checkpoint`, `pokeOracle` |
| `router/ViewModule` | Read-only views |
| `adapters/SwapAdapterV3Direct` | Exact-input swaps on the market's v3 pool (deployed by the factory) |
| `libraries/BucketLib`, `AccountingLib` | Strike grid, tokenIds, conversions; signed accumulator math |
| `interfaces/IPanoptic` | Minimal ABI-compatible Panoptic interfaces (Panoptic's own contracts do not compile under via-IR) |

The user and keeper modules each sit within about 0.8–1 KB of the 24 KB limit at `optimizer_runs = 200`; the router implementation (8.2 KB), buy module (20.0 KB), view module (9.6 KB) and factory (12.4 KB) have room. New logic will need another module or a trim.

Governance: `owner` is a 48-hour `TimelockController` (`script/Deploy.s.sol`), and every parameter has hard-coded bounds. `guardian` can pause new entries only; unwind, claim and topUp are never paused. A second, 7-day `TimelockController` owns the proxy's `ProxyAdmin` and so can upgrade the router (below).

### Upgrades

The spec makes core logic non-upgradeable. The implementation makes the router upgradeable with OpenZeppelin's standard `TransparentUpgradeableProxy` (v5.7), because the router's address cannot change: it owns the Panoptic account, every position and all collateral shares, and Panoptic positions cannot be moved to another account. No upgrade logic is custom.

- **Proxy.** The proxy holds all state. Its constructor deploys a `ProxyAdmin`, owned by the 7-day upgrade timelock, and is the only caller allowed to upgrade (`ProxyAdmin.upgradeAndCall`). Any other caller of `upgradeToAndCall` reaches the router, which answers `UnknownFunction`.
- **Implementation and modules.** The code does not fit in one contract under EIP-170, so the implementation still forwards most functions to four modules by delegatecall (same storage). The module addresses are immutables of each implementation, and the selector → module mapping (`moduleOf`) is compiled in. An upgrade deploys new modules and a new implementation (a *release*), then points the proxy at it.
  - The implementation's constructor checks each module: it must have code, report the router's Panoptic pool, asset, WETH, Permit2 and keeper module (a module's immutables are compiled in, so one built for another market would run on the wrong addresses), and every function it claims (`routedSelectors()`) must be routed to it. A wrong release cannot be deployed.
  - The implementation calls `_disableInitializers()`, and its fallback refuses to run anywhere but behind the proxy. Modules refuse direct calls (`onlyDelegated`).
  - The keeper module's internal reconcile hook is called by address, not routed, so it is not reachable from outside.
- **State changes in an upgrade** go in a `reinitializer(n)` function on the new implementation, called through `upgradeAndCall`'s data. If it reverts, the upgrade reverts.
- **Freezing**: `ProxyAdmin.renounceOwnership()`, through the timelock. Handing over: `transferOwnership`.
- **Trust.** The upgrader can install any code, including code that moves the router's collateral. Holders are protected by the delay: the upgrade timelock's 7 days are longer than the 48 hours on parameter changes, and unwind is never paused. So anyone who disagrees with a scheduled upgrade can leave before it executes (tested in `Upgrade.fork.t.sol`). The hard-coded parameter bounds hold only until an upgrade changes them.
- **Storage layout.** Sequential slots declared in `RouterBase` (not ERC-7201 namespaces; OpenZeppelin's `Initializable` uses its own namespaced slot). Every new implementation takes over the proxy's storage, so the layout is append-only:
  - Never reorder, retype or remove a variable.
  - Never add fields to `Bucket` or `Params`, which sit in an array or directly in slots.
  - Fields may be appended to `Leg` and `Position`, which are mapping values.
  - Never set state in a constructor or a variable declaration (it would land on the implementation): use `initialize`, or a `reinitializer` in an upgrade.

  `pnpm check:layout` (also in CI) checks that every module's layout equals the implementation's and that it extends `contracts/storage-layout.json`. Update the snapshot with `pnpm layout:snapshot` only after appending. OpenZeppelin's Upgrades plugin is not used: it needs `ffi`, and it rejects by default the module delegatecalls and immutables this design relies on.
- **Cost.**
  - Per call: the proxy's implementation lookup and two delegatecalls, about 7k gas (≈0.6% of a 1.2M-gas buy).
  - Per upgrade: modules carry their market's addresses as immutables, so each router needs its own new release, about 15–18M gas.
- **ETH.** WETH9's `withdraw` sends ETH with a 2,300-gas stipend. Through the proxy that still fits, because the implementation's address and slot are already warm in the transaction that unwraps (covered by every test that pays out ETH).
- **Procedure** (README *Upgrading the router*):
  1. `script/UpgradeRouter.s.sol` (env `ROUTER`, `SALT`) deploys the release. It records the proposal in `deployments/<chain>-upgrade.json`, including the Safe's `scheduleCalldata` and `executeCalldata` (a call from the timelock to the `ProxyAdmin`).
  2. The multisig schedules the proposal, then executes it after 7 days.
  3. `script/ExecuteUpgrade.s.sol` checks that the proxy runs the new release and records it. It can also execute the proposal itself when the broadcaster is an executor (Sepolia: `pnpm deploy:sepolia --steps upgrade` then `upgrade-execute`).

## 6. Markets: asset/quote and the factory

The router was written for ETH/USDC; it now serves any Panoptic V2 market on a Uniswap v3 pool, one router per market.

**Naming.** Production code says *asset* for the token bought and protected (was ETH/WETH) and *quote* for the token paid and paid out by the puts (was USDC): `ASSET`, `QUOTE`, `CT_ASSET`, `CT_QUOTE`, `ASSET_IS_TOKEN0`, `quoteIn`, `minAssetOut`, `minQuoteOut`, `positionEquityAsset`, and so on. Tests and scripts about the real USDC/WETH market keep concrete names. The spec's ETH reads as the asset and its USDC as the quote.

**What changed in the router.**
- The asset is a constructor argument and must be one of the market's two collateral tokens; the other is the quote. Token order was already a parameter everywhere (`BucketLib`).
- Native ETH is a convenience for whichever side is WETH, not an assumption. `_pull` takes ETH (and wraps it) or an approved ERC-20; `_send` pays ERC-20 or unwraps WETH. So `protectedBuy` is payable for a WETH quote (X/WETH markets), `topUp(id, amount)` and SELL_AND_CLOSE take the asset by approval unless it is WETH, and quote payouts on X/WETH markets arrive as ETH. `liquidateUser` still pays ERC-20 (WETH, not ETH) so a holder's `receive` cannot block it.
- The bounty cap is per market (`MAX_BOUNTY`, an immutable in asset units: 0.05 ETH and 0.001 WBTC are not the same amount). Grid and width are per market too, since the tick spacing differs (60 on 0.3% pools): `gridSpacing` must be a multiple of it.
- Everything else (strike grid, accounting, reconcile, rehedge) was already in ticks and CollateralTracker shares and needed no change. Decimals never enter the on-chain math.

**The factory.** A router is a proxy in front of five contracts (implementation and four modules) of up to about 23 KB each. The factory cannot contain their bytecode (EIP-170), and all four in one transaction would pass the per-transaction gas cap (EIP-7825). So `ProtectedBuyFactory` builds a market in stages:
1. `createMarket(panopticPool, asset, config)` (factory owner): checks that the asset is one of the market's tokens and that the market is on a v3 pool (its pool key is `abi.encode(pool)`; v4 markets are refused), deploys the market's swap adapter and stores the router configuration (owner, guardian, upgrader, parameters, bounty cap).
2. `deployNext(key, creationCode)` five times (anyone): keeper, buy, user and view modules, then the router implementation and its proxy. The factory accepts the code only if its keccak256 matches the hash approved at the factory's construction for that stage, and appends the constructor arguments itself. Whoever sends it, the result is the reviewed code wired to that market.

`getMarkets()` lists every market with its stage; the frontend shows the live ones. One market per (Panoptic pool, asset): a second router on the same pool protecting the other token is allowed. The factory owner chooses markets and parameters; each router belongs to the owner in its configuration (the timelock).

**Which markets exist (mainnet, December 2026, from both factories' `PoolDeployed` events).** 17 v3 markets and 10 v4 markets. Only the USDC/WETH 5 bps market holds real collateral (about $969k and 146 WETH). The rest hold between nothing and about $2.8k: WBTC/USDC, WBTC/WETH, cbBTC, LINK, AAVE, UNI, PAXG, XAUt, PENDLE, EIGEN, ENA, NEAR, LIT, DRV and others. A router on them works (tested on WBTC/USDC and WBTC/WETH with a seller provided by the test) but cannot open protection until someone sells puts there.

**Factory and upgrades.** Each market's router is its own `TransparentUpgradeableProxy` (§5 *Upgrades*). The factory builds it in six transactions instead of five: keeper, buy, user and view modules, then the implementation, whose stage also deploys and initializes the proxy (OpenZeppelin's code, part of the factory) with its `ProxyAdmin` owned by `config.upgrader`. The approved code hashes cover the code a market starts with; upgrades go through each market's `ProxyAdmin`, not the factory. A factory keeps deploying its original code for new markets: after an upgrade, deploy new markets from a new factory or upgrade them like the others.

**Not supported yet: Uniswap v4 markets.** They need a v4 swap adapter, Panoptic's v4 position manager (different pool key), and collateral in native ETH (`asset()` is `address(0)`).

## 7. Deployments

- **Mainnet** (`script/Deploy.s.sol`): the factory and the USDC/WETH market's router (a `TransparentUpgradeableProxy`), owned by a 48-hour `TimelockController`, with a 7-day `TimelockController` owning the `ProxyAdmin`; the deployer hands the factory to the 48-hour timelock after the first market. Simulated against a mainnet fork; not broadcast yet.
  - It refuses a `MULTISIG` without code, unless `ALLOW_EOA_MULTISIG=true`.
  - After deploying it checks roles, delays, the factory's owner, the proxy's admin and implementation, and the modules.
  - It records `deployments/mainnet.json`.
- **Records.** Deploy scripts write `deployments/<name>.json` only on a real broadcast. Simulations and anvil runs write `<name>.fork.json` (git-ignored), so a dry run can no longer overwrite a real record, as one did to `sepolia-panoptic.json`. An explicit `DEPLOYMENTS_FILE` still wins.
- **Sepolia** (`script/sepolia/`, `pnpm deploy:sepolia`): Panoptic has no usable v3 market on Sepolia, only Uniswap v4 test markets (native-ETH ones with prices pinned at the max tick, and two near-empty WETH ones). So the Sepolia deployment:
  - deploys Panoptic V2 core for v3 pools, with mainnet's live risk parameters;
  - creates a market on Sepolia's v3 USDC/WETH 5 bps pool;
  - deploys the factory and, through it, the router behind a 1-hour timelock, with a 2-hour upgrade timelock owning its `ProxyAdmin` (the factory stays with the deployer unless `FACTORY_OWNER` is set, so test markets need no timelock round);
  - can seed put sellers on the router's grid.

  Rehearsed end to end on a Sepolia fork, including a protected buy, a partial unwind and a sell-and-close.
- **Base** (`script/base/DeployBase.s.sol`): the factory and the WETH/USDC router, same governance as mainnet. **Panoptic V2 is not deployed on Base** (December 2026: its factories, SFPMs and pool implementation have no code at their deterministic Ethereum addresses there; Panoptic lists Ethereum and Robinhood Chain). So the script takes the Panoptic market as `PANOPTIC_POOL` and checks it is on Base's v3 WETH/USDC 5 bps pool; there is nothing to deploy against until Panoptic launches there. Deploying Panoptic ourselves on Base is not an option: it is BUSL-1.1 (`DeployPanopticBaseFork.s.sol` only runs on a local fork, for rehearsals).
  - On Base WETH (the OP Stack predeploy, WETH9 code) is token0 of the WETH/USDC pool, so the router's asset is token0. Covered by `test/fork/Base.fork.t.sol` (buy, ETH paid out through the proxy, partial and full unwind) and a scripted rehearsal on a Base fork (deploy, then a scheduled upgrade executed after 7 days).
  - Cost (Base block 68,670,461, gas price 0.006 gwei, L1 base fee 0.225 gwei): the deployment is 10 transactions and 26.1M gas, 123 KB of calldata. That is 0.000157 ETH of L2 execution plus 0.0000015 ETH of L1 data fee (from the `GasPriceOracle` predeploy's `getL1Fee`), about **0.00016 ETH**. It scales with Base's gas price: about 0.0013 ETH at 0.05 gwei, 0.013 ETH at 0.5 gwei. A router upgrade (new release, schedule, execute) is about 19M gas, 0.00012 ETH at today's price. Base's own `eth_estimateGas` matched the fork's gas within 1%: no Sepolia-style creation repricing.
  - Frontend: chain 8453 (`VITE_BASE_RPC_URL`), with Base's WETH predeploy and Uniswap QuoterV2. A local Base fork also runs as chain 31337, so `VITE_ANVIL_FORK=base` tells the app which addresses to use; `pnpm dev:setup:base` deploys and seeds one. Tested in a browser on a Base fork: buy, position card, full unwind keeping the ETH. Base's WETH/USDC pool is shallow: seeding swaps 60 ETH (about 2% price impact); 200 ETH moved it 8% and left Panoptic's TWAP well above spot for a while.
- Panoptic's sources compile against the OpenZeppelin version Panoptic pins (v5.0.2, `lib/openzeppelin-contracts-panoptic`). Newer OpenZeppelin proxies refuse to deploy without initializer data, which breaks Panoptic's `RiskEngineProxy`.
- **Sepolia gas rules have moved ahead of Foundry 1.6.** Contract creation on Sepolia now costs roughly 7× what Foundry's local EVM charges: a library deploy simulated at 577k gas needed 3.8M, and the v3 position manager needs about 30M. Sepolia accepts transactions that large (gas limits up to 120M seen). The first real deploy failed on that underestimate. `pnpm deploy:sepolia` now runs forge with `--skip-simulation`, so each transaction's gas comes from the node's estimate, and it checks that recorded addresses have code after each step. Check the same before deploying to mainnet.
- Panoptic transactions use more gas when mined a little after estimation (a new oracle epoch, interest accrual). The deploy tooling uses a 2× gas multiplier and the frontend a 25% buffer.
- **Premium commission:** mainnet's live risk engine charges a **7.5%** premium commission, not the 2.5% the spec assumes in §2. The router reads it live; the spec's reserve sizing (§3.1) should be recalibrated with it.

## 8. Open items

1. **Q7 calibration** with an archive RPC: in-range premium rate for the default width, p50/p90, to set the default reserve (§3.1 of the spec).
2. **Invariant fuzzing (M5).** The accounting invariant is asserted in every fork scenario, but there is no stateful random-sequence fuzz yet; it needs a fork-friendly handler and an archive RPC to be fast enough.
3. **Keeper bot (M4):** backrun `ForcedExercised`, call `reconcile`, then `rehedge`; run `consolidate` and `checkpoint` on a schedule.
4. **Seller liquidity on the grid.** Buyers can only use chunks someone sold. The frontend should show which grid strikes have seller liquidity; the router could also publish its grid for sellers.
5. **Insurance fund rebalancing.** After physical exercises the fund can hold a negative balance in one token against a positive one in the other. A keeper or owner swap to rebalance is not implemented.
6. **Safe mode:** burns of in-the-money legs settle physically and revert for lack of WETH. RETURN_RESERVE unwinds, liquidations and rehedges of such legs wait until Panoptic leaves safe mode; SELL_AND_CLOSE works throughout.
7. **External audit**, including the implementation's fixed module forwarding, the factory's staged deployment and the storage-layout rules for upgrades (the proxy itself is OpenZeppelin's).
8. **Seller liquidity on other markets.** Every Panoptic market except USDC/WETH is nearly empty (§6). The router works on them, but protection needs sellers.
9. **Uniswap v4 markets** (§6).
10. **The Sepolia deployment predates the factory and the proxy.** Redeploy with `pnpm deploy:sepolia` to use this version there.
11. **Pending-upgrade notice.** The frontend could read each router's upgrade timelock and warn holders that new code takes effect on a given date.
12. **Fork-test flakes at some prices.** At some mainnet blocks `test_fork_buy_secondBuyersUseSlots_thenConsolidate` (and the upgrade test built the same way) reverts `InsufficientCoverage`, and at block 26560318 the WBTC/USDC tests revert `StaleOracle` (the same on master). Pin `FORK_BLOCK` for reproducible runs.
