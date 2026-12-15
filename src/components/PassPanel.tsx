import { useCallback, useEffect, useState } from 'react'
import { useAccount, useSignTypedData } from 'wagmi'
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts'
import { QRCodeSVG } from 'qrcode.react'
import { BadgeCheck, QrCode, ScanLine } from 'lucide-react'
import { Card, Notice, Spinner } from './Shell'
import { QrScanner } from './QrScanner'
import { fmtDate } from '@/lib/app'
import {
  PRESENCE_REFRESH_S,
  decodePayload,
  encodePayload,
  presenceDomain,
  presenceTypes,
  sessionTypes,
  storage,
  type ReceiptPayload,
} from '@/lib/checkin'
import type { VaultView } from '@/hooks/useVault'

interface Session {
  key: `0x${string}`
  expiry: number
  sig: `0x${string}`
}

const sessionStore = (vault: string, attendee: string) => `seatlock:session:${vault.toLowerCase()}:${attendee.toLowerCase()}`

function loadSession(vault: string, attendee: string, now: number): Session | null {
  try {
    const s = JSON.parse(sessionStorage.getItem(sessionStore(vault, attendee)) ?? 'null') as Session | null
    return s && s.expiry > now + 60 ? s : null
  } catch {
    return null
  }
}

/** Rotating presence QR (signed by a short-lived session key) plus the attendee's saved receipt. */
export function PassPanel({ vault, view, now }: { vault: `0x${string}`; view: VaultView; now: number }) {
  const { address } = useAccount()
  const { signTypedDataAsync } = useSignTypedData()
  const [session, setSession] = useState<Session | null>(() => (address ? loadSession(vault, address, Math.floor(Date.now() / 1000)) : null))
  const [qr, setQr] = useState('')
  const [signing, setSigning] = useState(false)
  const [receipt, setReceipt] = useState<ReceiptPayload | null>(() => (address ? storage.loadReceipt(vault, address) : null))
  const [scanning, setScanning] = useState(false)
  const [paste, setPaste] = useState('')
  const [error, setError] = useState<string | null>(null)

  const start = Number(view.config.startTime)
  const end = Number(view.config.endTime)
  const windowOpen = now >= start - 30 * 60 && now <= end

  const activate = async () => {
    if (!address) return
    setSigning(true)
    setError(null)
    try {
      const key = generatePrivateKey()
      const expiry = Math.min(Math.floor(Date.now() / 1000) + 3 * 3600, end + 3600)
      const sig = await signTypedDataAsync({
        domain: presenceDomain,
        types: sessionTypes,
        primaryType: 'Session',
        message: { vault, sessionKey: privateKeyToAccount(key).address, expiry: BigInt(expiry) },
      })
      const s: Session = { key, expiry, sig }
      sessionStorage.setItem(sessionStore(vault, address), JSON.stringify(s))
      setSession(s)
    } catch {
      setError('Bạn đã từ chối ký hoặc ví không hỗ trợ ký dữ liệu.')
    } finally {
      setSigning(false)
    }
  }

  const refresh = useCallback(async () => {
    if (!address || !session) return
    const issuedAt = Math.floor(Date.now() / 1000)
    const account = privateKeyToAccount(session.key)
    const sig = await account.signTypedData({
      domain: presenceDomain,
      types: presenceTypes,
      primaryType: 'Presence',
      message: { vault, attendee: address, issuedAt: BigInt(issuedAt) },
    })
    setQr(
      encodePayload({
        t: 'presence',
        vault,
        attendee: address,
        issuedAt,
        sig,
        sessionKey: account.address,
        sessionExpiry: session.expiry,
        sessionSig: session.sig,
      }),
    )
  }, [address, session, vault])

  useEffect(() => {
    if (!session || !windowOpen) return
    const first = setTimeout(() => void refresh(), 0)
    const id = setInterval(() => void refresh(), PRESENCE_REFRESH_S * 1000)
    return () => {
      clearTimeout(first)
      clearInterval(id)
    }
  }, [session, windowOpen, refresh])

  const importReceipt = (text: string) => {
    const p = decodePayload(text)
    if (!p || p.t !== 'receipt' || !address) {
      setError('Mã không phải biên lai check-in.')
      return
    }
    if (p.vault.toLowerCase() !== vault.toLowerCase() || p.attendee.toLowerCase() !== address.toLowerCase()) {
      setError('Biên lai này không thuộc sự kiện hoặc ví của bạn.')
      return
    }
    storage.saveReceipt(p)
    setReceipt(p)
    setScanning(false)
    setPaste('')
    setError(null)
  }

  if (!address) return null

  return (
    <Card className="space-y-4">
      <div className="flex items-center gap-2">
        <QrCode className="size-4" />
        <h3 className="display text-lg font-bold">Vé check-in</h3>
      </div>

      {receipt ? (
        <div className="space-y-3">
          <Notice tone="ok">
            <span className="flex items-center gap-2 font-semibold">
              <BadgeCheck className="size-4" /> Đã check-in lúc {fmtDate(receipt.checkedInAt)}
            </span>
            <span className="mt-1 block text-xs">
              Giữ biên lai này làm bằng chứng. Nếu ban tổ chức bỏ sót tên bạn, bạn vẫn rút được cọc bằng biên lai.
            </span>
          </Notice>
          <div className="mx-auto w-fit rounded-2xl bg-white p-3">
            <QRCodeSVG value={encodePayload(receipt)} size={168} level="L" />
          </div>
        </div>
      ) : !windowOpen ? (
        <p className="text-sm" style={{ color: 'var(--muted)' }}>
          Mã QR xoay vòng mỗi {PRESENCE_REFRESH_S} giây sẽ xuất hiện từ 30 phút trước giờ bắt đầu cho đến khi sự kiện kết thúc.
        </p>
      ) : !session ? (
        <div className="space-y-3">
          <p className="text-sm" style={{ color: 'var(--muted)' }}>
            Ký một lần để mở vé. Sau đó mã QR tự đổi mỗi {PRESENCE_REFRESH_S} giây, ảnh chụp màn hình không dùng lại được.
          </p>
          <button className="btn-primary flex w-full items-center justify-center gap-2" disabled={signing} onClick={() => void activate()}>
            {signing ? (
              <>
                <Spinner /> Xác nhận trong ví…
              </>
            ) : (
              'Mở vé check-in'
            )}
          </button>
        </div>
      ) : (
        <div className="space-y-2">
          <div className="mx-auto w-fit rounded-2xl bg-white p-3">{qr ? <QRCodeSVG value={qr} size={216} level="L" /> : <div className="size-[216px] animate-pulse" />}</div>
          <p className="text-center text-xs" style={{ color: 'var(--muted)' }}>
            Đưa mã này cho lễ tân quét. Mã đổi mỗi {PRESENCE_REFRESH_S} giây.
          </p>
        </div>
      )}

      {!receipt && (
        <div className="space-y-2 border-t pt-3" style={{ borderColor: 'var(--border)' }}>
          <button className="btn-ghost flex w-full items-center justify-center gap-2" onClick={() => setScanning((v) => !v)}>
            <ScanLine className="size-4" /> {scanning ? 'Đóng camera' : 'Quét biên lai từ máy lễ tân'}
          </button>
          {scanning && <QrScanner onResult={importReceipt} />}
          <div className="flex gap-2">
            <input className="field mono text-xs" placeholder="Hoặc dán nội dung biên lai" value={paste} onChange={(e) => setPaste(e.target.value)} />
            <button className="btn-ghost" disabled={!paste} onClick={() => importReceipt(paste)}>
              Nhập
            </button>
          </div>
        </div>
      )}
      {error && <Notice tone="bad">{error}</Notice>}
    </Card>
  )
}
