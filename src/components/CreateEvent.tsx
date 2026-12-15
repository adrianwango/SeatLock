import { useMemo, useState } from 'react'
import { useAccount, usePublicClient } from 'wagmi'
import { generatePrivateKey, privateKeyToAccount } from 'viem/accounts'
import { isAddress, zeroAddress } from 'viem'
import { KeyRound } from 'lucide-react'
import { Card, Notice, Shell, Spinner } from './Shell'
import { SetupNotice } from './Home'
import { useTx } from '@/hooks/useTx'
import { useNow } from '@/hooks/useVault'
import { CHAIN_ID, FACTORY_ADDRESS, encodeMeta } from '@/lib/app'
import { PAYOUT_MODES, factoryAbi } from '@/lib/abi'
import { parseUsdc } from '@/onchain-money'
import { storage } from '@/lib/checkin'
import { navigate } from '@/lib/router'

const pad = (n: number) => String(n).padStart(2, '0')
function localInput(d: Date) {
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`
}
const toUnix = (v: string) => Math.floor(new Date(v).getTime() / 1000)

export function CreateEvent() {
  const { address } = useAccount()
  const publicClient = usePublicClient({ chainId: CHAIN_ID })
  const { send, busy } = useTx()
  const clock = useNow(5000)
  const [now] = useState(() => Date.now())
  const [name, setName] = useState('')
  const [description, setDescription] = useState('')
  const [location, setLocation] = useState('')
  const [deposit, setDeposit] = useState('15')
  const [capacity, setCapacity] = useState('100')
  const [start, setStart] = useState(() => localInput(new Date(now + 3 * 3600_000)))
  const [end, setEnd] = useState(() => localInput(new Date(now + 6 * 3600_000)))
  const [cancelHours, setCancelHours] = useState('1')
  const [mode, setMode] = useState(0)
  const [charity, setCharity] = useState('')
  const [signerChoice, setSignerChoice] = useState<'generate' | 'custom'>('generate')
  const [signerAddr, setSignerAddr] = useState('')

  const parsed = useMemo(() => {
    const startS = toUnix(start)
    const endS = toUnix(end)
    const cancelS = startS - Math.round(Number(cancelHours) * 3600)
    const nowS = clock
    let dep: bigint | null = null
    try {
      dep = parseUsdc(deposit)
    } catch {
      dep = null
    }
    const cap = Number(capacity)
    let error: string | null = null
    if (!name.trim()) error = 'Nhập tên sự kiện.'
    else if (!dep || dep <= 0n) error = 'Mức cọc phải lớn hơn 0.'
    else if (!Number.isInteger(cap) || cap < 1 || cap > 5000) error = 'Số ghế từ 1 đến 5000.'
    else if (!(startS < endS)) error = 'Giờ kết thúc phải sau giờ bắt đầu.'
    else if (endS - startS > 7 * 86400) error = 'Sự kiện dài tối đa 7 ngày.'
    else if (!(cancelS > nowS)) error = 'Hạn hủy miễn phí phải còn ở tương lai (giảm số giờ hoặc dời giờ bắt đầu).'
    else if (cancelS > startS) error = 'Hạn hủy phải trước giờ bắt đầu.'
    else if (mode === 2 && !isAddress(charity)) error = 'Nhập địa chỉ ví từ thiện hợp lệ.'
    else if (signerChoice === 'custom' && !isAddress(signerAddr)) error = 'Nhập địa chỉ ví check-in hợp lệ.'
    return { startS, endS, cancelS, dep, cap, error }
  }, [clock, start, end, cancelHours, deposit, capacity, name, mode, charity, signerChoice, signerAddr])

  if (!FACTORY_ADDRESS) {
    return (
      <Shell>
        <SetupNotice />
      </Shell>
    )
  }
  const factory = FACTORY_ADDRESS

  const submit = async () => {
    if (parsed.error || !parsed.dep || !address) return
    let signer: `0x${string}`
    let generatedKey: `0x${string}` | null = null
    if (signerChoice === 'generate') {
      generatedKey = generatePrivateKey()
      signer = privateKeyToAccount(generatedKey).address
    } else {
      signer = signerAddr as `0x${string}`
    }
    const ok = await send(
      {
        address: factory,
        abi: factoryAbi,
        functionName: 'createEvent',
        args: [
          {
            deposit: parsed.dep,
            capacity: parsed.cap,
            cancelDeadline: BigInt(parsed.cancelS),
            startTime: BigInt(parsed.startS),
            endTime: BigInt(parsed.endS),
            checkinSigner: signer,
            mode,
            charity: mode === 2 ? (charity as `0x${string}`) : zeroAddress,
            metadataURI: encodeMeta({ name: name.trim(), description: description.trim(), location: location.trim() }),
          },
        ],
      },
      'Đã tạo sự kiện và khóa quy tắc cọc.',
    )
    if (!ok || !publicClient) return
    const ids = await publicClient.readContract({ address: factory, abi: factoryAbi, functionName: 'eventsByOrganizer', args: [address] })
    const last = ids[ids.length - 1]
    if (last === undefined) return
    const vault = await publicClient.readContract({ address: factory, abi: factoryAbi, functionName: 'vaultOf', args: [last] })
    if (generatedKey) storage.saveSignerKey(vault, generatedKey)
    navigate(`/e/${vault}/manage`)
  }

  return (
    <Shell>
      <h1 className="display mb-1 text-3xl font-bold">Tạo sự kiện</h1>
      <p className="mb-5 text-sm" style={{ color: 'var(--muted)' }}>
        Quy tắc được khóa trên hợp đồng ngay khi tạo. Ban tổ chức không có hàm nào để rút quỹ cọc.
      </p>
      <div className="space-y-4">
        <Card className="space-y-3">
          <div>
            <label className="label">Tên sự kiện</label>
            <input className="field mt-1" value={name} onChange={(e) => setName(e.target.value)} placeholder="Hackathon Arc Hà Nội" maxLength={80} />
          </div>
          <div>
            <label className="label">Mô tả</label>
            <textarea className="field mt-1" rows={3} value={description} onChange={(e) => setDescription(e.target.value)} maxLength={600} />
          </div>
          <div>
            <label className="label">Địa điểm</label>
            <input className="field mt-1" value={location} onChange={(e) => setLocation(e.target.value)} maxLength={120} />
          </div>
        </Card>

        <Card className="space-y-3">
          <div className="grid grid-cols-2 gap-3">
            <div>
              <label className="label">Mức cọc (USDC)</label>
              <input className="field mt-1 tabular-nums" inputMode="decimal" value={deposit} onChange={(e) => setDeposit(e.target.value.replace(/[^0-9.]/g, ''))} />
            </div>
            <div>
              <label className="label">Số ghế tối đa</label>
              <input className="field mt-1 tabular-nums" inputMode="numeric" value={capacity} onChange={(e) => setCapacity(e.target.value.replace(/\D/g, ''))} />
            </div>
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div>
              <label className="label">Bắt đầu</label>
              <input type="datetime-local" className="field mt-1" value={start} onChange={(e) => setStart(e.target.value)} />
            </div>
            <div>
              <label className="label">Kết thúc</label>
              <input type="datetime-local" className="field mt-1" value={end} onChange={(e) => setEnd(e.target.value)} />
            </div>
          </div>
          <div>
            <label className="label">Hủy miễn phí đến trước giờ bắt đầu (giờ)</label>
            <input className="field mt-1 tabular-nums" inputMode="decimal" value={cancelHours} onChange={(e) => setCancelHours(e.target.value.replace(/[^0-9.]/g, ''))} />
          </div>
        </Card>

        <Card className="space-y-3">
          <p className="label">Tiền cọc của người vắng mặt</p>
          {PAYOUT_MODES.map((m) => (
            <label key={m.id} className="flex min-h-11 cursor-pointer items-start gap-3 rounded-2xl p-3 glass-inner" style={mode === m.id ? { borderColor: 'var(--accent)' } : undefined}>
              <input type="radio" name="mode" checked={mode === m.id} onChange={() => setMode(m.id)} className="mt-1" />
              <span>
                <span className="block text-sm font-semibold">{m.label}</span>
                <span className="block text-xs" style={{ color: 'var(--muted)' }}>
                  {m.hint}
                </span>
              </span>
            </label>
          ))}
          {mode === 2 && <input className="field mono" placeholder="Địa chỉ ví từ thiện 0x…" value={charity} onChange={(e) => setCharity(e.target.value.trim())} />}
        </Card>

        <Card className="space-y-3">
          <p className="label flex items-center gap-1.5">
            <KeyRound className="size-3.5" /> Ví ký check-in (lễ tân)
          </p>
          <div className="flex gap-2">
            <button className={signerChoice === 'generate' ? 'btn-primary flex-1' : 'btn-ghost flex-1'} onClick={() => setSignerChoice('generate')}>
              Tạo mới trên máy này
            </button>
            <button className={signerChoice === 'custom' ? 'btn-primary flex-1' : 'btn-ghost flex-1'} onClick={() => setSignerChoice('custom')}>
              Dùng địa chỉ có sẵn
            </button>
          </div>
          {signerChoice === 'generate' ? (
            <p className="text-xs" style={{ color: 'var(--muted)' }}>
              Khóa được tạo ngay trong trình duyệt và chỉ lưu trên thiết bị này. Mở trang quét trên máy lễ tân bằng cùng trình duyệt, hoặc nhập khóa vào máy khác sau.
            </p>
          ) : (
            <input className="field mono" placeholder="0x… (ví nóng của lễ tân)" value={signerAddr} onChange={(e) => setSignerAddr(e.target.value.trim())} />
          )}
        </Card>

        {parsed.error && <Notice tone="warn">{parsed.error}</Notice>}
        <button className="btn-primary flex w-full items-center justify-center gap-2" disabled={!!parsed.error || !!busy} onClick={() => void submit()}>
          {busy === 'wallet' ? (
            <>
              <Spinner /> Xác nhận trong ví…
            </>
          ) : busy === 'confirming' ? (
            <>
              <Spinner /> Đang xác nhận…
            </>
          ) : !address ? (
            'Kết nối ví để tạo'
          ) : (
            'Tạo sự kiện'
          )}
        </button>
      </div>
    </Shell>
  )
}
