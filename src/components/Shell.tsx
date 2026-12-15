import type { ReactNode } from 'react'
import { ConnectKitButton } from 'connectkit'
import { Armchair, ExternalLink, Wallet } from 'lucide-react'
import { Link } from '@/lib/router'
import { CHAIN } from '@/lib/app'

export function Shell({ children, wide = false }: { children: ReactNode; wide?: boolean }) {
  return (
    <div className="relative min-h-dvh overflow-hidden">
      <div className="pointer-events-none fixed inset-0 overflow-hidden" aria-hidden>
        <div
          className="absolute"
          style={{ top: '6%', left: '4%', width: 300, height: 300, borderRadius: '50%', background: 'radial-gradient(circle, rgba(133,177,237,0.22) 0%, transparent 70%)', filter: 'blur(60px)' }}
        />
        <div
          className="absolute"
          style={{ bottom: '6%', right: '6%', width: 280, height: 280, borderRadius: '50%', background: 'radial-gradient(circle, rgba(255,205,131,0.2) 0%, transparent 70%)', filter: 'blur(58px)' }}
        />
      </div>
      <div className={`relative z-10 mx-auto px-4 pb-24 pt-5 ${wide ? 'max-w-3xl' : 'max-w-xl'}`}>
        <header className="mb-6 flex items-center justify-between gap-3">
          <Link to="/" className="flex items-center gap-2">
            <span className="flex size-9 items-center justify-center rounded-xl" style={{ background: 'var(--accent)', color: '#fff' }}>
              <Armchair className="size-5" />
            </span>
            <span className="display text-xl font-bold" style={{ color: 'var(--ink)' }}>
              SeatLock
            </span>
          </Link>
          <nav className="flex items-center gap-2">
            <Link to="/create" className="hidden rounded-full px-3 py-2 text-xs font-semibold sm:inline-block glass-pill" style={{ color: 'var(--ink)' }}>
              Tạo sự kiện
            </Link>
            <ConnectKitButton.Custom>
              {({ isConnected, show, truncatedAddress }) => (
                <button onClick={show} className="btn-primary flex items-center gap-2 !rounded-full !px-4 text-xs">
                  <Wallet className="size-4" />
                  {isConnected ? truncatedAddress : 'Kết nối ví'}
                </button>
              )}
            </ConnectKitButton.Custom>
          </nav>
        </header>
        {children}
        <footer className="mt-10 flex flex-wrap items-center justify-between gap-2 text-xs" style={{ color: 'var(--subtle)' }}>
          <span>
            USDC trên {CHAIN.name}. Phí gas cũng bằng USDC, không cần token nào khác.
          </span>
          <a href="https://faucet.circle.com" target="_blank" rel="noopener noreferrer" className="inline-flex items-center gap-1 font-semibold" style={{ color: 'var(--accent-hover)' }}>
            Lấy USDC testnet <ExternalLink className="size-3" />
          </a>
        </footer>
      </div>
    </div>
  )
}

export function Card({ children, className = '' }: { children: ReactNode; className?: string }) {
  return <section className={`glass-card rounded-3xl p-5 ${className}`}>{children}</section>
}

export function Row({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex items-start justify-between gap-4 py-2 text-sm">
      <span style={{ color: 'var(--muted)' }}>{label}</span>
      <span className="text-right font-medium tabular-nums" style={{ color: 'var(--ink)' }}>
        {children}
      </span>
    </div>
  )
}

export function Spinner() {
  return <span className="inline-block size-4 animate-spin rounded-full border-2 border-white/40 border-t-white" />
}

export function Notice({ tone = 'info', children }: { tone?: 'info' | 'warn' | 'ok' | 'bad'; children: ReactNode }) {
  const color = { info: 'var(--accent-hover)', warn: 'var(--warn)', ok: 'var(--success)', bad: 'var(--danger)' }[tone]
  return (
    <div className="rounded-2xl p-3 text-sm glass-inner" style={{ color, borderColor: color }}>
      {children}
    </div>
  )
}
