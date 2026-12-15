import { useReadContract } from 'wagmi'
import { CalendarClock, Plus, ShieldCheck, Users } from 'lucide-react'
import { TokenUSDC } from '@web3icons/react'
import { Card, Notice, Shell } from './Shell'
import { Link } from '@/lib/router'
import { CHAIN_ID, FACTORY_ADDRESS, decodeMeta, fmtDate, usdc } from '@/lib/app'
import { Phase, factoryAbi } from '@/lib/abi'
import { useVault } from '@/hooks/useVault'

export const PHASE_LABEL: Record<number, string> = {
  [Phase.Open]: 'Đang mở đăng ký',
  [Phase.CancelClosed]: 'Đã hết hạn hủy miễn phí',
  [Phase.Live]: 'Đang diễn ra',
  [Phase.Ended]: 'Đã kết thúc',
  [Phase.Finalized]: 'Đã chốt danh sách',
  [Phase.Settled]: 'Đã quyết toán',
  [Phase.Cancelled]: 'Đã hủy',
  [Phase.EmergencyOpen]: 'Mở rút khẩn cấp',
}

function EventCard({ vault }: { vault: `0x${string}` }) {
  const { data } = useVault(vault)
  if (!data) return <div className="h-28 animate-pulse rounded-3xl glass-card" />
  const meta = decodeMeta(data.config.metadataURI)
  const full = data.state.registeredCount >= data.config.capacity
  return (
    <Link to={`/e/${vault}`} className="block rounded-3xl p-5 glass-card transition-transform hover:scale-[1.01]">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="display truncate text-lg font-bold">{meta.name}</h3>
          <p className="mt-1 flex items-center gap-1.5 text-xs" style={{ color: 'var(--muted)' }}>
            <CalendarClock className="size-3.5" /> {fmtDate(data.config.startTime)}
          </p>
        </div>
        <span className="shrink-0 rounded-full px-2.5 py-1 text-[11px] font-semibold glass-pill">{PHASE_LABEL[data.phase]}</span>
      </div>
      <div className="mt-4 flex items-center justify-between">
        <div className="flex items-baseline gap-1">
          <TokenUSDC variant="branded" size={18} />
          <span className="display text-2xl font-bold tabular-nums">{usdc(data.config.deposit)}</span>
          <span className="text-xs" style={{ color: 'var(--subtle)' }}>
            USDC cọc
          </span>
        </div>
        <span className="flex items-center gap-1.5 text-xs font-medium tabular-nums" style={{ color: full ? 'var(--danger)' : 'var(--muted)' }}>
          <Users className="size-3.5" />
          {data.state.registeredCount}/{data.config.capacity}
          {full && data.state.waitlistLength > 0n ? ` (+${data.state.waitlistLength} chờ)` : ''}
        </span>
      </div>
    </Link>
  )
}

function EventList() {
  const { data: count } = useReadContract({ address: FACTORY_ADDRESS, abi: factoryAbi, functionName: 'eventCount', chainId: CHAIN_ID, query: { refetchInterval: 15000 } })
  const total = Number(count ?? 0n)
  const limit = Math.min(total, 30)
  const { data: vaults, isLoading } = useReadContract({
    address: FACTORY_ADDRESS,
    abi: factoryAbi,
    functionName: 'getEventIds',
    args: [BigInt(total - limit), BigInt(limit)],
    chainId: CHAIN_ID,
    query: { enabled: limit > 0 },
  })
  if (count === undefined || isLoading) return <div className="h-28 animate-pulse rounded-3xl glass-card" />
  if (!vaults || vaults.length === 0) {
    return (
      <Card className="text-center">
        <p className="display text-lg font-bold">Chưa có sự kiện nào</p>
        <p className="mt-1 text-sm" style={{ color: 'var(--muted)' }}>
          Hãy là người đầu tiên khóa quy tắc cọc cho sự kiện của bạn.
        </p>
      </Card>
    )
  }
  return (
    <div className="space-y-3">
      {[...vaults].reverse().map((v) => (
        <EventCard key={v} vault={v} />
      ))}
    </div>
  )
}

export function SetupNotice() {
  return (
    <Notice tone="warn">
      Chưa cấu hình địa chỉ <span className="mono">EventFactory</span>. Triển khai hợp đồng rồi đặt{' '}
      <span className="mono">VITE_FACTORY_ADDRESS</span> trong <span className="mono">.env</span> (xem README), sau đó khởi động lại dev server.
    </Notice>
  )
}

export function Home() {
  return (
    <Shell>
      <section className="mb-6">
        <p className="label mb-2">Cọc USDC giữ chỗ trên Arc</p>
        <h1 className="display text-balance text-4xl font-bold leading-[1.05]">Đến thì nhận lại đủ. Bùng thì mất cọc.</h1>
        <p className="mt-3 text-pretty text-sm" style={{ color: 'var(--muted)' }}>
          Khóa 10 đến 20 USDC để giữ chỗ. Check-in đúng giờ, hợp đồng trả lại 100% cọc và có thể chia thêm từ tiền cọc của người vắng mặt. Hủy trước hạn thì lấy lại ngay.
        </p>
        <div className="mt-5 flex flex-wrap gap-2">
          <Link to="/create" className="btn-primary inline-flex items-center gap-2">
            <Plus className="size-4" /> Tạo sự kiện
          </Link>
        </div>
      </section>

      <div className="mb-6 grid grid-cols-3 gap-2 text-center text-[11px] font-semibold">
        {['Hủy trước hạn: hoàn 100%', 'Không ai rút được quỹ cọc', 'Quá 48 giờ: tự rút về ví'].map((t) => (
          <div key={t} className="flex flex-col items-center gap-1.5 rounded-2xl p-3 glass-pill">
            <ShieldCheck className="size-4" style={{ color: 'var(--success)' }} />
            {t}
          </div>
        ))}
      </div>

      <h2 className="label mb-3">Sự kiện</h2>
      {FACTORY_ADDRESS ? <EventList /> : <SetupNotice />}
    </Shell>
  )
}
