import { useMemo, useState } from 'react'
import { useAccount } from 'wagmi'
import { privateKeyToAccount } from 'viem/accounts'
import { isHex } from 'viem'
import { ArrowLeft, Copy, Download, ScanLine, ShieldAlert } from 'lucide-react'
import { toast } from 'sonner'
import { Card, Notice, Row, Shell, Spinner } from './Shell'
import { useTx } from '@/hooks/useTx'
import { useNow, useVault } from '@/hooks/useVault'
import { Link } from '@/lib/router'
import { CHECKIN_EARLY_S, FINALIZE_GRACE_S, Phase, vaultAbi } from '@/lib/abi'
import { countdown, decodeMeta, fmtDate, short } from '@/lib/app'
import { buildTree } from '@/lib/merkle'
import { decodePayload, storage, type ReceiptPayload } from '@/lib/checkin'

function download(name: string, text: string) {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }))
  const a = document.createElement('a')
  a.href = url
  a.download = name
  a.click()
  URL.revokeObjectURL(url)
}

export function Manage({ vault }: { vault: `0x${string}` }) {
  const { address } = useAccount()
  const { data, isLoading } = useVault(vault)
  const { send, busy } = useTx()
  const now = useNow()
  const [version, setVersion] = useState(0)
  const [importText, setImportText] = useState('')
  const [keyText, setKeyText] = useState('')

  const checkins = useMemo(() => {
    void version
    return storage.loadCheckins(vault)
  }, [vault, version])
  const localKey = useMemo(() => {
    void version
    return storage.loadSignerKey(vault)
  }, [vault, version])

  if (isLoading || !data) {
    return (
      <Shell>
        <div className="h-48 animate-pulse rounded-3xl glass-card" />
      </Shell>
    )
  }
  const { config, state, phase } = data
  const meta = decodeMeta(config.metadataURI)
  const isOrganizer = !!address && address.toLowerCase() === config.organizer.toLowerCase()
  const start = Number(config.startTime)
  const end = Number(config.endTime)
  const localSigner = localKey ? privateKeyToAccount(localKey).address : null
  const signerMatches = !!localSigner && localSigner.toLowerCase() === config.checkinSigner.toLowerCase()
  const canChangeSigner = now + CHECKIN_EARLY_S < start && !state.cancelledByOrganizer
  const canFinalize = !state.finalized && !state.cancelledByOrganizer && now > end && now <= end + FINALIZE_GRACE_S
  const unique = Array.from(new Set(checkins.map((c) => c.attendee.toLowerCase())))
  const busyNow = !!busy

  const importCheckins = () => {
    try {
      const raw = JSON.parse(importText) as unknown[]
      const merged = new Map<string, ReceiptPayload>(checkins.map((c) => [c.attendee.toLowerCase(), c]))
      for (const item of raw) {
        const p = decodePayload(JSON.stringify(item))
        if (p && p.t === 'receipt' && p.vault.toLowerCase() === vault.toLowerCase()) merged.set(p.attendee.toLowerCase(), p)
      }
      storage.saveCheckins(vault, [...merged.values()])
      setImportText('')
      setVersion((v) => v + 1)
      toast.success('Đã gộp danh sách check-in.')
    } catch {
      toast.error('Nội dung nhập không hợp lệ.')
    }
  }

  const importKey = () => {
    const k = keyText.trim().startsWith('0x') ? keyText.trim() : `0x${keyText.trim()}`
    if (!isHex(k) || k.length !== 66) {
      toast.error('Khóa riêng không hợp lệ.')
      return
    }
    storage.saveSignerKey(vault, k)
    setKeyText('')
    setVersion((v) => v + 1)
  }

  const finalize = async () => {
    if (unique.length === 0) return
    const tree = buildTree(unique)
    const ok = await send(
      { address: vault, abi: vaultAbi, functionName: 'finalize', args: [tree.root, tree.addresses.length] },
      'Đã chốt danh sách có mặt lên chuỗi.',
    )
    if (ok) localStorage.setItem(`seatlock:list:${vault.toLowerCase()}`, JSON.stringify(tree.addresses))
  }

  const publishedList = localStorage.getItem(`seatlock:list:${vault.toLowerCase()}`)

  return (
    <Shell>
      <Link to={`/e/${vault}`} className="mb-4 inline-flex items-center gap-1.5 text-xs font-semibold" style={{ color: 'var(--muted)' }}>
        <ArrowLeft className="size-3.5" /> Trang sự kiện
      </Link>
      <h1 className="display mb-1 text-3xl font-bold">Quản lý: {meta.name}</h1>
      {!isOrganizer && <Notice tone="warn">Ví đang kết nối không phải ban tổ chức. Bạn chỉ xem được thông tin.</Notice>}

      <div className="mt-4 space-y-4">
        <Card>
          <Row label="Đã đăng ký">
            {state.registeredCount}/{config.capacity}
          </Row>
          <Row label="Danh sách chờ">{String(state.waitlistLength)}</Row>
          <Row label="Đã check-in (máy này)">{unique.length}</Row>
          <Row label="Giờ kết thúc">{fmtDate(end)}</Row>
        </Card>

        <Card className="space-y-3">
          <h2 className="display text-lg font-bold">Check-in tại cửa</h2>
          <Row label="Ví ký check-in">
            <span className="mono text-xs">{short(config.checkinSigner)}</span>
          </Row>
          {localSigner ? (
            <Notice tone={signerMatches ? 'ok' : 'warn'}>
              {signerMatches ? 'Máy này giữ khóa của ví ký check-in.' : `Khóa trên máy này (${short(localSigner)}) khác ví ký đang đặt trên hợp đồng.`}
            </Notice>
          ) : (
            <Notice tone="info">Máy này chưa có khóa ký. Nhập khóa của ví check-in để mở trang quét.</Notice>
          )}
          <Link to={`/e/${vault}/scan`} className="btn-primary flex items-center justify-center gap-2">
            <ScanLine className="size-4" /> Mở máy quét lễ tân
          </Link>
          {localKey && (
            <button
              className="btn-ghost flex w-full items-center justify-center gap-2"
              onClick={() => {
                void navigator.clipboard.writeText(localKey)
                toast.success('Đã chép khóa riêng. Chỉ dán vào máy lễ tân của bạn.')
              }}
            >
              <Copy className="size-4" /> Chép khóa riêng để chuyển sang máy lễ tân
            </button>
          )}
          <div className="flex gap-2">
            <input className="field mono text-xs" placeholder="Nhập khóa riêng của ví check-in (0x…)" type="password" value={keyText} onChange={(e) => setKeyText(e.target.value)} />
            <button className="btn-ghost" disabled={!keyText} onClick={importKey}>
              Lưu
            </button>
          </div>
          {localSigner && !signerMatches && (
            <button
              className="btn-ghost w-full"
              disabled={!isOrganizer || !canChangeSigner || busyNow}
              onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'setCheckinSigner', args: [localSigner] }, 'Đã đổi ví ký check-in.')}
            >
              {canChangeSigner ? 'Đặt ví của máy này làm ví ký check-in' : 'Đã khóa ví ký (trước giờ bắt đầu 30 phút)'}
            </button>
          )}
        </Card>

        <Card className="space-y-3">
          <h2 className="display text-lg font-bold">Danh sách có mặt</h2>
          <p className="text-xs" style={{ color: 'var(--muted)' }}>
            Danh sách lưu trong trình duyệt của máy quét. Nếu quét bằng nhiều máy, xuất rồi gộp tại đây.
          </p>
          <div className="max-h-40 space-y-1 overflow-auto">
            {unique.length === 0 && <p className="text-sm" style={{ color: 'var(--subtle)' }}>Chưa có ai check-in.</p>}
            {checkins.map((c) => (
              <div key={c.attendee} className="flex justify-between text-xs">
                <span className="mono">{short(c.attendee)}</span>
                <span className="tabular-nums" style={{ color: 'var(--muted)' }}>{fmtDate(c.checkedInAt)}</span>
              </div>
            ))}
          </div>
          <div className="flex gap-2">
            <button className="btn-ghost flex flex-1 items-center justify-center gap-2" disabled={checkins.length === 0} onClick={() => download(`seatlock-checkins-${vault.slice(2, 8)}.json`, JSON.stringify(checkins))}>
              <Download className="size-4" /> Xuất
            </button>
          </div>
          <textarea className="field mono text-xs" rows={2} placeholder="Dán JSON check-in từ máy khác để gộp" value={importText} onChange={(e) => setImportText(e.target.value)} />
          <button className="btn-ghost w-full" disabled={!importText} onClick={importCheckins}>
            Gộp danh sách
          </button>
        </Card>

        <Card className="space-y-3">
          <h2 className="display text-lg font-bold">Chốt danh sách và hoàn cọc</h2>
          {state.finalized ? (
            <>
              <Notice tone="ok">Đã chốt {state.declaredAttended} người có mặt. Hãy công bố danh sách để mọi người tự rút bằng bằng chứng Merkle.</Notice>
              {publishedList ? (
                <div className="flex gap-2">
                  <button className="btn-primary flex flex-1 items-center justify-center gap-2" onClick={() => download(`seatlock-attendees-${vault.slice(2, 8)}.json`, publishedList)}>
                    <Download className="size-4" /> Tải danh sách đã chốt
                  </button>
                  <button
                    className="btn-ghost"
                    onClick={() => {
                      void navigator.clipboard.writeText(publishedList)
                      toast.success('Đã chép danh sách.')
                    }}
                  >
                    <Copy className="size-4" />
                  </button>
                </div>
              ) : (
                <Notice tone="warn">Máy này không giữ danh sách đã chốt. Dùng máy đã chốt để tải về.</Notice>
              )}
              <p className="text-xs" style={{ color: 'var(--muted)' }}>
                Đưa tệp lên kênh của sự kiện (Discord, Telegram, Gist). Người tham dự dán vào trang sự kiện, hoặc mở liên kết kèm tham số ?list=https://… tới tệp JSON.
              </p>
            </>
          ) : state.cancelledByOrganizer ? (
            <Notice tone="warn">Sự kiện đã hủy. Mọi người tự rút lại cọc.</Notice>
          ) : phase === Phase.EmergencyOpen ? (
            <Notice tone="bad">
              <span className="flex items-center gap-2 font-semibold">
                <ShieldAlert className="size-4" /> Quá hạn chốt: mọi người đã có thể tự rút 100% cọc.
              </span>
            </Notice>
          ) : (
            <>
              <p className="text-sm" style={{ color: 'var(--muted)' }}>
                {now <= end ? `Mở sau khi sự kiện kết thúc (${countdown(end - now)}).` : `Còn ${countdown(end + FINALIZE_GRACE_S - now)} để chốt trước khi mở rút khẩn cấp.`} Người đến chỉ cần có trong danh sách để nhận lại 100% cọc.
              </p>
              <button className="btn-primary flex w-full items-center justify-center gap-2" disabled={!isOrganizer || !canFinalize || unique.length === 0 || unique.length > state.registeredCount || busyNow} onClick={() => void finalize()}>
                {busyNow ? <Spinner /> : `Chốt ${unique.length} người có mặt lên chuỗi`}
              </button>
              {unique.length > state.registeredCount && <p className="text-xs" style={{ color: 'var(--danger)' }}>Danh sách có nhiều hơn số người đã đăng ký.</p>}
            </>
          )}
        </Card>

        {!state.finalized && !state.cancelledByOrganizer && now < start && (
          <Card className="space-y-2">
            <h2 className="display text-lg font-bold">Hủy sự kiện</h2>
            <p className="text-xs" style={{ color: 'var(--muted)' }}>
              Mọi người đã cọc (kể cả danh sách chờ) rút lại 100%. Không thể hoàn tác.
            </p>
            <button className="btn-ghost w-full" disabled={!isOrganizer || busyNow} onClick={() => void send({ address: vault, abi: vaultAbi, functionName: 'cancelEvent' }, 'Đã hủy sự kiện. Mọi người có thể rút lại cọc.')}>
              Hủy sự kiện
            </button>
          </Card>
        )}
      </div>
    </Shell>
  )
}
