import { useCallback, useState } from 'react'
import { useAccount, usePublicClient, useSwitchChain, useWriteContract } from 'wagmi'
import { useQueryClient } from '@tanstack/react-query'
import { toast } from 'sonner'
import { CHAIN_ID } from '@/lib/app'

export function parseOnchainError(error: unknown): string | null {
  const e = error as { code?: number; shortMessage?: string; message?: string; cause?: { shortMessage?: string } }
  const message = (e?.shortMessage ?? e?.cause?.shortMessage ?? e?.message ?? '').toLowerCase()
  if (e?.code === 4001 || message.includes('user rejected') || message.includes('user denied')) return null
  if (message.includes('insufficient funds') || message.includes('exceeds balance')) return 'Số dư USDC không đủ.'
  if (message.includes('seatsfull')) return 'Sự kiện đã hết chỗ.'
  if (message.includes('disputewindowopen')) return 'Chưa hết thời gian khiếu nại và đối soát.'
  if (message.includes('invalidproof')) return 'Bạn không có trong danh sách đã chốt.'
  if (message.includes('receiptwindowclosed')) return 'Đã hết thời hạn dùng biên lai.'
  if (message.includes('invalidreceipt')) return 'Biên lai không hợp lệ cho sự kiện này.'
  if (message.includes('reverted')) return `Giao dịch bị từ chối: ${e?.shortMessage ?? 'điều kiện hợp đồng chưa thỏa'}`
  if (message.includes('network') || message.includes('timeout')) return 'Lỗi mạng. Hãy thử lại.'
  return 'Có lỗi xảy ra. Hãy thử lại.'
}

export interface TxCall {
  address: `0x${string}`
  abi: readonly unknown[]
  functionName: string
  args?: readonly unknown[]
}

/** Sends one transaction on Arc Testnet: switches chain, waits for the receipt, refreshes reads. */
export function useTx() {
  const { chainId, isConnected } = useAccount()
  const { switchChainAsync } = useSwitchChain()
  const { writeContractAsync } = useWriteContract()
  const publicClient = usePublicClient({ chainId: CHAIN_ID })
  const queryClient = useQueryClient()
  const [busy, setBusy] = useState<'wallet' | 'confirming' | null>(null)
  const [lastHash, setLastHash] = useState<`0x${string}` | null>(null)

  const send = useCallback(
    async (call: TxCall, successMessage: string): Promise<boolean> => {
      if (!isConnected) {
        toast.error('Hãy kết nối ví trước.')
        return false
      }
      try {
        if (chainId !== CHAIN_ID) await switchChainAsync({ chainId: CHAIN_ID })
        setBusy('wallet')
        const hash = await writeContractAsync({ ...call, chainId: CHAIN_ID })
        setLastHash(hash)
        setBusy('confirming')
        const receipt = await publicClient?.waitForTransactionReceipt({ hash })
        if (receipt && receipt.status !== 'success') {
          toast.error('Giao dịch thất bại trên chuỗi.')
          return false
        }
        toast.success(successMessage)
        await queryClient.invalidateQueries()
        return true
      } catch (error) {
        const msg = parseOnchainError(error)
        if (msg) toast.error(msg)
        return false
      } finally {
        setBusy(null)
      }
    },
    [chainId, isConnected, publicClient, queryClient, switchChainAsync, writeContractAsync],
  )

  return { send, busy, lastHash }
}
