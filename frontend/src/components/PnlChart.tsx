import { useLayoutEffect, useRef, useState, type PointerEvent } from 'react'
import { draftArgs, useBuyQuote, type BuyDraft } from '../hooks/useBuyQuote'
import { useRouterState } from '../hooks/useRouter'
import { fmtPct, fmtUsd, toEth, toUsdc } from '../lib/math'
import { entryPrice, protectedPnl, unprotectedPnl, worstCasePnl, type PnlInputs } from '../lib/pnl'
import { Card, Notice, Stat } from './ui'

/** Shown while the buy form is empty. */
const EXAMPLE_USDC = 1_000_000_000n
const HEIGHT = 260
const M = { top: 22, right: 12, bottom: 30, left: 56 }
const SAMPLES = 241

const compactUsd = new Intl.NumberFormat(undefined, {
  style: 'currency',
  currency: 'USD',
  notation: 'compact',
  maximumFractionDigits: 1,
})

function signedUsd(v: number, digits = 0): string {
  const s = fmtUsd(Math.abs(v), digits)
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

/** P&L of the buy in the form, protected and not, across ETH prices. */
export function PnlChart({ draft }: { draft: BuyDraft }) {
  const { params } = useRouterState()
  const args = draftArgs(draft)
  const example = args.usdcIn === 0n
  const usdcIn = example ? EXAMPLE_USDC : args.usdcIn
  const q = useBuyQuote(usdcIn, draft.floorBps, args.reserveBps, params)
  const [boxRef, width] = useWidth()

  const inputs: PnlInputs | undefined =
    q.ethOut !== undefined &&
    q.rangeTopPrice !== undefined &&
    q.rangeBottomPrice !== undefined &&
    q.feesUsd !== undefined &&
    q.expectedCoverageBps !== undefined
      ? {
          usdcIn: toUsdc(usdcIn),
          ethBought: toEth(q.ethOut),
          reserveUsdc: toUsdc(q.reserveUsdc),
          notionalEth: (toEth(q.ethOut) * q.expectedCoverageBps) / 10_000,
          rangeLow: q.rangeBottomPrice,
          rangeHigh: q.rangeTopPrice,
          feesUsd: q.feesUsd,
        }
      : undefined

  const coverage = q.expectedCoverageBps ?? 0
  return (
    <Card
      title="How the protection pays"
      actions={
        <span className="text-xs text-neutral-500">
          {example ? 'example: ' : ''}
          {fmtUsd(toUsdc(usdcIn), 0)} at a {draft.floorBps / 100}% floor
        </span>
      }
    >
      <div
        className={
          '[--pnl-plain:#f47230] [--pnl-protected:#257de0] dark:[--pnl-plain:#e76624] dark:[--pnl-protected:#338ced]'
        }
      >
        {inputs && inputs.notionalEth === 0 ? (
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
            <Plot inputs={inputs} width={width} />
          ) : (
            <div style={{ height: HEIGHT }} className="flex items-center justify-center text-sm text-neutral-500">
              {q.error ? 'Could not load a quote.' : 'Loading quote…'}
            </div>
          )}
        </div>

        {inputs && <Summary inputs={inputs} coverage={coverage} />}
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

function Plot({ inputs, width }: { inputs: PnlInputs; width: number }) {
  const [hover, setHover] = useState<number | null>(null)
  const p0 = entryPrice(inputs)
  const strike = Math.sqrt(inputs.rangeLow * inputs.rangeHigh)
  // without seller liquidity there is no put: draw the unprotected buy alone
  const covered = inputs.notionalEth > 0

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
  const xTicks = niceTicks(xMin, xMax, Math.max(2, Math.floor(plotW / 90)))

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
        aria-label="Profit and loss by ETH price, with and without protection"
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
              {v === 0 ? '$0' : signedUsd(v)}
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
            {compactUsd.format(p)}
          </text>
        ))}
        <text x={width - M.right} y={HEIGHT - 2} textAnchor="end" className="fill-neutral-500 text-[11px]">
          ETH price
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
          You buy at {compactUsd.format(p0)}
        </text>
        {covered && (
          <text
            x={x(inputs.rangeHigh)}
            y={M.top - 8}
            textAnchor="end"
            className="fill-neutral-600 text-[11px] dark:fill-neutral-400"
          >
            Floor {compactUsd.format(strike)}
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
          usdcIn={inputs.usdcIn}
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
  usdcIn,
}: {
  left: number
  flip: boolean
  price: number
  prot?: number
  plain: number
  usdcIn: number
}) {
  return (
    <div
      className="pointer-events-none absolute top-6 w-60 rounded-lg border border-neutral-200 bg-white p-2.5 text-xs shadow-md dark:border-neutral-700 dark:bg-neutral-900"
      style={flip ? { right: `calc(100% - ${left}px + 12px)` } : { left: left + 12 }}
    >
      <div className="mb-1.5 font-medium">ETH at {fmtUsd(price, 0)}</div>
      {prot !== undefined && <TipRow color="var(--pnl-protected)" label="Protected" value={prot} usdcIn={usdcIn} />}
      <TipRow color="var(--pnl-plain)" label="No protection" value={plain} usdcIn={usdcIn} />
      {prot !== undefined && (
        <div className="mt-1.5 border-t border-neutral-200 pt-1.5 text-neutral-600 dark:border-neutral-700 dark:text-neutral-400">
          {prot >= plain
            ? `Protection saves ${fmtUsd(prot - plain, 0)}`
            : `Protection costs ${fmtUsd(plain - prot, 0)}`}
        </div>
      )}
    </div>
  )
}

function TipRow({ color, label, value, usdcIn }: { color: string; label: string; value: number; usdcIn: number }) {
  return (
    <div className="flex items-center justify-between gap-2 py-0.5">
      <span className="flex items-center gap-1.5 text-neutral-600 dark:text-neutral-400">
        <span className="h-2 w-2 rounded-full" style={{ background: color }} />
        {label}
      </span>
      <span className="font-medium tabular-nums">
        {signedUsd(value)} <span className="text-neutral-500">({fmtPct(value / usdcIn)})</span>
      </span>
    </div>
  )
}

function Summary({ inputs, coverage }: { inputs: PnlInputs; coverage: number }) {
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
            value={signedUsd(worst)}
            sub={`${fmtPct(worst / inputs.usdcIn)}${coverage === 10_000 ? `, ETH below ${fmtUsd(inputs.rangeLow, 0)}` : ''}`}
          />
          <Stat label="Without protection" value={signedUsd(-inputs.usdcIn)} sub="if ETH goes to zero" />
          <Stat label="Upfront cost" value={fmtUsd(inputs.feesUsd)} sub="commission + insurance" />
        </div>
      )}

      {covered && coverage < 10_000 && (
        <p className="mt-3 text-xs text-amber-700 dark:text-amber-400">
          Seller liquidity covers about {coverage / 100}% of this buy, so the rest of the ETH stays exposed.
        </p>
      )}
      {covered && (
        <p className="mt-3 text-xs text-neutral-500">
          Value at a later ETH price, counting the ETH in your wallet and the reserve. Not included: the premium the
          reserve pays while ETH trades inside the put’s range, which grows with time spent there.
        </p>
      )}

      <details className="mt-2 text-xs">
        <summary className="cursor-pointer text-neutral-500">Show as a table</summary>
        <table className="mt-2 w-full tabular-nums">
          <thead className="text-neutral-500">
            <tr>
              <th className="py-1 text-left font-normal">ETH price</th>
              {covered && <th className="py-1 text-right font-normal">Protected</th>}
              <th className="py-1 text-right font-normal">No protection</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((p) => (
              <tr key={p} className="border-t border-neutral-100 dark:border-neutral-800">
                <td className="py-1">{fmtUsd(p, 0)}</td>
                {covered && <td className="py-1 text-right">{signedUsd(protectedPnl(inputs, p))}</td>}
                <td className="py-1 text-right">{signedUsd(unprotectedPnl(inputs, p))}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </details>
    </>
  )
}
