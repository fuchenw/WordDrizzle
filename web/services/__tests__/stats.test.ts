import { test } from 'node:test';
import assert from 'node:assert/strict';
import { stats } from '../stats';
import { localVoice, speak } from '../speech';
import { DEFAULT_SETTINGS } from '../../constants';

test('year boundary, history identity, 90 day window and empty stats', () => {
  const now = new Date(2027, 0, 1, 12);
  const s = { id: 1, date_key: '2026-12-31', book_id: '0'.repeat(64), duration_sec: 80, chars_read: 100 };
  const e = {
    id: 1,
    word_key: 'tea',
    old_rating: null,
    new_rating: '5' as const,
    book_id: null,
    created_at: +now
  };
  const data = stats([], [e], [s, s, { ...s, id: 2, date_key: '2026-12-30' }], now);
  assert.equal(data.seconds, 160);
  assert.equal(data.streak, 3);
  assert.equal(data.trend.length, 90);
  assert.equal(data.trend[0].date, '2026-10-04');
  assert.equal(data.trend.at(-1).mastered, 1);
  assert.equal(stats([], [], []).streak, 0);
});
test('local English only, accent, cancellation, missing speech and length cap', (t) => {
  assert.equal(speak('hello', DEFAULT_SETTINGS), false);
  const calls: string[] = [];
  const synth = {
    getVoices: () => [
      { lang: 'en-US', localService: false },
      { lang: 'en-GB', localService: true },
      { lang: 'en-US', localService: true }
    ],
    cancel: () => calls.push('cancel'),
    speak: (u: SpeechSynthesisUtterance) => calls.push(u.lang + u.text.length)
  };
  Object.assign(globalThis, {
    speechSynthesis: synth,
    SpeechSynthesisUtterance: class {
      constructor(public text: string) {}
    }
  });
  t.after(() => {
    Reflect.deleteProperty(globalThis, 'speechSynthesis');
    Reflect.deleteProperty(globalThis, 'SpeechSynthesisUtterance');
  });
  assert.equal(localVoice('en-US').localService, true);
  speak('a'.repeat(300), DEFAULT_SETTINGS);
  speak(' Hi | Other', { ...DEFAULT_SETTINGS, speechAccent: 'en-GB' });
  assert.deepEqual(calls, ['cancel', 'en-US240', 'cancel', 'en-GB2']);
});

import { readingClock } from '../reading';
test('active intervals split at midnight, pause in background and cap idle time', (t) => {
  let now = +new Date(2026, 11, 31, 23, 59, 55);
  t.mock.method(Date, 'now', () => now);
  const rows = [];
  const clock = readingClock((...args) => rows.push(args), true);
  clock.interact(30);
  now += 10000;
  clock.visibility(false);
  now += 600000;
  clock.flush();
  clock.visibility(true);
  now += 300000;
  clock.flush();
  clock.interact(40);
  now += 1000;
  clock.flush();
  assert.deepEqual(rows, [
    ['2026-12-31', 5, 30],
    ['2027-01-01', 5, 0],
    ['2027-01-01', 120, 0],
    ['2027-01-01', 1, 40]
  ]);
});
