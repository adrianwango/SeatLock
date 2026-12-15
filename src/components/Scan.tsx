import { useMemo, useState } from 'react'
import { usePublicClient } from 'wagmi'
import { privateKeyToAccount } from 'viem/accounts'
import { verifyTypedData } from 'viem'
import { QRCodeSVG } from 'qrcode.react'
import { ArrowLeft, CheckCircle2, ShieldX } from 'lucide-react'
import { Card, Notice, Shell } from './Shell'
import { QrScanner } from './QrScanner'
import { Link } from '@/lib/router'
import { useVault } from '@/hooks/useVault'
import { CHAIN_ID, decodeMeta, fmtDate, short } from '@/lib/app'
import { CHECKIN_EARLY_S, Status, vaultAbi } from '@/lib/abi'
import {
  PRESENCE_TTL_S,
  decodePayload,
  encodePayload,
  presenceDomain,
  presenceTypes,
  receiptTypes,
  sessionTypes,
  storage,
  vaultDomain,
  type ReceiptPayload,
} from '@/lib/checkin'

type Outcome = { ok: true; receipt: ReceiptPayload; repeat: boolean } | { ok: false; reason: string }

/** Reception scanner: verifies a rotating presence QR and issues a signed check-in receipt. */
export function Scan({ vault }: { vault: `0x${string}` }) {
  const publicClient = usePublicClient({ chainId: CHAIN_ID })
  const { data } = useVault(vault)
  const [outcome, setOutcome] = useState<Outcome | null>(null)
  const [busy, setBusy] = useState(false)
  const [paste, setPaste] = useState('')
  const [version, setVersion] = useState(0)

  const signerKey = storage.loadSignerKey(vault)
  const signer = useMemo(() => (signerKey ? privateKeyToAccount(signerKey) : null), [signerKey])
  const count = useMemo(() => {
    void version
    return storage.loadCheckins(vault).length
  }, [vault, version])

  const verify = async (text: string) => {
    if (busy || !signer || !data || !publicClient) return
    setBusy(true)
    try {
      const p = decodePayload(text)
      if (!p || p.t !== 'presence') return setOutcome({ ok: false, reason: 'Không phải mã vé check-in.' })
      if (p.vault.toLowerCase() !== vault.toLowerCase()) return setOutcome({ ok: false, reason: 'Vé thuộc sự kiện khác.' })
      const nowS = Math.floor(Date.now() / 1000)
      if (nowS - p.issuedAt > PRESENCE_TTL_S || p.issuedAt - nowS > 10) return setOutcome({ ok: false, reason: 'Mã đã hết hạn. Yêu cầu khách đưa mã mới (mã đổi mỗi 15 giây).' })
      if (p.sessionExpiry <= nowS) return setOutcome({ ok: false, reason: 'Phiên vé đã hết hạn. Khách cần mở lại vé.' })
      const start = Number(data.config.startTime)
      const end = Number(data.config.endTime)
      if (nowS < start - CHECKIN_EARLY_S || nowS > end) return setOutcome({ ok: false, reason: 'Ngoài khung giờ check-in của sự kiện.' })

      const sessionOk = await verifyTypedData({
        address: p.attendee,
        domain: presenceDomain,
        types: sessionTypes,
        primaryType: 'Session',
        message: { vault: p.vault, sessionKey: p.sessionKey, expiry: BigInt(p.sessionExpiry) },
        signature: p.sessionSig,
      })
      const presenceOk = await verifyTypedData({
        address: p.sessionKey,
        domain: presenceDomain,
        types: presenceTypes,
        primaryType: 'Presence',
        message: { vault: p.vault, attendee: p.attendee, issuedAt: BigInt(p.issuedAt) },
        signature: p.sig,
      })
      if (!sessionOk || !presenceOk) return setOutcome({ ok: false, reason: 'Chữ ký không hợp lệ.' })

      const seat = await publicClient.readContract({ address: vault, abi: vaultAbi, functionName: 'seatOf', args: [p.attendee] })
      if (Number(seat.status) !== Status.Registered) return setOutcome({ ok: false, reason: `Ví ${short(p.attendee)} không có chỗ đã xác nhận trong sự kiện này.` })

      const list = storage.loadCheckins(vault)
      const existing = list.find((c) => c.attendee.toLowerCase() === p.attendee.toLowerCase())
      if (existing) return setOutcome({ ok: true, receipt: existing, repeat: true })

      const checkedInAt = nowS
      const sig = await signer.signTypedData({
        domain: vaultDomain(CHAIN_ID, vault),
        types: receiptTypes,
        primaryType: 'CheckIn',
        message: { attendee: p.attendee, checkedInAt: BigInt(checkedInAt) },
      })
      const receipt: ReceiptPayload = { t: 'receipt', vault, attendee: p.attendee, checkedInAt, sig }
      storage.saveCheckins(vault, [...list, receipt])
      setVersion((v) => v + 1)
      setOutcome({ ok: true, receipt, repeat: false })
    } catch {
      setOutcome({ ok: false, reason: 'Không xác minh được. Thử quét lại.' })
    } finally {
      setBusy(false)
    }
  }

  const meta = data ? decodeMeta(data.config.metadataURI) : null
  const mismatch = !!signer && !!data && signer.address.toLowerCase() !== data.config.checkinSigner.toLowerCase()

  return (
    <Shell>
      <Link to={`/e/${vault}/manage`} className="mb-4 inline-flex items-center gap-1.5 text-xs font-semibold" style={{ color: 'var(--muted)' }}>
        <ArrowLeft className="size-3.5" /> Quản lý
      </Link>
      <h1 className="display mb-1 text-3xl font-bold">Máy quét lễ tân</h1>
      <p className="mb-4 text-sm" style={{ color: 'var(--muted)' }}>
        {meta?.name} · {count} người đã check-in trên máy này
      </p>

      {!signer ? (
        <Notice tone="warn">Máy này chưa có khóa ký check-in. Vào Quản lý và nhập khóa riêng của ví check-in.</Notice>
      ) : (
        <div className="space-y-4">
          {mismatch && <Notice tone="warn">Khóa trên máy này khác ví ký trên hợp đồng. Biên lai sẽ không dùng được khi rút cọc.</Notice>}
          <Card className="space-y-3">
            <QrScanner onResult={(t) => void verify(t)} paused={busy} />
            <div className="flex gap-2">
              <input className="field mono text-xs" placeholder="Hoặc dán nội dung mã" value={paste} onChange={(e) => setPaste(e.target.value)} />
              <button className="btn-ghost" disabled={!paste || busy} onClick={() => void verify(paste)}>
                Xác minh
              </button>
            </div>
          </Card>

          {outcome && !outcome.ok && (
            <Notice tone="bad">
              <span className="flex items-center gap-2 font-semibold">
                <ShieldX className="size-4" /> {outcome.reason}
              </span>
            </Notice>
          )}
          {outcome?.ok && (
            <Card className="space-y-3 text-center">
              <div className="flex items-center justify-center gap-2 font-semibold" style={{ color: 'var(--success)' }}>
                <CheckCircle2 className="size-5" /> {outcome.repeat ? 'Đã check-in trước đó' : 'Check-in thành công'}
              </div>
              <p className="mono text-xs">{short(outcome.receipt.attendee)}</p>
              <p className="text-xs" style={{ color: 'var(--muted)' }}>
                {fmtDate(outcome.receipt.checkedInAt)}
              </p>
              <div className="mx-auto w-fit rounded-2xl bg-white p-3">
                <QRCodeSVG value={encodePayload(outcome.receipt)} size={176} level="L" />
              </div>
              <p className="text-xs" style={{ color: 'var(--muted)' }}>
                Khách quét mã này để giữ biên lai. Đây là bằng chứng rút cọc nếu bị bỏ sót khỏi danh sách.
              </p>
            </Card>
          )}
        </div>
      )}
    </Shell>
  )
}
