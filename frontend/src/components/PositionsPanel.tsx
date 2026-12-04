import { useState } from 'react'
import { parseEther } from 'viem'
import { useBalance, useConnection, useReadContract } from 'wagmi'
import {
  MAX_SPREAD_LIMIT,
  MAX_TICK,
  POOL_FEE,
  quoterAbi,
  ROUTER,
  routerAbi,
  TARGET_CHAIN_ID,
  TICK_SPACING,
} from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { useMarket } from '../hooks/useMarket'
import { useOwnedPositions, type PositionData } from '../hooks/usePositions'
import { useRouterState } from '../hooks/useRouter'
import { useTx } from '../hooks/useTx'
import { fmtNum, fmtPct, fmtUsd, halfRange, rangePutValueUsd, tickToEthPrice, toEth, toUsdc } from '../lib/math'
import { Badge, Button, Card, Field, inputClass, Notice, Segmented, Stat, TxStatusLine } from './ui'

const MODE_LABEL = ['None', 'Trailing', 'Fixed floor']

export function PositionsPanel() {
  const { address } = useConnection()
  const { positions, isLoading } = useOwnedPositions(address)

  return (
    <Card title="Your positions" actions={positions.length > 0 && <Badge>{positions.length}</Badge>}>
      {!address ? (
        <p className="text-sm text-neutral-500">Connect a wallet to see your positions.</p>
      ) : !ROUTER ? (
        <p className="text-sm text-neutral-500">Router not configured.</p>
      ) : isLoading ? (
        <p className="text-sm text-neutral-500">Loading…</p>
      ) : positions.length === 0 ? (
        <p className="text-sm text-neutral-500">No open positions. Buy protected ETH to open one.</p>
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

function PositionCard({ p }: { p: PositionData }) {
  const market = useMarket()
  const { params } = useRouterState()
  const [panel, setPanel] = useState<'none' | 'unwind' | 'topup'>('none')
  const claimTx = useTx()

  const notional = toEth(p.notional)
  const price = market.price
  const strike = p.bucket?.strike
  const strikePrice = strike === undefined ? undefined : tickToEthPrice(strike)
  const half = params ? halfRange(params.width, TICK_SPACING) : undefined
  const rangeBottom = strike !== undefined && half !== undefined ? tickToEthPrice(strike + half) : undefined
  const rangeTop = strike !== undefined && half !== undefined ? tickToEthPrice(strike - half) : undefined
  const hedged = p.bucket?.status === 1
  const intrinsic =
    hedged && rangeBottom && rangeTop && price ? rangePutValueUsd(notional, rangeBottom, rangeTop, price) : 0
  const equity = toEth(p.equityEth)
  const maintenance = toEth(p.maintenanceEth)
  const health = maintenance > 0 ? equity / maintenance : undefined
  const claimable = p.claimableUsdc > 0n || p.claimableWeth > 0n
  const status = statusOf(p)

  async function claim() {
    await claimTx.send({ address: ROUTER!, abi: routerAbi, functionName: 'claim', args: [p.id] })
  }

  return (
    <div className="rounded-xl border border-neutral-200 p-4 dark:border-neutral-800">
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <span className="font-semibold">#{String(p.id)}</span>
          <span className="tabular-nums">{fmtNum(notional)} ETH protected</span>
        </div>
        <Badge tone={status.tone}>{status.label}</Badge>
      </div>

      <div className="grid grid-cols-2 gap-x-4 gap-y-3 sm:grid-cols-3">
        <Stat
          label="Protected below"
          value={strikePrice ? fmtUsd(strikePrice) : '–'}
          sub={
            strikePrice && price
              ? `${fmtPct(Math.abs(strikePrice / price - 1))} ${strikePrice > price ? 'above' : 'below'} price`
              : undefined
          }
        />
        <Stat
          label="Pays in full below"
          value={rangeBottom ? fmtUsd(rangeBottom, 0) : '–'}
          sub="bottom of the put's range"
        />
        <Stat
          label="Put value now"
          value={fmtUsd(intrinsic)}
          sub={intrinsic > 0 ? 'in the money' : hedged ? 'out of the money' : 'no open put'}
        />
        <Stat
          label="Reserve equity"
          value={`${fmtNum(equity)} ETH`}
          sub={price ? `≈ ${fmtUsd(equity * price)}` : undefined}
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
          sub={maintenance > 0 ? `maintenance ${fmtNum(maintenance)} ETH` : undefined}
        />
        <Stat
          label="Held for you"
          value={`${fmtNum(toEth(p.holdingsWeth))} ETH`}
          sub={`+ ${fmtNum(toUsdc(p.holdingsUsdc), 2)} USDC`}
        />
      </div>

      <div className="mt-3 flex flex-wrap gap-x-4 gap-y-1 text-xs text-neutral-500">
        <span>Floor setting {p.floorBps / 100}%</span>
        <span>After payout: {MODE_LABEL[p.mode]}</span>
        <span>{p.legIndex === 0 ? 'Main position' : `Slot ${p.legIndex}`}</span>
        {claimable && (
          <span className="text-emerald-600">
            Claimable: {fmtNum(toUsdc(p.claimableUsdc > 0n ? p.claimableUsdc : 0n), 2)} USDC +{' '}
            {fmtNum(toEth(p.claimableWeth > 0n ? p.claimableWeth : 0n))} ETH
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

      {panel === 'unwind' && <UnwindForm p={p} intrinsicUsd={intrinsic} onDone={() => setPanel('none')} />}
      {panel === 'topup' && <TopUpForm p={p} onDone={() => setPanel('none')} />}
    </div>
  )
}

function UnwindForm({ p, intrinsicUsd, onDone }: { p: PositionData; intrinsicUsd: number; onDone: () => void }) {
  const { address } = useConnection()
  const market = useMarket()
  const tx = useTx()
  const [pct, setPct] = useState(100)
  const [sellEth, setSellEth] = useState(false)
  const mode = sellEth ? 1 : 0
  const ethBalance = useBalance({ address, chainId: TARGET_CHAIN_ID })
  const m = useMarketConfig()

  const amount = pct === 100 ? p.notional : (p.notional * BigInt(pct)) / 100n
  const frac = pct / 100
  const sellQuote = useReadContract({
    address: m.quoterV2,
    abi: quoterAbi,
    functionName: 'quoteExactInputSingle',
    args: [{ tokenIn: m.weth, tokenOut: m.usdc, amountIn: amount, fee: POOL_FEE, sqrtPriceLimitX96: 0n }],
    chainId: TARGET_CHAIN_ID,
    query: { enabled: mode === 1 && amount > 0n },
  })
  const price = market.price ?? 0
  const reserveBack = toEth(p.holdingsWeth) * frac * price + toUsdc(p.holdingsUsdc) * frac
  const putBack = intrinsicUsd * frac
  const notEnoughEth = mode === 1 && ethBalance.data !== undefined && ethBalance.data.value < amount
  // never send SELL_AND_CLOSE without a slippage floor
  const quoteMissing = mode === 1 && !sellQuote.data
  // SELL_AND_CLOSE: at least the market value of the ETH sent, less 1%
  const minUsdcOut = sellQuote.data ? (sellQuote.data[0] * 99n) / 100n : 0n

  async function unwind() {
    const ok = await tx.send({
      address: ROUTER!,
      abi: routerAbi,
      functionName: 'unwind',
      args: [
        {
          positionId: p.id,
          amount,
          mode,
          limits: [-MAX_TICK, MAX_TICK, MAX_SPREAD_LIMIT],
          minUsdcOut: mode === 1 ? minUsdcOut : 0n,
          deadline: BigInt(Math.floor(Date.now() / 1000) + 20 * 60),
        },
      ],
      value: mode === 1 ? amount : 0n,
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
          sellEth
            ? 'border-neutral-900 bg-white dark:border-neutral-300 dark:bg-neutral-900'
            : 'border-neutral-200 dark:border-neutral-800'
        }`}
      >
        <input
          type="checkbox"
          className="mt-0.5 h-4 w-4 shrink-0 accent-neutral-900 dark:accent-white"
          checked={sellEth}
          onChange={(e) => setSellEth(e.target.checked)}
        />
        <span>
          <span className="font-medium">Also sell the ETH I bought</span>
          <span className="block text-neutral-600 dark:text-neutral-400">
            Sends {fmtNum(toEth(amount))} ETH from your wallet, the amount this closes, and sells it in the same
            transaction. Everything comes back as USDC.
            {ethBalance.data !== undefined && ` Wallet: ${fmtNum(toEth(ethBalance.data.value))} ETH.`}
          </span>
        </span>
      </label>
      {!sellEth ? (
        <p className="text-sm text-neutral-600 dark:text-neutral-400">
          Closes the put and returns your share of the reserve{putBack > 0 ? ' plus the put’s value' : ''}: about{' '}
          <strong>{fmtUsd(reserveBack + putBack)}</strong> in ETH and USDC. The ETH you bought stays in your wallet.
        </p>
      ) : (
        <p className="text-sm text-neutral-600 dark:text-neutral-400">
          Your ETH is sold (or, if Panoptic is in safe mode, delivered to the put at its strike), the put is closed and
          the reserve is returned, all as USDC: about{' '}
          <strong>{fmtUsd(toUsdc(sellQuote.data?.[0] ?? 0n) + reserveBack + putBack)}</strong>, at least{' '}
          {fmtUsd(toUsdc(minUsdcOut))}.
        </p>
      )}
      {notEnoughEth && (
        <Notice>
          Your wallet holds {fmtNum(toEth(ethBalance.data!.value))} ETH; selling needs {fmtNum(toEth(amount))} ETH (part
          of what you bought sits in the reserve and comes back with this). Close a smaller share, or keep your ETH.
        </Notice>
      )}
      <Button className="w-full" disabled={tx.busy || notEnoughEth || quoteMissing} onClick={unwind}>
        {quoteMissing
          ? 'Fetching quote…'
          : sellEth
            ? `Close ${pct}% and sell ${fmtNum(toEth(amount))} ETH`
            : `Close ${pct}%, keep my ETH`}
      </Button>
      <TxStatusLine status={tx.status} error={tx.error} hash={tx.hash} />
    </div>
  )
}

function TopUpForm({ p, onDone }: { p: PositionData; onDone: () => void }) {
  const tx = useTx()
  const [amount, setAmount] = useState('0.05')
  let value = 0n
  try {
    value = parseEther(amount || '0')
  } catch {
    value = 0n
  }

  async function topUp() {
    const ok = await tx.send({ address: ROUTER!, abi: routerAbi, functionName: 'topUp', args: [p.id], value })
    if (ok) onDone()
  }

  return (
    <div className="mt-4 space-y-3 rounded-lg bg-neutral-50 p-3 dark:bg-neutral-950">
      <Field label="Add ETH to the reserve" hint="pays future premium; raises health">
        <div className="relative">
          <input className={inputClass} value={amount} onChange={(e) => setAmount(e.target.value)} />
          <span className="absolute top-2 right-3 text-sm text-neutral-500">ETH</span>
        </div>
      </Field>
      <Button className="w-full" disabled={tx.busy || value === 0n} onClick={topUp}>
        Top up
      </Button>
      <TxStatusLine status={tx.status} error={tx.error} hash={tx.hash} />
    </div>
  )
}
