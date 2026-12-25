// Short alert sounds, made by the browser itself (no sound files). The choice
// is remembered on this device. Browsers stay silent until someone has tapped
// the page once.
import { useCallback, useEffect, useRef, useState } from 'react'

export const SOUNDS = ['off', 'bell', 'double', 'low'] as const
export type Sound = typeof SOUNDS[number]
const STORAGE_KEY = 'hello-zen-sound'

// [starts after seconds, pitch in Hz, length in seconds]
const notes: Record<Sound, [number, number, number][]> = {
  off: [],
  bell: [[0, 1046, 0.7]],
  double: [[0, 880, 0.18], [0.25, 1175, 0.35]],
  low: [[0, 392, 0.3], [0.35, 392, 0.3], [0.7, 392, 0.3]],
}

let context: AudioContext | null = null
const audio = () => (context ??= new AudioContext())

function play(sound: Sound) {
  if (sound === 'off') return
  const a = audio()
  for (const [start, pitch, length] of notes[sound]) {
    const tone = a.createOscillator()
    const volume = a.createGain()
    tone.frequency.value = pitch
    volume.gain.setValueAtTime(0.5, a.currentTime + start)
    volume.gain.exponentialRampToValueAtTime(0.001, a.currentTime + start + length)
    tone.connect(volume).connect(a.destination)
    tone.start(a.currentTime + start)
    tone.stop(a.currentTime + start + length)
  }
}

export function useSound() {
  const [sound, setSound] = useState<Sound>(() => {
    const saved = localStorage.getItem(STORAGE_KEY) as Sound | null
    return saved && SOUNDS.includes(saved) ? saved : 'double'
  })
  const [silenced, setSilenced] = useState(() => audio().state !== 'running')
  useEffect(() => {
    const a = audio()
    const check = () => setSilenced(a.state !== 'running')
    const wake = () => { if (a.state !== 'running') a.resume().catch(() => {}) }
    a.addEventListener('statechange', check)
    window.addEventListener('pointerdown', wake)
    return () => { a.removeEventListener('statechange', check); window.removeEventListener('pointerdown', wake) }
  }, [])
  const choose = useCallback((s: Sound) => {
    localStorage.setItem(STORAGE_KEY, s)
    setSound(s)
    audio().resume().then(() => play(s)).catch(() => {})
  }, [])
  return { sound, choose, silenced: silenced && sound !== 'off' }
}

// Plays when an id appears that was not there before. ids null = not loaded.
// vibrate: also buzz, on phones that can.
export function useAlertOnNew(ids: string[] | null, sound: Sound, vibrate = false) {
  const known = useRef<Set<string> | null>(null)
  useEffect(() => {
    if (!ids) return
    const before = known.current
    known.current = new Set(ids)
    if (before && ids.some((id) => !before.has(id))) {
      play(sound)
      if (vibrate) navigator.vibrate?.([300, 150, 300])
    }
  }, [ids, sound, vibrate])
}
