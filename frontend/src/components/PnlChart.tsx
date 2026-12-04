import { useLayoutEffect, useRef, useState, type PointerEvent } from 'react'
import { parseUnits } from 'viem'
import { useMarketConfig } from '../config/market'
import { draftArgs, useBuyQuote, type BuyDraft } from '../hooks/useBuyQuote'
import { useRouterState } from '../hooks/useRouter'
import { fmtPct, toUnits } from '../lib/math'
import { displaySymbol, fmtCompactValue, fmtValue, isUsd, type Token } from '../lib/tokens'
import { entryPrice, protectedPnl, unprotectedPnl, worstCasePnl, type PnlInputs } from '../lib/pnl'
import { Card, Notice, Stat } from './ui'

const HEIGHT = 260
const M = { top: 22, right: 12, bottom: 30, left: 56 }
const SAMPLES = 241

/** A value in the quote token: whole dollars, or 4 places for other quote tokens. */
function whole(v: number, quote: Token): string {
  return fmtValue(v, quote, isUsd(quote) ? 0 : 4)
}

/** "+$1,234" / "−0.0123 ETH". */
function signed(v: number, quote: Token): string {
  const digits = isUsd(quote) ? 0 : 4
  const s = fmtValue(Math.abs(v), quote, digits)
  return Math.abs(v) < 0.5 * 10 ** -digits ? s : `${v < 0 ? '−' : '+'}${s}`
}

/** Axis ticks at a 1/2/5 × 10ⁿ step, about `count` of them across [lo, hi]. */
function niceTicks(lo: number, hi: number, count: number): number[] {
  const raw = (hi - lo) / count
  const mag = 10 ** Math.floor(Math.log10(raw))
  const step = [1, 2, 5, 10].map((k) => k * mag).find((s) => s >= raw) ?? 10 * mag
  const out: number[] = []
  for (let v = Math.ceil(lo / step) * step; v <= hi + 1e-9; v += step) out.push(v)
  return out
}

function useWidth() {
  const ref = useRef<HTMLDivElement>(null)
  const [width, setWidth] = useState(0)
  useLayoutEffect(() => {
    const el = ref.current
    if (!el) return
    setWidth(el.clientWidth)
    const ro = new ResizeObserver(([entry]) => setWidth(entry.contentRect.width))
    ro.observe(el)
    return () => ro.disconnect()
  }, [])
  return [ref, width] as const
}

/** P&L of the buy in the form, protected and not, across asset prices. */
export function PnlChart({ draft }: { draft: BuyDraft }) {
  const { params } = useRouterState()
  const m = useMarketConfig()
  const quote = m.quote
  const asset = displaySymbol(m.asset)
  const args = draftArgs(draft, quote.decimals)
  // with the form empty: 1,000 of a dollar quote, 1 of anything else
  const example = args.quoteIn === 0n
  const quoteIn = example ? parseUnits(isUsd(quote) ? '1000' : '1', quote.decimals) : args.quoteIn
  const q = useBuyQuote(quoteIn, draft.floorBps, args.reserveBps, params)
  const [boxRef, width] = useWidth()

  const inputs: PnlInputs | undefined =
    q.assetOut !== undefined &&
    q.rangeTopPrice !== undefined &&
    q.rangeBottomPrice !== undefined &&
    q.feesQuote !== undefined &&
    q.expectedCoverageBps !== undefined
      ? {
          quoteIn: toUnits(quoteIn, quote.decimals),
          assetBought: toUnits(q.assetOut, m.asset.decimals),
          reserveQuote: toUnits(q.reserveQuote, quote.decimals),
          notional: (toUnits(q.assetOut, m.asset.decimals) * q.expectedCoverageBps) / 10_000,
          rangeLow: q.rangeBottomPrice,
          rangeHigh: q.rangeTopPrice,
          feesQuote: q.feesQuote,
        }
      : undefined

  const coverage = q.expectedCoverageBps ?? 0
  return (
    <Card
      title="How the protection pays"
      actions={
        <span className="text-xs text-neutral-500">
          {example ? 'example: ' : ''}
          {whole(toUnits(quoteIn, quote.decimals), quote)} at a {draft.floorBps / 100}% floor
        </span>
      }
    >
      <div
        className={
          '[--pnl-plain:#f47230] [--pnl-protected:#257de0] dark:[--pnl-plain:#e76624] dark:[--pnl-protected:#338ced]'
        }
      >
        {inputs && inputs.notional === 0 ? (
          <div className="mb-3">
            <Notice>
              No one is selling puts at this floor right now, so this buy can’t be protected: the chart shows the
              unprotected buy only. Try another floor or a smaller amount.
            </Notice>
          </div>
        ) : (
          <div className="mb-3 flex flex-wrap gap-x-5 gap-y-1 text-xs text-neutral-600 dark:text-neutral-400">
            <LegendKey color="var(--pnl-protected)" label="Protected buy" />
            <LegendKey color="var(--pnl-plain)" label="Same buy, no protection" />
            <span className="flex items-center gap-1.5">
              <span className="h-3 w-3 rounded-sm bg-neutral-200 dark:bg-neutral-700" />
              Put’s range
            </span>
          </div>
        )}

        <div ref={boxRef} className="relative">
          {inputs && width > 0 ? (
            <Plot inputs={inputs} width={width} quote={quote} asset={asset} />
          ) : (
            <div style={{ height: HEIGHT }} className="flex items-center justify-center text-sm text-neutral-500">
              {q.error ? 'Could not load a quote.' : 'Loading quote…'}
            </div>
          )}
        </div>

        {inputs && <Summary inputs={inputs} coverage={coverage} quote={quote} asset={asset} />}
      </div>
    </Card>
  )
}

function LegendKey({ color, label }: { color: string; label: string }) {
  return (
    <span className="flex items-center gap-1.5">
      <span className="h-0.5 w-4 rounded-full" style={{ background: color }} />
      {label}
    </span>
  )
}

type Labels = { quote: Token; asset: string }

function Plot({ inputs, width, quote, asset }: { inputs: PnlInputs; width: number } & Labels) {
  const [hover, setHover] = useState<number | null>(null)
  const p0 = entryPrice(inputs)
  const strike = Math.sqrt(inputs.rangeLow * inputs.rangeHigh)
  // without seller liquidity there is no put: draw the unprotected buy alone
  const covered = inputs.notional > 0

  const xMin = Math.min(inputs.rangeLow * 0.85, p0 * 0.6)
  const xMax = p0 * 1.3
  const xs = Array.from({ length: SAMPLES }, (_, k) => xMin + ((xMax - xMin) * k) / (SAMPLES - 1))
  const plain = xs.map((p) => unprotectedPnl(inputs, p))
  const prot = covered ? xs.map((p) => protectedPnl(inputs, p)) : plain
  const lo = Math.min(...prot, ...plain, 0)
  const hi = Math.max(...prot, ...plain, 0)
  const yMin = lo - (hi - lo) * 0.08
  const yMax = hi + (hi - lo) * 0.08

  const plotW = width - M.left - M.right
  const plotH = HEIGHT - M.top - M.bottom
  const x = (p: number) => M.left + ((p - xMin) / (xMax - xMin)) * plotW
  const y = (v: number) => M.top + (1 - (v - yMin) / (yMax - yMin)) * plotH
  const path = (vs: number[]) => vs.map((v, k) => `${k ? 'L' : 'M'}${x(xs[k]).toFixed(1)},${y(v).toFixed(1)}`).join('')

  const yTicks = niceTicks(yMin, yMax, 4)
  // keep tick labels clear of the axis title at the right edge
  const xTicks = niceTicks(xMin, xMax, Math.max(2, Math.floor(plotW / 90))).filter((p) => x(p) < width - M.right - 70)

  function onMove(e: PointerEvent<SVGRectElement>) {
    const box = e.currentTarget.getBoundingClientRect()
    const frac = (e.clientX - box.left) / box.width
    setHover(Math.max(0, Math.min(SAMPLES - 1, Math.round(frac * (SAMPLES - 1)))))
  }

  // direct labels at the left edge, where the two lines are furthest apart
  const labelX = M.left + 8
  // the unprotected line rises under its label: clear it at the label's right end (~90px)
  const plainLabelAt = Math.min(SAMPLES - 1, Math.round(((labelX + 90 - M.left) / plotW) * (SAMPLES - 1)))
  const hx = hover === null ? 0 : x(xs[hover])
  return (
    <>
      <svg
        width={width}
        height={HEIGHT}
        role="img"
        aria-label={`Profit and loss by ${asset} price, with and without protection`}
      >
        {/* put's range */}
        {covered && (
          <rect
            x={x(inputs.rangeLow)}
            y={M.top}
            width={x(inputs.rangeHigh) - x(inputs.rangeLow)}
            height={plotH}
            className="fill-neutral-100 dark:fill-neutral-800"
          />
        )}
        {/* grid */}
        {yTicks.map((v) => (
          <g key={v}>
            <line
              x1={M.left}
              x2={width - M.right}
              y1={y(v)}
              y2={y(v)}
              strokeWidth={1}
              className={
                v === 0 ? 'stroke-neutral-400 dark:stroke-neutral-500' : 'stroke-neutral-200 dark:stroke-neutral-800'
              }
            />
            <text
              x={M.left - 8}
              y={y(v)}
              dy="0.32em"
              textAnchor="end"
              className="fill-neutral-500 text-[11px] tabular-nums"
            >
              {v === 0 ? whole(0, quote) : signed(v, quote)}
            </text>
          </g>
        ))}
        {xTicks.map((p) => (
          <text
            key={p}
            x={x(p)}
            y={HEIGHT - M.bottom + 18}
            textAnchor="middle"
            className="fill-neutral-500 text-[11px] tabular-nums"
          >
            {fmtCompactValue(p, quote)}
          </text>
        ))}
        <text x={width - M.right} y={HEIGHT - 2} textAnchor="end" className="fill-neutral-500 text-[11px]">
          {asset} price
        </text>

        {/* entry price */}
        <line
          x1={x(p0)}
          x2={x(p0)}
          y1={M.top}
          y2={M.top + plotH}
          className="stroke-neutral-400 dark:stroke-neutral-500"
        />
        <text
          x={x(p0) + 4}
          y={M.top - 8}
          textAnchor="start"
          className="fill-neutral-600 text-[11px] dark:fill-neutral-400"
        >
          You buy at {fmtCompactValue(p0, quote)}
        </text>
        {covered && (
          <text
            x={x(inputs.rangeHigh)}
            y={M.top - 8}
            textAnchor="end"
            className="fill-neutral-600 text-[11px] dark:fill-neutral-400"
          >
            Floor {fmtCompactValue(strike, quote)}
          </text>
        )}

        <path
          d={path(plain)}
          fill="none"
          stroke="var(--pnl-plain)"
          strokeWidth={2}
          strokeLinejoin="round"
          strokeLinecap="round"
        />
        {covered && (
          <>
            <path
              d={path(prot)}
              fill="none"
              stroke="var(--pnl-protected)"
              strokeWidth={2}
              strokeLinejoin="round"
              strokeLinecap="round"
            />
            <text x={labelX} y={y(prot[0]) - 8} className="fill-neutral-700 text-xs font-medium dark:fill-neutral-300">
              Protected
            </text>
          </>
        )}
        <text
          x={labelX}
          y={y(plain[plainLabelAt]) - 6}
          className="fill-neutral-700 text-xs font-medium dark:fill-neutral-300"
        >
          No protection
        </text>

        {hover !== null && (
          <g pointerEvents="none">
            <line x1={hx} x2={hx} y1={M.top} y2={M.top + plotH} className="stroke-neutral-500" strokeWidth={1} />
            <circle
              cx={hx}
              cy={y(plain[hover])}
              r={4}
              fill="var(--pnl-plain)"
              strokeWidth={2}
              className="stroke-white dark:stroke-neutral-900"
            />
            {covered && (
              <circle
                cx={hx}
                cy={y(prot[hover])}
                r={4}
                fill="var(--pnl-protected)"
                strokeWidth={2}
                className="stroke-white dark:stroke-neutral-900"
              />
            )}
          </g>
        )}
        <rect
          x={M.left}
          y={M.top}
          width={plotW}
          height={plotH}
          fill="transparent"
          onPointerMove={onMove}
          onPointerDown={onMove}
          onPointerLeave={() => setHover(null)}
        />
      </svg>

      {hover !== null && (
        <Tooltip
          left={hx}
          flip={hx > width / 2}
          price={xs[hover]}
          prot={covered ? prot[hover] : undefined}
          plain={plain[hover]}
          quoteIn={inputs.quoteIn}
          quote={quote}
          asset={asset}
        />
      )}
    </>
  )
}

function Tooltip({
  left,
  flip,
  price,
  prot,
  plain,
  quoteIn,
  quote,
  asset,
}: {
  left: number
  flip: boolean
  price: number
  prot?: number
  plain: number
  quoteIn: number
} & Labels) {
  return (
    <div
      className="pointer-events-none absolute top-6 w-60 rounded-lg border border-neutral-200 bg-white p-2.5 text-xs shadow-md dark:border-neutral-700 dark:bg-neutral-900"
      style={flip ? { right: `calc(100% - ${left}px + 12px)` } : { left: left + 12 }}
    >
      <div className="mb-1.5 font-medium">
        {asset} at {whole(price, quote)}
      </div>
      {prot !== undefined && (
        <TipRow color="var(--pnl-protected)" label="Protected" value={prot} quoteIn={quoteIn} quote={quote} />
      )}
      <TipRow color="var(--pnl-plain)" label="No protection" value={plain} quoteIn={quoteIn} quote={quote} />
      {prot !== undefined && (
        <div className="mt-1.5 border-t border-neutral-200 pt-1.5 text-neutral-600 dark:border-neutral-700 dark:text-neutral-400">
          {prot >= plain
            ? `Protection saves ${whole(prot - plain, quote)}`
            : `Protection costs ${whole(plain - prot, quote)}`}
        </div>
      )}
    </div>
  )
}

function TipRow({
  color,
  label,
  value,
  quoteIn,
  quote,
}: {
  color: string
  label: string
  value: number
  quoteIn: number
  quote: Token
}) {
  return (
    <div className="flex items-center justify-between gap-2 py-0.5">
      <span className="flex items-center gap-1.5 text-neutral-600 dark:text-neutral-400">
        <span className="h-2 w-2 rounded-full" style={{ background: color }} />
        {label}
      </span>
      <span className="font-medium tabular-nums">
        {signed(value, quote)} <span className="text-neutral-500">({fmtPct(value / quoteIn)})</span>
      </span>
    </div>
  )
}

function Summary({ inputs, coverage, quote, asset }: { inputs: PnlInputs; coverage: number } & Labels) {
  const p0 = entryPrice(inputs)
  const strike = Math.sqrt(inputs.rangeLow * inputs.rangeHigh)
  const worst = worstCasePnl(inputs)
  const covered = coverage > 0
  const rows = covered
    ? [p0 * 1.25, p0 * 1.1, p0, inputs.rangeHigh, strike, inputs.rangeLow, p0 * 0.7, p0 * 0.5]
    : [p0 * 1.25, p0 * 1.1, p0, p0 * 0.9, p0 * 0.7, p0 * 0.5]
  return (
    <>
      {covered && (
        <div className="mt-4 grid grid-cols-3 gap-4">
          <Stat
            label="Most you can lose"
            value={signed(worst, quote)}
            sub={`${fmtPct(worst / inputs.quoteIn)}${coverage === 10_000 ? `, ${asset} below ${whole(inputs.rangeLow, quote)}` : ''}`}
          />
          <Stat label="Without protection" value={signed(-inputs.quoteIn, quote)} sub={`if ${asset} goes to zero`} />
          <Stat label="Upfront cost" value={fmtValue(inputs.feesQuote, quote)} sub="commission + insurance" />
        </div>
      )}

      {covered && coverage < 10_000 && (
        <p className="mt-3 text-xs text-amber-700 dark:text-amber-400">
          Seller liquidity covers about {coverage / 100}% of this buy, so the rest of the {asset} stays exposed.
        </p>
      )}
      {covered && (
        <p className="mt-3 text-xs text-neutral-500">
          Value at a later {asset} price, counting the {asset} in your wallet and the reserve. Not included: the premium
          the reserve pays while {asset} trades inside the put’s range, which grows with time spent there.
        </p>
      )}

      <details className="mt-2 text-xs">
        <summary className="cursor-pointer text-neutral-500">Show as a table</summary>
        <table className="mt-2 w-full tabular-nums">
          <thead className="text-neutral-500">
            <tr>
              <th className="py-1 text-left font-normal">{asset} price</th>
              {covered && <th className="py-1 text-right font-normal">Protected</th>}
              <th className="py-1 text-right font-normal">No protection</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((p) => (
              <tr key={p} className="border-t border-neutral-100 dark:border-neutral-800">
                <td className="py-1">{whole(p, quote)}</td>
                {covered && <td className="py-1 text-right">{signed(protectedPnl(inputs, p), quote)}</td>}
                <td className="py-1 text-right">{signed(unprotectedPnl(inputs, p), quote)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </details>
    </>
  )
}
