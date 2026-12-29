import type { ReadingSessionRow, VocabEventRow } from './legacyLearningRows';
import type { VocabWord } from '../types';
import { overdue } from './srs';
import { compareLearningEvents,type LearningRows } from './learning';
export function day(date: Date) {
  return [
    date.getFullYear(),
    String(date.getMonth() + 1).padStart(2, '0'),
    String(date.getDate()).padStart(2, '0')
  ].join('-');
}
export function stats(
  words: VocabWord[],
  events: VocabEventRow[],
  sessions: ReadingSessionRow[],
  today = new Date()
) {
  const days = new Map<
    string,
    { date: string; seconds: number; added: number; mastered: number; events: number }
  >();
  function at(date: string) {
    if (!days.has(date)) days.set(date, { date, seconds: 0, added: 0, mastered: 0, events: 0 });
    return days.get(date)!;
  }
  const mastered = (r: string) => r === '5' || r === 'w';
  let seconds = 0;
  for (const s of new Map(sessions.map((s) => [s.id, s])).values()) {
    at(s.date_key).seconds += s.duration_sec;
    seconds += s.duration_sec;
  }
  const seen = new Set<string>();
  for (const e of [...events].sort((a, b) => a.created_at - b.created_at)) {
    const d = at(day(new Date(e.created_at)));
    d.events++;
    if (!seen.has(e.word_key) && !e.old_rating) d.added++;
    seen.add(e.word_key);
    if (mastered(e.new_rating) && !mastered(e.old_rating)) d.mastered++;
  }
  const distribution = Object.fromEntries([...'12345wi'].map((r) => [r, 0]));
  for (const w of words) {
    distribution[w.rating]++;
    if (!seen.has(w.word) && w.addedDate) {
      const d = at(day(new Date(w.addedDate)));
      d.added++;
      if (mastered(w.rating)) d.mastered++;
    }
  }
  const date = new Date(today);
  let streak = 0;
  while (days.get(day(date))?.events || days.get(day(date))?.seconds) {
    streak++;
    date.setDate(date.getDate() - 1);
  }
  const trend = Array.from({ length: 90 }, (_, i) =>
    at(day(new Date(today.getFullYear(), today.getMonth(), today.getDate() + i - 89)))
  );
  return {
    streak,
    seconds,
    total: words.length,
    mastered: distribution['5'] + distribution.w,
    due: words.filter((w) => overdue(w, today.getTime() / 1000) >= 0).length,
    distribution,
    trend
  };
}

// V3 own/imported history share the same source. Unknown dates contribute to
// totals but never masquerade as today's streak/activity.
export function learningStats(words:VocabWord[],rows:LearningRows,today=new Date()) {
  const days=new Map<string,{date:string;seconds:number;added:number;mastered:number;events:number}>();
  const at=(date:string)=>{if(!days.has(date))days.set(date,{date,seconds:0,added:0,mastered:0,events:0});return days.get(date);};
  let seconds=0,unknownSeconds=0;
  for(const r of rows.reading_events){const s=r.duration_ms/1000;seconds+=s;if(r.day!==null)at(r.day).seconds+=s;else unknownSeconds+=s;}
  const prior=new Map<string,string>(),mastered=(r:string)=>r==='5'||r==='w';
  for(const e of [...rows.rating_events].sort(compareLearningEvents)){
    const old=prior.get(e.term_id);
    if(e.at_ms!==null){const d=at(day(new Date(e.at_ms)));d.events++;if(!old)d.added++;if(mastered(e.rating)&&!mastered(old))d.mastered++;}
    prior.set(e.term_id,e.rating);
  }
  const distribution=Object.fromEntries([...'12345wi'].map(r=>[r,0]));
  for(const word of words)if(word.rating)distribution[word.rating]++;
  let streak=0;const date=new Date(today);
  while(days.get(day(date))?.events||days.get(day(date))?.seconds){streak++;date.setDate(date.getDate()-1);}
  return {seconds,unknownSeconds,streak,total:words.length,mastered:distribution['5']+distribution.w,
    due:words.filter(w=>overdue(w,today.getTime()/1000)>=0).length,distribution,
    trend:Array.from({length:90},(_,i)=>at(day(new Date(today.getFullYear(),today.getMonth(),today.getDate()+i-89))))};
}
