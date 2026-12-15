import { useState } from 'react'
import { erc20Abi, parseSignature } from 'viem'
import { useAccount, useReadContract, useSignTypedData, useSwitchChain } from 'wagmi'
import { toast } from 'sonner'
import { ConnectKitButton } from 'connectkit'
import { Card, Notice, Spinner } from './Shell'
import { useTx, parseOnchainError } from '@/hooks/useTx'
import { CHAIN_ID, USDC_ADDRESS, countdown, usdc } from '@/lib/app'
import { Phase, Status, vaultAbi } from '@/lib/abi'
import type { VaultView } from '@/hooks/useVault'

const permitTypes = {
  Permit: [
    { name: 'owner', type: 'address' },
    { name: 'spender', type: 'address' },
    { name: 'value', type: 'uint256' },
    { name: 'nonce', type: 'uint256' },
    { name: 'deadline', type: 'uint256' },
  ],
} as const

function BusyLabel({ busy, idle }: { busy: 'wallet' | 'confirming' | null; idle: string }) {
  if (busy === 'wallet')
    return (
      <span className="flex items-center justify-center gap-2">
        <Spinner /> Xác nhận trong ví…
      </span>
    )
  if (busy === 'confirming')
    return (
      <span className="flex items-center justify-center gap-2">
        <Spinner /> Đang xác nhận…
      </span>
    )
  return <>{idle}</>
}

export function AttendeeActions({ vault, view, now }: { vault: `0x${string}`; view: VaultView; now: number }) {
  const { address, chainId } = useAccount()
  const { switchChainAsync } = useSwitchChain()
  const { signTypedDataAsync } = useSignTypedData()
  const { send, busy } = useTx()
  const [signing, setSigning] = useState(false)
  const { config, state, phase, seatStatus } = view
  const deposit = config.deposit

  const balance = useReadContract({
    address: USDC_ADDRESS,
    abi: erc20Abi,
    functionName: 'balanceOf',
    args: address ? [address] : undefined,
    chainId: CHAIN_ID,
    query: { enabled: !!address, refetchInterval: 10000 },
  })
  const allowance = useReadContract({
    address: USDC_ADDRESS,
    abi: erc20Abi,
    functionName: 'allowance',
    args: address ? [address, vault] : undefined,
    chainId: CHAIN_ID,
    query: { enabled: !!address },
  })
  const nonce = useReadContract({
    address: USDC_ADDRESS,
    abi: [{ type: 'function', name: 'nonces', stateMutability: 'view', inputs: [{ name: 'owner', type: 'address' }], outputs: [{ type: 'uint256' }] }] as const,
    functionName: 'nonces',
    args: address ? [address] : undefined,
    chainId: CHAIN_ID,
    query: { enabled: !!address },
  })

  const cancelLeft = Number(config.cancelDeadline) - now
  const full = state.registeredCount >= config.capacity
  const registrationOpen = !state.cancelledByOrganizer && now < Number(config.startTime) && phase !== Phase.Cancelled
  const lowBalance = balance.data !== undefined && balance.data < deposit
  const isBusy = !!busy || signing

  const approveIfNeeded = async (): Promise<boolean> => {
    if ((allowance.data ?? 0n) >= deposit) return true
    return send({ address: USDC_ADDRESS, abi: erc20Abi, functionName: 'approve', args: [vault, deposit] }, 'Đã cấp quyền cho vault.')
  }

  const register = async () => {
    if (!address) return
    try {
      if (chainId !== CHAIN_ID) await switchChainAsync({ chainId: CHAIN_ID })
      setSigning(true)
      const deadline = BigInt(now + 1800)
      const signature = await signTypedDataAsync({
        domain: { name: 'USDC', version: '2', chainId: CHAIN_ID, verifyingContract: USDC_ADDRESS },
        types: permitTypes,
        primaryType: 'Permit',
        message: { owner: address, spender: vault, value: deposit, nonce: nonce.data ?? 0n, deadline },
      })
      setSigning(false)
      const { r, s, v, yParity } = parseSignature(signature)
      await send(
        { address: vault, abi: vaultAbi, functionName: 'registerWithPermit', args: [deadline, Number(v ?? BigInt(27 + (yParity ?? 0))), r, s] },
        'Đã cọc và giữ chỗ.',
      )
    } catch (error) {
      setSigning(false)
      const msg = parseOnchainError(error)
      if (msg) {
        // Wallet cannot sign the permit: fall back to approve then register.
        toast.message('Ví không ký được permit, chuyển sang cấp quyền thủ công.')
        if (await approveIfNeeded()) await send({ address: vault, abi: vaultAbi, functionName: 'register' }, 'Đã cọc và giữ chỗ.')
      }
    }
  }

  const join = async () => {
    if (await approveIfNeeded()) await send({ address: vault, abi: vaultAbi, functionName: 'joinWaitlist' }, 'Đã vào danh sách chờ. Cọc sẽ được hoàn nếu bạn rời đi.')
  }

  if (!address) {
    return (
      <Card>
        <p className="mb-3 text-sm" style={{ color: 'var(--muted)' }}>
          Kết nối ví để cọc {usdc(deposit)} USDC và giữ chỗ.
        </p>
        <ConnectKitButton.Custom>
          {({ show }) => (
            <button className="btn-primary w-full" onClick={show}>
              Kết nối ví
            </button>
          )}
        </ConnectKitButton.Custom>
      </Card>
    )
  }

  // Unlocked refunds after an organizer cancel or a missed finalization.
  if (phase === Phase.Cancelled || phase === Phase.EmergencyOpen) {
    if (seatStatus === Status.Registered) {
      return (
        <Card className="space-y-3">
          <Notice tone="warn">
            {phase === Phase.Cancelled ? 'Ban tổ chức đã hủy sự kiện.' : 'Ban tổ chức không chốt danh sách trong 48 giờ.'} Bạn có thể rút lại 100% cọc.
          </Notice>
          <button className="btn-primary w-full" disabled={isBusy} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'emergencyWithdraw' }, 'Đã rút lại toàn bộ cọc.')}>
            <BusyLabel busy={busy} idle={`Rút lại ${usdc(deposit)} USDC`} />
          </button>
        </Card>
      )
    }
  }

  if (seatStatus === Status.Waitlisted) {
    return (
      <Card className="space-y-3">
        <Notice tone="info">Bạn đang trong danh sách chờ. Khi có người hủy, bạn tự động được nhận chỗ.</Notice>
        <button className="btn-ghost w-full" disabled={isBusy} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'leaveWaitlist' }, 'Đã rời danh sách chờ và nhận lại cọc.')}>
          <BusyLabel busy={busy} idle="Rời danh sách chờ, nhận lại cọc" />
        </button>
      </Card>
    )
  }

  if (seatStatus === Status.Registered && phase <= Phase.CancelClosed) {
    return (
      <Card className="space-y-3">
        <Notice tone="ok">Bạn đã có chỗ. {usdc(deposit)} USDC đang được khóa trong vault.</Notice>
        {cancelLeft > 0 ? (
          <>
            <button className="btn-ghost w-full" disabled={isBusy} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'cancel' }, 'Đã hủy và nhận lại 100% cọc.')}>
              <BusyLabel busy={busy} idle="Hủy chỗ, nhận lại 100% cọc" />
            </button>
            <p className="text-center text-xs" style={{ color: 'var(--muted)' }}>
              Hủy miễn phí còn {countdown(cancelLeft)}
            </p>
          </>
        ) : (
          <p className="text-center text-xs" style={{ color: 'var(--warn)' }}>
            Đã quá hạn hủy miễn phí. Hãy đến và check-in để nhận lại cọc.
          </p>
        )}
      </Card>
    )
  }

  if (seatStatus === Status.None || seatStatus === Status.Cancelled) {
    if (!registrationOpen) return null
    return (
      <Card className="space-y-3">
        <div className="flex items-baseline justify-between">
          <span className="label">Số dư USDC</span>
          <span className="text-sm font-semibold tabular-nums">{balance.data === undefined ? '…' : usdc(balance.data)}</span>
        </div>
        {lowBalance && (
          <Notice tone="warn">
            Bạn cần ít nhất {usdc(deposit)} USDC. Dùng nút “Get test USDC” ở thanh bên của Arc Studio hoặc{' '}
            <a className="font-semibold underline" href="https://faucet.circle.com" target="_blank" rel="noopener noreferrer">
              faucet.circle.com
            </a>
            .
          </Notice>
        )}
        {!full ? (
          <button className="btn-primary w-full" disabled={isBusy || lowBalance} onClick={() => void register()}>
            <BusyLabel busy={busy ?? (signing ? 'wallet' : null)} idle={`Cọc ${usdc(deposit)} USDC và giữ chỗ`} />
          </button>
        ) : cancelLeft > 0 ? (
          <>
            <Notice tone="info">Sự kiện đã đầy. Vào danh sách chờ: bạn cọc trước và tự động nhận chỗ khi có người hủy.</Notice>
            <button className="btn-primary w-full" disabled={isBusy || lowBalance} onClick={() => void join()}>
              <BusyLabel busy={busy} idle={`Vào danh sách chờ (${usdc(deposit)} USDC)`} />
            </button>
          </>
        ) : (
          <Notice tone="warn">Sự kiện đã đầy và hết hạn hủy, không thể vào danh sách chờ.</Notice>
        )}
        <p className="text-xs" style={{ color: 'var(--muted)' }}>
          Hủy trước hạn: hoàn 100%. Có mặt và check-in: hoàn 100%.
        </p>
      </Card>
    )
  }

  return null
}
