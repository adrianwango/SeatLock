import { useEffect, useState } from 'react'
import { useAccount, useReadContracts } from 'wagmi'
import { zeroAddress } from 'viem'
import { CHAIN_ID } from '@/lib/app'
import { vaultAbi, type VaultConfig, type VaultState } from '@/lib/abi'

export function useNow(intervalMs = 1000): number {
  const [now, setNow] = useState(() => Math.floor(Date.now() / 1000))
  useEffect(() => {
    const id = setInterval(() => setNow(Math.floor(Date.now() / 1000)), intervalMs)
    return () => clearInterval(id)
  }, [intervalMs])
  return now
}

export interface VaultView {
  config: VaultConfig
  state: VaultState
  phase: number
  seatStatus: number
  bonusClaimed: boolean
  pendingPayout: bigint
  claimedViaReceipt: boolean
}

export function useVault(vault: `0x${string}` | undefined) {
  const { address } = useAccount()
  const me = address ?? zeroAddress
  const base = { address: vault, abi: vaultAbi, chainId: CHAIN_ID } as const
  const result = useReadContracts({
    allowFailure: false,
    contracts: [
      { ...base, functionName: 'getConfig' },
      { ...base, functionName: 'getState' },
      { ...base, functionName: 'phase' },
      { ...base, functionName: 'seatOf', args: [me] },
      { ...base, functionName: 'pendingPayout', args: [me] },
      { ...base, functionName: 'claimedViaReceipt', args: [me] },
    ],
    query: { enabled: !!vault, refetchInterval: 8000 },
  })

  let data: VaultView | undefined
  if (result.data) {
    const [config, st, phase, seat, pending, viaReceipt] = result.data
    data = {
      config: config,
      state: {
        registeredCount: st[0],
        waitlistLength: st[1],
        finalized: st[2],
        cancelledByOrganizer: st[3],
        settled: st[4],
        merkleRoot: st[5],
        declaredAttended: st[6],
        finalizedAt: st[7],
        bonusPerAttendee: st[8],
        merkleClaims: st[9],
        receiptClaims: st[10],
      },
      phase: Number(phase),
      seatStatus: Number(seat.status),
      bonusClaimed: seat.bonusClaimed,
      pendingPayout: pending,
      claimedViaReceipt: viaReceipt,
    }
  }
  return { data, isLoading: result.isLoading, error: result.error, refetch: result.refetch }
}
