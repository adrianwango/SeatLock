import { useEffect, useRef, useState } from 'react'
import jsQR from 'jsqr'
import { Camera, CameraOff } from 'lucide-react'

/** Scans QR codes from the device camera. Calls onResult with each distinct decoded string. */
export function QrScanner({ onResult, paused = false }: { onResult: (text: string) => void; paused?: boolean }) {
  const videoRef = useRef<HTMLVideoElement>(null)
  const [error, setError] = useState<string | null>(null)
  const last = useRef<{ text: string; at: number }>({ text: '', at: 0 })
  const pausedRef = useRef(paused)
  const onResultRef = useRef(onResult)

  useEffect(() => {
    pausedRef.current = paused
    onResultRef.current = onResult
  })

  useEffect(() => {
    const run = { stream: null as MediaStream | null, raf: 0, stopped: false }
    const canvas = document.createElement('canvas')
    const ctx = canvas.getContext('2d', { willReadFrequently: true })

    const tick = () => {
      const video = videoRef.current
      if (run.stopped || !video || !ctx) return
      if (video.readyState === video.HAVE_ENOUGH_DATA && !pausedRef.current) {
        canvas.width = video.videoWidth
        canvas.height = video.videoHeight
        ctx.drawImage(video, 0, 0, canvas.width, canvas.height)
        const img = ctx.getImageData(0, 0, canvas.width, canvas.height)
        const code = jsQR(img.data, img.width, img.height, { inversionAttempts: 'dontInvert' })
        if (code?.data) {
          const nowMs = Date.now()
          if (code.data !== last.current.text || nowMs - last.current.at > 4000) {
            last.current = { text: code.data, at: nowMs }
            onResultRef.current(code.data)
          }
        }
      }
      run.raf = requestAnimationFrame(tick)
    }

    navigator.mediaDevices
      ?.getUserMedia({ video: { facingMode: 'environment' }, audio: false })
      .then((s) => {
        if (run.stopped) {
          s.getTracks().forEach((t) => t.stop())
          return
        }
        run.stream = s
        if (videoRef.current) {
          videoRef.current.srcObject = s
          void videoRef.current.play()
        }
        run.raf = requestAnimationFrame(tick)
      })
      .catch(() => setError('Không mở được camera. Cho phép quyền camera hoặc dán mã vào ô bên dưới.'))

    return () => {
      run.stopped = true
      cancelAnimationFrame(run.raf)
      run.stream?.getTracks().forEach((t) => t.stop())
    }
  }, [])

  if (error) {
    return (
      <div className="flex items-center gap-2 rounded-2xl p-4 text-sm glass-inner" style={{ color: 'var(--muted)' }}>
        <CameraOff className="size-4 shrink-0" /> {error}
      </div>
    )
  }
  return (
    <div className="relative overflow-hidden rounded-2xl bg-black/80">
      <video ref={videoRef} playsInline muted className="aspect-square w-full object-cover" />
      <span className="absolute left-3 top-3 flex items-center gap-1 rounded-full bg-black/50 px-2 py-1 text-[11px] font-semibold text-white">
        <Camera className="size-3" /> Đang quét
      </span>
    </div>
  )
}
