import React,{useEffect,useState} from 'react';
import {useLiveQuery} from 'dexie-react-hooks';
import {db,setLearningFavorite,deleteLearningSentence} from '../services/db';
import {compareLearningEvents,type Sentence} from '../services/learning';
import {verifiedCorpusLocation,queueCorpusVerification} from '../services/corpus';
import {localVoice,speakCorpusSentence} from '../services/speech';
import type {Book,UserSettings} from '../types';

function Card({card,word,settings,onOpen}:{card:Sentence;word:string;settings:UserSettings;onOpen:(book:Book,cfi:string)=>void}){
  const favorite=useLiveQuery(async()=>{
    const events=await db.favorite_events.where('sentence_id').equals(card.id).toArray();
    return events.sort(compareLearningEvents).at(-1)?.favorite??false;
  },[card.id],false);
  const [busy,setBusy]=useState(false),[message,report]=useState(''),[canJump,setJump]=useState(false);
  const [voice,setVoice]=useState(()=>Boolean(localVoice(settings.speechAccent)));
  const bookKeys=useLiveQuery(()=>db.books.toCollection().primaryKeys(),[]);
  const locationKeys=useLiveQuery(()=>db.sentenceLocations.where('sentence_id').equals(card.id).primaryKeys(),[card.id]);
  const revision=JSON.stringify([bookKeys,locationKeys]);
  useEffect(()=>{
    const controller=new AbortController();setJump(false);
    if(bookKeys&&locationKeys?.length)
      void queueCorpusVerification(word,card,controller.signal).then(result=>{if(!controller.signal.aborted)setJump(Boolean(result));}).catch(()=>{});
    return()=>controller.abort();
  },[card.id,word,revision]);
  useEffect(()=>{
    const refresh=()=>setVoice(Boolean(localVoice(settings.speechAccent)));refresh();
    globalThis.speechSynthesis?.addEventListener?.('voiceschanged',refresh);
    return()=>globalThis.speechSynthesis?.removeEventListener?.('voiceschanged',refresh);
  },[settings.speechAccent]);
  async function mutate(deleting:boolean){
    if(busy)return;
    if(deleting&&!confirm('Delete this example permanently? Your vocabulary and rating stay.'))return;
    setBusy(true);report('');
    try{if(deleting)await deleteLearningSentence(card.id);else await setLearningFavorite(card.id,!favorite);}
    catch{report('Unable to save. Please retry.');}
    finally{setBusy(false);}
  }
  async function jump(){
    if(busy)return;
    setBusy(true);report('');
    try{
      const verified=await verifiedCorpusLocation(word,card);
      if(verified)onOpen(verified.book,verified.cfi);
      else{setJump(false);report('The local source or position is no longer available.');}
    }catch{setJump(false);report('The local source or position is no longer available.');}
    finally{setBusy(false);}
  }
  return <div data-corpus-card={card.id} className="border-t py-3">
    <p className="font-serif text-lg whitespace-pre-wrap">{card.text}</p>
    <small className="text-slate-500">Source: {card.source_title??'Not recorded'}</small>
    <div className="flex flex-wrap gap-3 text-sm mt-2">
      <button disabled={!voice} onClick={()=>{if(!speakCorpusSentence(card.text,settings))report('Local English voice unavailable');}}>▶ Sentence</button>
      {!voice&&<small>Local English voice unavailable</small>}
      <button disabled={busy} aria-pressed={favorite} onClick={()=>void mutate(false)}>{favorite?'★ Favorited':'☆ Favorite'}</button>
      <button disabled={busy} onClick={()=>void mutate(true)}>Delete example</button>
      {canJump&&<button disabled={busy} onClick={()=>void jump()}>Return to original ↗</button>}
    </div>
    {message&&<p role="status" className="text-sm">{message}</p>}
  </div>;
}
export default function CorpusExamples({cards,word,settings,openInitially=false,onOpen}:{cards:Sentence[];word:string;settings:UserSettings;openInitially?:boolean;onOpen:(book:Book,cfi:string)=>void}){
  const [open,setOpen]=useState(openInitially),[limit,more]=useState(20);
  if(!cards.length)return null;
  return <details open={open} onToggle={event=>setOpen(event.currentTarget.open)}>
    <summary>Examples</summary>
    {open&&<>
      <p className="text-sm text-slate-500">Saved: {cards.length}</p>
      {cards.slice(0,limit).map(card=><Card key={card.id} {...{card,word,settings,onOpen}}/>)}
      {cards.length>limit&&<button onClick={()=>more(limit+20)}>Show more examples</button>}
    </>}
  </details>;
}
