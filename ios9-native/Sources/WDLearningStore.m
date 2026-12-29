#import "WDLearningStore.h"
#import "WDV3Exchange.h"
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <math.h>
#import <stdlib.h>
#import <limits.h>

static const sqlite3_int64 WDL3Max = 9007199254740991LL, WDL3Epoch = 253402300799999LL;
static const sqlite3_int64 WDL3Day = 86400000LL;
static const char WDL3Schema[] =
    "CREATE TABLE wd3_meta(version INTEGER PRIMARY KEY NOT NULL CHECK(version=3));"
    "CREATE TABLE wd3_terms(id TEXT PRIMARY KEY NOT NULL,kind TEXT NOT NULL,text TEXT NOT NULL);"
    "CREATE TABLE wd3_sentences(id TEXT PRIMARY KEY NOT NULL,term_id TEXT NOT NULL,text TEXT NOT NULL,source_title TEXT,created_at_ms INTEGER);"
    "CREATE INDEX wd3_sentence_term ON wd3_sentences(term_id);"
    "CREATE TABLE wd3_rating_events(id TEXT PRIMARY KEY NOT NULL,term_id TEXT NOT NULL,at_ms INTEGER,rating TEXT NOT NULL,kind TEXT NOT NULL);"
    "CREATE INDEX wd3_rating_term ON wd3_rating_events(term_id,at_ms,id);"
    "CREATE TABLE wd3_lookup_baselines(term_id TEXT PRIMARY KEY NOT NULL,count INTEGER NOT NULL);"
    "CREATE TABLE wd3_lookup_events(id TEXT PRIMARY KEY NOT NULL,term_id TEXT NOT NULL,at_ms INTEGER,count INTEGER NOT NULL);"
    "CREATE INDEX wd3_lookup_term ON wd3_lookup_events(term_id);"
    "CREATE TABLE wd3_reading_events(id TEXT PRIMARY KEY NOT NULL,at_ms INTEGER,day TEXT,utc_offset_min INTEGER,duration_ms INTEGER NOT NULL,chars_read INTEGER NOT NULL);"
    "CREATE TABLE wd3_favorite_events(id TEXT PRIMARY KEY NOT NULL,sentence_id TEXT NOT NULL,at_ms INTEGER,favorite INTEGER NOT NULL CHECK(favorite IN(0,1)));"
    "CREATE INDEX wd3_favorite_sentence ON wd3_favorite_events(sentence_id,at_ms,id);"
    "CREATE TABLE wd3_sentence_deletions(sentence_id TEXT PRIMARY KEY NOT NULL);"
    // Local-only source details and historical ambiguities are never exported.
    "CREATE TABLE wd3_sentence_locations(sentence_id TEXT NOT NULL,book_id TEXT NOT NULL,chapter_index INTEGER NOT NULL,char_offset INTEGER NOT NULL,"
    "PRIMARY KEY(sentence_id,book_id,chapter_index,char_offset));"
    "CREATE TABLE wd3_legacy_context(word_key TEXT PRIMARY KEY NOT NULL,raw_text TEXT NOT NULL,source_title TEXT);";

static BOOL W3Exec(sqlite3 *db,const char *sql) {return sqlite3_exec(db,sql,NULL,NULL,NULL)==SQLITE_OK;}
static BOOL W3Bind(sqlite3_stmt *stmt,int i,id value) {
    if (value==NSNull.null) return sqlite3_bind_null(stmt,i)==SQLITE_OK;
    if ([value isKindOfClass:NSNumber.class]) return sqlite3_bind_int64(stmt,i,[value longLongValue])==SQLITE_OK;
    if (![value isKindOfClass:NSString.class]) return NO;
    NSData *bytes=[value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return bytes && bytes.length<=INT_MAX && sqlite3_bind_text(stmt,i,bytes.bytes,(int)bytes.length,SQLITE_TRANSIENT)==SQLITE_OK;
}
static BOOL W3Write(sqlite3 *db,const char *sql,NSArray *args) {
    sqlite3_stmt *stmt=NULL;
    BOOL ok=sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)==SQLITE_OK;
    for (NSUInteger i=0;ok&&i<args.count;i++) ok=W3Bind(stmt,(int)i+1,args[i]);
    ok=ok&&sqlite3_step(stmt)==SQLITE_DONE;
    sqlite3_finalize(stmt); return ok;
}
static NSArray *W3Rows(sqlite3 *db,const char *sql,NSArray *args) {
    sqlite3_stmt *stmt=NULL; NSMutableArray *rows=[NSMutableArray array];
    BOOL ok=sqlite3_prepare_v2(db,sql,-1,&stmt,NULL)==SQLITE_OK;
    for(NSUInteger i=0;ok&&i<args.count;i++) ok=W3Bind(stmt,(int)i+1,args[i]);
    int rc=SQLITE_ERROR;
    while(ok&&(rc=sqlite3_step(stmt))==SQLITE_ROW) {
        NSMutableDictionary *row=[NSMutableDictionary dictionary];
        for(int col=0;col<sqlite3_column_count(stmt);col++) {
            NSString *key=[NSString stringWithUTF8String:sqlite3_column_name(stmt,col)];
            id value=nil;
            int type=sqlite3_column_type(stmt,col);
            if(type==SQLITE_NULL) value=NSNull.null;
            else if(type==SQLITE_INTEGER) value=@(sqlite3_column_int64(stmt,col));
            else if(type==SQLITE_TEXT) value=[[NSString alloc] initWithBytes:sqlite3_column_text(stmt,col) length:sqlite3_column_bytes(stmt,col) encoding:NSUTF8StringEncoding];
            if(!key||!value){ok=NO;break;}
            row[key]=value;
        }
        if(ok) [rows addObject:row];
    }
    sqlite3_finalize(stmt); return ok&&rc==SQLITE_DONE ? rows : nil;
}
static NSString *W3Text(id x) {return [x isKindOfClass:NSString.class]?x:nil;}
static BOOL W3Integer(id x,sqlite3_int64 min,sqlite3_int64 max) {
    return [x isKindOfClass:NSNumber.class] && [x longLongValue]>=min && [x longLongValue]<=max;
}
static BOOL W3Space(unichar c) {
    return (c>=9&&c<=13)||c==32||c==0x85||c==0xa0||c==0x1680||(c>=0x2000&&c<=0x200a)||
      c==0x2028||c==0x2029||c==0x202f||c==0x205f||c==0x3000;
}
static NSString *W3ValidText(NSString *s,NSUInteger limit) {
    if(![s isKindOfClass:NSString.class]||!s.length||s.length>limit||![s dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO]) return nil;
    BOOL nonspace=NO;
    for(NSUInteger i=0;i<s.length;i++) {
        unichar c=[s characterAtIndex:i];
        if((c<32&&c!=9&&c!=10&&c!=13)||c==127) return nil;
        if((!W3Space(c)||c==0x85)&&c!=0xfeff) nonspace=YES;
    }
    return nonspace?[s precomposedStringWithCanonicalMapping]:nil;
}
static NSString *W3Hex(const unsigned char *data,NSUInteger length) {
    static const char digits[]="0123456789abcdef";
    char buffer[65];
    if(length>32) return nil;
    for(NSUInteger i=0;i<length;i++){buffer[i*2]=digits[data[i]>>4];buffer[i*2+1]=digits[data[i]&15];}
    buffer[length*2]=0;return [NSString stringWithUTF8String:buffer];
}
NSString *WDLearningHash(NSArray<NSString *> *parts) {
    CC_SHA256_CTX ctx; CC_SHA256_Init(&ctx);
    for(NSString *part in parts) {
        NSData *bytes=[part dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!bytes||bytes.length>UINT32_MAX) return nil;
        NSData *head=[[NSString stringWithFormat:@"%lu:",(unsigned long)bytes.length] dataUsingEncoding:NSASCIIStringEncoding];
        CC_SHA256_Update(&ctx,head.bytes,(CC_LONG)head.length); CC_SHA256_Update(&ctx,bytes.bytes,(CC_LONG)bytes.length);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256_Final(digest,&ctx); return W3Hex(digest,sizeof digest);
}
NSDictionary *WDLearningTerm(NSString *word) {
    NSString *input=W3ValidText(word,1024);
    if(!input) return nil;
    NSMutableString *text=[NSMutableString string];BOOL space=NO;
    for(NSUInteger i=0;i<input.length;i++) {
        unichar c=[input characterAtIndex:i];
        if(W3Space(c)){space=text.length>0;continue;}
        if(space){[text appendString:@" "];space=NO;}
        if((c>='A'&&c<='Z')||(c>=0xc0&&c<=0xd6)||(c>=0xd8&&c<=0xde)) c+=32;
        // Keep paired UTF-16 units together when appending supplementary scalars.
        if(c>=0xd800&&c<=0xdbff&&i+1<input.length) {
            unichar pair[2]={c,[input characterAtIndex:++i]};
            [text appendString:[NSString stringWithCharacters:pair length:2]];
        } else [text appendFormat:@"%C",c];
    }
    if(!W3ValidText(text,1024))return nil;
    NSString *kind=[text rangeOfString:@" "].location!=NSNotFound?@"phrase":@"word";
    NSString *identifier=WDLearningHash(@[@"wd3/term",kind,text]);
    return identifier?@{@"id":identifier,@"kind":kind,@"text":[text copy]}:nil;
}
static NSDictionary *W3Term(sqlite3 *db,NSString *word) {
    NSDictionary *term=WDLearningTerm(word);
    return term&&W3Write(db,"INSERT OR IGNORE INTO wd3_terms(id,kind,text) VALUES(?,?,?)",@[term[@"id"],term[@"kind"],term[@"text"]])?term:nil;
}
static NSString *W3NewID(void) {
    unsigned char bytes[16]; arc4random_buf(bytes,sizeof bytes); return W3Hex(bytes,sizeof bytes);
}
static NSString *W3LegacyID(NSString *table,NSArray *parts,NSMutableDictionary *occurrences) {
    NSMutableArray *input=[NSMutableArray arrayWithArray:@[@"wd3/legacy",table]];
    [input addObjectsFromArray:parts];
    NSString *group=WDLearningHash(input); if(!group)return nil;
    NSUInteger occurrence=[occurrences[group] unsignedIntegerValue];
    occurrences[group]=@(occurrence+1);
    [input addObject:[NSString stringWithFormat:@"%lu",(unsigned long)occurrence]];
    return WDLearningHash(input);
}
static BOOL W3RatingValue(NSString *rating) {
    return rating.length==1&&[@"12345wi" rangeOfString:rating options:NSLiteralSearch].location!=NSNotFound;
}
static BOOL W3RatingInsert(sqlite3 *db,NSString *identifier,NSString *term,id stamp,NSString *rating,NSString *kind) {
    return W3RatingValue(rating)&&W3Write(db,"INSERT INTO wd3_rating_events(id,term_id,at_ms,rating,kind) VALUES(?,?,?,?,?)",@[identifier,term,stamp,rating,kind]);
}
static NSString *W3Sentence(sqlite3 *db,NSString *term,NSString *sentence,NSString *title,id stamp) {
    NSString *text=W3ValidText(sentence,32768),*source=title?W3ValidText(title,1024):nil;
    if(!text||(title&&!source)) return nil;
    NSString *identifier=WDLearningHash(@[@"wd3/sentence",term,text,source?@"1":@"0",source?:@""]);
    if(!identifier)return nil;
    // Never reinsert payload or its locations once a tombstone exists.
    if(!W3Write(db,"INSERT OR IGNORE INTO wd3_sentences(id,term_id,text,source_title,created_at_ms)"
                    " SELECT ?,?,?,?,? WHERE NOT EXISTS(SELECT 1 FROM wd3_sentence_deletions WHERE sentence_id=?)",
                    @[identifier,term,text,source?:NSNull.null,stamp,identifier]))return nil;
    if(!W3Write(db,"UPDATE wd3_sentences SET created_at_ms=CASE WHEN created_at_ms IS NULL THEN ? WHEN ? IS NULL THEN created_at_ms ELSE MIN(created_at_ms,?) END WHERE id=?",@[stamp,stamp,stamp,identifier])) return nil;
    return identifier;
}
static id W3OldStamp(id x) {return W3Integer(x,0,WDL3Epoch)?x:NSNull.null;}
static NSString *W3Part(id x) {return x==NSNull.null?@"null":[x description];}

static BOOL W3Migrate(sqlite3 *db) {
    NSArray *vocab=W3Rows(db,"SELECT word_key,rating,context_sentence,book_title,updated_at,lookup_count FROM vocab ORDER BY word_key",@[]);
    NSArray *history=W3Rows(db,"SELECT word_key,new_rating,created_at FROM vocab_events ORDER BY id",@[]);
    NSArray *pending=W3Rows(db,"SELECT word_key,lookup_count FROM pending_lookups ORDER BY word_key",@[]);
    NSArray *reading=W3Rows(db,"SELECT date_key,duration_sec,chars_read FROM reading_sessions ORDER BY id",@[]);
    if(!vocab||!history||!pending||!reading)return NO;
    NSMutableDictionary *occ=[NSMutableDictionary dictionary];
    for(NSDictionary *r in history) {
        NSDictionary *term=W3Term(db,W3Text(r[@"word_key"]));NSString *rating=W3Text(r[@"new_rating"]);
        id stamp=W3OldStamp(r[@"created_at"]);
        if(!term||!W3RatingValue(rating))return NO;
        NSString *identifier=W3LegacyID(@"rating_events",@[term[@"id"],W3Part(stamp),rating,@"rating"],occ);
        if(!identifier||!W3RatingInsert(db,identifier,term[@"id"],stamp,rating,@"rating"))return NO;
    }
    for(NSDictionary *r in vocab) {
        NSDictionary *term=W3Term(db,W3Text(r[@"word_key"]));NSString *rating=W3Text(r[@"rating"]);
        id stamp=W3OldStamp(r[@"updated_at"]);
        if(!term||!W3RatingValue(rating)) return NO;
        NSArray *winner=W3Rows(db,"SELECT rating,at_ms FROM wd3_rating_events WHERE term_id=? ORDER BY COALESCE(at_ms,-1) DESC,id DESC LIMIT 1",@[term[@"id"]]);
        if(!winner)return NO;
        NSDictionary *old=winner.firstObject;
        if(!old||![old[@"rating"] isEqual:rating]||![old[@"at_ms"] isEqual:stamp]) {
            NSString *identifier=W3LegacyID(@"rating_events",@[term[@"id"],W3Part(stamp),rating,@"snapshot"],occ);
            if(!identifier||!W3RatingInsert(db,identifier,term[@"id"],stamp,rating,@"snapshot"))return NO;
        }
        NSString *raw=W3Text(r[@"context_sentence"]), *title=W3Text(r[@"book_title"]);
        if(raw.length) {
            if(!W3Write(db,"INSERT INTO wd3_legacy_context VALUES(?,?,?)",@[r[@"word_key"],raw,title?:NSNull.null]))return NO;
            NSArray *pieces=[raw componentsSeparatedByString:@" | "];
            BOOL clear=YES;
            for(NSString *piece in pieces) if(!W3ValidText(piece,32768)) clear=NO;
            if(!clear) pieces=@[raw]; // preserve ambiguous original rather than guessing.
            for(NSString *piece in pieces) {
                // A combined row has only one last-known title; attribution would be false.
                if(!W3ValidText(piece,32768)) continue; // raw remains in the local recovery table.
                NSString *knownTitle=pieces.count==1&&[raw rangeOfString:@" | "].location==NSNotFound?W3ValidText(title,1024):nil;
                if(!W3Sentence(db,term[@"id"],piece,knownTitle,NSNull.null))return NO;
            }
        }
    }
    for(NSArray *rows in @[vocab,pending]) for(NSDictionary *r in rows) {
        NSDictionary *term=W3Term(db,W3Text(r[@"word_key"]));id count=r[@"lookup_count"];
        if(!term||!W3Integer(count,0,WDL3Max))return NO;
        if(!W3Write(db,"INSERT OR IGNORE INTO wd3_lookup_baselines VALUES(?,?)",@[term[@"id"],count])||
           !W3Write(db,"UPDATE wd3_lookup_baselines SET count=MAX(count,?) WHERE term_id=?",@[count,term[@"id"]]))return NO;
    }
    for(NSDictionary *r in reading) {
        id sec=r[@"duration_sec"],chars=r[@"chars_read"];
        NSString *day=W3Text(r[@"date_key"]);
        if(!W3Integer(sec,0,86400)||!W3Integer(chars,0,WDL3Max)||(![sec longLongValue]&&![chars longLongValue]))return NO;
        id dur=@([sec longLongValue]*1000);id date=day.length?day:NSNull.null;
        NSString *identifier=W3LegacyID(@"reading_events",@[@"null",W3Part(date),@"null",W3Part(dur),W3Part(chars)],occ);
        if(!identifier||!W3Write(db,"INSERT INTO wd3_reading_events VALUES(?,?,?,?,?,?)",@[identifier,NSNull.null,date,NSNull.null,dur,chars]))return NO;
    }
    return YES;
}

static BOOL W3Prepared(sqlite3 *db) {
    NSArray *r=W3Rows(db,"SELECT version FROM wd3_meta",@[]);
    return r.count==1&&[r.firstObject[@"version"] isEqual:@3];
}
static BOOL W3OrdinaryDirectory(NSString *path) {
    struct stat st;return lstat(path.fileSystemRepresentation,&st)==0&&S_ISDIR(st.st_mode);
}
// A consistent SQLite backup of the pre-V3 database while the main handle
// holds BEGIN IMMEDIATE, but has not changed any learning data.
NSString *WDLearningBackup(sqlite3 *db) {
    const char *filename=sqlite3_db_filename(db,"main");if(!filename||!*filename)return nil;
    NSString *source=[NSString stringWithUTF8String:filename];if(!source)return nil;
    NSString *base=[[source stringByDeletingLastPathComponent] stringByAppendingPathComponent:@".learning-backups"];
    NSFileManager *fm=NSFileManager.defaultManager;
    if(!W3OrdinaryDirectory(base)) {
        if(![fm createDirectoryAtPath:base withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:NULL]||!W3OrdinaryDirectory(base))return nil;
    }
    NSString *folder=[base stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if(![fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions:@0700} error:NULL]||!W3OrdinaryDirectory(folder))return nil;
    NSString *tmp=[folder stringByAppendingPathComponent:@"pending.sqlite"];
    NSString *dest=[folder stringByAppendingPathComponent:@"user_state.sqlite"];
    sqlite3 *old=NULL,*copy=NULL;
    BOOL ok=sqlite3_open_v2(filename,&old,SQLITE_OPEN_READONLY,NULL)==SQLITE_OK &&
      sqlite3_open_v2(tmp.fileSystemRepresentation,&copy,SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE,NULL)==SQLITE_OK;
    if(ok) {
        sqlite3_backup *backup=sqlite3_backup_init(copy,"main",old,"main");
        ok=backup&&sqlite3_backup_step(backup,-1)==SQLITE_DONE;
        if(backup&&sqlite3_backup_finish(backup)!=SQLITE_OK)ok=NO;
    }
    if(ok) {
        NSArray *check=W3Rows(copy,"PRAGMA integrity_check",@[]);
        ok=check.count==1&&[check.firstObject[@"integrity_check"] isEqual:@"ok"]&&
          [W3Rows(copy,"PRAGMA application_id",@[]).firstObject[@"application_id"] isEqual:@1464095572]&&
          [W3Rows(copy,"PRAGMA user_version",@[]).firstObject[@"user_version"] isEqual:@1];
        NSArray *tables=@[@"vocab",@"vocab_events",@"reading_sessions",@"reading_progress",@"bookmarks",@"pending_lookups",@"folders",@"book_meta"];
        if(W3Prepared(old))tables=[tables arrayByAddingObjectsFromArray:@[@"wd3_meta",@"wd3_terms",@"wd3_sentences",@"wd3_rating_events",@"wd3_lookup_baselines",@"wd3_lookup_events",@"wd3_reading_events",@"wd3_favorite_events",@"wd3_sentence_deletions",@"wd3_sentence_locations",@"wd3_legacy_context"]];
        for(NSString *table in tables) {
            NSString *sql=[@"SELECT count(*) AS n FROM " stringByAppendingString:table];
            NSArray *a=W3Rows(old,sql.UTF8String,@[]),*b=W3Rows(copy,sql.UTF8String,@[]);
            if(!a||![a isEqual:b])ok=NO;
        }
    }
    if(sqlite3_close(copy)!=SQLITE_OK)ok=NO;
    if(sqlite3_close(old)!=SQLITE_OK)ok=NO;
    if(ok)ok=[fm moveItemAtPath:tmp toPath:dest error:NULL];
    // Never erase a successfully verified backup on later migration failure.
    if(!ok)[fm removeItemAtPath:tmp error:NULL];
    return ok?[NSString stringWithFormat:@".learning-backups/%@/user_state.sqlite",folder.lastPathComponent]:nil;
}
BOOL WDLearningPrepare(sqlite3 *db) {
    if(!db)return NO;
    if(W3Prepared(db))return YES;
    if(!W3Exec(db,"BEGIN IMMEDIATE"))return NO;
    BOOL ok=W3Prepared(db)||(WDLearningBackup(db)!=nil&&W3Exec(db,WDL3Schema)&&W3Migrate(db)&&
        W3Exec(db,"INSERT INTO wd3_meta VALUES(3)"));
    ok=ok&&W3Exec(db,"COMMIT");
    if(!ok)W3Exec(db,"ROLLBACK");
    return ok;
}
NSDictionary *WDLearningSnapshot(sqlite3 *db) {
    if(!W3Prepared(db))return nil;
    NSMutableDictionary *out=[@{@"format_version":@3} mutableCopy];
    NSDictionary *queries=@{
      @"terms":@"SELECT id,kind,text FROM wd3_terms ORDER BY id",
      @"sentences":@"SELECT id,term_id,text,source_title,created_at_ms FROM wd3_sentences ORDER BY id",
      @"rating_events":@"SELECT id,term_id,at_ms,rating,kind FROM wd3_rating_events ORDER BY id",
      @"lookup_baselines":@"SELECT term_id,count FROM wd3_lookup_baselines ORDER BY term_id",
      @"lookup_events":@"SELECT id,term_id,at_ms,count FROM wd3_lookup_events ORDER BY id",
      @"reading_events":@"SELECT id,at_ms,day,utc_offset_min,duration_ms,chars_read FROM wd3_reading_events ORDER BY id",
      @"favorite_events":@"SELECT id,sentence_id,at_ms,favorite FROM wd3_favorite_events ORDER BY id",
      @"sentence_deletions":@"SELECT sentence_id FROM wd3_sentence_deletions ORDER BY sentence_id"};
    for(NSString *table in queries) {
        NSArray *rows=W3Rows(db,[queries[table] UTF8String],@[]);if(!rows)return nil;
        if([table isEqual:@"favorite_events"]) {
            NSMutableArray *converted=[NSMutableArray array];
            for(NSDictionary *r in rows){NSMutableDictionary *copy=[r mutableCopy]; copy[@"favorite"]=@([r[@"favorite"] boolValue]);[converted addObject:copy];}
            rows=converted;
        }
        out[table]=rows;
    }
    return out;
}
BOOL WDLearningRecordLookup(sqlite3 *db,NSString *word,sqlite3_int64 stamp) {
    NSDictionary *term=W3Term(db,word);
    if(!term)return NO;
    NSArray *count=W3Rows(db,"SELECT COALESCE((SELECT count FROM wd3_lookup_baselines WHERE term_id=?1),0)+COALESCE((SELECT SUM(count) FROM wd3_lookup_events WHERE term_id=?1),0) AS n",@[term[@"id"]]);
    if(!W3Integer(count.firstObject[@"n"],0,WDL3Max-1))return NO;
    return term&&stamp>=0&&stamp<=WDL3Epoch&&W3Write(db,"INSERT INTO wd3_lookup_events VALUES(?,?,?,1)",@[W3NewID(),term[@"id"],@(stamp)]);
}
BOOL WDLearningRecordRating(sqlite3 *db,NSString *word,NSString *rating,NSString *kind,sqlite3_int64 stamp,
                           NSString *sentence,NSString *title,NSString *book,NSInteger chapter,NSUInteger offset) {
    NSDictionary *term=W3Term(db,word);
    if(!term||stamp<0||stamp>WDL3Epoch||!W3RatingInsert(db,W3NewID(),term[@"id"],@(stamp),rating,kind))return NO;
    if(!sentence.length)return YES;
    NSString *identifier=W3Sentence(db,term[@"id"],sentence,title.length?title:nil,@(stamp));
    if(!identifier)return NO;
    // Local-only location. Corpus UI checks actual book identity and text again before jumping.
    return !book||W3Write(db,"INSERT OR IGNORE INTO wd3_sentence_locations"
                              " SELECT ?,?,?,? WHERE EXISTS(SELECT 1 FROM wd3_sentences WHERE id=?)",
                              @[identifier,book,@(chapter),@(offset),identifier]);
}
static NSString *W3Day(sqlite3_int64 shifted) {
    static const sqlite3_int64 max=253402300799999LL;
    if(shifted<0||shifted>max)return nil;
    NSDateFormatter *formatter=[NSDateFormatter new];formatter.locale=[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.calendar=[[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    formatter.timeZone=[NSTimeZone timeZoneForSecondsFromGMT:0];formatter.dateFormat=@"yyyy-MM-dd";
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:shifted/1000.0]];
}
BOOL WDLearningRecordReading(sqlite3 *db,NSDate *start,NSUInteger seconds,NSUInteger characters,NSTimeZone *zone) {
    sqlite3_int64 at=(sqlite3_int64)floor(start.timeIntervalSince1970*1000.0),duration=(sqlite3_int64)seconds*1000;
    if(at<0||at>WDL3Epoch||seconds>86400||characters>WDL3Max||(!seconds&&!characters))return NO;
    sqlite3_int64 done=0;NSUInteger assigned=0;
    do {
        sqlite3_int64 point=at+done;NSDate *date=[NSDate dateWithTimeIntervalSince1970:point/1000.0];
        NSInteger offsetSeconds=[zone secondsFromGMTForDate:date];
        if(offsetSeconds%60||offsetSeconds<-14*3600||offsetSeconds>14*3600)return NO;
        sqlite3_int64 shifted=point+offsetSeconds*1000, remaining=duration-done;
        NSString *day=W3Day(shifted);if(!day)return NO;
        sqlite3_int64 piece=MIN(remaining,WDL3Day-shifted%WDL3Day);
        NSDate *transition=[zone nextDaylightSavingTimeTransitionAfterDate:date];
        if(transition) {
            // Preserve interval boundaries when the offset changes within this session.
            sqlite3_int64 next=(sqlite3_int64)ceil(transition.timeIntervalSince1970*1000.0);
            if(next>point)piece=MIN(piece,next-point);
        }
        if(piece<0||(remaining>0&&!piece)||point+MAX(piece-1,0)>WDL3Epoch)return NO;
        NSUInteger count=piece==remaining?characters-assigned:
          (NSUInteger)((characters/(NSUInteger)duration)*(NSUInteger)(done+piece)+
                       ((characters%(NSUInteger)duration)*(NSUInteger)(done+piece))/(NSUInteger)duration)-assigned;
        if(!W3Write(db,"INSERT INTO wd3_reading_events VALUES(?,?,?,?,?,?)",
          @[W3NewID(),@(point),day,@(offsetSeconds/60),@(piece),@(count)]))return NO;
        done+=piece;assigned+=count;
    }while(done<duration);
    return YES;
}
BOOL WDLearningHasTerm(sqlite3 *db,NSString *word) {
 NSDictionary *term=WDLearningTerm(word);return term&&W3Rows(db,"SELECT id FROM wd3_terms WHERE id=?",@[term[@"id"]]).count==1;
}
NSArray *WDLearningMatchingTermIDs(sqlite3 *db,NSString *query) {
 if(!query.length||query.length>1024)return @[];
 NSArray *rows=W3Rows(db,"SELECT DISTINCT term_id FROM wd3_sentences WHERE instr(lower(text),lower(?1))>0 OR instr(lower(source_title),lower(?1))>0 ORDER BY term_id",@[query]);
 return rows?[rows valueForKey:@"term_id"]:nil;
}
NSArray *WDLearningCorpusTerms(sqlite3 *db) {
 return W3Rows(db,"SELECT t.id,t.kind,t.text,(SELECT count(*) FROM wd3_sentences s WHERE s.term_id=t.id) AS sentence_count FROM wd3_terms t ORDER BY t.text,t.id",@[]);
}
NSArray *WDLearningSentences(sqlite3 *db,NSString *word) {
    NSDictionary *term=WDLearningTerm(word);if(!term)return @[];
    NSArray *rows=W3Rows(db,"SELECT s.id,s.term_id,s.text,s.source_title,s.created_at_ms,"
                         "COALESCE((SELECT f.favorite FROM wd3_favorite_events f WHERE f.sentence_id=s.id "
                         "ORDER BY COALESCE(f.at_ms,-1) DESC,CASE WHEN length(f.id)=32 THEN 2 ELSE 0 END DESC,f.id DESC LIMIT 1),0) AS favorite"
                         " FROM wd3_sentences s WHERE s.term_id=? ORDER BY favorite DESC,COALESCE(s.created_at_ms,-1) DESC,s.id",@[term[@"id"]]);
    if(!rows)return nil;
    NSMutableArray *out=[NSMutableArray array];
    for(NSDictionary *r in rows) {
        NSMutableDictionary *copy=[r mutableCopy];copy[@"favorite"]=@([r[@"favorite"] boolValue]);
        NSArray *locations=W3Rows(db,"SELECT book_id,chapter_index,char_offset FROM wd3_sentence_locations WHERE sentence_id=? ORDER BY book_id,chapter_index,char_offset",@[r[@"id"]]);
        if(!locations)return nil;
        copy[@"local_locations"]=locations;[out addObject:copy];
    }
    return out;
}
BOOL WDLearningFavorite(sqlite3 *db,NSString *sentenceID,BOOL favorite,sqlite3_int64 stamp) {
    return W3Rows(db,"SELECT id FROM wd3_sentences WHERE id=?",@[sentenceID]).count==1&&
      stamp>=0&&stamp<=WDL3Epoch&&W3Write(db,"INSERT INTO wd3_favorite_events VALUES(?,?,?,?)",@[W3NewID(),sentenceID,@(stamp),@(favorite)]);
}
BOOL WDLearningDeleteSentence(sqlite3 *db,NSString *sentenceID) {
    if(W3Rows(db,"SELECT id FROM wd3_sentences WHERE id=?",@[sentenceID]).count!=1)
      return W3Rows(db,"SELECT sentence_id FROM wd3_sentence_deletions WHERE sentence_id=?",@[sentenceID]).count==1;
    return W3Write(db,"INSERT OR IGNORE INTO wd3_sentence_deletions VALUES(?)",@[sentenceID])&&
      W3Write(db,"DELETE FROM wd3_favorite_events WHERE sentence_id=?",@[sentenceID])&&
      W3Write(db,"DELETE FROM wd3_sentence_locations WHERE sentence_id=?",@[sentenceID])&&
      W3Write(db,"DELETE FROM wd3_sentences WHERE id=?",@[sentenceID]);
}

// All table/column names are code constants. Caller owns write lock, validated
// merge and full backup. No book/prefs/location fields originate in the wire.
BOOL WDLearningReplace(sqlite3 *db,NSDictionary *document) {
    NSDictionary *cols=@{
      @"terms":@[@"id",@"kind",@"text"],@"sentences":@[@"id",@"term_id",@"text",@"source_title",@"created_at_ms"],
      @"rating_events":@[@"id",@"term_id",@"at_ms",@"rating",@"kind"],@"lookup_baselines":@[@"term_id",@"count"],
      @"lookup_events":@[@"id",@"term_id",@"at_ms",@"count"],@"reading_events":@[@"id",@"at_ms",@"day",@"utc_offset_min",@"duration_ms",@"chars_read"],
      @"favorite_events":@[@"id",@"sentence_id",@"at_ms",@"favorite"],@"sentence_deletions":@[@"sentence_id"]};
    for(NSString *table in WDV3Tables()){
        NSArray *columns=cols[table];NSMutableArray *marks=[NSMutableArray array];
        for(NSString *unused in columns){(void)unused;[marks addObject:@"?"];}
        NSString *name=[@"wd3_" stringByAppendingString:table];
        NSString *del=[@"DELETE FROM " stringByAppendingString:name];
        NSString *insert=[NSString stringWithFormat:@"INSERT INTO %@(%@) VALUES(%@)",name,[columns componentsJoinedByString:@","],[marks componentsJoinedByString:@","]];
        if(!W3Exec(db,del.UTF8String))return NO;
        for(NSDictionary *row in document[table]){
            NSMutableArray *args=[NSMutableArray array];for(NSString *c in columns)[args addObject:row[c]];
            if(!W3Write(db,insert.UTF8String,args))return NO;
        }
    }
    if(!W3Exec(db,"DELETE FROM wd3_sentence_locations WHERE sentence_id IN (SELECT sentence_id FROM wd3_sentence_deletions)"))return NO;
    NSMutableDictionary *winners=[NSMutableDictionary dictionary],*counts=[NSMutableDictionary dictionary],*first=[NSMutableDictionary dictionary];
    for(NSDictionary *r in document[@"rating_events"]){
        NSString *key=r[@"term_id"];if(!winners[key]||WDV3EventOrder(r,winners[key])>0)winners[key]=r;
    }
    for(NSDictionary *r in document[@"lookup_baselines"])counts[r[@"term_id"]]=r[@"count"];
    for(NSDictionary *r in document[@"lookup_events"]){NSString *key=r[@"term_id"];counts[key]=@([counts[key] longLongValue]+[r[@"count"] longLongValue]);}
    for(NSDictionary *r in document[@"sentences"]){
        NSString *key=r[@"term_id"];NSDictionary *old=first[key];
        long long a=r[@"created_at_ms"]==NSNull.null?-1:[r[@"created_at_ms"] longLongValue],b=old[@"created_at_ms"]==NSNull.null?-1:[old[@"created_at_ms"] longLongValue];
        if(!old||a>b||(a==b&&[r[@"id"] compare:old[@"id"] options:NSLiteralSearch]>0))first[key]=r;
    }
    for(NSDictionary *term in document[@"terms"]){
        NSString *word=term[@"text"],*identifier=term[@"id"];NSDictionary *rating=winners[identifier],*sentence=first[identifier];
        NSNumber *count=counts[identifier]?:@0;
        if(rating){
            // Compatibility projection only: absent time in V3 remains null;
            // legacy schema requires int, so zero is the undated sentinel.
            id stamp=rating[@"at_ms"]==NSNull.null?@0:rating[@"at_ms"];
            id text=sentence[@"text"]?:NSNull.null, title=sentence[@"source_title"]?:NSNull.null;
            if(!W3Write(db,"INSERT OR IGNORE INTO vocab(word_key,rating,updated_at,lookup_count,context_sentence,book_title)"
                " VALUES(?,?,?,?,?,?)",@[word,rating[@"rating"],stamp,count,text,title])||
               !W3Write(db,"UPDATE vocab SET rating=?,updated_at=?,lookup_count=?,context_sentence=?,book_title=? WHERE word_key=?",
                @[rating[@"rating"],stamp,count,text,title,word])||
               !W3Write(db,"DELETE FROM pending_lookups WHERE word_key=?",@[word]))return NO;
        }else if(count.longLongValue>0){
            if(!W3Write(db,"INSERT OR REPLACE INTO pending_lookups VALUES(?,?)",@[word,count]))return NO;
        }
    }
    return YES;
}
