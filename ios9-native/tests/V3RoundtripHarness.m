// Exact production codec + native SQLite writer; no UIKit or private data.
// Usage: V3RoundtripHarness <shared/fixtures> OR <device-a.json> <device-b.json>.
#import <Foundation/Foundation.h>
#import "../Sources/WDV3Exchange.h"
#import "../Sources/WDLearningStore.h"
#import <sqlite3.h>

static int fail(NSString *text){fprintf(stderr,"%s\n",text.UTF8String);return 1;}
static NSDictionary *readDoc(NSString *path){
 NSError *e=nil;NSDictionary *d=WDV3Parse([NSData dataWithContentsOfFile:path],&e);
 if(!d)fprintf(stderr,"V3 parse: %s\n",e.localizedDescription.UTF8String);return d;
}
static BOOL exerciseDatabase(NSDictionary *merged){
 NSString *folder=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
 NSFileManager *fm=NSFileManager.defaultManager;
 if(![fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:NULL])return NO;
 NSString *path=[folder stringByAppendingPathComponent:@"fixture.sqlite"];
 sqlite3 *db=NULL;BOOL ok=sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK;
 const char *legacy=
 "PRAGMA application_id=1464095572;PRAGMA user_version=1;"
 "CREATE TABLE vocab(word_key TEXT PRIMARY KEY,rating TEXT NOT NULL,context_sentence TEXT,book_id TEXT,chapter_index INTEGER,char_offset INTEGER,updated_at INTEGER NOT NULL,lookup_count INTEGER DEFAULT 0,book_title TEXT);"
 "CREATE TABLE vocab_events(id INTEGER PRIMARY KEY,word_key TEXT,new_rating TEXT,created_at INTEGER);"
 "CREATE TABLE pending_lookups(word_key TEXT PRIMARY KEY,lookup_count INTEGER);"
 "CREATE TABLE reading_sessions(id INTEGER PRIMARY KEY,date_key TEXT,duration_sec INTEGER,chars_read INTEGER);"
 "CREATE TABLE reading_progress(book_id TEXT,anchor INTEGER);INSERT INTO reading_progress VALUES('local-book',9);"
 "CREATE TABLE bookmarks(bookmark_id TEXT,anchor INTEGER);INSERT INTO bookmarks VALUES('local-mark',7);"
 "CREATE TABLE folders(folder_id TEXT);CREATE TABLE book_meta(book_id TEXT);";
 ok=ok&&sqlite3_exec(db,legacy,NULL,NULL,NULL)==SQLITE_OK&&WDLearningPrepare(db)&&
    sqlite3_exec(db,"BEGIN IMMEDIATE",NULL,NULL,NULL)==SQLITE_OK&&WDLearningBackup(db)!=nil&&
    WDLearningReplace(db,merged)&&sqlite3_exec(db,"COMMIT",NULL,NULL,NULL)==SQLITE_OK;
 sqlite3_close(db);db=NULL;
 ok=ok&&sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK&&
    [WDV3Validate(WDLearningSnapshot(db),NULL) isEqual:merged];
 sqlite3_stmt *s=NULL;
 ok=ok&&sqlite3_prepare_v2(db,"SELECT (SELECT anchor FROM reading_progress),(SELECT anchor FROM bookmarks)",-1,&s,NULL)==SQLITE_OK&&
    sqlite3_step(s)==SQLITE_ROW&&sqlite3_column_int(s,0)==9&&sqlite3_column_int(s,1)==7;
 sqlite3_finalize(s);sqlite3_close(db);
 // Only remove this UUID-named synthetic directory.
 [fm removeItemAtPath:folder error:NULL];
 return ok;
}
// 13: Generate actual native-side records with the production store, then
// merge a real Web download in a fresh, disposable native database.
static const sqlite3_int64 stamp=1798559999000LL;
static BOOL execSQL(sqlite3 *db,const char *sql){return sqlite3_exec(db,sql,NULL,NULL,NULL)==SQLITE_OK;}
static NSDictionary *snapshot(sqlite3 *db){return WDV3Validate(WDLearningSnapshot(db),NULL);}
static BOOL localRows(sqlite3 *db){
 sqlite3_stmt *s=NULL;BOOL ok=sqlite3_prepare_v2(db,"SELECT (SELECT anchor FROM reading_progress),(SELECT anchor FROM bookmarks),(SELECT book_id FROM book_meta),(SELECT folder_id FROM folders)",-1,&s,NULL)==SQLITE_OK&&sqlite3_step(s)==SQLITE_ROW&&
  sqlite3_column_int(s,0)==9&&sqlite3_column_int(s,1)==7&&
  sqlite3_column_text(s,2)&&[[NSString stringWithUTF8String:(const char *)sqlite3_column_text(s,2)] isEqual:@"local-only-native-book"]&&
  sqlite3_column_text(s,3)&&[[NSString stringWithUTF8String:(const char *)sqlite3_column_text(s,3)] isEqual:@"local-only-native-folder"];
 sqlite3_finalize(s);return ok;
}
static BOOL initLegacy(sqlite3 *db){
 const char *sql=
 "PRAGMA application_id=1464095572;PRAGMA user_version=1;"
 "CREATE TABLE vocab(word_key TEXT PRIMARY KEY,rating TEXT NOT NULL,context_sentence TEXT,book_id TEXT,chapter_index INTEGER,char_offset INTEGER,updated_at INTEGER NOT NULL,lookup_count INTEGER DEFAULT 0,book_title TEXT);"
 "CREATE TABLE vocab_events(id INTEGER PRIMARY KEY,word_key TEXT,new_rating TEXT,created_at INTEGER);"
 "CREATE TABLE pending_lookups(word_key TEXT PRIMARY KEY,lookup_count INTEGER);"
 "CREATE TABLE reading_sessions(id INTEGER PRIMARY KEY,date_key TEXT,duration_sec INTEGER,chars_read INTEGER);"
 "CREATE TABLE reading_progress(book_id TEXT,anchor INTEGER);INSERT INTO reading_progress VALUES('local-only-native-book',9);"
 "CREATE TABLE bookmarks(bookmark_id TEXT,anchor INTEGER);INSERT INTO bookmarks VALUES('local-only-native-mark',7);"
 "CREATE TABLE folders(folder_id TEXT);INSERT INTO folders VALUES('local-only-native-folder');"
 "CREATE TABLE book_meta(book_id TEXT);INSERT INTO book_meta VALUES('local-only-native-book');"
 "INSERT INTO vocab(word_key,rating,context_sentence,updated_at,lookup_count) VALUES('legacy-shared','2','Shared sentence.',1798559999000,5);"
 "INSERT INTO vocab_events VALUES(1,'legacy-shared','2',1798559999000);"
 "INSERT INTO vocab_events VALUES(2,'native-only-legacy','3',1798559998000);"
 "INSERT INTO vocab(word_key,rating,context_sentence,updated_at,lookup_count) VALUES('delete-web','2','Web deletes this.',1798559999000,0);"
 "INSERT INTO vocab_events VALUES(3,'delete-web','2',1798559999000);"
 "INSERT INTO pending_lookups VALUES('legacy-shared',4);"
 "INSERT INTO reading_sessions VALUES(1,'2026-12-28',60,20);";
 return execSQL(db,sql)&&WDLearningPrepare(db);
}
static BOOL saveDocument(NSDictionary *doc,NSString *folder,NSString *name){
 NSData *data=[NSJSONSerialization dataWithJSONObject:doc options:0 error:NULL];
 NSString *path=[folder stringByAppendingPathComponent:name];
 return data&&[WDV3Parse(data,NULL) isEqual:doc]&&![NSFileManager.defaultManager fileExistsAtPath:path]&&[data writeToFile:path atomically:YES];
}
static NSDictionary *mergedDoc(NSDictionary *a,NSDictionary *b){return WDV3Plan(a,b,NULL)[@"merged"];}
static BOOL applySynthetic(sqlite3 *db,NSDictionary *incoming,BOOL failWrite){
 NSDictionary *before=snapshot(db),*after=mergedDoc(before,incoming);if(!before||!after)return NO;
 if(!execSQL(db,"BEGIN IMMEDIATE"))return NO;
 NSString *backup=WDLearningBackup(db);
 const char *filename=sqlite3_db_filename(db,"main");
 NSString *folder=[[NSString stringWithUTF8String:filename] stringByDeletingLastPathComponent];
 sqlite3 *copy=NULL;BOOL ok=backup&&sqlite3_open_v2([folder stringByAppendingPathComponent:backup].fileSystemRepresentation,&copy,SQLITE_OPEN_READONLY,NULL)==SQLITE_OK&&
  [snapshot(copy) isEqual:before]&&localRows(copy);
 if(copy)sqlite3_close(copy);
 if(ok&&failWrite)ok=execSQL(db,"CREATE TEMP TRIGGER fixture_abort BEFORE INSERT ON wd3_rating_events BEGIN SELECT RAISE(ABORT,'fixture failure'); END");
 if(ok){
  BOOL wrote=WDLearningReplace(db,after);
  if(failWrite){
   BOOL rollback=execSQL(db,"ROLLBACK");
   // Trigger was transactional, therefore rollback also removes it.
   return !wrote&&rollback&&[snapshot(db) isEqual:before]&&localRows(db);
  }
  ok=wrote&&[snapshot(db) isEqual:after]&&localRows(db)&&execSQL(db,"COMMIT");
 }
 if(!ok)execSQL(db,"ROLLBACK");return ok;
}
static BOOL seedNative(sqlite3 *db){
 if(!execSQL(db,"BEGIN IMMEDIATE"))return NO;
 NSString *localBook=[@"" stringByPaddingToLength:64 withString:@"b" startingAtIndex:0];
 NSDictionary *term=WDLearningTerm(@"legacy-shared");
 NSString *shared=WDLearningHash(@[@"wd3/sentence",term[@"id"],@"Shared sentence.",@"0",@""]);
 NSString *webDeletes=WDLearningHash(@[@"wd3/sentence",WDLearningTerm(@"delete-web")[@"id"],@"Web deletes this.",@"0",@""]);
 BOOL ok=shared&&webDeletes&&WDLearningFavorite(db,webDeletes,YES,stamp)&&WDLearningRecordLookup(db,@"legacy-shared",stamp)&&
  WDLearningRecordRating(db,@"legacy-shared",@"1",@"review",stamp,@"Shared sentence.",nil,localBook,0,0)&&
  WDLearningFavorite(db,shared,YES,stamp)&&WDLearningDeleteSentence(db,shared)&&
  WDLearningRecordLookup(db,@"dog",stamp)&&
  WDLearningRecordRating(db,@"dog",@"1",@"rating",stamp,@"Native dog survives.",@"Native synthetic",localBook,1,4)&&
  WDLearningRecordRating(db,@"native-only",@"4",@"rating",stamp,@"Native survives.",nil,nil,0,0)&&
  WDLearningRecordRating(db,@"native-only",@"5",@"review",stamp+1,nil,nil,nil,0,0)&&
  WDLearningRecordReading(db,[NSDate dateWithTimeIntervalSince1970:1798559999.0],2,7,[NSTimeZone timeZoneForSecondsFromGMT:28800]);
 ok=ok&&execSQL(db,"COMMIT");if(!ok)execSQL(db,"ROLLBACK");return ok;
}
static NSDictionary *offlineSeed(NSString *web,NSString *folder){
 NSDictionary *incoming=readDoc(web);if(!incoming)return nil;
 NSFileManager *fm=NSFileManager.defaultManager;
 // Only an entirely new directory is accepted; never point this tool at app data.
 if([fm fileExistsAtPath:folder]||![fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:NULL])return nil;
 NSString *path=[folder stringByAppendingPathComponent:@"synthetic.sqlite"];
 sqlite3 *db=NULL;BOOL ok=sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK&&initLegacy(db)&&seedNative(db);
 NSDictionary *before=ok?snapshot(db):nil;
 ok=ok&&before&&saveDocument(before,folder,@"actual-ios-before.json");
 NSDictionary *expected=ok?mergedDoc(before,incoming):nil;
 NSDictionary *reverse=ok?mergedDoc(incoming,before):nil;
 ok=ok&&expected&&[expected isEqual:reverse]&&applySynthetic(db,incoming,YES)&&applySynthetic(db,incoming,NO)&&applySynthetic(db,incoming,NO);
 if(db)sqlite3_close(db);db=NULL;
 ok=ok&&sqlite3_open(path.fileSystemRepresentation,&db)==SQLITE_OK&&[snapshot(db) isEqual:expected]&&localRows(db);
 if(ok)ok=saveDocument(snapshot(db),folder,@"actual-ios-after-web.json");
 if(db)sqlite3_close(db);
 return ok?expected:nil;
}
static NSDictionary *continueNative(NSString *folder,NSString *web){
 // Only a directory created by --offline-seed (own fixture marker and SQLite).
 NSString *marker=[folder stringByAppendingPathComponent:@"actual-ios-before.json"];
 NSString *fixture=[folder stringByAppendingPathComponent:@"synthetic.sqlite"];
 NSDictionary *before=readDoc(marker),*incoming=readDoc(web);
 if(!before||!incoming||![NSFileManager.defaultManager fileExistsAtPath:fixture])return nil;
 sqlite3 *db=NULL;BOOL ok=sqlite3_open_v2(fixture.fileSystemRepresentation,&db,SQLITE_OPEN_READWRITE,NULL)==SQLITE_OK&&localRows(db);
 NSDictionary *current=ok?snapshot(db):nil;
 NSDictionary *expected=current?mergedDoc(current,incoming):nil;
 ok=ok&&expected&&applySynthetic(db,incoming,NO)&&applySynthetic(db,incoming,NO);
 if(db)sqlite3_close(db);db=NULL;
 ok=ok&&sqlite3_open_v2(fixture.fileSystemRepresentation,&db,SQLITE_OPEN_READONLY,NULL)==SQLITE_OK&&[snapshot(db) isEqual:expected]&&localRows(db)&&saveDocument(snapshot(db),folder,@"actual-ios-after-return.json");
 if(db)sqlite3_close(db);
 return ok?expected:nil;
}
int main(int argc,char **argv){
 @autoreleasepool {
  if(argc==4&&[[NSString stringWithUTF8String:argv[1]] isEqual:@"--offline-seed"]){
   NSDictionary *result=offlineSeed([NSString stringWithUTF8String:argv[2]],[NSString stringWithUTF8String:argv[3]]);
   if(!result)return fail(@"offline-seed FAIL (use a new synthetic directory)");
   fprintf(stderr,"Native production seed, backup/rollback, merge/reopen PASS\n");return 0;
  }
  if(argc==4&&[[NSString stringWithUTF8String:argv[1]] isEqual:@"--return"]){
   if(!continueNative([NSString stringWithUTF8String:argv[2]],[NSString stringWithUTF8String:argv[3]]))return fail(@"return FAIL");
   fprintf(stderr,"Native actual Web return, repeat/reopen PASS\n");return 0;
  }
  if(argc!=2&&argc!=3)return fail(@"usage: V3RoundtripHarness fixture-directory | a.json b.json | --offline-seed actual-web.json new-directory | --return synthetic-directory actual-web-return.json");
  NSString *base=[NSString stringWithUTF8String:argv[1]],*first=base,*second;
  if(argc==2){first=[base stringByAppendingPathComponent:@"valid/device-a.json"];second=[base stringByAppendingPathComponent:@"valid/device-b.json"];}
  else second=[NSString stringWithUTF8String:argv[2]];
  NSDictionary *a=readDoc(first),*b=readDoc(second);if(!a||!b)return 1;
  NSDictionary *ab=WDV3Plan(a,b,NULL)[@"merged"],*ba=WDV3Plan(b,a,NULL)[@"merged"];
  if(!ab||![ab isEqual:ba]||![ab isEqual:WDV3Plan(ab,a,NULL)[@"merged"]]||![ab isEqual:WDV3Plan(ab,b,NULL)[@"merged"]])return fail(@"V3 convergence FAIL");
  if(argc==2){
   NSDictionary *gold=readDoc([base stringByAppendingPathComponent:@"valid/merged.json"]);
   if(![ab isEqual:gold])return fail(@"canonical golden FAIL");
   NSString *bad=[base stringByAppendingPathComponent:@"invalid"];
   NSArray *names=[NSFileManager.defaultManager contentsOfDirectoryAtPath:bad error:NULL];if(!names.count)return fail(@"no invalid fixtures");
   for(NSString *n in names)if(WDV3Parse([NSData dataWithContentsOfFile:[bad stringByAppendingPathComponent:n]],NULL))return fail(@"bad fixture accepted");
  }
  if(!exerciseDatabase(ab))return fail(@"SQLite real roundtrip FAIL");
  NSData *out=[NSJSONSerialization dataWithJSONObject:ab options:0 error:NULL];
  if(!out)return fail(@"export FAIL");fwrite(out.bytes,1,out.length,stdout);fputc('\n',stdout);return 0;
 }
}
