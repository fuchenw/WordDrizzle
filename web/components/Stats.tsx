import React, { useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db, readLearningRows, projectLearningVocab } from '../services/db';
import { learningTables } from '../services/learning';
import { learningStats } from '../services/stats';

export default function Stats() {
  const [range, set] = useState(30);
  const data = useLiveQuery(()=>db.transaction('r',[db.vocab,...learningTables.map(n=>db.table(n))],async()=>{
    const rows=await readLearningRows();return learningStats(projectLearningVocab(rows,await db.vocab.toArray()),rows);
  }));
  if (!data) return <p>Loading…</p>;
  const days = data.trend.slice(-range);
  const max = Math.max(1, ...days.flatMap((d) => [d.added, d.mastered]));
  return (
    <section className="study max-w-4xl mx-auto p-6 dark:bg-slate-900 dark:text-slate-100">
      <h1>Reading activity</h1>
      <div className="flex flex-wrap gap-6 my-6">
        {Object.entries({
          'Day streak': data.streak,
          'Reading minutes': Math.floor(data.seconds / 60),
          Words: data.total,
          Mastered: data.mastered,
          Due: data.due
        }).map(([k, v]) => (
          <div key={k}>
            {k}
            <strong className="block text-3xl">{v}</strong>
          </div>
        ))}
      </div>
      {!!data.unknownSeconds&&<p className="text-xs">Includes {Math.floor(data.unknownSeconds/60)} minutes with unknown date (not counted in streak).</p>}
      <h2>Ratings</h2>
      {Object.entries(data.distribution).map(([r, n]) => (
        <div key={r} className="flex gap-3 items-center">
          <b className="w-4">{r}</b>
          <progress className="w-2/3" max={data.total || 1} value={n} />
          {n} · {Math.round((100 * n) / (data.total || 1))}%
        </div>
      ))}
      <h2>
        <span className="text-blue-500">New</span> / <span className="text-teal-500">Mastered</span>{' '}
        <select aria-label="Trend range" value={range} onChange={(e) => set(+e.target.value)}>
          {[7, 30, 90].map((n) => (
            <option key={n} value={n}>
              {n} days
            </option>
          ))}
        </select>
      </h2>
      <svg viewBox={'0 0 ' + range * 10 + ' 100'} preserveAspectRatio="none" className="w-full h-36 border-b">
        {days.map((d, i) => (
          <g key={d.date}>
            <title>
              {d.date} · {d.added} new · {d.mastered} mastered
            </title>
            <rect
              x={i * 10}
              width="4"
              height={(100 * d.added) / max}
              y={100 - (100 * d.added) / max}
              fill="#3b82f6"
            />
            <rect
              x={i * 10 + 4}
              width="4"
              height={(100 * d.mastered) / max}
              y={100 - (100 * d.mastered) / max}
              fill="#14b8a6"
            />
          </g>
        ))}
      </svg>
      <h2>Last 12 weeks</h2>
      <div className="grid grid-rows-7 grid-flow-col gap-1">
        {data.trend.slice(-84).map((d) => (
          <div
            key={d.date}
            className="h-5 rounded bg-teal-600"
            style={{ opacity: Math.min(1, 0.1 + (d.events + d.added) * 0.12 + d.seconds / 1800) }}
            title={d.date + ' · ' + d.seconds + 's · ' + d.added + ' new'}
          />
        ))}
      </div>
    </section>
  );
}
