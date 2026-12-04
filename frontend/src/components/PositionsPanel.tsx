import { useState } from 'react'
import { erc20Abi, parseUnits } from 'viem'
import { useBalance, useConnection, useReadContract, useReadContracts } from 'wagmi'
import { MAX_SPREAD_LIMIT, MAX_TICK, quoterAbi, routerAbi, TARGET_CHAIN_ID } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { useMarket } from '../hooks/useMarket'
import { useOwnedPositions, type PositionData } from '../hooks/usePositions'
import { useRouterState } from '../hooks/useRouter'
import { useTx } from '../hooks/useTx'
import { fmtNum, fmtPct, halfRange, rangePrices, rangePutValue, toUnits } from '../lib/math'
import { amountDigits, displaySymbol, fmtAmount, fmtValue } from '../lib/tokens'
import { Badge, Button, Card, Field, inputClass, Notice, Segmented, Stat, TxStatusLine } from './ui'

const MODE_LABEL = ['None', 'Trailing', 'Fixed floor']

export function PositionsPanel() {
  const { address } = useConnection()
  const m = useMarketConfig()
  const { positions, isLoading } = useOwnedPositions(address)

  return (
    <Card title="Your positions" actions={positions.length > 0 && <Badge>{positions.length}</Badge>}>
      {!address ? (
        <p className="text-sm text-neutral-500">Connect a wallet to see your positions.</p>
      ) : isLoading ? (
        <p className="text-sm text-neutral-500">Loading…</p>
      ) : positions.length === 0 ? (
        <p className="text-sm text-neutral-500">
          No open positions in this market. Buy protected {displaySymbol(m.asset)} to open one.
        </p>
      ) : (
        <div className="space-y-4">
          {positions.map((p) => (
            <PositionCard key={String(p.id)} p={p} />
          ))}
        </div>
      )}
    </Card>
  )
}

function statusOf(p: PositionData): { label: string; tone: 'green' | 'amber' | 'red' | 'neutral' | 'blue' } {
  const s = p.bucket?.status
  const rehedged = p.effectiveBucketId !== p.bucketId
  if (s === 1) return { label: rehedged ? 'Protected (re-hedged)' : 'Protected', tone: 'green' }
  if (s === 2) return { label: 'Paid out · awaiting re-hedge', tone: 'amber' }
  if (s === 3) return { label: 'Unhedged · waiting for price', tone: 'amber' }
  if (s === 4) return { label: 'Not hedged · payout kept', tone: 'neutral' }
  return { label: 'Unknown', tone: 'neutral' }
}

/**
 * Supplying `amount` of the market's asset from the wallet: native ETH when the asset is WETH (the router wraps it),
 * otherwise an ERC-20 approval to the router first.
 */
function useAssetFunding(amount: bigint) {
  const { address } = useConnection()
  const m = useMarketConfig()
  const native = m.asset.isWeth
  const eth = useBalance({ address, chainId: TARGET_CHAIN_ID, query: { enabled: native && !!address } })
  const erc20 = useReadContracts({
    contracts: [
      {
        address: m.asset.address,
        abi: erc20Abi,
        functionName: 'balanceOf',
        args: [address!],
        chainId: TARGET_CHAIN_ID,
      },
      {
        address: m.asset.address,
        abi: erc20Abi,
        functionName: 'allowance',
        args: [address!, m.router],
        chainId: TARGET_CHAIN_ID,
      },
    ],
    query: { enabled: !native && !!address, refetchInterval: 15_000 },
  })
  const balance = native ? eth.data?.value : erc20.data?.[0]?.result
  const allowance = native ? amount : (erc20.data?.[1]?.result ?? 0n)
  return {
    balance,
    short: balance !== undefined && balance < amount,
    needsApproval: amount > 0n && allowance < amount,
    /** msg.value for the router call */
    value: native ? amount : 0n,
    approveRequest: { address: m.asset.address, abi: erc20Abi, functionName: 'approve', args: [m.router, amount] },
  }
}

function PositionCard({ p }: { p: PositionData }) {
  const m = useMarketConfig()
  const market = useMarket()
  const { params } = useRouterState()
  const [panel, setPanel] = useState<'none' | 'unwind' | 'topup'>('none')
  const claimTx = useTx()
  const asset = displaySymbol(m.asset)

  const notional = toUnits(p.notional, m.asset.decimals)
  const price = market.price
  const strike = p.bucket?.strike
  const half = params ? halfRange(params.width, m.tickSpacing) : undefined
  const range = strike !== undefined && half !== undefined ? rangePrices(strike, half, m.priceCtx) : undefined
  const strikePrice = range?.strike
  const hedged = p.bucket?.status === 1
  const putValue = hedged && range && price ? rangePutValue(notional, range.low, range.high, price) : 0
  const equity = toUnits(p.equityAsset, m.asset.decimals)
  const maintenance = toUnits(p.maintenanceAsset, m.asset.decimals)
  const health = maintenance > 0 ? equity / maintenance : undefined
  const claimable = p.claimableQuote > 0n || p.claimableAsset > 0n
  const status = statusOf(p)
  const digits = amountDigits(m.asset)

  async function claim() {
    await claimTx.send({ address: m.router, abi: routerAbi, functionName: 'claim', args: [p.id] })
  }

  return (
    <div className="rounded-xl border border-neutral-200 p-4 dark:border-neutral-800">
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <span className="font-semibold">#{String(p.id)}</span>
          <span className="tabular-nums">
            {fmtNum(notional, digits)} {asset} protected
          </span>
        </div>
        <Badge tone={status.tone}>{status.label}</Badge>
      </div>

      <div className="grid grid-cols-2 gap-x-4 gap-y-3 sm:grid-cols-3">
        <Stat
          label="Protected below"
          value={strikePrice ? fmtValue(strikePrice, m.quote) : '–'}
          sub={
            strikePrice && price
              ? `${fmtPct(Math.abs(strikePrice / price - 1))} ${strikePrice > price ? 'above' : 'below'} price`
              : undefined
          }
        />
        <Stat
          label="Pays in full below"
          value={range ? fmtValue(range.low, m.quote, 0) : '–'}
          sub="bottom of the put's range"
        />
        <Stat
          label="Put value now"
          value={fmtValue(putValue, m.quote)}
          sub={putValue > 0 ? 'in the money' : hedged ? 'out of the money' : 'no open put'}
        />
        <Stat
          label="Reserve equity"
          value={`${fmtNum(equity, digits)} ${asset}`}
          sub={price ? `≈ ${fmtValue(equity * price, m.quote)}` : undefined}
        />
        <Stat
          label="Health"
          value={
            health === undefined ? (
              'n/a'
            ) : (
              <span className={health < 1 ? 'text-red-600' : health < 1.5 ? 'text-amber-600' : 'text-emerald-600'}>
                {fmtNum(health, 2)}×
              </span>
            )
          }
          sub={maintenance > 0 ? `maintenance ${fmtNum(maintenance, digits)} ${asset}` : undefined}
        />
        <Stat
          label="Held for you"
          value={fmtAmount(p.holdingsAsset, m.asset)}
          sub={`+ ${fmtAmount(p.holdingsQuote, m.quote)}`}
        />
      </div>

      <div className="mt-3 flex flex-wrap gap-x-4 gap-y-1 text-xs text-neutral-500">
        <span>Floor setting {p.floorBps / 100}%</span>
        <span>After payout: {MODE_LABEL[p.mode]}</span>
        <span>{p.legIndex === 0 ? 'Main position' : `Slot ${p.legIndex}`}</span>
        {claimable && (
          <span className="text-emerald-600">
            Claimable: {fmtAmount(p.claimableQuote > 0n ? p.claimableQuote : 0n, m.quote)} +{' '}
            {fmtAmount(p.claimableAsset > 0n ? p.claimableAsset : 0n, m.asset)}
          </span>
        )}
      </div>

      {health !== undefined && health < 1 && (
        <div className="mt-3">
          <Notice tone="red">
            Reserve is below maintenance: anyone can close this protection and return the remainder to you. Top up to
            keep it.
          </Notice>
        </div>
      )}

      <div className="mt-4 flex flex-wrap gap-2">
        <Button
          variant={panel === 'unwind' ? 'primary' : 'secondary'}
          onClick={() => setPanel(panel === 'unwind' ? 'none' : 'unwind')}
        >
          Unwind
        </Button>
        <Button
          variant={panel === 'topup' ? 'primary' : 'secondary'}
          onClick={() => setPanel(panel === 'topup' ? 'none' : 'topup')}
        >
          Top up reserve
        </Button>
        {claimable && (
          <Button variant="secondary" disabled={claimTx.busy} onClick={claim}>
            Claim payout
          </Button>
        )}
      </div>
      <div className="mt-2">
        <TxStatusLine status={claimTx.status} error={claimTx.error} hash={claimTx.hash} />
      </div>

      {panel === 'unwind' && <UnwindForm p={p} putValue={putValue} onDone={() => setPanel('none')} />}
      {panel === 'topup' && <TopUpForm p={p} onDone={() => setPanel('none')} />}
    </div>
  )
}

function UnwindForm({ p, putValue, onDone }: { p: PositionData; putValue: number; onDone: () => void }) {
  const m = useMarketConfig()
  const market = useMarket()
  const tx = useTx()
  const [pct, setPct] = useState(100)
  const [sellAsset, setSellAsset] = useState(false)
  const mode = sellAsset ? 1 : 0
  const asset = displaySymbol(m.asset)
  const quote = displaySymbol(m.quote)

  const amount = pct === 100 ? p.notional : (p.notional * BigInt(pct)) / 100n
  const funding = useAssetFunding(amount)
  const frac = pct / 100
  const sellQuote = useReadContract({
    address: m.quoterV2,
    abi: quoterAbi,
    functionName: 'quoteExactInputSingle',
    args: [
      { tokenIn: m.asset.address, tokenOut: m.quote.address, amountIn: amount, fee: m.fee, sqrtPriceLimitX96: 0n },
    ],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: mode === 1 && amount > 0n },
  })
  const price = market.price ?? 0
  const reserveBack =
    toUnits(p.holdingsAsset, m.asset.decimals) * frac * price + toUnits(p.holdingsQuote, m.quote.decimals) * frac
  const putBack = putValue * frac
  const notEnough = mode === 1 && funding.short
  // never send SELL_AND_CLOSE without a slippage floor
  const quoteMissing = mode === 1 && !sellQuote.data
  // SELL_AND_CLOSE: at least the market value of the asset sent, less 1%
  const minQuoteOut = sellQuote.data ? (sellQuote.data[0] * 99n) / 100n : 0n
  const needsApproval = mode === 1 && funding.needsApproval

  async function unwind() {
    if (needsApproval) {
      await tx.send(funding.approveRequest)
      return
    }
    const ok = await tx.send({
      address: m.router,
      abi: routerAbi,
      functionName: 'unwind',
      args: [
        {
          positionId: p.id,
          amount,
          mode,
          limits: [-MAX_TICK, MAX_TICK, MAX_SPREAD_LIMIT],
          minQuoteOut: mode === 1 ? minQuoteOut : 0n,
          deadline: BigInt(Math.floor(Date.now() / 1000) + 20 * 60),
        },
      ],
      value: mode === 1 ? funding.value : 0n,
    })
    if (ok) onDone()
  }

  return (
    <div className="mt-4 space-y-3 rounded-lg bg-neutral-50 p-3 dark:bg-neutral-950">
      <Field label="How much protection to close">
        <Segmented
          value={pct}
          onChange={setPct}
          options={[25, 50, 75, 100].map((v) => ({ value: v, label: `${v}%` }))}
        />
      </Field>
      <label
        className={`flex cursor-pointer gap-3 rounded-lg border p-3 text-sm transition ${
          sellAsset
            ? 'border-neutral-900 bg-white dark:border-neutral-300 dark:bg-neutral-900'
            : 'border-neutral-200 dark:border-neutral-800'
        }`}
      >
        <input
          type="checkbox"
          className="mt-0.5 h-4 w-4 shrink-0 accent-neutral-900 dark:accent-white"
          checked={sellAsset}
          onChange={(e) => setSellAsset(e.target.checked)}
        />
        <span>
          <span className="font-medium">Also sell the {asset} I bought</span>
          <span className="block text-neutral-600 dark:text-neutral-400">
            Sends {fmtAmount(amount, m.asset)} from your wallet, the amount this closes, and sells it in the same
            transaction. Everything comes back as {quote}.
            {funding.balance !== undefined && ` Wallet: ${fmtAmount(funding.balance, m.asset)}.`}
          </span>
        </span>
      </label>
      {!sellAsset ? (
        <p className="text-sm text-neutral-600 dark:text-neutral-400">
          Closes the put and returns your share of the reserve{putBack > 0 ? ' plus the put’s value' : ''}: about{' '}
          <strong>{fmtValue(reserveBack + putBack, m.quote)}</strong> in {asset} and {quote}. The {asset} you bought
          stays in your wallet.
        </p>
      ) : (
        <p className="text-sm text-neutral-600 dark:text-neutral-400">
          Your {asset} is sold (or, if Panoptic is in safe mode, delivered to the put at its strike), the put is closed
          and the reserve is returned, all as {quote}: about{' '}
          <strong>
            {fmtValue(toUnits(sellQuote.data?.[0] ?? 0n, m.quote.decimals) + reserveBack + putBack, m.quote)}
          </strong>
          , at least {fmtAmount(minQuoteOut, m.quote)}.
        </p>
      )}
      {notEnough && (
        <Notice>
          Your wallet holds {fmtAmount(funding.balance!, m.asset)}; selling needs {fmtAmount(amount, m.asset)} (part of
          what you bought sits in the reserve and comes back with this). Close a smaller share, or keep your {asset}.
        </Notice>
      )}
      <Button className="w-full" disabled={tx.busy || notEnough || quoteMissing} onClick={unwind}>
        {quoteMissing
          ? 'Fetching quote…'
          : needsApproval
            ? `Approve ${fmtAmount(amount, m.asset)}`
            : sellAsset
              ? `Close ${pct}% and sell ${fmtAmount(amount, m.asset)}`
              : `Close ${pct}%, keep my ${asset}`}
      </Button>
      <TxStatusLine status={tx.status} error={tx.error} hash={tx.hash} />
    </div>
  )
}

function TopUpForm({ p, onDone }: { p: PositionData; onDone: () => void }) {
  const m = useMarketConfig()
  const tx = useTx()
  const asset = displaySymbol(m.asset)
  // about 2% of the position by default
  const [amount, setAmount] = useState(() =>
    String(Number((toUnits(p.notional, m.asset.decimals) * 0.02).toPrecision(2))),
  )
  let value = 0n
  try {
    value = parseUnits(amount || '0', m.asset.decimals)
  } catch {
    value = 0n
  }
  const funding = useAssetFunding(value)

  async function topUp() {
    if (funding.needsApproval) {
      await tx.send(funding.approveRequest)
      return
    }
    const ok = await tx.send({
      address: m.router,
      abi: routerAbi,
      functionName: 'topUp',
      args: [p.id, value],
      value: funding.value,
    })
    if (ok) onDone()
  }

  return (
    <div className="mt-4 space-y-3 rounded-lg bg-neutral-50 p-3 dark:bg-neutral-950">
      <Field label={`Add ${asset} to the reserve`} hint="pays future premium; raises health">
        <div className="relative">
          <input className={inputClass} value={amount} onChange={(e) => setAmount(e.target.value)} />
          <span className="absolute top-2 right-3 text-sm text-neutral-500">{asset}</span>
        </div>
      </Field>
      {funding.short && <Notice>Your wallet holds {fmtAmount(funding.balance!, m.asset)}.</Notice>}
      <Button className="w-full" disabled={tx.busy || value === 0n || funding.short} onClick={topUp}>
        {funding.needsApproval ? `Approve ${fmtAmount(value, m.asset)}` : 'Top up'}
      </Button>
      <TxStatusLine status={tx.status} error={tx.error} hash={tx.hash} />
    </div>
  )
}
