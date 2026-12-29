import ePub, { EpubCFI } from 'epubjs';
import { db } from './db';
import { bookContentHash } from './bookIdentity';
import { makeTerm, normalizeTerm, type Sentence } from './learning';
import { selectionText, extractSelectionContext } from './selection';
import { generateHeadwordCandidates } from './lemmatizer';
import type { Book } from '../types';

type Verified = { book:Book; cfi:string };
// Strictly validate the stored local row against the current bytes and the
// original, un-decorated EPUB document. Never resolve a title or text search.
export async function verifiedCorpusLocation(word:string, card:Sentence):Promise<Verified|null> {
  if(makeTerm(word).id!==card.term_id)return null;
  const actual=await db.sentences.get(card.id);
  if(!actual||actual.text!==card.text||await db.sentence_deletions.get(card.id))return null;
  const locations=await db.sentenceLocations.where('sentence_id').equals(card.id).toArray();
  for(const location of locations){
    if(!/^[a-f0-9]{64}$/.test(location.bookHash)||!location.cfi.startsWith('epubcfi('))continue;
    const book=await db.books.get(location.bookId);
    if(!book||await bookContentHash(book.data)!==location.bookHash)continue;
    let parsedBook:ReturnType<typeof ePub>|undefined;
    try{
      const cfi:any=new EpubCFI(location.cfi);
      if(!cfi.range||cfi.spinePos<0)continue;
      // Copy because zip parsers are permitted to retain the supplied buffer.
      parsedBook=ePub(book.data.slice(0));await parsedBook.opened;
      const range=await parsedBook.getRange(location.cfi);
      if(!range||range.collapsed||range.startContainer.nodeType!==3||range.endContainer.nodeType!==3)continue;
      // epub.js can repair malformed offsets. Do not accept such a repair.
      if(new EpubCFI(range,cfi.base).toString()!==location.cfi)continue;
      const selection={rangeCount:1,getRangeAt:()=>range,toString:()=>range.toString()} as unknown as Selection;
      const selected=selectionText(range.startContainer.ownerDocument!,selection);
      const term=makeTerm(word);
      if(normalizeTerm(selected)!==term.text &&
        (term.kind!=='word'||!generateHeadwordCandidates(selected).map(normalizeTerm).includes(term.text)))continue;
      const context=extractSelectionContext(range.startContainer.ownerDocument!,selection).normalize('NFC');
      if(context!==card.text)continue;
      return {book,cfi:location.cfi};
    }catch{/* Invalid or inaccessible source: keep the card, hide its jump. */}
    finally{parsedBook?.destroy();}
  }
  return null;
}

let background=Promise.resolve<unknown>(undefined);
// Expanded groups can contain many historical cards. Only one background
// source decode at a time; canceled/unmounted cards never start work.
export function queueCorpusVerification(word:string,card:Sentence,signal:AbortSignal) {
  const next=background.then(()=>signal.aborted?null:verifiedCorpusLocation(word,card));
  background=next.catch(()=>undefined);
  return next;
}
