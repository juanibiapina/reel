// Playing along without a video: the notes come down by a clock of their own, which stops at each chord until it
// is played. Times are in seconds of the song.

// Notes this close together are one chord, as in notes.blood.
const CHORD = 0.06
// How long before its time a key counts.
const EARLY = 0.45
const LEAD_IN = 1.5

export const isBlack = (pitch) => [1, 3, 6, 8, 10].includes(pitch % 12)
const NAMES = ['C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B']
export const nameOf = (pitch) => NAMES[pitch % 12]

export class Practice {
  constructor(notes, hands = 'both') {
    this.notes = [...notes].sort((a, b) => a.at - b.at || a.pitch - b.pitch)
    this.end = Math.max(0, ...this.notes.map((n) => n.end))
    this.pace = 1
    this.paused = false
    this.from = this.to = null
    this.setHands(hands)
    this.place(this.start)
  }

  get start() { return (this.chords[0]?.at ?? 0) - LEAD_IN }

  mine(note) { return this.hands === 'both' || (this.hands === 'left') === note.left }

  setHands(hands) {
    this.hands = hands
    this.chords = []
    for (const n of this.notes) {
      if (!this.mine(n)) continue
      const last = this.chords.at(-1)
      if (last && n.at - last.at < CHORD) last.left.set(n.pitch, n)
      else this.chords.push({ at: n.at, left: new Map([[n.pitch, n]]), all: [] })
    }
    for (const c of this.chords) c.all = [...c.left]
    if (this.time !== undefined) this.place(this.time)
  }

  // The next chord to wait for is the first from here on.
  place(time) {
    this.time = Math.min(Math.max(time, this.start), this.end + 1)
    this.next = this.chords.findIndex((c) => c.at >= this.time - 0.001)
    if (this.next < 0) this.next = this.chords.length
    for (const c of this.chords.slice(this.next)) c.left = new Map(c.all)
  }

  get chord() { return this.chords[this.next] }
  get waiting() { return !this.paused && !!this.chord && this.time >= this.chord.at }
  get over() { return !this.chord && this.time >= this.end }

  advance(seconds) {
    if (this.paused || this.over) return
    const stop = this.chord ? this.chord.at : Infinity
    this.time = Math.max(this.time, Math.min(this.time + seconds * this.pace, stop))
    // Only once the last chord of the part has been played.
    if (this.to !== null && this.time >= this.to && !this.waiting) this.place(this.from)
  }

  // Says whether the key was right, wrong, or neither, as one of the other hand's.
  strike(pitch) {
    if (this.paused) return 'free'
    for (let i = this.next; i < this.chords.length && this.chords[i].at <= this.time + EARLY; i++) {
      if (!this.chords[i].left.delete(pitch)) continue
      this.pass()
      return 'right'
    }
    const near = this.notes.some((n) => n.pitch === pitch && n.at <= this.time + EARLY && n.end >= this.time - EARLY)
    return near ? 'free' : 'wrong'
  }

  pass() { while (this.chord && this.chord.left.size === 0) this.next++ }

  skip() {
    if (!this.chord) return
    this.time = Math.max(this.time, this.chord.at)
    this.chord.left.clear()
    this.pass()
  }

  back() {
    const to = Math.max(0, this.next - 1)
    if (!this.chords[to]) return
    this.place(this.chords[to].at)
    this.time = Math.max(this.start, this.time - 0.6)
  }

  // The first time it starts the part to repeat, then ends it, then takes it away.
  repeat() {
    if (this.from === null) this.from = Math.max(this.start, (this.chord ? Math.min(this.chord.at, this.time) : this.time) - 0.6)
    else if (this.to === null && this.time > this.from + 1) this.to = this.time
    else this.from = this.to = null
  }
}
