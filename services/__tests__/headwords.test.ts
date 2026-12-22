import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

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
const source = readFileSync(new URL('../../ios9-native/Sources/WDStorage.m', import.meta.url), 'utf8');
const helpers = source.slice(
  source.indexOf('static BOOL WDIsWordKey'),
  source.indexOf('// Reuse the primary-key statement')
);
test('WDHeadwords source keeps common doubled endings and restores silent e before bare stems', () => {
  assert.ok(Object.keys(golden).length >= 60);
  assert.match(helpers, /last != 's' && last != 'l' && last != 'f' && last != 'z'/);
  assert.match(
    helpers,
    /if \(!restore\) \[words addObject:stem\];\s+\[words addObject:\[stem stringByAppendingString:@"e"\]\];\s+if \(restore\)/
  );
  for (const form of ['children', 'went', 'better', 'analyses', 'mice', 'feet'])
    assert.ok(helpers.includes('@"' + form + '": @"' + golden[form] + '"'));
});

// Compile the production Objective-C functions on hosts with Apple Foundation.
test('Foundation WDHeadwords resolves the Web golden list', { skip: process.platform !== 'darwin' }, (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'worddrizzle-lemma-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'main.m'),
    binary = join(dir, 'words');
  const dictionary = [
    ...Object.values(golden),
    'bas',
    'us',
    'car',
    'hat',
    'not',
    'rat',
    'pas',
    'cal',
    'stuf',
    'buz'
  ];
  const objc = (w: string) => '@"' + w + '"';
  writeFileSync(
    file,
    '#import <Foundation/Foundation.h>\n' +
      helpers +
      '\nint main(void){ @autoreleasepool { NSSet *dict=[NSSet setWithArray:@[' +
      dictionary.map(objc).join(',') +
      ']];\n' +
      Object.entries(golden)
        .map(
          ([word, base]) =>
            '{NSString *match=nil; for(NSString *w in WDHeadwords(' +
            objc(word) +
            ')) if([dict containsObject:w]){match=w;break;} if(![match isEqual:' +
            objc(base) +
            ']){NSLog(@"Failed: ' +
            word +
            '");return 1;}}'
        )
        .join('\n') +
      '\n}return 0;}'
  );
  execFileSync('xcrun', [
    'clang',
    '-fobjc-arc',
    '-fno-objc-exceptions',
    '-framework',
    'Foundation',
    file,
    '-o',
    binary
  ]);
  execFileSync(binary);
});
