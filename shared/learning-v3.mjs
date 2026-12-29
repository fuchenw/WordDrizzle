// Normative, dependency-free reference; the CLI/Node implementation is not a client DB adapter.
import { createHash, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const LIMIT = 16 * 1024 * 1024;
const ROWS = 100_000;
const MAX_EPOCH = 253402300799999; // 9999-12-31T23:59:59.999Z
const DAY = 86_400_000;
const RATING = /^[1-5wi]$/;
const HASH = /^[0-9a-f]{64}$/;
const EVENT = /^(?:[0-9a-f]{32}|[0-9a-f]{64})$/;
const WS = /[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/gu;
const TABLES = ['terms', 'sentences', 'rating_events', 'lookup_baselines', 'lookup_events',
  'reading_events', 'favorite_events', 'sentence_deletions'];
const invalid = (p, m) => { throw new TypeError(p + ': ' + m); };
const cmp = (a,b) => a < b ? -1 : a > b ? 1 : 0;
const own = (o,k) => Object.getOwnPropertyDescriptor(o,k);
const hash = (...parts) => {
  const h = createHash('sha256');
  for (const part of parts) {
    const bytes = Buffer.from(part, 'utf8');
    h.update(String(bytes.length) + ':');
    h.update(bytes);
  }
  return h.digest('hex');
};
function string(v, p, n, allowEmpty=false) {
  if (typeof v !== 'string' || v.length > n || (!allowEmpty && !v.trim()) ||
      /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/u.test(v) || !v.isWellFormed())
    return invalid(p,'invalid text');
  return v;
}
function integer(v,p,min=0,max=Number.MAX_SAFE_INTEGER) {
  if (!Number.isSafeInteger(v) || v < min || v > max) return invalid(p,'invalid integer');
  return v;
}
const nullable = (v,f) => v === null ? null : f(v);
const matches = (v,p,r) => typeof v === 'string' && r.exec(v)?.[0]===v ? v : invalid(p,'invalid identifier or value');
const at = (v,p) => nullable(v,x=>integer(x,p,0,MAX_EPOCH));
const bool = (v,p) => typeof v === 'boolean' ? v : invalid(p,'expected boolean');
const field = (name, fn) => [name, fn];
const id = field('id',(v,p)=>matches(v,p,HASH));
const eventId = field('id',(v,p)=>matches(v,p,EVENT));
const termIdField = field('term_id',(v,p)=>matches(v,p,HASH));
const sentenceIdField = field('sentence_id',(v,p)=>matches(v,p,HASH));
const atField = field('at_ms',at);
function record(v,p,fields) {
  const keys = fields.map(([k])=>k);
  if (v === null || typeof v !== 'object' || Array.isArray(v) ||
      ![Object.prototype,null].includes(Object.getPrototypeOf(v)) ||
      Reflect.ownKeys(v).length !== keys.length || !keys.every(k=> {
        const d=own(v,k); return d && d.enumerable && Object.hasOwn(d,'value');
      })) invalid(p,'unexpected or missing field');
  return Object.fromEntries(fields.map(([k,f])=>[k,f(v[k],p+'.'+k)]));
}
function arr(v,p,f) {
  if (!Array.isArray(v) || v.length > ROWS || Reflect.ownKeys(v).length !== v.length+1)
    invalid(p,'expected bounded dense array');
  const out=[];
  for (let i=0;i<v.length;i++) {
    const d=own(v,String(i)); if (!d || !d.enumerable || !Object.hasOwn(d,'value')) invalid(p,'invalid array member');
    out.push(f(d.value,p+'['+i+']'));
  }
  return out;
}
export function normalizeTerm(value) {
  return string(value,'term',1024).normalize('NFC').replace(/[A-Z\u00c0-\u00d6\u00d8-\u00de]/g,c=>String.fromCharCode(c.charCodeAt(0)+32)).replace(WS,' ').replace(/^ | $/g,'');
}
export function makeTerm(value) {
  const text = normalizeTerm(value);
  string(text,'term',1024);
  const kind = text.includes(' ') ? 'phrase':'word';
  return {id:hash('wd3/term',kind,text),kind,text};
}
export function makeSentence(term_id,text,source_title=null,created_at_ms=null) {
  matches(term_id,'term_id',HASH);
  text=string(text,'sentence.text',32768).normalize('NFC');
  if (source_title!==null) source_title=string(source_title,'source_title',1024).normalize('NFC');
  return {id:hash('wd3/sentence',term_id,text,source_title===null?'0':'1',source_title??''),
    term_id,text,source_title,created_at_ms:at(created_at_ms,'created_at_ms')};
}
export const newEventId = () => randomBytes(16).toString('hex');
// Payload parts are typed by the caller; all are wire strings in the field order specified in README.
export function legacyEventId(table,parts,ordinal) {
  if (!['rating_events','reading_events'].includes(table) || !Array.isArray(parts) ||
      !parts.every(x=>typeof x==='string'&&x.isWellFormed()) || !Number.isSafeInteger(ordinal) || ordinal<0)
    invalid('legacy','invalid historical key');
  return hash('wd3/legacy',table,...parts,String(ordinal));
}
function term(v,p) {
  const r=record(v,p,[id,field('kind',(v,p)=>matches(v,p,/^(?:word|phrase)$/)),
    field('text',(v,p)=>string(v,p,1024))]);
  if (JSON.stringify(r)!==JSON.stringify(makeTerm(r.text))) invalid(p,'term not canonical');
  return r;
}
function sentence(v,p) {
  const r=record(v,p,[id,termIdField,field('text',(v,p)=>string(v,p,32768)),
    field('source_title',(v,p)=>nullable(v,x=>string(x,p,1024))),field('created_at_ms',at)]);
  if (JSON.stringify(r)!==JSON.stringify(makeSentence(r.term_id,r.text,r.source_title,r.created_at_ms)))
    invalid(p,'sentence not canonical');
  return r;
}
function day(v,p) {
  matches(v,p,/^\d{4}-\d\d-\d\d$/);
  if (v.startsWith('0000') || Number.isNaN(Date.parse(v+'T00:00:00Z')) ||
      new Date(v+'T00:00:00Z').toISOString().slice(0,10)!==v) invalid(p,'invalid civil date');
  return v;
}
function reading(v,p) {
  const r=record(v,p,[eventId,atField,field('day',(v,p)=>nullable(v,x=>day(x,p))),
    field('utc_offset_min',(v,p)=>nullable(v,x=>integer(x,p,-840,840))),
    field('duration_ms',(v,p)=>integer(v,p,0,DAY)),
    field('chars_read',integer)]);
  if (!r.duration_ms && !r.chars_read) invalid(p,'empty reading activity');
  if (r.at_ms===null) {
    if (r.utc_offset_min!==null) invalid(p,'unknown instant cannot have timezone');
  } else {
    if (r.day===null || r.utc_offset_min===null) invalid(p,'known instant requires civil day and offset');
    const shifted=r.at_ms+r.utc_offset_min*60_000;
    const end=shifted+Math.max(r.duration_ms-1,0); // half-open interval; midnight boundary allowed.
    if (shifted<0 || end>MAX_EPOCH || Math.floor(shifted/DAY)!==Math.floor(end/DAY) ||
        new Date(shifted).toISOString().slice(0,10)!==r.day) invalid(p,'inconsistent civil day or unsplit segment');
  }
  return r;
}
const validators = {
  terms:term, sentences:sentence,
  rating_events:(v,p)=>{
    const r=record(v,p,[eventId,termIdField,atField,field('rating',(v,p)=>matches(v,p,RATING)),
      field('kind',(v,p)=>matches(v,p,/^(?:rating|review|snapshot)$/))]);
    if (r.kind==='snapshot' && r.id.length!==64) invalid(p,'snapshot requires historical id');
    return r;
  },
  lookup_baselines:(v,p)=>record(v,p,[termIdField,field('count',integer)]),
  lookup_events:(v,p)=>record(v,p,[eventId,termIdField,atField,field('count',(v,p)=>integer(v,p,1))]),
  reading_events:reading,
  favorite_events:(v,p)=>record(v,p,[eventId,sentenceIdField,atField,field('favorite',bool)]),
  sentence_deletions:(v,p)=>record(v,p,[sentenceIdField]),
};
const rowKey=(table,row)=>table==='lookup_baselines'?row.term_id:table==='sentence_deletions'?row.sentence_id:row.id;
export const empty = ()=>Object.fromEntries([['format_version',3],...TABLES.map(t=>[t,[]])]);
export function validate(doc) {
  const r=record(doc,'$',[
    field('format_version',(v,p)=>v===3?3:invalid(p,'only version 3 accepted')),
    ...TABLES.map(t=>field(t,(v,p)=>arr(v,p,validators[t])))
  ]);
  const terms=new Set(r.terms.map(x=>x.id)), sentences=new Set(r.sentences.map(x=>x.id));
  const dead=new Set(r.sentence_deletions.map(x=>x.sentence_id));
  const allEvents=new Set();
  for (const t of TABLES) {
    const keys=new Set();
    for (const row of r[t]) {
      const key=rowKey(t,row);
      if (keys.has(key)) invalid(t,'duplicate record');
      keys.add(key);
      if (t.endsWith('_events')) {
        if (allEvents.has(key)) invalid(t,'duplicate event id across tables');
        allEvents.add(key);
      }
      if (Object.hasOwn(row,'term_id')&&!terms.has(row.term_id)) invalid(t,'missing term');
      if (Object.hasOwn(row,'sentence_id')&&!sentences.has(row.sentence_id)&&!dead.has(row.sentence_id)) invalid(t,'missing sentence');
    }
    r[t].sort((a,b)=>cmp(rowKey(t,a),rowKey(t,b)));
  }
  // A tombstone is sufficient by itself, and no longer exports deleted text or favorite events.
  r.sentences=r.sentences.filter(x=>!dead.has(x.id));
  r.favorite_events=r.favorite_events.filter(x=>!dead.has(x.sentence_id));
  // Guard sum overflow even when every row individually fits a safe integer.
  lookupTotals(r); readingTotals(r);
  return r;
}
// Strict syntax parser: JSON.parse alone silently discards duplicate fields or rounds numbers.
export function parse(text) {
  if (typeof text!=='string'||Buffer.byteLength(text,'utf8')>LIMIT||!text.isWellFormed()) invalid('$','invalid or oversized JSON');
  let i=0;
  const ws=()=>{while(i<text.length&&/[\t\r\n ]/.test(text[i])) i++;};
  const bad=()=>invalid('$','malformed JSON');
  function str() {
    const start=i++;
    while(i<text.length) {
      const c=text[i++];
      if(c==='\\') i++;
      else if(c==='"') { try{return JSON.parse(text.slice(start,i));}catch{bad();} }
    }
    return bad();
  }
  function value(depth) {
    if(depth>12) invalid('$','nesting too deep');
    ws(); const c=text[i];
    if(c==='"') return str();
    if(c==='{') {
      i++; const obj=Object.create(null), seen=new Set(); ws();
      if(text[i]==='}') { i++; return obj; }
      while(i<text.length) {
        ws(); if(text[i]!=='"') bad();
        const k=str(); if(seen.has(k)) invalid('$','duplicate field');
        seen.add(k); ws(); if(text[i++]!==':') bad();
        obj[k]=value(depth+1); ws();
        const end=text[i++]; if(end==='}') return obj; if(end!==',') bad();
      }
      return bad();
    }
    if(c==='[') {
      i++; const list=[]; ws(); if(text[i]===']') {i++;return list;}
      while(i<text.length) {
        if(list.length>=ROWS) invalid('$','too many rows');
        list.push(value(depth+1)); ws(); const end=text[i++];
        if(end===']') return list; if(end!==',') bad();
      }
      return bad();
    }
    for(const [token,result] of [['null',null],['true',true],['false',false]]) {
      if(text.startsWith(token,i)){i+=token.length;return result;}
    }
    const n=/^-?(?:0|[1-9][0-9]*)/.exec(text.slice(i,i+32));
    if(!n) return bad();
    i+=n[0].length; const result=Number(n[0]);
    if(!Number.isSafeInteger(result)) invalid('$','unsafe integer');
    return result;
  }
  const doc=value(0); ws(); if(i!==text.length) bad();
  return validate(doc);
}
export function stringify(doc) {
  const result=JSON.stringify(validate(doc));
  if(Buffer.byteLength(result,'utf8')>LIMIT) invalid('$','oversized exchange');
  return result;
}
function add(a,b) {
  const n=a+b;if(!Number.isSafeInteger(n)) invalid('$','aggregate exceeds integer limit');
  return n;
}
export function lookupTotals(doc) {
  const rows=new Map(doc.lookup_baselines.map(r=>[r.term_id,r.count]));
  for(const r of doc.lookup_events) rows.set(r.term_id,add(rows.get(r.term_id)??0,r.count));
  return rows;
}
export function readingTotals(doc) {
  const rows=new Map();
  for(const r of doc.reading_events) {
    const row=rows.get(r.day)??{duration_ms:0,chars_read:0};
    rows.set(r.day,{duration_ms:add(row.duration_ms,r.duration_ms),chars_read:add(row.chars_read,r.chars_read)});
  }
  return rows;
}
const priority=r=>r.id.length===32?2:r.kind==='snapshot'?1:0;
const eventOrder=(a,b)=>cmp(a.at_ms??-1,b.at_ms??-1)||cmp(priority(a),priority(b))||cmp(a.id,b.id);
function winners(rows,key) {
  const result=new Map();
  for(const r of rows) {
    const old=result.get(r[key]);
    if(!old||eventOrder(r,old)>0) result.set(r[key],r);
  }
  return result;
}
export const currentRatings = doc=>winners(doc.rating_events,'term_id');
export const liveSentences = doc=>{
  const dead=new Set(doc.sentence_deletions.map(r=>r.sentence_id));
  const fav=winners(doc.favorite_events,'sentence_id');
  return doc.sentences.filter(r=>!dead.has(r.id)).map(r=>({...r,favorite:fav.get(r.id)?.favorite??false}));
};
export function merge(local,incoming) {
  const a=validate(local),b=validate(incoming),out=empty();
  for (const table of TABLES) {
    const map=new Map(a[table].map(r=>[rowKey(table,r),r]));
    for(const r of b[table]) {
      const key=rowKey(table,r),old=map.get(key);
      if(!old) map.set(key,r);
      else if(table==='lookup_baselines') map.set(key,{...old,count:Math.max(old.count,r.count)});
      else if(table==='sentences') {
        // Content is hash-addressed; historical/parallel creation time can vary.
        if(JSON.stringify({...old,created_at_ms:null})!==JSON.stringify({...r,created_at_ms:null}))
          invalid(table,'identity collision');
        const times=[old.created_at_ms,r.created_at_ms].filter(x=>x!==null);
        map.set(key,{...old,created_at_ms:times.length?Math.min(...times):null});
      }
      else if(JSON.stringify(old)!==JSON.stringify(r)) invalid(table,'identity collision');
    }
    out[table]=[...map.values()];
  }
  return validate(out);
}
if(process.argv[1]&&pathToFileURL(process.argv[1]).href===import.meta.url) {
  try {const files=process.argv.slice(2); if(!files.length) invalid('$','usage: learning-v3.mjs input.json [input2.json ...]');
    const doc=files.map(f=>parse(new TextDecoder('utf-8',{fatal:true}).decode(readFileSync(f)))).reduce(merge); console.log(stringify(doc));}
  catch(e){console.error(e.message);process.exitCode=1;}
}
