import { useEffect, useRef } from 'react';
import { recordLearningReading } from './db';
import type { ReadingEvent } from './learning';
import { day } from './stats';

// Anonymous Web source. Never send a filename or a synthetic reading position.
const anonymous = '0'.repeat(64);
type ReadingPiece=Omit<ReadingEvent,'id'>;
export function splitLearningReading(start:number,end:number,chars:number,offsetAt=(t:number)=>-new Date(t).getTimezoneOffset()):ReadingPiece[] {
  if(end<=start)return [];
  const pieces:ReadingPiece[]=[];
  let cursor=start,remaining=chars;
  while(cursor<end) {
    const offset=offsetAt(cursor);
    const civil=new Date(cursor+offset*60000),day=civil.toISOString().slice(0,10);
    const midnight=Date.parse(day+'T00:00:00Z')+86400000-offset*60000;
    let stop=Math.min(end,midnight);
    // Probe offset changes (DST). Clock intervals are limited to two active minutes;
    // sampling in 1-minute steps also works when called on longer intervals.
    for(let t=cursor;t<stop;) {
      const probe=Math.min(t+60000,stop-1);
      if(offsetAt(probe)!==offset) {
        let lo=t,hi=probe;
        while(hi-lo>1){const mid=Math.floor((lo+hi)/2);if(offsetAt(mid)===offset)lo=mid;else hi=mid;}
        stop=hi;break;
      }
      if(probe===stop-1)break;
      t=probe;
    }
    const duration_ms=stop-cursor;
    const chars_read=stop===end?remaining:Math.floor(chars*duration_ms/(end-start));
    remaining-=chars_read;
    if(duration_ms||chars_read)pieces.push({at_ms:cursor,day,utc_offset_min:offset,duration_ms,chars_read});
    cursor=stop;
  }
  return pieces;
}
export function readingClock(
  write: (date: string, seconds: number, chars: number) => void,
  initiallyVisible: boolean, writeV3?: (piece:ReadingPiece)=>void
) {
  let last = Date.now(),
    cursor = last,
    chars = 0,
    visible = initiallyVisible;
  let remainder = 0;
  const flush = () => {
    const now = Date.now(),
      end = Math.min(now, last + 120000);
    if(visible && cursor<end && writeV3) {
      for(const piece of splitLearningReading(cursor,end,chars))writeV3(piece);
      chars=0;cursor=now;return;
    }
    if(writeV3) {cursor=now;return;}
    while (visible && cursor < end) {
      const date = new Date(cursor);
      const stop = Math.min(end, new Date(date.getFullYear(), date.getMonth(), date.getDate() + 1).getTime());
      const elapsed = stop - cursor + remainder;
      const duration_sec = Math.floor(elapsed / 1000);
      remainder = elapsed % 1000;
      if (duration_sec) {
        write(day(date), duration_sec, chars);
        chars = 0;
      }
      cursor = stop;
    }
    cursor = now;
  };
  const interact = (n = 0) => {
    if (!visible) return;
    if (Date.now() - last > 120000) flush();
    last = Date.now();
    chars += n;
  };
  return {
    flush,
    interact,
    visibility: (next: boolean) => {
      flush();
      visible = next;
      if (visible) last = Date.now();
    }
  };
}

export function useReading() {
  const activity = useRef((chars = 0) => {});
  useEffect(() => {
    // Append immutable V3 pieces and the transitional legacy stats projection.
    let legacyRemainder=0;
    const clock = readingClock(()=>{}, !document.hidden, piece => {
      const seconds=Math.floor((piece.duration_ms+legacyRemainder)/1000);
      legacyRemainder=(piece.duration_ms+legacyRemainder)%1000;
      void recordLearningReading(piece,{
        book_id:anonymous,date_key:piece.day,duration_sec:seconds,chars_read:piece.chars_read
      });
    });
    activity.current = clock.interact;
    const change = () => clock.visibility(!document.hidden);
    const flush = clock.flush;
    document.addEventListener('visibilitychange', change);
    window.addEventListener('pagehide', flush);
    const timer = setInterval(flush, 60000);
    return () => {
      clearInterval(timer);
      document.removeEventListener('visibilitychange', change);
      window.removeEventListener('pagehide', flush);
      flush();
    };
  }, []);
  return activity;
}
