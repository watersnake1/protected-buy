import { rangePutValue } from './math'

/** What a protected buy holds, for a profit-and-loss sketch at a later asset price. Values are in quote units. */
export interface PnlInputs {
  /** quote paid in */
  quoteIn: number
  /** all asset bought: sent to the wallet plus kept in the reserve */
  assetBought: number
  /** quote kept in the reserve */
  reserveQuote: number
  /** asset covered by the put */
  notional: number
  /** the put's price range: it starts paying below `rangeHigh` and pays in full below `rangeLow` */
  rangeLow: number
  rangeHigh: number
  /** one-off costs at entry (commission + insurance fee), in quote */
  feesQuote: number
}

/** Average price paid per unit of asset on the swap. */
export function entryPrice(i: PnlInputs): number {
  return (i.quoteIn - i.reserveQuote) / i.assetBought
}

/**
 * P&L (quote units) of the protected buy with the asset at `price`: the asset (wallet + reserve), the reserve's quote
 * and the put's value, less entry fees. Premium that streams from the reserve while the price trades inside the put's
 * range is not included: it depends on time spent there.
 */
export function protectedPnl(i: PnlInputs, price: number): number {
  const put = rangePutValue(i.notional, i.rangeLow, i.rangeHigh, price)
  return i.assetBought * price + i.reserveQuote + put - i.feesQuote - i.quoteIn
}

/** P&L (quote units) of spending the same quote on the asset at the same price, with no protection. */
export function unprotectedPnl(i: PnlInputs, price: number): number {
  return (i.quoteIn / entryPrice(i)) * price - i.quoteIn
}

/** The protected buy's P&L however far the asset falls (at a price of zero). */
export function worstCasePnl(i: PnlInputs): number {
  return protectedPnl(i, 0)
}
