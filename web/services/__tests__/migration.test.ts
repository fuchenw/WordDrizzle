import 'fake-indexeddb/auto';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import Dexie from 'dexie';
import { db, getUserSettings } from '../db';

test('upgrade populated v3 with separate 5/w and local title, preserving library and CFI', async () => {
  const old = new Dexie('OpenDialectDB');
  old
    .version(3)
    .stores({
      books: '++id, &hash, title, lastCfi, addedDate',
      vocab: '++id, &word, level, status, addedDate, bookId, [status+level], [bookId+status]',
      settings: 'id',
      annotations: '++id, bookId, cfiRange, type, addedDate, [bookId+type]'
    });
  await old.table('books').add({ id: 1, title: 'Title', hash: 'local', lastCfi: 'cfi' });
  await old.table('annotations').add({ bookId: 1, cfiRange: 'original' });
  await old.table('settings').put({ id: 'default', knownWords: { tea: '5', coffee: 'w' } });
  for (const word of ['tea', 'coffee'])
    await old.table('vocab').add({ word, bookId: 1, addedDate: 42, status: 'known', level: 0 });
  old.close();
  await db.open();
  assert.equal((await db.vocab.get({ word: 'tea' })).rating, '5');
  const coffee = await db.vocab.get({ word: 'coffee' });
  assert.equal(coffee.rating, 'w');
  assert.equal(coffee.updatedAt, 42);
  assert.equal(coffee.lookupCount, 0);
  assert.equal(coffee.bookTitle, 'Title');
  assert.equal((await getUserSettings()).knownWords.tea, '5');
  assert.equal((await db.books.get(1)).lastCfi, 'cfi');
  assert.equal((await db.annotations.get(1)).cfiRange, 'original');
  db.close();
});
