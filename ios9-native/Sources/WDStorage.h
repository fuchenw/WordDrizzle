#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Posted on any thread when the verified dictionary catalog or active selection
// changes (e.g. after a Wi-Fi upload). Listeners invalidate lazily and never
// close SQLite handles from another thread.
extern NSString * const WDDictionaryCatalogChangedNotification;

// One reader instance per open book. Keep its SQLite handles on the creating thread.
@interface WDStorage : NSObject

@property(nonatomic, readonly, copy) NSString *title;
@property(nonatomic, readonly, copy) NSString *bookID;
@property(nonatomic, readonly, copy, nullable) NSURL *bookURL;
@property(nonatomic, readonly) BOOL canSaveState;

// Detached full v2 rows for the whole library (including lookup_count and all five
// extension arrays, even when empty), not just the current book. Each call opens and
// closes its own state connection. Missing records never mean delete.
// Keep this exact snapshot for the compare-and-apply step, after saving its backup.
+ (nullable NSDictionary *)stateSnapshotWithError:(NSError * _Nullable * _Nullable)error;
// Same v2 vocabulary rows without loading unrelated history into the review UI.
+ (nullable NSArray<NSDictionary *> *)vocabularyWithError:(NSError * _Nullable * _Nullable)error;
+ (BOOL)applyState:(NSDictionary *)merged
       ifUnchanged:(NSDictionary *)baseline
             error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)updateRating:(NSString *)rating
             forWord:(NSString *)key
               error:(NSError * _Nullable * _Nullable)error;
// V3 learning-only detached data; local_locations returned only by corpus API.
+ (nullable NSDictionary *)learningSnapshotWithError:(NSError **)error;
+ (nullable NSArray *)learningSentencesForWord:(NSString *)word error:(NSError **)error;
+ (BOOL)setLearningSentenceID:(NSString *)identifier favorite:(BOOL)favorite error:(NSError **)error;
+ (BOOL)deleteLearningSentenceID:(NSString *)identifier error:(NSError **)error;
+ (BOOL)updateLearningReviewRating:(NSString *)rating forWord:(NSString *)word error:(NSError **)error;
// Lightweight in-memory SRS helpers based on existing v2 vocab fields
// (rating, lookup_count, updated_at in Unix milliseconds). No schema changes.
// Returns 0 for ratings outside 1–4 (e.g. 5/w/i).
+ (NSTimeInterval)srsIntervalSecondsForRating:(NSString *)rating lookupCount:(NSUInteger)lookupCount;
// now is Unix seconds. Returns negative value if excluded (5/w/i) or not yet due;
// returns >= 0 (seconds overdue) when due for review.
+ (NSTimeInterval)srsOverdueSecondsForVocabRow:(NSDictionary *)row now:(NSTimeInterval)now;
+ (BOOL)isVocabRowDueForReview:(NSDictionary *)row now:(NSTimeInterval)now;

// Independent immutable snapshot for a worker. Counts are in 1–5/w/i order.
// seconds, total, mastered (5), streak, distribution and 90 local days ending
// today (oldest first); each day includes date, seconds, chars and distribution.
+ (nullable NSDictionary *)statisticsWithError:(NSError * _Nullable * _Nullable)error;

// A refresh may run on a serial worker; only immutable metadata crosses threads.
// Rows: title, author, chapterCount, bookID, bookURL (absent for sample), and
// chapterIndex/updatedAt when valid progress exists. Folder errors may accompany a fallback.
// A catalog row can also include progressFraction and vocabRate (both 0…1),
// coverCached, coverAssetID (imported V4 books), and folderID. Missing or unresolved folder IDs belong to the root.
+ (NSArray<NSDictionary<NSString *, id> *> *)bookCatalogWithError:(NSError * _Nullable * _Nullable)error;
// Scan books/ root and valid direct subdirectories for a verified book with
// the given 64-char hex bookID. Returns the canonical file URL or nil.
+ (nullable NSURL *)existingBookURLForBookID:(NSString *)bookID;

// Shelf worker only. Fresh, bounded sample per explicit request, never a full-book
// claim. Returns English token count, candidate count and the durable 0…1 rate.
+ (nullable NSDictionary *)estimateBookID:(NSString *)bookID
                                 bookURL:(nullable NSURL *)bookURL
                               cancelled:(BOOL (^)(void))cancelled
                                   error:(NSError * _Nullable * _Nullable)error;
// Validate a private, staged direct child of NSTemporaryDirectory, never publish it.
+ (BOOL)validateWiFiDictionaryAtURL:(NSURL *)url;

// Folder rows: folderID, name, sortOrder. Use IDs, not display names, for edits.
// Shelf operations have their own state connection. nil folderID moves a book
// to the root; nil bookURL must match the bundled sample's bookID.
+ (nullable NSArray<NSDictionary<NSString *, id> *> *)shelfFoldersWithError:(NSError * _Nullable * _Nullable)error;
+ (BOOL)createFolderNamed:(NSString *)name error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)renameFolderID:(NSString *)folderID name:(NSString *)name error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)deleteFolderID:(NSString *)folderID error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)moveBookID:(NSString *)bookID
           bookURL:(nullable NSURL *)bookURL
        toFolderID:(nullable NSString *)folderID
             error:(NSError * _Nullable * _Nullable)error;
// Permanently remove a verified external book file under books/ root or a valid
// direct subdirectory, and delete its book_meta row while keeping learned vocab
// and review history intact. Never deletes the bundled sample book.
+ (BOOL)deleteBookID:(NSString *)bookID
             bookURL:(NSURL *)bookURL
               error:(NSError * _Nullable * _Nullable)error;

- (nullable instancetype)initWithBookURL:(nullable NSURL *)bookURL
                                  error:(NSError * _Nullable * _Nullable)error NS_DESIGNATED_INITIALIZER;
- (nullable instancetype)initWithError:(NSError * _Nullable * _Nullable)error;
- (instancetype)init NS_UNAVAILABLE;

// Results use the schema v1 column names; empty means no result or a read error.
- (NSArray<NSDictionary<NSString *, id> *> *)chapters;
- (NSArray<NSDictionary<NSString *, id> *> *)paragraphsForChapterID:(NSInteger)chapterID;

// Independent read-only handle for a worker. Literal, case-insensitive,
// at most 100 hits: chapter_index, title, char_offset (UTF-16), context.
+ (nullable NSArray<NSDictionary *> *)searchBookID:(NSString *)bookID
                                         bookURL:(nullable NSURL *)bookURL
                                           query:(NSString *)query;
// Returns this book's navigable bookmark_id, chapter_id, char_offset, title, note.
- (NSArray<NSDictionary *> *)bookmarks;
- (BOOL)addBookmarkAtChapterID:(NSInteger)chapterID charOffset:(NSUInteger)offset note:(nullable NSString *)note;
- (BOOL)removeBookmarkID:(NSString *)bookmarkID;
// Local device preferences only. Verified external sources, legacy root first.
// Rows expose dictionaryID and title, never a URL. Empty catalog = book only;
// otherwise missing/stale selections default to the first verified dictionary.
+ (NSArray<NSDictionary<NSString *, id> *> *)dictionaryCatalog;
+ (nullable NSString *)briefDictionaryIDForCatalog:(NSArray *)catalog;
+ (NSArray<NSString *> *)detailDictionaryIDsForCatalog:(NSArray *)catalog;
+ (void)setBriefDictionaryID:(NSString *)dictionaryID;
+ (void)setDetailDictionaryIDs:(NSArray<NSString *> *)dictionaryIDs;
+ (void)notifyDictionaryCatalogChanged;

// Returns matches in detail preference order, with dictionaryID/dictionaryTitle.
// Shared detail_text can contain untrusted HTML; book-local results keep detail_json.
// A miss across all selected sources falls back to the book dictionary.
- (NSArray<NSDictionary<NSString *, id> *> *)definitionsForWord:(NSString *)word;
// For visible-word decoration only; does not read the detailed definition column.
- (nullable NSDictionary<NSString *, id> *)summaryForWord:(NSString *)word;
// Read-only brief definitions for CSV export (active brief dictionary with frequency.json fallback).
+ (NSDictionary<NSString *, NSString *> *)briefDefinitionsForWords:(NSArray<NSString *> *)words;
// Normalized exact key followed by offline English base-form candidates.
// Phrases containing spaces are never stripped or lemmatized.
+ (NSArray<NSString *> *)headwordCandidatesForWord:(NSString *)word;

// Optional standalone frequency table at Documents/WordDrizzle/frequency.json
// (max 32 MiB). An active table owns all ranks, including misses.
+ (nullable NSNumber *)frequencyRankForWord:(NSString *)word;
+ (BOOL)hasFrequencyTable;
+ (NSDictionary<NSString *, id> *)frequencyTableStatus;
+ (BOOL)validateFrequencyJSONAtURL:(NSURL *)url
                             count:(NSUInteger * _Nullable)count
                             error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)installFrequencyJSONFromURL:(NSURL *)url
                              error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)removeFrequencyJSONWithError:(NSError * _Nullable * _Nullable)error;
+ (void)reloadFrequencyTable;

// Optional illustrations: read just placement metadata on the reader's thread.
// The media worker reopens the verified content file read-only on its own thread.
- (NSArray<NSDictionary *> *)assetPlacementsForChapterID:(NSInteger)chapterID;
+ (nullable NSData *)assetDataWithID:(NSString *)assetID bookID:(NSString *)bookID bookURL:(NSURL *)bookURL;

- (nullable NSString *)ratingForWord:(NSString *)word;
// Explicit lookup only, never inline decoration. Unrated counts remain local
// until the word first receives a real rating, including via import.
- (BOOL)recordLookupForWord:(NSString *)word;
// Reader-owned index. Refresh after returning from an import or vocabulary review.
- (NSDictionary<NSString *, NSArray<NSDictionary *> *> *)phraseIndex;
- (void)invalidatePhraseIndex;
- (NSDictionary<NSString *, NSString *> *)ratingsForPhraseKeys:(NSArray<NSString *> *)keys includeHiddenRatings:(BOOL)includeHiddenRatings;
- (BOOL)saveRating:(NSString *)rating
           forWord:(NSString *)word
   contextSentence:(nullable NSString *)contextSentence
         chapterID:(NSInteger)chapterID
        charOffset:(NSUInteger)charOffset;
// Foreground reading deltas only. Splits local midnights in one transaction;
// immutable slices aggregate by date, retaining the v2 sync history contract.
- (BOOL)recordReadingAtDate:(NSDate *)start durationSeconds:(NSUInteger)seconds characterCount:(NSUInteger)characters;
// The paragraph index is derived from the chapter-relative UTF-16 offset, not a screen page.
- (nullable NSDictionary<NSString *, id> *)readingProgress;
- (BOOL)saveReadingProgressForChapterID:(NSInteger)chapterID charOffset:(NSUInteger)charOffset;

@end

NS_ASSUME_NONNULL_END
