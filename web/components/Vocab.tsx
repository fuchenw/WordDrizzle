import React, { useState, useEffect } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db, readLearningVocab, getUserSettings, syncWordVocabStatus, updateUserSettings } from '../services/db';
import { overdue } from '../services/srs';
import { csvRows, exportVocabCsv } from '../services/export';
import { generateHeadwordCandidates } from '../services/lemmatizer';
import { KNOWN_STATUS_OPTIONS as ratings } from '../services/readerStyles';
import CorpusExamples from './CorpusExamples';
import { Book, KnownWordStatus, VocabWord } from '../types';
import { Speak } from './Preferences';

export default function Vocab({onOpenCorpus}:{onOpenCorpus:(book:Book,cfi:string)=>void}) {
  const words = useLiveQuery(readLearningVocab, [], []);
  const settings = useLiveQuery(getUserSettings);
  const [query, search] = useState(''),
    [rating, filter] = useState(''),
    [mode, choose] = useState('All'),
    [sort, order] = useState('Updated');
  const [quiz, toggle] = useState(false),
    [answer, show] = useState(''),
    [done, skip] = useState<string[]>([]);
  const [learning, l] = useState(false),
    [stubborn, s] = useState(false),
    [delta, d] = useState(false);
  const [limit, more] = useState(60);
  const [csvMessage, report] = useState('');
  const [clock, tick] = useState(() => Date.now() / 1000);
  useEffect(() => {
    const timer = setInterval(() => tick(Date.now() / 1000), 30000);
    return () => clearInterval(timer);
  }, []);
  const q = query.toLowerCase().trim();
  const candidates = generateHeadwordCandidates(q);
  const now = clock;
  const due = (w: VocabWord) => overdue(w, now);
  const list = words
    .filter(
      (w) =>
        (!rating || rating === w.rating) &&
        (!quiz || !done.includes(w.word)) &&
        (mode === 'All' ||
          (mode === 'Due' && due(w) >= 0) ||
          (mode === 'Stubborn' && w.lookupCount >= 2) ||
          (mode === 'Phrases' && w.word.includes(' '))) &&
        (!q ||
          candidates.includes(w.word) ||
          [w.word, w.translation, ...w.learningSentences.flatMap(s=>[s.text,s.source_title]), ...(w.learningSentences.length?[]:[w.contextSentence,w.bookTitle])].some((t) => t?.toLowerCase().includes(q)))
    )
    .sort((a, b) =>
      sort === 'Overdue'
        ? due(b) - due(a)
        : sort === 'Lookups'
          ? b.lookupCount - a.lookupCount
          : (b.updatedAt??0) - (a.updatedAt??0)
    );
  const first = list[0];
  async function rate(w: VocabWord, r: KnownWordStatus) {
    await syncWordVocabStatus(w.word, r, undefined, quiz?'review':'rating');
    show('');
    if (quiz) skip((prev) => [...prev, w.word]);
  }
  useEffect(() => {
    function key(e: KeyboardEvent) {
      if (!quiz || !first || e.repeat || (e.target as Element)?.matches('input,select,textarea')) return;
      if (e.key === ' ') {
        e.preventDefault();
        show(first.word);
      }
      const r = e.key.toLowerCase() as KnownWordStatus;
      if (ratings.includes(r)) void rate(first, r);
    }
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  });
  async function download() {
    const time = Date.now();
    const rows = csvRows(words, learning, stubborn, delta ? settings.lastCsvExportAt : -1);
    if (!rows.length) return report('No matching words.');
    const titles = new Map((await db.books.toArray()).map((b) => [b.id, b.title]));
    exportVocabCsv(
      rows.map((w) => ({ ...w, bookTitle: w.bookTitle || titles.get(w.bookId) })),
      'WordDrizzle.csv'
    );
    await updateUserSettings({ lastCsvExportAt: time });
    report(rows.length + ' rows exported.');
  }
  if (!settings) return null;
  return (
    <section className="study max-w-4xl mx-auto p-6">
      <h1>Vocabulary · {list.length}</h1>
      <div className="flex flex-wrap gap-2 my-4">
        <input
          type="search"
          placeholder="Search words, books, examples"
          className="grow"
          value={query}
          onChange={(e) => search(e.target.value)}
        />
        <select aria-label="Rating" value={rating} onChange={(e) => filter(e.target.value)}>
          <option value="">All ratings</option>
          {ratings.map((r) => (
            <option key={r}>{r}</option>
          ))}
        </select>
        <select
          aria-label="Filter"
          value={mode}
          onChange={(e) => {
            choose(e.target.value);
            order(e.target.value === 'Due' ? 'Overdue' : 'Updated');
          }}
        >
          {['All', 'Due', 'Stubborn', 'Phrases'].map((m) => (
            <option key={m}>{m}</option>
          ))}
        </select>
        <select aria-label="Sort" value={sort} onChange={(e) => order(e.target.value)}>
          {['Updated', 'Overdue', 'Lookups'].map((m) => (
            <option key={m}>{m}</option>
          ))}
        </select>
        <button
          onClick={() => {
            toggle(!quiz);
            show('');
            skip([]);
          }}
        >
          {quiz ? 'End quiz' : 'Self-test'}
        </button>
      </div>
      <details>
        <summary>Export Anki CSV</summary>
        <div className="flex gap-4 items-center my-3 flex-wrap">
          <label>
            <input type="checkbox" checked={learning} onChange={() => l(!learning)} /> Learning (1–4)
          </label>
          <label>
            <input type="checkbox" checked={stubborn} onChange={() => s(!stubborn)} /> Lookups ≥ 2
          </label>
          <label>
            <input type="checkbox" checked={delta} onChange={() => d(!delta)} /> Since last export
          </label>
          <button onClick={download}>Download CSV</button>
          <span role="status">{csvMessage}</span>
        </div>
      </details>
      {!list.length && <p className="my-8">No words left in this view.</p>}
      {list.slice(0, quiz ? 1 : limit).map((w) => (
        <article key={w.word} className="rounded-xl border p-5 bg-white my-3 break-words">
          <span className="float-right text-blue-700">Rating {w.rating??'—'}</span>
          <strong className="text-xl font-serif">{w.word}</strong>
          <p className="text-sm text-slate-500">
            {w.bookTitle} · {w.lookupCount} lookups ·{' '}
            {due(w) >= 0
              ? 'Due · ' + Math.floor(due(w) / 3600) + 'h overdue'
              : /[1-4]/.test(w.rating)
                ? 'Scheduled'
                : 'Outside review'}
          </p>
          {quiz && answer !== w.word ? (
            <button onClick={() => show(w.word)}>Show answer · Space</button>
          ) : (
            <>
              <p className="my-3">{w.translation}</p>
              <CorpusExamples cards={w.learningSentences} word={w.word} settings={settings} openInitially={quiz} onOpen={onOpenCorpus}/>
              {!w.learningSentences.length&&w.contextSentence&&<p className="text-sm">Legacy context: {w.contextSentence}</p>}
              <Speak settings={settings} word={w.word} />
            </>
          )}
          <div className="flex gap-2">
            {ratings.map((r) => (
              <button key={r} aria-pressed={w.rating === r} onClick={() => rate(w, r)}>
                {r}
              </button>
            ))}
          </div>
        </article>
      ))}
      {!quiz && list.length > limit && <button onClick={() => more(limit + 60)}>Show more</button>}
    </section>
  );
}
