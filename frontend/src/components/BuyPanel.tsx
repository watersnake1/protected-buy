import { useState } from 'react'
import { erc20Abi } from 'viem'
import { useBalance, useConnection, useReadContracts } from 'wagmi'
import { MAX_SPREAD_LIMIT, MAX_TICK, routerAbi, TARGET_CHAIN_ID } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { draftArgs, useBuyQuote, type BuyDraft } from '../hooks/useBuyQuote'
import { useMarket } from '../hooks/useMarket'
import { useRouterState } from '../hooks/useRouter'
import { useTx } from '../hooks/useTx'
import { fmtNum, fmtPct, toUnits } from '../lib/math'
import { amountDigits, displaySymbol, fmtAmount, fmtValue } from '../lib/tokens'
import { Button, Card, Field, inputClass, Notice, Row, Segmented, TxStatusLine } from './ui'

const FLOORS = [8500, 8750, 9000, 9250, 9500]
const COVERAGE = [2500, 5000, 7500, 10_000]
const modes = (asset: string) => [
  { value: 1, label: 'Trailing', help: 'After a payout, re-open protection at the same % below the new price.' },
  {
    value: 2,
    label: 'Fixed floor',
    help: `After a payout, re-open at the same strike once ${asset} is back above it.`,
  },
  { value: 0, label: 'None', help: 'After a payout, keep the payout and stay unprotected.' },
]

export function BuyPanel({ draft, onDraft }: { draft: BuyDraft; onDraft: (d: BuyDraft) => void }) {
  const { address, chainId } = useConnection()
  const { params, paused } = useRouterState()
  const m = useMarketConfig()
  const market = useMarket()
  const tx = useTx()
  const asset = displaySymbol(m.asset)
  const quote = displaySymbol(m.quote)
  // the router takes native ETH for a WETH quote: no approval, the wallet's ETH balance
  const payNative = m.quote.isWeth

  const { amount, floorBps, reservePct } = draft
  const setAmount = (amount: string) => onDraft({ ...draft, amount })
  const setFloorBps = (floorBps: number) => onDraft({ ...draft, floorBps })
  const setReservePct = (reservePct: string) => onDraft({ ...draft, reservePct })
  const [minCoverageBps, setMinCoverageBps] = useState(5000)
  const [mode, setMode] = useState(1)
  const [slippagePct, setSlippagePct] = useState('0.5')

  const { quoteIn, reserveBps } = draftArgs(draft, m.quote.decimals)
  const slippageBps = Math.round(Number(slippagePct) * 100) || 0
  const q = useBuyQuote(quoteIn, floorBps, reserveBps, params)

  const native = useBalance({ address, chainId: TARGET_CHAIN_ID, query: { enabled: payNative && !!address } })
  const wallet = useReadContracts({
    contracts: [
      {
        address: m.quote.address,
        abi: erc20Abi,
        functionName: 'balanceOf',
        args: [address!],
        chainId: TARGET_CHAIN_ID,
      },
      {
        address: m.quote.address,
        abi: erc20Abi,
        functionName: 'allowance',
        args: [address!, m.router],
        chainId: TARGET_CHAIN_ID,
      },
    ],
    query: { enabled: !payNative && !!address, refetchInterval: 15_000 },
  })
  const balance = payNative ? native.data?.value : wallet.data?.[0]?.result
  const allowance = payNative ? quoteIn : (wallet.data?.[1]?.result ?? 0n)

  const reserveOk = params ? reserveBps >= params.minReserveBps && reserveBps <= params.maxReserveBps : true
  const problems: string[] = []
  if (paused) problems.push('New protected buys are paused.')
  if (!reserveOk && params)
    problems.push(`Reserve must be between ${params.minReserveBps / 100}% and ${params.maxReserveBps / 100}%.`)
  if (balance !== undefined && quoteIn > balance) problems.push(`Amount exceeds your ${quote} balance.`)
  if (q.outOfTheMoney === false)
    problems.push('The current price is inside this floor’s strike range: pick a lower floor.')
  if (q.expectedCoverageBps !== undefined && q.expectedCoverageBps < minCoverageBps)
    problems.push(
      q.expectedCoverageBps === 0
        ? 'Sellers have not sold enough puts at this strike. Try another floor or a smaller amount.'
        : `Seller liquidity covers about ${q.expectedCoverageBps / 100}% of this buy, below your minimum coverage.`,
    )

  const wrongChain = !!address && chainId !== TARGET_CHAIN_ID
  const needsApproval = quoteIn > 0n && allowance < quoteIn
  const ready = !!address && !wrongChain && quoteIn > 0n && q.assetOut !== undefined && problems.length === 0

  async function approve() {
    await tx.send({ address: m.quote.address, abi: erc20Abi, functionName: 'approve', args: [m.router, quoteIn] })
  }

  async function buy() {
    if (!q.assetOut) return
    const minAssetOut = (q.assetOut * BigInt(10_000 - slippageBps)) / 10_000n
    const ok = await tx.send({
      address: m.router,
      abi: routerAbi,
      functionName: 'protectedBuy',
      args: [
        {
          quoteIn,
          minAssetOut,
          reserveBps,
          floorBps,
          minCoverageBps,
          putLimits: [-MAX_TICK, MAX_TICK, MAX_SPREAD_LIMIT],
          mode,
          deadline: BigInt(Math.floor(Date.now() / 1000) + 20 * 60),
          permit: '0x',
        },
      ],
      value: payNative ? quoteIn : 0n,
    })
    if (ok) setAmount('')
  }

  const assetOut = q.assetOut === undefined ? undefined : toUnits(q.assetOut, m.asset.decimals)
  return (
    <Card title={`Buy protected ${asset}`}>
      <div className="space-y-4">
        <Field
          label="You pay"
          hint={
            balance !== undefined && (
              <button
                type="button"
                className="underline"
                onClick={() => setAmount(String(toUnits(balance, m.quote.decimals)))}
              >
                Balance {fmtAmount(balance, m.quote)}
              </button>
            )
          }
        >
          <div className="relative">
            <input
              className={inputClass}
              inputMode="decimal"
              value={amount}
              onChange={(e) => setAmount(e.target.value)}
              placeholder="0"
            />
            <span className="absolute top-2 right-3 text-sm text-neutral-500">{quote}</span>
          </div>
        </Field>

        <Field label="Protection floor" hint="put strike as % of the price after your swap">
          <Segmented
            value={floorBps}
            onChange={setFloorBps}
            options={FLOORS.map((f) => ({ value: f, label: `${f / 100}%` }))}
          />
        </Field>

        <details className="rounded-lg border border-neutral-200 px-3 py-2 dark:border-neutral-800">
          <summary className="cursor-pointer text-sm font-medium">Advanced</summary>
          <div className="mt-3 space-y-3">
            <Field
              label="Margin reserve"
              hint={params ? `${params.minReserveBps / 100}–${params.maxReserveBps / 100}% of the purchase` : undefined}
            >
              <div className="relative">
                <input className={inputClass} value={reservePct} onChange={(e) => setReservePct(e.target.value)} />
                <span className="absolute top-2 right-3 text-sm text-neutral-500">%</span>
              </div>
            </Field>
            <Field label="Minimum coverage" hint={`smallest share of your ${asset} the put may cover`}>
              <Segmented
                value={minCoverageBps}
                onChange={setMinCoverageBps}
                options={COVERAGE.map((c) => ({ value: c, label: `${c / 100}%` }))}
              />
            </Field>
            <Field label="After a payout" hint={modes(asset).find((o) => o.value === mode)?.help}>
              <Segmented value={mode} onChange={setMode} options={modes(asset)} />
            </Field>
            <Field label="Slippage tolerance">
              <div className="relative">
                <input className={inputClass} value={slippagePct} onChange={(e) => setSlippagePct(e.target.value)} />
                <span className="absolute top-2 right-3 text-sm text-neutral-500">%</span>
              </div>
            </Field>
          </div>
        </details>

        {quoteIn > 0n && (
          <div className="rounded-lg bg-neutral-50 px-3 py-2 dark:bg-neutral-950">
            <Row
              label={`${asset} bought`}
              value={assetOut === undefined ? '…' : `${fmtNum(assetOut, amountDigits(m.asset))} ${asset}`}
            />
            <Row
              label="Sent to your wallet"
              value={q.assetToWallet === undefined ? '…' : fmtAmount(q.assetToWallet, m.asset)}
              hint="if fully covered"
            />
            <Row
              label="Kept as margin reserve"
              value={
                q.reserveAsset === undefined
                  ? '…'
                  : `${fmtAmount(q.reserveAsset, m.asset)} + ${fmtAmount(q.reserveQuote, m.quote)}`
              }
            />
            <Row
              label="Protected below"
              value={q.floorPrice ? fmtValue(q.floorPrice, m.quote) : '…'}
              hint={market.price && q.floorPrice ? `(${fmtPct(q.floorPrice / market.price - 1)})` : undefined}
            />
            <Row
              label="Put pays from / in full below"
              value={
                q.rangeTopPrice && q.rangeBottomPrice
                  ? `${fmtValue(q.rangeTopPrice, m.quote, 0)} / ${fmtValue(q.rangeBottomPrice, m.quote, 0)}`
                  : '…'
              }
            />
            <Row
              label="Seller liquidity at this strike"
              value={
                q.maxBuyAsset === undefined
                  ? '…'
                  : `≈ ${fmtNum(q.maxBuyAsset, amountDigits(m.asset))} ${asset} available`
              }
              hint={q.existingBucket ? '(shared bucket)' : undefined}
            />
            <Row
              label="Expected coverage"
              value={q.expectedCoverageBps === undefined ? '…' : `${q.expectedCoverageBps / 100}%`}
            />
            <Row
              label="Fees"
              value={q.feesQuote === undefined ? '…' : `≈ ${fmtValue(q.feesQuote, m.quote)}`}
              hint="commission + insurance"
            />
          </div>
        )}

        {problems.map((p) => (
          <Notice key={p}>{p}</Notice>
        ))}

        {!address ? (
          <Button className="w-full" disabled>
            Connect a wallet to buy
          </Button>
        ) : wrongChain ? (
          <Button className="w-full" disabled>
            Switch network to continue
          </Button>
        ) : needsApproval ? (
          <Button className="w-full" disabled={!ready || tx.busy} onClick={approve}>
            Approve {fmtAmount(quoteIn, m.quote)}
          </Button>
        ) : (
          <Button className="w-full" disabled={!ready || tx.busy} onClick={buy}>
            Buy protected {asset}
          </Button>
        )}
        <TxStatusLine status={tx.status} error={tx.error} hash={tx.hash} />
        <p className="text-xs text-neutral-500">
          Premium is paid from the reserve while {asset} trades inside the put’s range. Keep the reserve above
          maintenance (top up any time) or the protection can be closed and the rest returned to you.
        </p>
      </div>
    </Card>
  )
}
