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
int main(int argc,char **argv){
 @autoreleasepool {
  if(argc!=2&&argc!=3)return fail(@"usage: V3RoundtripHarness fixture-directory | a.json b.json");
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
