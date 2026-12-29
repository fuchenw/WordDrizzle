// Local legacy IndexedDB row shapes retained for migration and compatibility views.
// No JSON exchange reader or writer lives here.
import type { KnownWordStatus } from '../types';
export interface VocabEventRow {
  id:number; word_key:string; old_rating:KnownWordStatus|null; new_rating:KnownWordStatus;
  book_id:string|null; created_at:number;
}
export interface ReadingSessionRow {
  id:number; book_id:string; date_key:string; duration_sec:number; chars_read:number;
}
