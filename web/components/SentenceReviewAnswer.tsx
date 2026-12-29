import React,{useEffect,useState} from 'react';
import {loadDictionary} from '../services/dictionary';
import {loadStarDict,lookupStarDictDefinition} from '../services/stardict';
import {generateHeadwordCandidates} from '../services/lemmatizer';
import {AVAILABLE_STARDICTS} from '../constants';

// On explicit reveal, use the saved definition or the current local dictionary.
// V3 doesn't transfer a dictionary; an absent definition is an honest empty state.
export default function SentenceReviewAnswer({word,translation,dictId}:{word:string;translation?:string;dictId:string}){
  const [definition,setDefinition]=useState<string|undefined>(translation||undefined);
  useEffect(()=>{
    let current=true;
    setDefinition(translation||undefined);
    if(translation)return;
    void (async()=>{
      try{
        const dictionary=await loadDictionary();
        const keys=word.includes(' ')?[word]:[word,...generateHeadwordCandidates(word)];
        for(const key of keys)if(Object.hasOwn(dictionary,key)&&dictionary[key].definition){
          if(current)setDefinition(dictionary[key].definition);return;
        }
        const entry=AVAILABLE_STARDICTS.find(value=>value.id===dictId);
        if(entry){
          await loadStarDict(entry);
          const value=await lookupStarDictDefinition(entry,word,{allowFallback:!word.includes(' ')});
          if(current)setDefinition(value??'');return;
        }
      }catch{/* Optional local dictionary unavailable. */}
      if(current)setDefinition('');
    })();
    return()=>{current=false;};
  },[word,translation,dictId]);
  return <p className="my-3 whitespace-pre-wrap" data-review-definition role="status">
    {definition===undefined?'Looking up local definition…':definition||'No local definition available.'}
  </p>;
}
