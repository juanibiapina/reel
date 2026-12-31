import { Practice, isBlack, nameOf } from './practice.js'

const $ = (id) => document.getElementById(id)
const clock = (t) => `${Math.floor(Math.max(0, t) / 60)}:${String(Math.floor(Math.max(0, t) % 60)).padStart(2, '0')}`
const saved = (key, other) => { try { return JSON.parse(localStorage.getItem(key)) ?? other } catch { return other } }
const save = (key, value) => localStorage.setItem(key, JSON.stringify(value))

// ---- The songs

const videoOf = (text) => text.match(/(?:v=|youtu\.be\/|\/shorts\/|\/live\/|\/embed\/)([\w-]{11})/)?.[1] ?? text.trim().match(/^[\w-]{11}$/)?.[0]
const ask = (path, how = {}) => fetch(path, { cache: 'no-cache', signal: AbortSignal.timeout(4000), ...how })
let songs = saved('songs', [])
let reached = true

function draw() {
  $('none').hidden = songs.length > 0 || saved('waiting', []).length > 0
  const waiting = saved('waiting', []).map((id) => ({ id, title: 'Waiting for your Mac', channel: '', state: 'unsent', trouble: '' }))
  $('songs').replaceChildren(...[...waiting, ...songs].map((song) => {
    const row = document.createElement('li')
    const open = document.createElement('button')
    open.className = 'open'
    open.disabled = song.state !== 'ready' && song.state !== 'failed'
    const image = document.createElement('img')
    image.alt = ''
    image.loading = 'lazy'
    image.src = `https://i.ytimg.com/vi/${song.id}/mqdefault.jpg`
    const words = document.createElement('span')
    words.className = 'words'
    const title = document.createElement('span')
    title.className = 'title'
    title.textContent = song.title || 'A video'
    const about = document.createElement('span')
    about.className = 'about' + (song.state === 'failed' ? ' bad' : '')
    about.textContent = { ready: song.channel, coming: reached ? 'Finding the notes…' : 'Your Mac will go on with this when Reel is open.', unsent: 'It is sent when Reel is open there.', failed: `${song.trouble} Tap to try again.` }[song.state]
    words.append(title, about)
    open.append(image, words)
    open.onclick = () => song.state === 'failed' ? add(song.id) : play(song)
    const away = document.createElement('button')
    away.className = 'away'
    away.setAttribute('aria-label', `Delete ${title.textContent}`)
    away.append($('bin').content.cloneNode(true))
    away.onclick = () => { if (confirm(`Delete “${title.textContent}” from the phone?`)) remove(song.id) }
    row.append(open, away)
    return row
  }))
}

async function refresh() {
  try {
    for (const id of saved('waiting', [])) {
      const r = await ask(`/add?v=${id}`, { method: 'POST' })
      if (!r.ok) break
      save('waiting', saved('waiting', []).filter((x) => x !== id))
    }
    for (const id of saved('gone', [])) {
      const r = await ask(`/remove?v=${id}`, { method: 'POST' })
      if (!r.ok) break
      save('gone', saved('gone', []).filter((x) => x !== id))
    }
    const r = await ask('/songs.json')
    if (!r.ok) throw new Error(r.status)
    const gone = saved('gone', [])
    songs = (await r.json()).filter((s) => !gone.includes(s.id))
    save('songs', songs)
    reached = true
    // Every song is kept, so that none needs the Mac at the piano.
    const kept = await caches.open('notes')
    for (const song of songs) if (song.state === 'ready' && !(await kept.match(`/notes/${song.id}`))) await kept.add(`/notes/${song.id}`)
  } catch { reached = false }
  if ($('stage').hidden) draw()
}

function add(id) {
  save('gone', saved('gone', []).filter((x) => x !== id))
  save('waiting', [...new Set([id, ...saved('waiting', [])])])
  draw()
  refresh()
}

// Without the Mac it goes from here at once, and from there later.
async function remove(id) {
  save('waiting', saved('waiting', []).filter((x) => x !== id))
  save('gone', [...new Set([...saved('gone', []), id])])
  songs = songs.filter((s) => s.id !== id)
  save('songs', songs)
  draw()
  await (await caches.open('notes')).delete(`/notes/${id}`)
  refresh()
}

async function notesOf(id) {
  const kept = await caches.open('notes')
  const known = await kept.match(`/notes/${id}`)
  if (known) return (await known.json()).notes
  const r = await ask(`/notes/${id}`)
  if (!r.ok) throw new Error(r.status)
  await kept.put(`/notes/${id}`, r.clone())
  return (await r.json()).notes
}

$('add').onsubmit = (e) => {
  e.preventDefault()
  const id = videoOf($('link').value)
  $('link').setCustomValidity(id ? '' : "That isn't a link to a YouTube video.")
  if (!id) { $('link').reportValidity(); return }
  $('link').value = ''
  add(id)
}
$('link').oninput = () => $('link').setCustomValidity('')

// ---- The piano

// Plugged into the Mac. Reel tells of each key as it moves, and ten times a second that it is still there.
let piano = ''
let line = null
let heard = 0
let tried = 0
const down = new Map()

function press(pitch) { down.set(pitch, now ? now.strike(pitch) : 'free') }

const linked = () => heard > 0 && performance.now() - heard < 3000

function listen() {
  line?.close()
  line = new EventSource('/keys')
  tried = performance.now()
  line.onmessage = ({ data }) => {
    heard = performance.now()
    if (data === '.') return
    const pitch = data & 127
    if (data & 128) press(pitch)
    else down.delete(pitch)
  }
  line.addEventListener('songs', refresh)
  line.addEventListener('piano', ({ data }) => { heard = performance.now(); piano = data; down.clear(); tellDevice() })
}

function tellDevice() {
  const says = !heard && performance.now() - tried < 3000 ? 'Looking for your Mac…' : !linked() ? 'Open Reel on your Mac to play. You can look through the songs without it.' : piano ? `${piano} is connected.` : 'Plug your piano into the Mac.'
  if ($('device').textContent !== says) $('device').textContent = says
}

// A connection that died in the phone's sleep says nothing of it.
setInterval(() => {
  if (document.visibilityState !== 'visible') return
  if (!linked()) { piano = ''; down.clear(); if (performance.now() - tried > 6000) listen() }
  tellDevice()
}, 2000)

// ---- Playing

const view = $('view')
const pen = view.getContext('2d')
const AHEAD = 3
let now = null
let low = 21, high = 108
let awake = null
let last = 0

async function play(song) {
  let notes
  try { notes = await notesOf(song.id) } catch { reached = false; draw(); return }
  now = new Practice(notes, saved('hands', 'both'))
  now.pace = saved('pace', 1)
  // Whole octaves around what is played, and never so few that the keys look like another instrument's.
  low = Math.floor(Math.min(...notes.map((n) => n.pitch)) / 12) * 12
  high = Math.floor(Math.max(...notes.map((n) => n.pitch)) / 12) * 12 + 11
  while (high - low < 35) { if (low > 36) low -= 12; else high += 12 }
  low = Math.max(21, low)
  high = Math.min(108, high)
  $('library').hidden = true
  $('stage').hidden = false
  history.pushState({ playing: true }, '')
  settle()
  stayAwake()
  last = performance.now()
  requestAnimationFrame(frame)
}

function leave() {
  now = null
  down.clear()
  awake?.release()
  awake = null
  $('stage').hidden = true
  $('library').hidden = false
  refresh()
}

async function stayAwake() { try { awake = await navigator.wakeLock?.request('screen') } catch { awake = null } }

function settle() {
  for (const b of $('hands').children) b.setAttribute('aria-pressed', b.dataset.hands === now.hands)
  $('pace').textContent = `${now.pace * 100}%`
  $('pace').setAttribute('aria-pressed', now.pace < 1)
  $('repeat').textContent = now.from === null ? 'Repeat' : now.to === null ? `${clock(now.from)} to here` : `${clock(now.from)}–${clock(now.to)}`
  $('repeat').setAttribute('aria-pressed', now.from !== null)
}

$('leave').onclick = () => history.back()
addEventListener('popstate', () => { if (now) leave() })
for (const b of $('hands').children) b.onclick = () => { now.setHands(b.dataset.hands); save('hands', b.dataset.hands); settle() }
$('pace').onclick = () => { now.pace = { 1: 0.5, 0.5: 0.75, 0.75: 1 }[now.pace]; save('pace', now.pace); settle() }
$('repeat').onclick = () => { now.repeat(); settle() }
$('back').onclick = () => now.back()
$('skip').onclick = () => now.skip()

// ---- What is seen

// The middle of a key, in white keys from C.
const MIDDLES = [0.5, 0.9, 1.5, 2.08, 2.5, 3.5, 3.85, 4.5, 5, 5.5, 6.14, 6.5]
const across = (pitch) => Math.floor(pitch / 12) * 7 + MIDDLES[pitch % 12]
const edgeLeft = () => across(low) - 0.5
const whites = () => across(high) + 0.5 - edgeLeft()
const HANDS = { left: '#5aa2ff', right: '#ffb02e' }
const handOf = (note) => note.left ? HANDS.left : HANDS.right

function size() {
  const k = devicePixelRatio, w = view.clientWidth, h = view.clientHeight
  if (view.width !== Math.round(w * k) || view.height !== Math.round(h * k)) { view.width = Math.round(w * k); view.height = Math.round(h * k) }
  pen.setTransform(k, 0, 0, k, 0, 0)
  const one = w / whites()
  const keys = Math.min(h * 0.42, Math.max(76, one * 4.6))
  return { w, h, one, keys, lane: h - keys }
}

function box(x, y, w, h, r, color) { pen.fillStyle = color; pen.beginPath(); pen.roundRect(x, y, w, h, r); pen.fill() }

function frame(t) {
  if (!now) return
  if (!drag) now.advance(Math.min(0.1, (t - last) / 1000))
  last = t
  const s = size()
  pen.clearRect(0, 0, s.w, s.h)
  paintLane(s)
  paintKeys(s)
  const chord = now.chord
  const names = chord ? [...chord.left.keys()].sort((a, b) => a - b).map(nameOf).join('  ') : ''
  const says = now.paused ? 'Paused' : now.over ? 'That was all of it' : !linked() ? 'Open Reel on your Mac' : !piano ? 'Plug your piano into the Mac' : names
  if ($('says').textContent !== says) $('says').textContent = says
  $('says').classList.toggle('quiet', !now.waiting || !piano)
  requestAnimationFrame(frame)
}

function paintLane({ w, one, lane }) {
  pen.save()
  pen.beginPath()
  pen.rect(0, 0, w, lane)
  pen.clip()
  pen.fillStyle = '#1f1f24'
  for (let p = Math.ceil(low / 12) * 12; p <= high; p += 12) pen.fillRect((across(p) - 0.5 - edgeLeft()) * one, 0, 1, lane)
  pen.textAlign = 'center'
  pen.textBaseline = 'alphabetic'
  for (const dark of [false, true]) {
    for (const n of now.notes) {
      if (n.at > now.time + AHEAD) break
      if (n.end < now.time || isBlack(n.pitch) !== dark) continue
      const bottom = lane * (1 - (n.at - now.time) / AHEAD)
      const tall = Math.max(8, lane * (n.end - n.at) / AHEAD - 2)
      const wide = one * (dark ? 0.62 : 0.88)
      const x = (across(n.pitch) - edgeLeft()) * one
      pen.globalAlpha = now.mine(n) ? 1 : 0.25
      box(x - wide / 2, bottom - tall, wide, tall, Math.min(5, wide / 4), handOf(n))
      if (wide >= 15 && tall >= 16 && now.mine(n)) {
        pen.font = `600 ${Math.min(14, wide * 0.62)}px system-ui`
        pen.fillStyle = '#0e0e10'
        pen.fillText(nameOf(n.pitch), x, Math.min(bottom, lane) - 5)
      }
    }
  }
  pen.globalAlpha = 1
  pen.restore()
  if (now.paused) { pen.font = '600 17px system-ui'; pen.textAlign = 'center'; pen.fillStyle = '#f2f2f4'; pen.fillText('Tap to go on', w / 2, lane / 2) }
}

function paintKeys({ one, keys, lane }) {
  const wanted = now.chord && now.chord.at < now.time + 0.45 ? now.chord.left : new Map()
  pen.textAlign = 'center'
  for (const dark of [false, true]) {
    for (let p = low; p <= high; p++) {
      if (isBlack(p) !== dark) continue
      const wide = dark ? one * 0.6 : one - 1
      const tall = dark ? keys * 0.62 : keys
      const x = (across(p) - edgeLeft()) * one
      const touched = down.get(p)
      const color = touched === 'right' ? '#43d17a' : touched === 'wrong' ? '#ff5a52' : wanted.has(p) ? handOf(wanted.get(p)) : touched ? (dark ? '#6b6b74' : '#b4b4bd') : dark ? '#1a1a1d' : '#e8e8ec'
      box(x - wide / 2, lane, wide, tall, [0, 0, 4, 4], color)
      if (!wanted.has(p) && p % 12) continue
      const big = Math.min(wanted.has(p) ? 18 : 12, one * (dark ? 0.5 : 0.6))
      pen.font = `600 ${big}px system-ui`
      pen.fillStyle = wanted.has(p) ? '#0e0e10' : '#77777f'
      pen.fillText(wanted.has(p) ? nameOf(p) : `C${p / 12 - 1}`, x, lane + tall - 8)
    }
  }
}

// ---- Fingers on the view: a tap stops and goes on, a drag moves through the song, and the keys can be played

let drag = null
const keyAt = (x, y, s) => {
  const at = x / s.one + edgeLeft()
  const keys = Array.from({ length: high - low + 1 }, (_, i) => low + i)
  return (y < s.lane + s.keys * 0.62 && keys.find((p) => isBlack(p) && Math.abs(across(p) - at) < 0.3)) || keys.find((p) => !isBlack(p) && Math.abs(across(p) - at) <= 0.5)
}
const touches = new Map()
view.onpointerdown = (e) => {
  const s = size(), r = view.getBoundingClientRect(), x = e.clientX - r.left, y = e.clientY - r.top
  view.setPointerCapture(e.pointerId)
  if (y >= s.lane) { const p = keyAt(x, y, s); if (p) { touches.set(e.pointerId, p); press(p) } }
  else if (!drag) drag = { id: e.pointerId, y, time: now.time, lane: s.lane, moved: false }
}
view.onpointermove = (e) => {
  if (e.pointerId !== drag?.id) return
  const by = e.clientY - view.getBoundingClientRect().top - drag.y
  if (Math.abs(by) > 10) drag.moved = true
  if (drag.moved) now.place(drag.time + by / drag.lane * AHEAD)
}
view.onpointerup = view.onpointercancel = (e) => {
  if (touches.has(e.pointerId)) { down.delete(touches.get(e.pointerId)); touches.delete(e.pointerId) }
  if (e.pointerId !== drag?.id) return
  if (!drag.moved && e.type === 'pointerup') { if (now.over) now.place(now.start); else now.paused = !now.paused }
  drag = null
}

// ---- Coming in

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState !== 'visible') { if (now) now.paused = true; line?.close(); return }
  listen()
  if (now) stayAwake()
  else refresh()
})
setInterval(() => { if (!now && document.visibilityState === 'visible' && (saved('waiting', []).length || songs.some((s) => s.state === 'coming'))) refresh() }, 4000)

navigator.serviceWorker?.register('/sw.js')
// A newer version of this page has come.
if (navigator.serviceWorker?.controller) navigator.serviceWorker.addEventListener('controllerchange', () => { if (!now) location.reload() })
navigator.storage?.persist?.()
history.replaceState(null, '', location.href)
draw()
listen()
const given = new URLSearchParams(location.search)
const shared = videoOf([given.get('url'), given.get('text'), given.get('title')].filter(Boolean).join(' '))
if (location.search) history.replaceState(null, '', '/')
if (shared) add(shared)
else refresh()
