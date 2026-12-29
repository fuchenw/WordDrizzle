#import <Foundation/Foundation.h>
#import <sqlite3.h>
NS_ASSUME_NONNULL_BEGIN
// The caller owns the connection and thread. Prepare acquires its own write
// transaction; event insertion is called within the legacy writer transaction.
BOOL WDLearningPrepare(sqlite3 *db);
// Caller holds BEGIN IMMEDIATE; returns relative path of verified full backup.
NSString * _Nullable WDLearningBackup(sqlite3 *db);
BOOL WDLearningReplace(sqlite3 *db, NSDictionary *document);
NSDictionary * _Nullable WDLearningSnapshot(sqlite3 *db);
NSDictionary * _Nullable WDLearningTerm(NSString *word);
NSString * _Nullable WDLearningHash(NSArray<NSString *> *parts);
BOOL WDLearningRecordLookup(sqlite3 *db, NSString *word, sqlite3_int64 stamp);
BOOL WDLearningRecordRating(sqlite3 *db, NSString *word, NSString *rating, NSString *kind,
                            sqlite3_int64 stamp, NSString * _Nullable sentence, NSString * _Nullable title,
                            NSString * _Nullable bookID, NSInteger chapter, NSUInteger offset);
BOOL WDLearningRecordReading(sqlite3 *db, NSDate *start, NSUInteger seconds, NSUInteger characters, NSTimeZone *zone);
NSArray * _Nullable WDLearningCorpusTerms(sqlite3 *db);
BOOL WDLearningHasTerm(sqlite3 *db,NSString *word);
NSArray * _Nullable WDLearningMatchingTermIDs(sqlite3 *db,NSString *query);
NSArray * _Nullable WDLearningSentences(sqlite3 *db, NSString *word);
BOOL WDLearningFavorite(sqlite3 *db, NSString *sentenceID, BOOL favorite, sqlite3_int64 stamp);
BOOL WDLearningDeleteSentence(sqlite3 *db, NSString *sentenceID);
NS_ASSUME_NONNULL_END
