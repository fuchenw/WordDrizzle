import type { KnownWordStatus } from '../types';

export type Term = { id: string; kind: 'word' | 'phrase'; text: string };
export type Sentence = { id: string; term_id: string; text: string; source_title: string | null; created_at_ms: number | null };
export type RatingEvent = { id: string; term_id: string; at_ms: number | null; rating: KnownWordStatus; kind: 'rating' | 'review' | 'snapshot' };
export type LookupBaseline = { term_id: string; count: number };
export type LookupEvent = { id: string; term_id: string; at_ms: number | null; count: number };
export type ReadingEvent = { id: string; at_ms: number | null; day: string | null; utc_offset_min: number | null; duration_ms: number; chars_read: number };
export type FavoriteEvent = { id: string; sentence_id: string; at_ms: number | null; favorite: boolean };
export type SentenceDeletion = { sentence_id: string };
export type LearningRows = {
  format_version: 3; terms: Term[]; sentences: Sentence[]; rating_events: RatingEvent[];
  lookup_baselines: LookupBaseline[]; lookup_events: LookupEvent[]; reading_events: ReadingEvent[];
  favorite_events: FavoriteEvent[]; sentence_deletions: SentenceDeletion[];
};
export type SentenceLocation = { sentence_id: string; bookId: number; bookHash: string; cfi: string };
export const learningTables = ['terms', 'sentences', 'rating_events', 'lookup_baselines', 'lookup_events',
  'reading_events', 'favorite_events', 'sentence_deletions'] as const;
export const isRating = (v: unknown): v is KnownWordStatus => typeof v === 'string' && /^[1-5wi]$/.test(v);
export const knownTime = (v: unknown): number | null => typeof v === 'number' && Number.isSafeInteger(v) &&
  v >= 0 && v <= 253402300799999 ? v : null;
export const knownCount = (v: unknown): number | null => typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 ? v : null;
const validText = (v: string, max: number) => typeof v === 'string' && v.length <= max && !!v.trim() &&
  !/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?:^|[^\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(v);
const WS = /[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/g;
export function normalizeTerm(value: string) {
  if (!validText(value,1024)) throw new TypeError('Invalid learning term');
  const text = value.normalize('NFC').replace(/[A-Z\u00c0-\u00d6\u00d8-\u00de]/g,c=>String.fromCharCode(c.charCodeAt(0)+32))
    .replace(WS,' ').replace(/^ | $/g,'');
  if (!validText(text,1024)) throw new TypeError('Invalid learning term');
  return text;
}

// Synchronous SHA-256 (FIPS 180-4), needed inside IndexedDB version-change
// transactions, also on HTTP LAN origins where crypto.subtle is unavailable.
// IDs are integrity keys, not authentication secrets; new event IDs use CSPRNG.
const K = new Uint32Array([
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
]);
const rot = (n: number, a: number) => (n >>> a) | (n << (32-a));
export function sha256Parts(...parts: string[]) {
  const enc = new TextEncoder();
  const chunks = parts.flatMap(part => { const data=enc.encode(part); return [enc.encode(data.length+':'),data]; });
  const size = chunks.reduce((n,b)=>n+b.length,0);
  const raw = new Uint8Array(size);
  let off=0; for (const chunk of chunks) {raw.set(chunk,off);off+=chunk.length;}
  return sha256Bytes(raw);
}
export function sha256Bytes(raw:Uint8Array) {
  const size=raw.length;
  const bytes=new Uint8Array(Math.ceil((size+9)/64)*64);
  bytes.set(raw);
  bytes[size]=128;
  const view = new DataView(bytes.buffer);
  view.setUint32(bytes.length-8,Math.floor(size/0x20000000));
  view.setUint32(bytes.length-4,size*8);
  const h = new Uint32Array([0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19]);
  const w = new Uint32Array(64);
  for (let start=0; start<bytes.length; start+=64) {
    for (let i=0;i<16;i++) w[i]=view.getUint32(start+i*4);
    for (let i=16;i<64;i++) {
      const a=w[i-15],b=w[i-2];
      w[i]=w[i-16]+(rot(a,7)^rot(a,18)^(a>>>3))+w[i-7]+(rot(b,17)^rot(b,19)^(b>>>10));
    }
    let [a,b,c,d,e,f,g,j]=h;
    for (let i=0;i<64;i++) {
      const t1=(j+(rot(e,6)^rot(e,11)^rot(e,25))+((e&f)^(~e&g))+K[i]+w[i])>>>0;
      const t2=((rot(a,2)^rot(a,13)^rot(a,22))+((a&b)^(a&c)^(b&c)))>>>0;
      j=g;g=f;f=e;e=(d+t1)>>>0;d=c;c=b;b=a;a=(t1+t2)>>>0;
    }
    [a,b,c,d,e,f,g,j].forEach((value,i)=>{h[i]+=value;});
  }
  return Array.from(h,v=>v.toString(16).padStart(8,'0')).join('');
}
export function makeTerm(raw: string): Term {
  const text=normalizeTerm(raw), kind=text.includes(' ') ? 'phrase' : 'word';
  return {id:sha256Parts('wd3/term',kind,text),kind,text};
}
export function makeSentence(term_id: string,text: string,source_title: string|null=null,created_at_ms: number|null=null): Sentence {
  if (!/^[0-9a-f]{64}$/.test(term_id) || !validText(text,32768) || (source_title!==null && !validText(source_title,1024)) ||
      (created_at_ms!==null && knownTime(created_at_ms)===null)) throw new TypeError('Invalid learning sentence');
  text=text.normalize('NFC'); source_title=source_title?.normalize('NFC')??null;
  return {id:sha256Parts('wd3/sentence',term_id,text,source_title===null?'0':'1',source_title??''),term_id,text,source_title,created_at_ms};
}
export function legacyEventId(table: 'rating_events'|'reading_events',parts: string[],ordinal: number) {
  return sha256Parts('wd3/legacy',table,...parts,String(ordinal));
}
export const newEventId = () => Array.from(globalThis.crypto.getRandomValues(new Uint8Array(16)),v=>v.toString(16).padStart(2,'0')).join('');
export function compareLearningEvents(a: { id: string; at_ms: number|null; kind?: string },b: typeof a) {
  const priority=(e: typeof a)=>e.id.length===32?2:e.kind==='snapshot'?1:0;
  return (a.at_ms??-1)-(b.at_ms??-1) || priority(a)-priority(b) || (a.id<b.id?-1:a.id>b.id?1:0);
}
