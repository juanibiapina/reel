import { expect, test } from 'bun:test'
import { Practice } from './practice.js'

const song = () => new Practice([
  { at: 11, end: 11.8, pitch: 48, left: true }, { at: 11.01, end: 11.8, pitch: 64, left: false },
  { at: 12, end: 12.8, pitch: 66, left: false },
  { at: 13, end: 13.8, pitch: 50, left: true }, { at: 13, end: 13.8, pitch: 67, left: false },
])

test('it stops at a chord until all of it is struck', () => {
  const p = song()
  p.advance(10)
  expect([p.time, p.waiting]).toEqual([11, true])
  expect([p.strike(48), p.strike(65)]).toEqual(['right', 'wrong'])
  p.advance(1)
  expect(p.time).toBe(11)
  p.strike(64)
  p.advance(0.5)
  expect([p.time, p.waiting]).toEqual([11.5, false])
})

test('somebody a little early is never stopped', () => {
  const p = song()
  let stops = 0
  for (let i = 0; i < 400 && !p.over; i++) {
    if (p.chord && p.time > p.chord.at - 0.2) for (const pitch of [...p.chord.left.keys()]) p.strike(pitch)
    p.advance(0.016)
    stops += p.waiting
  }
  expect([stops, p.over]).toEqual([0, true])
})

test("one hand waits only for its own notes, and the other's are not wrong", () => {
  const p = song()
  p.setHands('left')
  p.advance(10)
  expect(p.strike(64)).toBe('free')
  p.strike(48)
  p.advance(10)
  expect(p.time).toBe(13)
})

test('a part repeats once its last chord is played', () => {
  const p = song()
  p.advance(10)
  p.repeat()
  for (const x of [48, 64]) p.strike(x)
  p.advance(10)
  p.repeat()
  expect([p.from, p.to]).toEqual([10.4, 12])
  p.advance(1)
  expect(p.time).toBe(12)
  p.strike(66)
  p.advance(0.1)
  expect([p.time, p.next]).toEqual([10.4, 0])
})

test('skipping and going back move by one chord, and what was struck is to be struck again', () => {
  const p = song()
  p.skip()
  p.skip()
  expect(p.next).toBe(2)
  p.back()
  expect(p.next).toBe(1)
  p.advance(10)
  expect([p.time, p.waiting]).toEqual([12, true])
})
