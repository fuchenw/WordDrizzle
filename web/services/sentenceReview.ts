import { makeTerm, normalizeTerm, type Sentence } from './learning';
import { generateHeadwordCandidates } from './lemmatizer';

const fold = (value:string) => value.normalize('NFC')
  .replace(/[A-Z\u00c0-\u00d6\u00d8-\u00de]/g,c=>String.fromCharCode(c.charCodeAt(0)+32))
  .replace(/[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/g,' ');
export function sentenceContainsTerm(word:string,text:string):boolean {
  let term:string;
  try{term=normalizeTerm(word);}catch{return false;}
  if(term.includes(' ')){
    const escaped=term.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');
    return new RegExp('(^|[^\\p{L}\\p{N}_])'+escaped+'($|[^\\p{L}\\p{N}_])','u').test(fold(text));
  }
  // Morphological candidates match saved lemmas, without substring guesses
  // (e.g. cat is not a target in catalogue; dogs can prompt dog).
  for(const token of text.normalize('NFC').match(/[\p{L}\p{N}]+(?:['’_-][\p{L}\p{N}]+)*/gu)??[]){
    try{
      if(normalizeTerm(token)===term||generateHeadwordCandidates(token).some(value=>normalizeTerm(value)===term))return true;
    }catch{/* Invalid/oversized token isn't a target. */}
  }
  return false;
}
// Pick from live corpus records only; no legacy concatenated context, fallback
// synthetic sentence, title-based association or CFI lookup is needed for review.
export function selectReviewSentence(word:string,cards:readonly Sentence[],deleted:ReadonlySet<string>,favorites:ReadonlySet<string>=new Set()):Sentence|undefined {
  let termId:string;try{termId=makeTerm(word).id;}catch{return undefined;}
  return cards.filter(card=>card.term_id===termId&&!deleted.has(card.id)&&sentenceContainsTerm(word,card.text)).sort((a,b)=>
    Number(favorites.has(b.id))-Number(favorites.has(a.id)) ||
    (b.created_at_ms??-1)-(a.created_at_ms??-1) || (a.id<b.id?-1:a.id>b.id?1:0)
  )[0];
}
