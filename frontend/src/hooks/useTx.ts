import { useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { BaseError, ContractFunctionRevertedError, type Abi, type Address, type Hex } from 'viem'
import { useConnection, usePublicClient, useWriteContract } from 'wagmi'
import { TARGET_CHAIN_ID } from '../config/contracts'

export type TxStatus = 'idle' | 'simulating' | 'signing' | 'confirming' | 'success' | 'error'

export type TxRequest = {
  address: Address
  abi: Abi
  functionName: string
  args?: readonly unknown[]
  value?: bigint
}

const FRIENDLY: Record<string, string> = {
  InsufficientCoverage:
    'Not enough seller liquidity at this strike for your minimum coverage. Try a different floor or a lower minimum coverage.',
  StrikeInRange: 'The current price is inside this strike’s range. Pick a lower floor.',
  GridFull: 'All strike buckets are in use. Try a floor near an existing bucket.',
  BucketBusy:
    'All slots in this strike bucket are taken until a keeper consolidates it. Try again later or another floor.',
  HealthLow: 'The router’s account is too close to Panoptic’s margin requirement to take new buys right now.',
  EntriesPaused: 'New protected buys are paused. Existing positions can still be unwound.',
  SlippageExceeded: 'Price moved beyond your slippage tolerance.',
  ReserveOutOfBounds: 'Reserve is outside the allowed range.',
  FloorOutOfBounds: 'Floor is outside the allowed range.',
  NotPositionOwner: 'You do not hold this position’s receipt.',
  NothingToDo: 'Nothing to do.',
  StaleDeadline: 'The transaction deadline passed. Try again.',
  NotEnoughTokens:
    'Panoptic would settle this close physically (it is in safe mode after a sharp move) and the router lacks the asset for it. Tick “Also sell” to deliver it, or try again later.',
  StaleOracle: 'Panoptic’s oracle is catching up with a recent price move. Try again in a few minutes.',
  PriceImpactTooLarge: 'Price impact too large for Panoptic right now. Try a smaller amount.',
  EffectiveLiquidityAboveThreshold: 'Not enough seller liquidity for this size.',
  AccountInsolvent: 'The router account would fall below Panoptic’s margin requirement.',
}

export function describeError(e: unknown): string {
  if (e instanceof BaseError) {
    const revert = e.walk((err) => err instanceof ContractFunctionRevertedError)
    if (revert instanceof ContractFunctionRevertedError) {
      const name = revert.data?.errorName
      if (name) return FRIENDLY[name] ?? name
      return revert.reason ?? revert.shortMessage
    }
    return e.shortMessage
  }
  return e instanceof Error ? e.message : String(e)
}

/** Simulate, send and confirm a contract call; refreshes all reads on success. */
export function useTx() {
  const publicClient = usePublicClient({ chainId: TARGET_CHAIN_ID })
  const { address } = useConnection()
  const { mutateAsync } = useWriteContract()
  const queryClient = useQueryClient()
  const [status, setStatus] = useState<TxStatus>('idle')
  const [hash, setHash] = useState<Hex>()
  const [error, setError] = useState<string>()

  async function send(req: TxRequest): Promise<boolean> {
    if (!publicClient || !address) return false
    setError(undefined)
    setHash(undefined)
    try {
      setStatus('simulating')
      const { request } = await publicClient.simulateContract({ ...req, account: address } as never)
      // Panoptic's gas use depends on time (oracle epochs, interest accrual), so the estimate made now can fall short
      // when the transaction is mined a little later: add a 25% buffer.
      const estimate = await publicClient.estimateContractGas({ ...req, account: address } as never)
      setStatus('signing')
      const txHash = await mutateAsync({
        ...(request as object),
        gas: (estimate * 125n) / 100n,
        chainId: TARGET_CHAIN_ID,
      } as never)
      setHash(txHash)
      setStatus('confirming')
      const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash })
      if (receipt.status !== 'success') throw new Error('Transaction reverted')
      setStatus('success')
      await queryClient.invalidateQueries()
      return true
    } catch (e) {
      setStatus('error')
      setError(describeError(e))
      return false
    }
  }

  const busy = status === 'simulating' || status === 'signing' || status === 'confirming'
  return { send, status, hash, error, busy, reset: () => setStatus('idle') }
}
