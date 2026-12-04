import { useState } from 'react'
import { erc20Abi, parseUnits } from 'viem'
import { useConnection, useReadContracts } from 'wagmi'
import { MAX_SPREAD_LIMIT, MAX_TICK, ROUTER, routerAbi, TARGET_CHAIN_ID } from '../config/contracts'
import { useMarketConfig } from '../config/market'
import { useBuyQuote } from '../hooks/useBuyQuote'
import { useMarket } from '../hooks/useMarket'
import { useRouterState } from '../hooks/useRouter'
import { useTx } from '../hooks/useTx'
import { fmtNum, fmtPct, fmtUsd, toEth, toUsdc } from '../lib/math'
import { Button, Card, Field, inputClass, Notice, Row, Segmented, TxStatusLine } from './ui'

const FLOORS = [8500, 8750, 9000, 9250, 9500]
const COVERAGE = [2500, 5000, 7500, 10_000]
const MODES = [
  { value: 1, label: 'Trailing', help: 'After a payout, re-open protection at the same % below the new price.' },
  { value: 2, label: 'Fixed floor', help: 'After a payout, re-open at the same strike once ETH is back above it.' },
  { value: 0, label: 'None', help: 'After a payout, keep the payout and stay unprotected.' },
]

export function BuyPanel() {
  const { address, chainId } = useConnection()
  const { params, paused } = useRouterState()
  const m = useMarketConfig()
  const market = useMarket()
  const tx = useTx()

  const [amount, setAmount] = useState('1000')
  const [floorBps, setFloorBps] = useState(9000)
  const [reservePct, setReservePct] = useState('5')
  const [minCoverageBps, setMinCoverageBps] = useState(5000)
  const [mode, setMode] = useState(1)
  const [slippagePct, setSlippagePct] = useState('0.5')

  const usdcIn = safeParse(amount, 6)
  const reserveBps = Math.round(Number(reservePct) * 100) || 0
  const slippageBps = Math.round(Number(slippagePct) * 100) || 0
  const q = useBuyQuote(usdcIn, floorBps, reserveBps, params)

  const wallet = useReadContracts({
    contracts: [
      { address: m.usdc, abi: erc20Abi, functionName: 'balanceOf', args: [address!], chainId: TARGET_CHAIN_ID },
      {
        address: m.usdc,
        abi: erc20Abi,
        functionName: 'allowance',
        args: [address!, ROUTER!],
        chainId: TARGET_CHAIN_ID,
      },
    ],
    query: { enabled: !!address && !!ROUTER, refetchInterval: 15_000 },
  })
  const balance = wallet.data?.[0]?.result
  const allowance = wallet.data?.[1]?.result ?? 0n

  const reserveOk = params ? reserveBps >= params.minReserveBps && reserveBps <= params.maxReserveBps : true
  const problems: string[] = []
  if (!ROUTER) problems.push('Router address not configured (VITE_ROUTER_ADDRESS).')
  if (paused) problems.push('New protected buys are paused.')
  if (!reserveOk && params)
    problems.push(`Reserve must be between ${params.minReserveBps / 100}% and ${params.maxReserveBps / 100}%.`)
  if (balance !== undefined && usdcIn > balance) problems.push('Amount exceeds your USDC balance.')
  if (q.outOfTheMoney === false)
    problems.push('The current price is inside this floor’s strike range: pick a lower floor.')
  if (q.expectedCoverageBps !== undefined && q.expectedCoverageBps < minCoverageBps)
    problems.push(
      q.expectedCoverageBps === 0
        ? 'Sellers have not sold enough puts at this strike. Try another floor or a smaller amount.'
        : `Seller liquidity covers about ${q.expectedCoverageBps / 100}% of this buy, below your minimum coverage.`,
    )

  const wrongChain = !!address && chainId !== TARGET_CHAIN_ID
  const needsApproval = usdcIn > 0n && allowance < usdcIn
  const ready = !!address && !wrongChain && usdcIn > 0n && q.ethOut !== undefined && problems.length === 0

  async function approve() {
    await tx.send({ address: m.usdc, abi: erc20Abi, functionName: 'approve', args: [ROUTER!, usdcIn] })
  }

  async function buy() {
    if (!q.ethOut) return
    const minEthOut = (q.ethOut * BigInt(10_000 - slippageBps)) / 10_000n
    const ok = await tx.send({
      address: ROUTER!,
      abi: routerAbi,
      functionName: 'protectedBuy',
      args: [
        {
          usdcIn,
          minEthOut,
          reserveBps,
          floorBps,
          minCoverageBps,
          putLimits: [-MAX_TICK, MAX_TICK, MAX_SPREAD_LIMIT],
          mode,
          deadline: BigInt(Math.floor(Date.now() / 1000) + 20 * 60),
          permit: '0x',
        },
      ],
    })
    if (ok) setAmount('')
  }

  const ethOut = q.ethOut === undefined ? undefined : toEth(q.ethOut)
  return (
    <Card title="Buy protected ETH">
      <div className="space-y-4">
        <Field
          label="You pay"
          hint={
            balance !== undefined && (
              <button type="button" className="underline" onClick={() => setAmount(String(toUsdc(balance)))}>
                Balance {fmtNum(toUsdc(balance), 2)} USDC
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
            <span className="absolute top-2 right-3 text-sm text-neutral-500">USDC</span>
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
            <Field label="Minimum coverage" hint="smallest share of your ETH the put may cover">
              <Segmented
                value={minCoverageBps}
                onChange={setMinCoverageBps}
                options={COVERAGE.map((c) => ({ value: c, label: `${c / 100}%` }))}
              />
            </Field>
            <Field label="After a payout" hint={MODES.find((m) => m.value === mode)?.help}>
              <Segmented value={mode} onChange={setMode} options={MODES} />
            </Field>
            <Field label="Slippage tolerance">
              <div className="relative">
                <input className={inputClass} value={slippagePct} onChange={(e) => setSlippagePct(e.target.value)} />
                <span className="absolute top-2 right-3 text-sm text-neutral-500">%</span>
              </div>
            </Field>
          </div>
        </details>

        {usdcIn > 0n && (
          <div className="rounded-lg bg-neutral-50 px-3 py-2 dark:bg-neutral-950">
            <Row label="ETH bought" value={ethOut === undefined ? '…' : `${fmtNum(ethOut)} ETH`} />
            <Row
              label="Sent to your wallet"
              value={q.ethToWallet === undefined ? '…' : `${fmtNum(toEth(q.ethToWallet))} ETH`}
              hint="if fully covered"
            />
            <Row
              label="Kept as margin reserve"
              value={
                q.reserveEth === undefined
                  ? '…'
                  : `${fmtNum(toEth(q.reserveEth))} ETH + ${fmtNum(toUsdc(q.reserveUsdc), 2)} USDC`
              }
            />
            <Row
              label="Protected below"
              value={q.floorPrice ? fmtUsd(q.floorPrice) : '…'}
              hint={market.price && q.floorPrice ? `(${fmtPct(q.floorPrice / market.price - 1)})` : undefined}
            />
            <Row
              label="Put pays from / in full below"
              value={
                q.rangeTopPrice && q.rangeBottomPrice
                  ? `${fmtUsd(q.rangeTopPrice, 0)} / ${fmtUsd(q.rangeBottomPrice, 0)}`
                  : '…'
              }
            />
            <Row
              label="Seller liquidity at this strike"
              value={q.maxBuyEth === undefined ? '…' : `≈ ${fmtNum(q.maxBuyEth, 2)} ETH available`}
              hint={q.existingBucket ? '(shared bucket)' : undefined}
            />
            <Row
              label="Expected coverage"
              value={q.expectedCoverageBps === undefined ? '…' : `${q.expectedCoverageBps / 100}%`}
            />
            <Row
              label="Fees"
              value={
                ethOut !== undefined && q.floorPrice && q.insuranceFeeEth !== undefined
                  ? `≈ ${fmtUsd(ethOut * q.floorPrice * 0.0003 + toEth(q.insuranceFeeEth) * (market.price ?? 0))}`
                  : '…'
              }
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
            Approve {fmtNum(toUsdc(usdcIn), 2)} USDC
          </Button>
        ) : (
          <Button className="w-full" disabled={!ready || tx.busy} onClick={buy}>
            Buy protected ETH
          </Button>
        )}
        <TxStatusLine status={tx.status} error={tx.error} hash={tx.hash} />
        <p className="text-xs text-neutral-500">
          Premium is paid from the reserve while ETH trades inside the put’s range. Keep the reserve above maintenance
          (top up any time) or the protection can be closed and the rest returned to you.
        </p>
      </div>
    </Card>
  )
}

function safeParse(v: string, decimals: number): bigint {
  try {
    return v.trim() ? parseUnits(v.trim(), decimals) : 0n
  } catch {
    return 0n
  }
}
