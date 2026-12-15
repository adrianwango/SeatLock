import { useEffect, useMemo, useState } from 'react'
import { useAccount } from 'wagmi'
import { isAddress } from 'viem'
import { Coins, FileUp } from 'lucide-react'
import { Card, Notice, Spinner } from './Shell'
import { useTx } from '@/hooks/useTx'
import { CHAIN_ID, countdown, fmtDate, usdc } from '@/lib/app'
import { DISPUTE_WINDOW_S, RECONCILE_GRACE_S, Status, vaultAbi } from '@/lib/abi'
import { buildTree, proofFor, type MerkleTree } from '@/lib/merkle'
import { storage } from '@/lib/checkin'
import type { VaultView } from '@/hooks/useVault'

const listKey = (vault: string) => `seatlock:list:${vault.toLowerCase()}`

export function parseList(text: string): string[] {
  const t = text.trim()
  let items: unknown[] = []
  try {
    const j = JSON.parse(t) as unknown
    items = Array.isArray(j) ? j : Array.isArray((j as { addresses?: unknown[] }).addresses) ? (j as { addresses: unknown[] }).addresses : []
  } catch {
    items = t.split(/[\s,;]+/)
  }
  return items.filter((x): x is string => typeof x === 'string' && isAddress(x))
}

/** The finalized attendee list. Verified against the on-chain Merkle root before use. */
export function useAttendeeList(vault: string, root: string, enabled: boolean) {
  const [tree, setTree] = useState<MerkleTree | null>(null)
  const [error, setError] = useState<string | null>(null)

  const apply = (addresses: string[]): boolean => {
    try {
      const built = buildTree(addresses)
      if (built.root.toLowerCase() !== root.toLowerCase()) {
        setError('Danh sách này không khớp mã Merkle mà ban tổ chức đã chốt trên chuỗi.')
        return false
      }
      setTree(built)
      setError(null)
      localStorage.setItem(listKey(vault), JSON.stringify(built.addresses))
      return true
    } catch {
      setError('Danh sách không hợp lệ.')
      return false
    }
  }

  useEffect(() => {
    if (!enabled) return
    const saved = localStorage.getItem(listKey(vault))
    if (saved) {
      try {
        const built = buildTree(parseList(saved))
        if (built.root.toLowerCase() === root.toLowerCase()) {
          setTree(built)
          return
        }
      } catch {
        /* fall through to URL */
      }
    }
    const url = new URLSearchParams(window.location.search).get('list')
    if (url && /^https:\/\//.test(url)) {
      fetch(url)
        .then((r) => r.text())
        .then((text) => apply(parseList(text)))
        .catch(() => setError('Không tải được danh sách từ liên kết.'))
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [enabled, vault, root])

  return { tree, error, importText: (text: string) => apply(parseList(text)) }
}

export function ClaimPanel({ vault, view, now }: { vault: `0x${string}`; view: VaultView; now: number }) {
  const { address } = useAccount()
  const { send, busy } = useTx()
  const { config, state, seatStatus } = view
  const [paste, setPaste] = useState('')
  const { tree, error, importText } = useAttendeeList(vault, state.merkleRoot, state.finalized)

  const finalizedAt = Number(state.finalizedAt)
  const receiptEnds = finalizedAt + DISPUTE_WINDOW_S
  const settleAt = receiptEnds + RECONCILE_GRACE_S
  const proof = useMemo(() => (tree && address ? proofFor(tree, address) : null), [tree, address])
  const receipt = address ? storage.loadReceipt(vault, address) : null
  const isSplit = config.mode === 0
  const busyNow = !!busy

  if (!state.finalized || !address) return null

  const onFile = async (file: File | undefined) => {
    if (file) importText(await file.text())
  }

  return (
    <Card className="space-y-4">
      <div className="flex items-center gap-2">
        <Coins className="size-4" />
        <h3 className="display text-lg font-bold">Rút cọc</h3>
      </div>
      <Notice tone="info">
        Danh sách có mặt đã được chốt lúc {fmtDate(state.finalizedAt)}: {state.declaredAttended} người. Thời hạn dùng biên lai: {now <= receiptEnds ? `còn ${countdown(receiptEnds - now)}` : 'đã hết'}.
      </Notice>

      {seatStatus === Status.Registered && (
        <div className="space-y-3">
          {proof ? (
            <button className="btn-primary w-full" disabled={busyNow} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'claim', args: [proof] }, 'Đã nhận lại 100% cọc.')}>
              {busyNow ? <Spinner /> : `Nhận lại ${usdc(config.deposit)} USDC`}
            </button>
          ) : (
            <>
              {tree && <Notice tone="warn">Địa chỉ của bạn không có trong danh sách đã chốt.</Notice>}
              {receipt && now <= receiptEnds && (
                <button
                  className="btn-primary w-full"
                  disabled={busyNow}
                  onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'claimWithReceipt', args: [BigInt(receipt.checkedInAt), receipt.sig] }, 'Đã nhận lại cọc bằng biên lai check-in.')}
                >
                  {busyNow ? <Spinner /> : 'Bị bỏ sót? Rút cọc bằng biên lai check-in'}
                </button>
              )}
              {!tree && !receipt && <Notice tone="warn">Cần danh sách đã chốt (do ban tổ chức công bố) hoặc biên lai check-in để rút cọc.</Notice>}
            </>
          )}
          {!tree && (
            <div className="space-y-2 rounded-2xl p-3 glass-inner">
              <p className="flex items-center gap-1.5 text-xs font-semibold">
                <FileUp className="size-3.5" /> Nhập danh sách đã chốt (JSON hoặc mỗi địa chỉ một dòng)
              </p>
              <textarea className="field mono text-xs" rows={3} value={paste} onChange={(e) => setPaste(e.target.value)} />
              <div className="flex gap-2">
                <button className="btn-ghost flex-1" disabled={!paste} onClick={() => importText(paste)}>
                  Kiểm tra và nạp
                </button>
                <label className="btn-ghost flex flex-1 cursor-pointer items-center justify-center">
                  Chọn tệp
                  <input type="file" accept=".json,.txt" className="hidden" onChange={(e) => void onFile(e.target.files?.[0])} />
                </label>
              </div>
              {error && <p className="text-xs" style={{ color: 'var(--danger)' }}>{error}</p>}
            </div>
          )}
        </div>
      )}

      {seatStatus === Status.Claimed && (
        <div className="space-y-3">
          <Notice tone="ok">Bạn đã nhận lại tiền cọc.</Notice>
          {view.claimedViaReceipt && !state.settled && proof && (
            <button
              className="btn-ghost w-full"
              disabled={busyNow}
              onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'reconcileOverlap', args: [address, proof] }, 'Đã đối soát, tránh đếm trùng.')}
            >
              Đối soát: bạn có trong danh sách chốt
            </button>
          )}
          {isSplit && !view.bonusClaimed && (
            <button
              className="btn-primary w-full"
              disabled={busyNow || now <= settleAt}
              onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'claimBonus' }, 'Đã nhận thưởng từ quỹ phạt.')}
            >
              {now <= settleAt ? `Thưởng từ quỹ phạt mở sau ${countdown(settleAt - now)}` : state.settled && state.bonusPerAttendee === 0n ? 'Xác nhận (không có thưởng)' : 'Nhận thưởng từ quỹ phạt'}
            </button>
          )}
          {isSplit && view.bonusClaimed && <p className="text-xs" style={{ color: 'var(--muted)' }}>Bạn đã nhận thưởng.</p>}
        </div>
      )}

      {!state.settled && now > settleAt && (
        <button className="btn-ghost w-full" disabled={busyNow} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'settle' }, 'Đã quyết toán quỹ phạt.')}>
          Quyết toán quỹ phạt
        </button>
      )}
      {view.pendingPayout > 0n && (
        <button className="btn-primary w-full" disabled={busyNow} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'withdrawPayout' }, 'Đã rút khoản được chia.')}>
          Rút {usdc(view.pendingPayout)} USDC được chia cho ví của bạn
        </button>
      )}
      <p className="text-[11px]" style={{ color: 'var(--subtle)' }}>
        Chain {CHAIN_ID}. Các khoản chưa rút vẫn nằm trong vault và có thể rút bất cứ lúc nào.
      </p>
    </Card>
  )
}
