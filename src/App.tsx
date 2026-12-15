import { isAddress } from 'viem'
import { Home } from '@/components/Home'
import { CreateEvent } from '@/components/CreateEvent'
import { EventPage } from '@/components/EventPage'
import { Manage } from '@/components/Manage'
import { Scan } from '@/components/Scan'
import { Shell, Notice } from '@/components/Shell'
import { usePath } from '@/lib/router'

export default function App() {
  const path = usePath()
  const parts = path.split('/').filter(Boolean)

  if (parts.length === 0) return <Home />
  if (parts[0] === 'create') return <CreateEvent />
  if (parts[0] === 'e' && parts[1] && isAddress(parts[1])) {
    const vault = parts[1]
    if (parts[2] === 'manage') return <Manage vault={vault} />
    if (parts[2] === 'scan') return <Scan vault={vault} />
    return <EventPage vault={vault} />
  }
  return (
    <Shell>
      <Notice tone="warn">Không tìm thấy trang này.</Notice>
    </Shell>
  )
}
