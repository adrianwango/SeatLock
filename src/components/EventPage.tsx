import { useAccount } from 'wagmi'
import { ArrowLeft, ExternalLink, MapPin, Settings2 } from 'lucide-react'
import { TokenUSDC } from '@web3icons/react'
import { Card, Notice, Row, Shell } from './Shell'
import { PHASE_LABEL } from './Home'
import { AttendeeActions } from './AttendeeActions'
import { PassPanel } from './PassPanel'
import { ClaimPanel } from './ClaimPanel'
import { Link } from '@/lib/router'
import { PAYOUT_MODES, Phase, Status } from '@/lib/abi'
import { addressUrl, decodeMeta, fmtDate, short, usdc } from '@/lib/app'
import { useNow, useVault } from '@/hooks/useVault'

export function EventPage({ vault }: { vault: `0x${string}` }) {
  const { address } = useAccount()
  const { data, isLoading, error } = useVault(vault)
  const now = useNow()

  if (isLoading) {
    return (
      <Shell>
        <div className="h-48 animate-pulse rounded-3xl glass-card" />
      </Shell>
    )
  }
  if (!data || error) {
    return (
      <Shell>
        <Notice tone="bad">Không đọc được sự kiện này trên Arc Testnet. Kiểm tra lại liên kết.</Notice>
      </Shell>
    )
  }

  const { config, state, phase, seatStatus } = data
  const meta = decodeMeta(config.metadataURI)
  const isOrganizer = !!address && address.toLowerCase() === config.organizer.toLowerCase()
  const seatsPct = Math.min(100, Math.round((state.registeredCount / config.capacity) * 100))
  const mode = PAYOUT_MODES[config.mode]
  const fee = config.treasury !== '0x0000000000000000000000000000000000000000' && config.feeBps > 0 ? `${config.feeBps / 100}%` : null

  return (
    <Shell>
      <Link to="/" className="mb-4 inline-flex items-center gap-1.5 text-xs font-semibold" style={{ color: 'var(--muted)' }}>
        <ArrowLeft className="size-3.5" /> Tất cả sự kiện
      </Link>

      <div className="space-y-4">
        <Card>
          <div className="mb-3 flex flex-wrap items-center gap-2">
            <span className="rounded-full px-2.5 py-1 text-[11px] font-semibold glass-pill">{PHASE_LABEL[phase]}</span>
            {seatStatus === Status.Registered && (
              <span className="rounded-full px-2.5 py-1 text-[11px] font-semibold" style={{ background: 'rgba(26,128,71,0.12)', color: 'var(--success)' }}>
                Bạn đã có chỗ
              </span>
            )}
          </div>
          <h1 className="display text-balance text-3xl font-bold leading-tight">{meta.name}</h1>
          {meta.location && (
            <p className="mt-2 flex items-center gap-1.5 text-sm" style={{ color: 'var(--muted)' }}>
              <MapPin className="size-4" /> {meta.location}
            </p>
          )}
          {meta.description && (
            <p className="mt-3 whitespace-pre-line text-pretty text-sm" style={{ color: 'var(--ink-2)' }}>
              {meta.description}
            </p>
          )}

          <div className="mt-5 flex items-baseline gap-1.5">
            <TokenUSDC variant="branded" size={26} />
            <span className="display text-5xl font-bold tabular-nums">{usdc(config.deposit)}</span>
            <span className="text-lg font-medium" style={{ color: 'var(--subtle)' }}>
              USDC cọc
            </span>
          </div>

          <div className="mt-4">
            <div className="mb-1.5 flex justify-between text-xs font-medium tabular-nums" style={{ color: 'var(--muted)' }}>
              <span>
                {state.registeredCount}/{config.capacity} chỗ
              </span>
              {state.waitlistLength > 0n && <span>{String(state.waitlistLength)} đang chờ</span>}
            </div>
            <div className="h-2 overflow-hidden rounded-full" style={{ background: 'rgba(18,45,69,0.08)' }}>
              <div className="h-full rounded-full" style={{ width: `${seatsPct}%`, background: 'var(--accent)' }} />
            </div>
          </div>
        </Card>

        <AttendeeActions vault={vault} view={data} now={now} />
        {seatStatus === Status.Registered && phase <= Phase.Ended && <PassPanel key={address} vault={vault} view={data} now={now} />}
        <ClaimPanel vault={vault} view={data} now={now} />

        <Card>
          <h2 className="label mb-1">Quy tắc đã khóa trên hợp đồng</h2>
          <Row label="Hủy miễn phí đến">{fmtDate(config.cancelDeadline)}</Row>
          <Row label="Bắt đầu">{fmtDate(config.startTime)}</Row>
          <Row label="Kết thúc">{fmtDate(config.endTime)}</Row>
          <Row label="Tiền cọc của người vắng">{mode.label}</Row>
          <Row label="Phí giao thức trên quỹ phạt">{fee ?? 'Không'}</Row>
          <Row label="Ban tổ chức">
            <a className="mono inline-flex items-center gap-1 text-xs" href={addressUrl(config.organizer)} target="_blank" rel="noopener noreferrer">
              {short(config.organizer)} <ExternalLink className="size-3" />
            </a>
          </Row>
          <Row label="Hợp đồng vault">
            <a className="mono inline-flex items-center gap-1 text-xs" href={addressUrl(vault)} target="_blank" rel="noopener noreferrer">
              {short(vault)} <ExternalLink className="size-3" />
            </a>
          </Row>
          <p className="mt-2 text-xs" style={{ color: 'var(--subtle)' }}>
            Không có hàm nào cho ban tổ chức rút quỹ cọc. Nếu sau khi kết thúc 48 giờ danh sách chưa được chốt, mọi người tự rút 100% về ví.
          </p>
        </Card>

        {isOrganizer && (
          <Link to={`/e/${vault}/manage`} className="btn-ghost flex items-center justify-center gap-2">
            <Settings2 className="size-4" /> Quản lý sự kiện
          </Link>
        )}
      </div>
    </Shell>
  )
}
