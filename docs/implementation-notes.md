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
| One contract | Router + `UserModule` + `KeeperModule` + `ViewModule` (delegatecall, shared `RouterBase` storage) | EIP-170: one contract was 42 KB |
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
| `ProtectedBuyRouter` | Entry point: `protectedBuy`, admin, ERC-6909 receipts. Forwards everything else via `fallback`. |
| `router/RouterBase` | Storage layout, immutables and all shared internal logic. **Add state only here.** |
| `router/UserModule` | `unwind`, `claim`, `topUp`, `setRehedgeMode`, `liquidateUser` |
| `router/KeeperModule` | `reconcile` (and the internal reconcile hook), `rehedge`, `consolidate`, `checkpoint`, `pokeOracle` |
| `router/ViewModule` | Read-only views |
| `adapters/SwapAdapterV3Direct` | Exact-input swaps on the market's v3 pool (deployed by the factory) |
| `libraries/BucketLib`, `AccountingLib` | Strike grid, tokenIds, conversions; signed accumulator math |
| `interfaces/IPanoptic` | Minimal ABI-compatible Panoptic interfaces (Panoptic's own contracts do not compile under via-IR) |

The router, user module and keeper module each sit within about 1.2–1.3 KB of the 24 KB limit at `optimizer_runs = 200`. New logic will need another module or a trim.

Governance: `owner` is a 48-hour `TimelockController` (`script/Deploy.s.sol`), and every parameter has hard-coded bounds. `guardian` can pause new entries only; unwind, claim and topUp are never paused.

## 6. Markets: asset/quote and the factory

The router was written for ETH/USDC; it now serves any Panoptic V2 market on a Uniswap v3 pool, one router per market.

**Naming.** Production code says *asset* for the token bought and protected (was ETH/WETH) and *quote* for the token paid and paid out by the puts (was USDC): `ASSET`, `QUOTE`, `CT_ASSET`, `CT_QUOTE`, `ASSET_IS_TOKEN0`, `quoteIn`, `minAssetOut`, `minQuoteOut`, `positionEquityAsset`, and so on. Tests and scripts about the real USDC/WETH market keep concrete names. The spec's ETH reads as the asset and its USDC as the quote.

**What changed in the router.**
- The asset is a constructor argument and must be one of the market's two collateral tokens; the other is the quote. Token order was already a parameter everywhere (`BucketLib`).
- Native ETH is a convenience for whichever side is WETH, not an assumption. `_pull` takes ETH (and wraps it) or an approved ERC-20; `_send` pays ERC-20 or unwraps WETH. So `protectedBuy` is payable for a WETH quote (X/WETH markets), `topUp(id, amount)` and SELL_AND_CLOSE take the asset by approval unless it is WETH, and quote payouts on X/WETH markets arrive as ETH. `liquidateUser` still pays ERC-20 (WETH, not ETH) so a holder's `receive` cannot block it.
- The bounty cap is per market (`MAX_BOUNTY`, an immutable in asset units: 0.05 ETH and 0.001 WBTC are not the same amount). Grid and width are per market too, since the tick spacing differs (60 on 0.3% pools): `gridSpacing` must be a multiple of it.
- Everything else (strike grid, accounting, reconcile, rehedge) was already in ticks and CollateralTracker shares and needed no change. Decimals never enter the on-chain math.

**The factory.** A router is four contracts of about 23 KB each. The factory cannot contain their bytecode (EIP-170), and all four in one transaction would pass the per-transaction gas cap (EIP-7825). So `ProtectedBuyFactory` builds a market in stages:
1. `createMarket(panopticPool, asset, config)` (factory owner): checks that the asset is one of the market's tokens and that the market is on a v3 pool (its pool key is `abi.encode(pool)`; v4 markets are refused), deploys the market's swap adapter and stores the router configuration (owner, guardian, parameters, bounty cap).
2. `deployNext(key, creationCode)` four times (anyone): keeper module, user module, view module, router. The factory accepts the code only if its keccak256 matches the hash approved at the factory's construction for that stage, and appends the constructor arguments itself. Whoever sends it, the result is the reviewed code wired to that market.

`getMarkets()` lists every market with its stage; the frontend shows the live ones. One market per (Panoptic pool, asset): a second router on the same pool protecting the other token is allowed. The factory owner chooses markets and parameters; each router belongs to the owner in its configuration (the timelock).

**Which markets exist (mainnet, December 2026, from both factories' `PoolDeployed` events).** 17 v3 markets and 10 v4 markets. Only the USDC/WETH 5 bps market holds real collateral (about $969k and 146 WETH). The rest hold between nothing and about $2.8k: WBTC/USDC, WBTC/WETH, cbBTC, LINK, AAVE, UNI, PAXG, XAUt, PENDLE, EIGEN, ENA, NEAR, LIT, DRV and others. A router on them works (tested on WBTC/USDC and WBTC/WETH with a seller provided by the test) but cannot open protection until someone sells puts there.

**Not supported yet: Uniswap v4 markets.** They need a v4 swap adapter, Panoptic's v4 position manager (different pool key), and collateral in native ETH (`asset()` is `address(0)`).

## 7. Deployments

- **Mainnet** (`script/Deploy.s.sol`): the factory and the USDC/WETH market's router, owned by a 48-hour `TimelockController`; the deployer hands the factory to the timelock after the first market. Simulated against a mainnet fork; not broadcast yet.
- **Sepolia** (`script/sepolia/`, `pnpm deploy:sepolia`): Panoptic has no usable v3 market on Sepolia, only Uniswap v4 test markets (native-ETH ones with prices pinned at the max tick, and two near-empty WETH ones). So the Sepolia deployment:
  - deploys Panoptic V2 core for v3 pools, with mainnet's live risk parameters;
  - creates a market on Sepolia's v3 USDC/WETH 5 bps pool;
  - deploys the factory and, through it, the router behind a 1-hour timelock (the factory stays with the deployer unless `FACTORY_OWNER` is set, so test markets need no timelock round);
  - can seed put sellers on the router's grid.

  Rehearsed end to end on a Sepolia fork, including a protected buy, a partial unwind and a sell-and-close.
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
7. **External audit**, and a review of the module and delegatecall pattern in particular.
8. **Seller liquidity on other markets.** Every Panoptic market except USDC/WETH is nearly empty (§6). The router works on them, but protection needs sellers.
9. **Uniswap v4 markets** (§6).
10. **The Sepolia deployment predates the factory.** Redeploy with `pnpm deploy:sepolia` to use this version there.
