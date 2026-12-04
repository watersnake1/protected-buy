import { rangePutValueUsd } from './math'

/** What a protected buy holds, for a profit-and-loss sketch at a later ETH price. */
export interface PnlInputs {
  /** USDC paid in */
  usdcIn: number
  /** all ETH bought: sent to the wallet plus kept in the reserve */
  ethBought: number
  /** USDC kept in the reserve */
  reserveUsdc: number
  /** ETH covered by the put */
  notionalEth: number
  /** the put's price range: it starts paying below `rangeHigh` and pays in full below `rangeLow` */
  rangeLow: number
  rangeHigh: number
  /** one-off costs at entry (commission + insurance fee), in USD */
  feesUsd: number
}

/** Average price paid per ETH on the swap. */
export function entryPrice(i: PnlInputs): number {
  return (i.usdcIn - i.reserveUsdc) / i.ethBought
}

/**
 * P&L (USD) of the protected buy with ETH at `price`: the ETH (wallet + reserve), the reserve's USDC and the put's
 * value, less entry fees. Premium that streams from the reserve while ETH trades inside the put's range is not
 * included: it depends on time spent there.
 */
export function protectedPnl(i: PnlInputs, price: number): number {
  const put = rangePutValueUsd(i.notionalEth, i.rangeLow, i.rangeHigh, price)
  return i.ethBought * price + i.reserveUsdc + put - i.feesUsd - i.usdcIn
}

/** P&L (USD) of spending the same USDC on ETH at the same price, with no protection. */
export function unprotectedPnl(i: PnlInputs, price: number): number {
  return (i.usdcIn / entryPrice(i)) * price - i.usdcIn
}

/** The protected buy's P&L however far ETH falls (at a price of zero). */
export function worstCasePnl(i: PnlInputs): number {
  return protectedPnl(i, 0)
}
