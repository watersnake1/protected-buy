# Protected Buy Router — Specification

**Status:** Draft v0.1 · 2026-12-03
**Chain:** Ethereum mainnet
**Dependencies:** Uniswap v4 (existing ETH/USDC 5 bps pool), Panoptic V2 (existing ETH/USDC 5 bps v4 market)

---

## Abstract

The Protected Buy Router lets a user turn USDC into spot ETH with downside protection in a single transaction, using only existing liquidity. No new pool is created, and no Uniswap hook is required.

In one atomic call the router does the following:

1. Swaps the user's USDC for ETH on an existing Uniswap v4 ETH/USDC pool.
2. Keeps a fixed share (X%) of the ETH received as a margin reserve.
3. Deposits that reserve as collateral into Panoptic V2.
4. Opens a long perpetual put on Panoptic sized to cover the **entire** amount of ETH bought.
5. Sends the remaining ETH to the user's wallet.

If any step fails, the whole transaction reverts, so a user never ends up with unprotected ETH from a protected buy.

All users' puts live in **one Panoptic account owned by the router**. The router keeps per-user records internally (who owns how much put, how much collateral, what premium they owe, what payouts they are due) instead of deploying a contract per user. To fit Panoptic's limit of 26 open legs per account:

- Puts are grouped into a small number of shared **strike buckets**.
- Each bucket has a few **slots**: near-identical tokenIds one tick-spacing apart. New entrants can join a bucket without reopening the whole position.

Users can unwind their protection at any time. When a put is force-closed by a third party, which Panoptic allows for perpetual options, the router records the payout, credits it to the affected users and **automatically re-hedges** at a new strike. A permissionless keeper is paid a bounty to trigger this.

---

## 1. Goals and non-goals

**Goals**
- One-transaction "buy ETH with protection" using existing Uniswap v4 liquidity and the existing Panoptic V2 market.
- Put size covers all of `ETH_out` whenever Panoptic's margin requirements and seller liquidity allow it. Otherwise the router covers the largest size it can, down to a user-set minimum.
- Spot ETH (minus the reserve) goes straight to the user's wallet.
- Per-user records inside a single router contract. No per-user contracts.
- User-initiated unwind, full or partial.
- Automatic re-hedge after a force-close.

**Non-goals (v1)**
- Custody of the user's spot ETH. The router holds only the reserve.
- Selling protection to users from pre-bought inventory.
- Hedging on Derive, or any other off-chain-matched venue.
- Multi-chain support, or underlyings other than ETH.
- A Uniswap hook or a new pool. This could be added later as a distribution channel without changing the core.

---

## 2. External dependencies

| Component | Role | Notes |
|---|---|---|
| Uniswap v4 `PoolManager` | Spot swap via `unlock` → `swap` → settle/take | The swap fully completes, and the lock is released, before any Panoptic call. That avoids the `AlreadyUnlocked` conflict. |
| ETH/USDC 5 bps v4 pool | Spot liquidity and the price reference for strikes | This is the same pool that hosts Panoptic's market, so the strike is priced on the pool the user traded. |
| Panoptic V2 `PanopticPool` (ETH/USDC 5 bps v4 market) | Opens and closes long puts via `dispatch`. Force-closes come in via third-party `dispatchFrom`. | `dispatch` and `dispatchFrom` are `nonReentrant`. |
| Panoptic `CollateralTracker` (ETH side, plus USDC side for payouts) | ERC-4626 collateral vaults. The router is the share holder. | Reserve deposits earn lending yield, which is passed through to users. |
| Panoptic `RiskEngine` (crypto blue-chip tier) | Margin, fees, oracle limits | Values below come from the published V2 release config. Read `PanopticPool.riskEngine()` at deploy time to confirm. |
| Panoptic `PanopticQuery` | Read-only views for premium owed and account solvency | Exact view functions to be confirmed (§13). |

**Panoptic parameters this spec depends on (blue-chip tier, V2 release config):**

| Parameter | Value | Used for |
|---|---|---|
| Buyer collateral ratio | 1% of notional | Minimum reserve |
| Notional commission | 3 bps at open | Entry cost, and the cost of merging slots |
| Streamia commission | 2.5% of premium | Premium accounting |
| Max open legs per account | 26 | Bucket/slot budget |
| Oracle deviation limit at dispatch | 513 ticks (~5%) | Protected buys revert during violent moves |
| Force-exercise cost | 50% of the long leg's remaining time value; minimum commission if out of range | Re-hedge economics |

---

## 3. Defaults chosen

| Decision | Default | Bounds / notes |
|---|---|---|
| Put size | **100% of `ETH_out`** (includes the reserve itself) | Falls back through a coverage ladder (§4, step 6) down to `minCoverageBps`. |
| Reserve X | **5.00% of `ETH_out`** | Protocol minimum 2.00%, maximum 20.00%. Users may choose more. See §3.1. |
| Spot ETH destination | User's wallet | |
| Strike (floor) | **90% of entry price**, snapped to the bucket grid | User may choose any grid level from 75% to 100%. |
| Range width | Total width ≈ 10% of price (≈ ±5% around the strike) | Admin parameter, calibrated on fork (§13). Below the range the payoff is a vanilla put (K − S); inside it the corner is rounded. |
| Bucket grid | Strike levels every **2.5%** in price | Coarse on purpose, so users share buckets. |
| Bucket / slot budget | **6 buckets × 4 legs (1 main position + 3 slots) = 24 legs**, 2 legs kept free for re-hedge/migration | Grid-full policy: join the nearest live bucket within ±1 grid step, else revert `GridFull`. |
| Swap venue | Direct swap on the ETH/USDC 5 bps v4 pool | Behind a `SwapAdapter` interface, so a Universal Router adapter can be added later. |
| Re-hedge mode | `TRAILING_PCT` (new strike = same floor % below the current price) | Users may pick `NONE` or `FIXED_FLOOR`. |
| Insurance fee | 5 bps of notional at entry, taken from the reserve | Funds keeper bounties and covers deficits. |
| Maintenance level per user | Equity ≥ 1.5% of notional | Below this, anyone can call `liquidateUser`. |

### 3.1 Reserve sizing (why X = 5%)

The reserve must:
- satisfy Panoptic's margin requirement for the router's whole account at all times,
- pay entry costs, and
- fund the streaming premium ("streamia") for a meaningful period.

| Component | % of notional | Reason |
|---|---|---|
| Panoptic buyer requirement | 1.00% | Published buyer collateral ratio. |
| Safety buffer on requirement (+25%) | 0.25% | Requirement can rise with pool utilization and oracle divergence. |
| Notional commission | 0.03% | Charged at open. |
| Insurance fee | 0.05% | §3 |
| **Streamia runway** | **3.67%** | Whatever remains. |
| **Total** | **5.00%** | |

**How streamia behaves:**
- It accrues **only while the price is inside the put's range**. Above the range (ETH well above the floor) protection costs nothing. Below the range (ETH has crashed through the floor) the put pays out and also costs nothing.
- The expensive case is ETH drifting around the strike for a long time.
- So 3.67% is a budget for time spent *in range*, not for calendar time.

**Calibration rule (milestone M1):**
- Measure the in-range streamia rate for the default width on a mainnet fork, using historical blocks.
- Size `runwayBps` so the default reserve covers **at least 30 days in range at the 90th-percentile streamia rate**.
- If 3.67% falls short, raise the default X.
- The protocol minimum of 2.00% stays: it covers the requirement, buffer and fees, plus a thin runway, for users who plan to top up.

**When the reserve runs low:**
- Users can call `topUp`.
- If they don't, `liquidateUser` closes **only their protection** and returns what is left. Their spot ETH is in their wallet and is never touched.

---

## 4. Transaction flow: `protectedBuy`

```
User ──USDC──▶ Router
               │ 1. pull USDC (Permit2)
               │ 2. PoolManager.unlock → swap USDC→ETH on 5bps pool → settle/take
               │    (unlock returns; v4 lock released)
               │ 3. reserve = ETH_out × X
               │ 4. checkpoint target bucket (premium accrual)
               │ 5. CollateralTracker(ETH).deposit(reserve) → shares to Router
               │ 6. coverage ladder: try dispatch(longPut, size) for size ∈ {100,75,50,25}% of ETH_out
               │    stop at first success ≥ minCoverageBps, else revert
               │ 7. if partial coverage: redeem surplus reserve
               │ 8. record Position (owner, bucket, slot, notional, shares, snapshots, policy)
               │ 9. mint position receipt (ERC-6909 id) to user
               └─10. send ETH_out − reserve (+ any surplus) to user
```

**Step details**

1. **Pull USDC** via Permit2 signature or allowance.
2. **Swap.**
   - The router implements `IUnlockCallback`.
   - Exact-input USDC→ETH, with `minEthOut` and `deadline` enforced.
   - The router receives native ETH.
   - Nothing that touches Panoptic happens inside the callback.
3. **Reserve.**
   - `reserve = ETH_out × reserveBps / 10_000`.
   - `reserveBps` must lie in `[minReserveBps, maxReserveBps]`.
4. **Bucket selection.**
   - `targetPrice = postSwapPrice × floorBps`.
   - Snap to the 2.5% grid to get the strike tick.
   - Use the live bucket at that strike, or open a new one if a bucket is free. Otherwise take the nearest live bucket within ±1 grid step, or revert `GridFull`.
   - Choose the first free slot in that bucket. If none is free, revert `BucketBusy` (the keeper merges slots regularly, §6).
   - Checkpoint the bucket before its size changes (§9).
5. **Collateral deposit.** Native ETH, or WETH if native isn't supported (§13, Q1), into the ETH CollateralTracker, with the router as receiver. Record the user's share count.
6. **Coverage ladder.**
   - Call `PanopticPool.dispatch` inside `try/catch`.
   - Pass the router's full stored position list plus the new slot tokenId, `positionSize = coverage × ETH_out`, and the user-supplied tick and spread limits.
   - On revert (not enough seller liquidity, spread above the limit, margin, oracle deviation), retry at the next lower rung.
   - Rungs: 100% → 75% → 50% → 25%. Stop below `minCoverageBps` (default 5000) and revert `InsufficientCoverage`.
7. **Partial coverage.** Required reserve = X × covered notional. Redeem the surplus collateral shares and add the ETH to the user's payout in step 10.
8. **Record** the Position (§7).
9. **Receipt.** An ERC-6909 token id = `positionId`, balance 1. It is transferable, and ownership of the protection moves with it.
10. **Send the spot ETH** last. This is the only external call to the user, guarded by `nonReentrant`.

**Atomicity:** any revert after step 2 unwinds the swap as well. The user either gets protected ETH or keeps their USDC.

---

## 5. Contract architecture

```
ProtectedBuyRouter        main contract: entry points, Panoptic account owner, records, ERC-6909 receipts
 ├─ SwapAdapterV4Direct   unlock/swap/settle against the ETH/USDC 5bps v4 pool (swappable module)
 ├─ BucketLib             strike grid, slot allocation, tokenId construction, stored position list
 ├─ AccountingLib         per-bucket accumulators, per-user equity, invariants
 └─ PanopticAdapter       dispatch wrappers, coverage ladder, reconcile helpers, view decoding
```

- Core logic is not upgradeable.
- Parameters can be changed by the owner (a multisig) within hard-coded bounds, behind a 48-hour timelock.
- `SwapAdapter` can be replaced, through the timelock, to add a Universal Router route later.

---

## 6. Panoptic account model

**One account, 26 legs.** All puts are held by `address(router)`. Each single-leg long put uses one leg.

**Stored position list.**
- The router keeps `TokenId[] positionList` in storage.
- Every `dispatch` and every withdrawal needs the full list, because Panoptic checks it against its stored hash of the account's positions.
- A force-close changes the real list without the router knowing. After one, every router call that touches Panoptic reverts until `reconcile()` has run (§10).

**Buckets and slots.**
- A bucket is a strike level on the grid with the fixed default width.
- Its legs are:
  - one **main position** (tokenId at `strikeTick`), and
  - up to 3 **slots** (tokenIds at `strikeTick + k × tickSpacing`, k = 1…3). Economically they are almost the same put, but Panoptic treats them as distinct tokenIds.
- New entries go into a free slot and pay the 3 bps commission only on their own size.

**Merging (`consolidate(bucketId)`, permissionless, bounty-paid).**
- Close the main position and all slots, then reopen the main position at the combined size.
- Costs 3 bps on the bucket's total size, charged to the bucket's accumulator.
- Triggered when a bucket has ≥ 2 filled slots, or by the keeper on a schedule.
- If V2 `dispatch` turns out to support resizing a held tokenId (§13, Q3), slots and merging are replaced by direct resizes.

**Grid lifecycle.**
- A bucket with zero size is closed and its legs freed.
- Buckets far from the current price (more than 25% away) stay open while users hold them. Above their range they cost nothing.

---

## 7. State

```solidity
enum BucketStatus { ACTIVE, EXERCISED, UNHEDGED, MIGRATED }
enum RehedgeMode  { NONE, TRAILING_PCT, FIXED_FLOOR }

struct Bucket {
    int24   strikeTick;
    int24   width;                    // Panoptic width units
    uint8   slotMask;                 // bit 0 = main position, bits 1..3 = slots in use
    uint128[4] legSize;               // current Panoptic positionSize per leg
    uint128 totalNotional;            // sum of user notionals attributed to this bucket (ETH)
    uint128 noRehedgeNotional;        // notional whose owners chose RehedgeMode.NONE
    uint256 accPremium0PerNotional;   // streamia accrued, token0 (ETH), 1e18-scaled
    uint256 accPremium1PerNotional;   // streamia accrued, token1 (USDC)
    uint256 accPayout0PerNotional;    // realized put value + exercise fees, token0
    uint256 accPayout1PerNotional;    // realized put value + exercise fees, token1
    uint32  successor;                // bucket that replaced this one after a re-hedge
    uint32  rehedgeCount;             // within the current window
    uint64  rehedgeWindowStart;
    BucketStatus status;
}

struct Position {
    address owner;                    // mirrors ERC-6909 holder; updated on transfer
    uint32  bucketId;
    uint8   legIndex;                 // 0 = main position, 1..3 = slot (until merged)
    uint128 notional;                 // ETH covered
    uint128 collateralShares;         // ETH CollateralTracker shares from the reserve
    uint256 premium0Snap; uint256 premium1Snap;
    uint256 payout0Snap;  uint256 payout1Snap;
    uint16  floorBps;
    RehedgeMode mode;
    int24   fixedFloorTick;           // used by FIXED_FLOOR
}

TokenId[] positionList;               // mirrors Panoptic's view of the router account
uint128 lastBalance0; uint128 lastBalance1; // CollateralTracker asset balances after the last router action
uint256 insuranceFund0; uint256 insuranceFund1;
```

---

## 8. External interface

### 8.1 User functions

```solidity
function protectedBuy(BuyParams calldata p) external returns (uint256 positionId);
struct BuyParams {
    uint256 usdcIn;
    uint256 minEthOut;
    uint16  reserveBps;      // default 500
    uint16  floorBps;        // default 9000
    uint16  minCoverageBps;  // default 5000
    int24[3] putLimits;      // tick low, tick high, max spread (for dispatch)
    RehedgeMode mode;        // default TRAILING_PCT
    uint256 deadline;
    bytes   permit;          // optional Permit2 payload
}

function topUp(uint256 positionId) external payable;          // add ETH to the reserve

function unwind(uint256 positionId, uint128 amount, UnwindMode mode, int24[3] calldata limits)
    external payable returns (uint256 ethOut, uint256 usdcOut);
enum UnwindMode { RETURN_RESERVE, SELL_AND_CLOSE }

function claim(uint256 positionId) external returns (uint256 eth, uint256 usdc); // pending payouts only

function setRehedgeMode(uint256 positionId, RehedgeMode mode, int24 fixedFloorTick) external;
```

**`unwind` behavior**
1. `reconcileIfNeeded()`, then checkpoint the bucket.
2. Remove `amount` of size:
   - If the position is still in its own slot and `amount == notional`, close that slot.
   - Otherwise close the main position and reopen it at `size − amount`, or merge.
3. Value realized by closing the put (if in the money) goes into the bucket's payout accumulator **before** the user's share is removed, so they receive their pro-rata part.
4. Settle the user:
   - ETH: `assets(shares × amount/notional) − premiumOwed + payout0`
   - USDC: `payout1 − premium owed in USDC`
5. **`SELL_AND_CLOSE`:** the user sends ETH equal to `amount` with the call. The router swaps it ETH→USDC on the same pool and returns USDC. This locks in the protected value.
6. Withdraw from the CollateralTrackers, passing the remaining position list. Panoptic checks the account stays solvent.

### 8.2 Keeper functions (permissionless, bounty from the insurance fund)

| Function | Purpose | Bounty condition |
|---|---|---|
| `reconcile()` | Detect force-closed or liquidated tokenIds, rebuild `positionList`, credit payouts (§10) | A change was found |
| `rehedge(bucketId)` | Reopen protection for an `EXERCISED` or `UNHEDGED` bucket | A position was opened |
| `consolidate(bucketId)` | Merge slots into the main position | ≥ 2 slots merged |
| `checkpoint(bucketId)` | Accrue premium into the accumulators | None (gas only) |
| `liquidateUser(positionId)` | Close an under-maintained user's protection and return the remainder | User equity < maintenance |
| `pokeOracle()` | Pass-through to Panoptic `pokeOracle` | None |

### 8.3 Admin functions (owner multisig, 48-hour timelock, bounded)

`setReserveBounds`, `setDefaultReserveBps`, `setGrid` (only when no buckets are live), `setWidth` (only when no buckets are live), `setMaintenanceBps`, `setInsuranceFeeBps`, `setBounties`, `setSwapAdapter`, `pauseEntries` (no timelock; blocks only new `protectedBuy`, never `unwind`, `claim` or `topUp`).

---

## 9. Accounting

**Accrual basis.**
- Premium is accrued per tokenId at every checkpoint. The router reads the owed long premium for each leg from Panoptic's views (§13, Q5).
- The change since the last checkpoint is spread over the bucket's `totalNotional`:
  `accPremiumXPerNotional += Δowed_X × 1e18 / totalNotional`.
- Because premium is recorded as it accrues, it doesn't matter **when** sellers settle it against the router's collateral. Seller-initiated settlement changes the router's balances but not users' records.

**Per-user values.**
```
premiumOwed_u[X] = notional_u × (accPremiumXPerNotional − premiumXSnap_u) / 1e18
payout_u[X]      = notional_u × (accPayoutXPerNotional  − payoutXSnap_u)  / 1e18
equity_u (ETH)   = assets(collateralShares_u)
                   + payout_u[0] − premiumOwed_u[0]
                   + (payout_u[1] − premiumOwed_u[1]) / oraclePrice
```

- Unrealized put value is **left out** of `equity_u` for maintenance checks. That's conservative: liquidating a user whose put is in the money closes it and pays its value out to them anyway.
- **Maintenance:** `equity_u ≥ notional_u × maintenanceBps / 10_000` (default 150), checked at Panoptic's oracle tick. Anyone may call `liquidateUser` when it fails.
- **Lending yield:** reserve shares earn lending interest in the CollateralTracker. Users receive it automatically through `assets(shares)`.

**Invariants (fuzzed, §14)**
1. `Σ users' claims (ETH + USDC at oracle price) + insurance fund ≤ router's actual CollateralTracker assets + realized balances held`.
2. `Σ position.notional over a bucket == bucket.totalNotional`.
3. `Σ legSize over a bucket's active legs == bucket.totalNotional − (size not covered, if UNHEDGED)`.
4. `positionList` matches Panoptic's stored position hash after every router action.
5. `positionList.length ≤ 26`.

**Global health.**
- After each action the router computes `accountHealth = collateralValue / panopticRequirement`.
- Below 1.5×: `protectedBuy` reverts `HealthLow`.
- Below 1.2×: the keeper bounty for `liquidateUser` doubles, and the worst users are liquidated first. This is enforced off-chain by keeper ordering, and on-chain by allowing any under-maintenance position to be liquidated.

---

## 10. Force-close detection and automatic re-hedging

**Why it happens.** Panoptic options never expire, so a seller (or anyone) can force-close a long position for a fee. When the put is out of range the fee is only the minimum commission. The typical case: ETH crashes through the floor, the put is deep in the money and below its range, and a seller force-closes it to free their liquidity.

**Detection: `reconcile()`.**
1. For each tokenId in `positionList`, read the router's balance from Panoptic. A zero balance means the leg was force-closed or liquidated.
2. Remove closed legs from `positionList`. Mark their bucket `EXERCISED` if any leg is gone; if only some legs are gone, those legs' size moves to "not covered".
3. **Attributing the payout:**
   - The change in balance is `currentBalanceX − lastBalanceX`, after removing the premium already recorded and any router-initiated movements (none, since `lastBalance` is snapshotted at the end of every router action).
   - When `reconcile` lands in the **same block** as the force-close, this change is exactly the realized put value plus the exercise fee. A bounty makes searchers backrun `ForcedExercised(exercisor, user = router, tokenId, exerciseFee)`.
   - If several buckets were hit between snapshots, split the change by each closed leg's intrinsic value at the oracle tick.
   - Credit it to `accPayoutXPerNotional` of the affected bucket(s).
4. Set `lastBalanceX` to the current values.

Every router function that touches Panoptic calls `reconcileIfNeeded()` first, which is a cheap check of Panoptic's position hash. So a stale list blocks nothing for long.

**Re-hedge: `rehedge(bucketId)`.**
- Requires status `EXERCISED` or `UNHEDGED`, and `rehedgeCount < maxRehedgesPerWindow` (default 3 per 24 hours). The limit stops a griefer from repeatedly force-closing to drain fees.
- Size to re-hedge = `totalNotional − noRehedgeNotional`.
- New strike:
  - `TRAILING_PCT`: `oraclePrice × floorBps`, snapped to the grid.
  - `FIXED_FLOOR`: re-hedge only once the oracle price is back above `fixedFloorTick`. Until then the bucket stays `UNHEDGED`, and the user has already been paid the put's value down to that floor.
- Funding: the opening commission and any extra margin come first from the bucket's undistributed payout, then from users' reserves through the accumulators.
- Open the new position through the same coverage ladder. If no rung succeeds, the bucket stays `UNHEDGED` and the keeper retries.
- On success:
  - The old bucket becomes `MIGRATED`, with `successor = newBucketId`.
  - `NONE`-mode users stay in the old bucket with their payout claimable.
  - Everyone else moves to the successor **lazily**: their next interaction follows the `successor` pointer, carries their notional and snapshots over, and keeps their accumulated payout claimable. The re-hedge call never loops over users.
- If the grid is full, the bucket merges into the nearest live bucket within ±1 grid step, or stays `UNHEDGED` until legs free up.

---

## 11. Risk controls and security

| Risk | Control |
|---|---|
| Router account liquidated by Panoptic (all users' puts closed) | Per-user maintenance level + `liquidateUser`; global health gates; insurance fund; reserve buffer above the 1% requirement |
| One user's premium eating others' collateral | Accrual accounting per bucket and per user; internal liquidation before the reserve hits zero |
| Spot swap sandwiched | `minEthOut`, `deadline`, private submission recommended in the frontend |
| Put opened at a bad price | `putLimits` (tick bounds and max spread) passed straight through to `dispatch` |
| Oracle deviation during volatility | Panoptic reverts `dispatch` beyond 513 ticks; the whole buy reverts and the user keeps their USDC |
| Reentrancy (native ETH sends, Panoptic callbacks) | `nonReentrant` on all external entry points; checks-effects-interactions; ETH sent to the user last |
| Stale `positionList` after a force-close | `reconcileIfNeeded()` at the start of every Panoptic-touching path |
| Griefing through repeated force-closes | Re-hedge rate limit per bucket; costs charged to the bucket's payout first |
| Admin abuse | Bounded parameters, 48-hour timelock, a pause that can only block new entries |
| Leg exhaustion | 24 of 26 legs budgeted; `GridFull` and `BucketBusy` reverts; merge bounty |
| ERC-6909 receipt transfer | `owner` updated in the transfer hook; all user functions check the receipt holder |

---

## 12. Events and errors

**Events**
```
ProtectedBuy(positionId, owner, usdcIn, ethOut, reserve, notional, bucketId, strikeTick, coverageBps)
Unwound(positionId, amount, mode, ethOut, usdcOut)
ToppedUp(positionId, amount)
Claimed(positionId, eth, usdc)
UserLiquidated(positionId, liquidator, ethReturned, usdcReturned, bounty)
Reconciled(removedTokenIds, payout0, payout1)
Rehedged(oldBucketId, newBucketId, notional, newStrikeTick)
Consolidated(bucketId, newSize)
BucketStatusChanged(bucketId, status)
```

**Errors**
`GridFull`, `BucketBusy`, `InsufficientCoverage`, `ReserveOutOfBounds`, `HealthLow`, `NotPositionOwner`, `StaleDeadline`, `SlippageExceeded`, `RehedgeRateLimited`, `NotLiquidatable`, `EntriesPaused`

---

## 13. Open questions to settle on a mainnet fork (milestone M0)

| # | Question | Design impact |
|---|---|---|
| Q1 | Does the ETH/USDC v4 market's token0 CollateralTracker accept native ETH (`payable` deposit), or does it require WETH? | Adds a wrap/unwrap step if WETH is needed |
| Q2 | Exact `TokenId` encoding for a single-leg long ETH put on this market: asset, tokenType, isLong, optionRatio, strike, width, riskPartner | `BucketLib.tokenIdFor()` |
| Q3 | Can `dispatch` resize a tokenId the router already holds, and can one call close and reopen it? | Whether slots/merging are needed at all |
| Q4 | How does a force-close pay the exercised account: put value and fee, as CollateralTracker shares, in which token(s)? | `reconcile()` payout attribution |
| Q5 | Which views return accrued owed premium per tokenId and leg for an account (`PanopticQuery` / `PanopticPool`)? | `checkpoint()` |
| Q6 | Panoptic's margin requirement for the router account after a mint (needed for the health gates) | `accountHealth` |
| Q7 | In-range streamia rate for the default width over historical blocks (median, p90) | Final default X (§3.1) |
| Q8 | Gas for `protectedBuy` with 1 vs 24 legs in `positionList` | Grid size; whether to shard into multiple accounts later |

---

## 14. Test plan

- **Fork tests (M0):** answer Q1–Q8 against live mainnet state.
- **Unit tests:** grid snapping, slot allocation, tokenId construction, accumulator math, coverage ladder.
- **Integration tests (fork):**
  - full `protectedBuy` → time passes in range → `unwind` RETURN_RESERVE
  - `protectedBuy` → crash below the range → `unwind` SELL_AND_CLOSE (check the protected value is locked in)
  - partial coverage when seller liquidity is thin
  - third-party force-close → same-block `reconcile` → `rehedge` (TRAILING_PCT); FIXED_FLOOR waits for recovery; NONE users can claim
  - `liquidateUser` when the reserve is exhausted
  - `consolidate` with 3 filled slots
- **Invariant fuzzing (Foundry):** random sequences of buys, unwinds, top-ups, time warps, price moves, seller settlements and force-closes. Assert invariants 1–5 (§9) after every step.
- **Adversarial tests:** repeated force-close griefing, oracle deviation mid-buy, reentrancy via the user's receive function, transfer of a receipt during an active re-hedge.

---

## 15. Milestones

| Milestone | Scope |
|---|---|
| M0 | Fork tests answering Q1–Q8; finalize the TokenId encoding and default X |
| M1 | Router with a single bucket: `protectedBuy`, `unwind`, `topUp`, `claim`, accrual accounting |
| M2 | Bucket grid, slots, `consolidate`, ERC-6909 receipts |
| M3 | `reconcile`, `rehedge`, `liquidateUser`, health gates, insurance fund |
| M4 | Keeper bot (event listener, bounty logic, same-block backrun of `ForcedExercised`) |
| M5 | Invariant fuzzing, adversarial suite, external audit |
| Later | Universal Router swap adapter; optional Uniswap hook pool as a distribution channel; Derive V3 hedging for large sizes |
