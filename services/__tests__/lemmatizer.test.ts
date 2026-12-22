import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateHeadwordCandidates, resolveLemma } from '../lemmatizer';

const golden = {
  based: 'base',
  using: 'use',
  caring: 'care',
  hated: 'hate',
  noted: 'note',
  rated: 'rate',
  hoping: 'hope',
  hopped: 'hop',
  limited: 'limit',
  visited: 'visit',
  opened: 'open',
  passed: 'pass',
  called: 'call',
  studies: 'study',
  dying: 'die',
  leaves: 'leaf',
  children: 'child',
  went: 'go',
  better: 'good',
  analyses: 'analysis',
  boxes: 'box',
  stopped: 'stop',
  running: 'run',
  bigger: 'big',
  stuffed: 'stuff',
  buzzing: 'buzz',
  listening: 'listen',
  happened: 'happen',
  offered: 'offer',
  entered: 'enter',
  covered: 'cover',
  developed: 'develop',
  focused: 'focus',
  benefited: 'benefit',
  edited: 'edit',
  making: 'make',
  taking: 'take',
  living: 'live',
  loving: 'love',
  moved: 'move',
  saved: 'save',
  shared: 'share',
  baked: 'bake',
  faked: 'fake',
  lined: 'line',
  timed: 'time',
  named: 'name',
  placed: 'place',
  faced: 'face',
  forced: 'force',
  tried: 'try',
  carried: 'carry',
  happier: 'happy',
  quickest: 'quick',
  strongest: 'strong',
  mice: 'mouse',
  women: 'woman',
  men: 'man',
  feet: 'foot',
  geese: 'goose',
  teeth: 'tooth',
  people: 'person',
  worse: 'bad',
  bought: 'buy',
  brought: 'bring',
  taught: 'teach',
  stood: 'stand',
  sat: 'sit',
  readied: 'ready',
  won: 'win',
  lost: 'lose',
  caught: 'catch',
  swimming: 'swim',
  planning: 'plan',
  walked: 'walk',
  babies: 'baby',
  flying: 'fly'
};
const dictionary = Object.fromEntries(
  [...Object.values(golden), 'bas', 'us', 'car', 'hat', 'not', 'rat', 'pas', 'cal', 'stuf', 'buz'].map(
    (lemma) => [lemma, { lemma, definition: '', level: 1 }]
  )
);
for (const [form, expected] of Object.entries(golden))
  test(form + ' → ' + expected, () => {
    assert.equal(generateHeadwordCandidates(form)[0], form);
    assert.equal(resolveLemma(form, dictionary), expected);
  });
test('exact and known priorities, fallback and phrases', () => {
  assert.equal(resolveLemma('limited', { ...dictionary, limited: dictionary.limit }), 'limited');
  assert.equal(resolveLemma('using', dictionary, { using: 'w' }), 'using');
  assert.equal(resolveLemma('xxyying', {}), 'xxyying');
  assert.deepEqual(generateHeadwordCandidates('Based on'), ['based on']);
});
