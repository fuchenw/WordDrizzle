#import "WDV3Exchange.h"
#import "WDLearningStore.h"
#import <CoreFoundation/CoreFoundation.h>
#import <string.h>

static const long long MaxInt=9007199254740991LL, MaxEpoch=253402300799999LL, DayMS=86400000;
static id V3Fail(NSError **err,NSString *message) {
 if(err)*err=[NSError errorWithDomain:@"WordDrizzle.V3" code:3 userInfo:@{NSLocalizedDescriptionKey:message}];return nil;
}
NSArray *WDV3Tables(void) {return @[@"terms",@"sentences",@"rating_events",@"lookup_baselines",@"lookup_events",@"reading_events",@"favorite_events",@"sentence_deletions"];}
NSString *WDV3Key(NSString *table) {return [table isEqual:@"lookup_baselines"]?@"term_id":[table isEqual:@"sentence_deletions"]?@"sentence_id":@"id";}
NSDictionary *WDV3Empty(void) {
 NSMutableDictionary *d=[@{@"format_version":@3} mutableCopy];for(NSString *t in WDV3Tables())d[t]=@[];return d;
}
static BOOL Integer(id x,long long lo,long long hi) {
 return [x isKindOfClass:NSNumber.class]&&CFGetTypeID((__bridge CFTypeRef)x)!=CFBooleanGetTypeID()&&
 [x longLongValue]>=lo&&[x longLongValue]<=hi&&[x isEqualToNumber:@([x longLongValue])];
}
static BOOL Time(id x) {return x==NSNull.null||Integer(x,0,MaxEpoch);}
static BOOL Hex(id x,BOOL event) {
 return [x isKindOfClass:NSString.class]&&([x length]==64||(event&&[x length]==32))&&
 [x rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].location==NSNotFound;
}
static BOOL Text(id x,NSUInteger limit) {
 if(![x isKindOfClass:NSString.class]||![x length]||[x length]>limit||![x dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO])return NO;
 NSString *s=x;
 NSCharacterSet *ws=[NSCharacterSet characterSetWithCharactersInString:@"\t\r\n \u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"];
 BOOL nonempty=NO;
 for(NSUInteger i=0;i<s.length;i++){
   unichar c=[s characterAtIndex:i];if((c<32&&c!=9&&c!=10&&c!=13)||c==127)return NO;
   if(![ws characterIsMember:c])nonempty=YES;
 }
 return nonempty;
}
static BOOL Literal(NSString *a,NSString *b) {return [a compare:b options:NSLiteralSearch]==NSOrderedSame;}
static BOOL NFC(NSString *s) {return Literal(s,s.precomposedStringWithCanonicalMapping);}
static BOOL Keys(id x,NSArray *keys) {
 return [x isKindOfClass:NSDictionary.class]&&[x count]==keys.count&&
 [[NSSet setWithArray:[x allKeys]] isEqual:[NSSet setWithArray:keys]];
}
static BOOL Day(NSString *v) {
 if(![v isKindOfClass:NSString.class]||v.length!=10)return NO;
 unsigned p[3]={0},j=0;
 for(NSUInteger i=0;i<10;i++){
   unichar c=[v characterAtIndex:i];
   if(i==4||i==7){if(c!='-')return NO;j++;}
   else{if(c<'0'||c>'9')return NO;p[j]=p[j]*10+c-'0';}
 }
 const unsigned md[]={31,28,31,30,31,30,31,31,30,31,30,31};
 return p[0]&&p[1]&&p[1]<=12&&p[2]&&p[2]<=md[p[1]-1]+(p[1]==2&&p[0]%4==0&&(p[0]%100||p[0]%400==0));
}
// Integer civil date calculation (Gregorian; no OS locale, formatter, or DST).
static NSString *CivilDay(long long shifted) {
 if(shifted<0||shifted>MaxEpoch)return nil;
 long long z=shifted/DayMS+719468,era=z/146097,doe=z-era*146097;
 long long yoe=(doe-doe/1460+doe/36524-doe/146096)/365,y=yoe+era*400;
 long long doy=doe-(365*yoe+yoe/4-yoe/100),mp=(5*doy+2)/153,d=doy-(153*mp+2)/5+1,m=mp+(mp<10?3:-9);
 y+=(m<=2);return [NSString stringWithFormat:@"%04lld-%02lld-%02lld",y,m,d];
}
static BOOL Row(NSString *t,NSDictionary *r) {
 if([t isEqual:@"terms"]){
  if(!Keys(r,@[@"id",@"kind",@"text"])||!Hex(r[@"id"],NO)||!Text(r[@"text"],1024))return NO;
  NSDictionary *term=WDLearningTerm(r[@"text"]);
  return term&&[term[@"id"] isEqual:r[@"id"]]&&[term[@"kind"] isEqual:r[@"kind"]]&&Literal(term[@"text"],r[@"text"]);
 }
 if([t isEqual:@"sentences"]){
  if(!Keys(r,@[@"id",@"term_id",@"text",@"source_title",@"created_at_ms"])||!Hex(r[@"id"],NO)||!Hex(r[@"term_id"],NO)||!Text(r[@"text"],32768)||!NFC(r[@"text"])||!Time(r[@"created_at_ms"]))return NO;
  id title=r[@"source_title"];if(title!=NSNull.null&&(!Text(title,1024)||!NFC(title)))return NO;
  return [r[@"id"] isEqual:WDLearningHash(@[@"wd3/sentence",r[@"term_id"],r[@"text"],title==NSNull.null?@"0":@"1",title==NSNull.null?@"":title])];
 }
 if([t isEqual:@"lookup_baselines"])return Keys(r,@[@"term_id",@"count"])&&Hex(r[@"term_id"],NO)&&Integer(r[@"count"],0,MaxInt);
 if([t isEqual:@"sentence_deletions"])return Keys(r,@[@"sentence_id"])&&Hex(r[@"sentence_id"],NO);
 if(![r isKindOfClass:NSDictionary.class]||!Hex(r[@"id"],YES)||!Time(r[@"at_ms"]))return NO;
 if([t isEqual:@"rating_events"])
  return Keys(r,@[@"id",@"term_id",@"at_ms",@"rating",@"kind"])&&Hex(r[@"term_id"],NO)&&
  [@[@"1",@"2",@"3",@"4",@"5",@"w",@"i"] containsObject:r[@"rating"]]&&
  [@[@"rating",@"review",@"snapshot"] containsObject:r[@"kind"]]&&(![r[@"kind"] isEqual:@"snapshot"]||[r[@"id"] length]==64);
 if([t isEqual:@"lookup_events"])return Keys(r,@[@"id",@"term_id",@"at_ms",@"count"])&&Hex(r[@"term_id"],NO)&&Integer(r[@"count"],1,MaxInt);
 if([t isEqual:@"favorite_events"])return Keys(r,@[@"id",@"sentence_id",@"at_ms",@"favorite"])&&Hex(r[@"sentence_id"],NO)&&CFGetTypeID((__bridge CFTypeRef)r[@"favorite"])==CFBooleanGetTypeID();
 if(![t isEqual:@"reading_events"]||!Keys(r,@[@"id",@"at_ms",@"day",@"utc_offset_min",@"duration_ms",@"chars_read"])||
    !Integer(r[@"duration_ms"],0,DayMS)||!Integer(r[@"chars_read"],0,MaxInt)||
    (![r[@"duration_ms"] longLongValue]&&![r[@"chars_read"] longLongValue])||
    (r[@"day"]!=NSNull.null&&!Day(r[@"day"])))return NO;
 if(r[@"at_ms"]==NSNull.null)return r[@"utc_offset_min"]==NSNull.null;
 if(!Integer(r[@"utc_offset_min"],-840,840)||r[@"day"]==NSNull.null)return NO;
 long long shift=[r[@"at_ms"] longLongValue]+[r[@"utc_offset_min"] longLongValue]*60000;
 long long end=shift+MAX(0,[r[@"duration_ms"] longLongValue]-1);
 return shift>=0&&end<=MaxEpoch&&shift/DayMS==end/DayMS&&[CivilDay(shift) isEqual:r[@"day"]];
}
static BOOL Add(NSMutableDictionary *s,id key,NSNumber *n) {
 long long old=[s[key] longLongValue],v=n.longLongValue;if(v>MaxInt-old)return NO;s[key]=@(old+v);return YES;
}
NSDictionary *WDV3Validate(id input,NSError **error) {
 NSArray *tables=WDV3Tables();
 if(!Keys(input,[@[@"format_version"] arrayByAddingObjectsFromArray:tables])||
 !Integer(input[@"format_version"],3,3))return V3Fail(error,@"仅支持学习交换 JSON V3；旧版 V2 或未知版本未导入。");
 NSMutableDictionary *out=[input mutableCopy];NSMutableSet *terms=[NSMutableSet set],*sentences=[NSMutableSet set],*dead=[NSMutableSet set],*events=[NSMutableSet set];
 for(NSString *table in tables){
  NSArray *rows=input[table];if(![rows isKindOfClass:NSArray.class]||rows.count>100000)return V3Fail(error,@"学习表缺失或超过记录上限。");
  NSMutableSet *seen=[NSMutableSet set];NSString *key=WDV3Key(table);
  for(NSDictionary *r in rows){
   if(!Row(table,r)||[seen containsObject:r[key]])return V3Fail(error,@"学习记录字段、标识或重复记录无效。");
   [seen addObject:r[key]];
   if([table hasSuffix:@"_events"]){if([events containsObject:r[key]])return V3Fail(error,@"跨表重复事件标识。");[events addObject:r[key]];}
  }
  if([table isEqual:@"terms"])[terms unionSet:seen];
  if([table isEqual:@"sentences"])[sentences unionSet:seen];
  if([table isEqual:@"sentence_deletions"])[dead unionSet:seen];
  out[table]=[rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[key] compare:b[key] options:NSLiteralSearch];}];
 }
 NSMutableDictionary *counts=[NSMutableDictionary dictionary],*time=[NSMutableDictionary dictionary],*chars=[NSMutableDictionary dictionary];
 for(NSString *table in tables)for(NSDictionary *r in out[table]){
  if(r[@"term_id"]&&![terms containsObject:r[@"term_id"]])return V3Fail(error,@"存在缺少目标词的记录。");
  if(r[@"sentence_id"]&&![sentences containsObject:r[@"sentence_id"]]&&![dead containsObject:r[@"sentence_id"]])return V3Fail(error,@"存在缺少例句的记录。");
  if(([table isEqual:@"lookup_events"]||[table isEqual:@"lookup_baselines"])&&!Add(counts,r[@"term_id"],r[@"count"]))return V3Fail(error,@"计数溢出。");
  if([table isEqual:@"reading_events"]&&(!Add(time,r[@"day"],r[@"duration_ms"])||!Add(chars,r[@"day"],r[@"chars_read"])))return V3Fail(error,@"阅读累计溢出。");
 }
 for(NSString *table in @[@"sentences",@"favorite_events"]){
  NSMutableArray *live=[NSMutableArray array];NSString *key=[table isEqual:@"sentences"]?@"id":@"sentence_id";
  for(NSDictionary *r in out[table])if(![dead containsObject:r[key]])[live addObject:r];out[table]=live;
 }
 return out;
}
static int HexUnit(const unsigned char *bytes){
 int value=0;for(int i=0;i<4;i++){int c=bytes[i];if(c>='0'&&c<='9')value=value*16+c-'0';else if(c>='a'&&c<='f')value=value*16+c-'a'+10;else if(c>='A'&&c<='F')value=value*16+c-'A'+10;else return -1;}return value;
}
static BOOL Space(unsigned char c){return c==' '||c=='\n'||c=='\r'||c=='\t';}
static BOOL Digit(unsigned char c){return c>='0'&&c<='9';}
// Foundation discards duplicate keys. Count every unquoted colon, then compare
// to exact shape's field count. Full UTF-8 string/escape and integer lexical checks.
static NSUInteger Fields(NSData *data){
 const unsigned char *b=data.bytes;NSUInteger n=data.length,count=0,depth=0;BOOL quote=NO,first=YES;unsigned char last=0;
 for(NSUInteger i=0;i<n;i++){
  unsigned char c=b[i];
  if(quote&&c=='\\'){
   if(++i==n)return 0;
   if(b[i]=='u'){
    if(n-i<5)return 0;int unit=HexUnit(b+i+1);i+=4;
    if(unit<=0||(unit>=0xdc00&&unit<=0xdfff))return 0;
    if(unit>=0xd800&&unit<=0xdbff){if(n-i<7||b[i+1]!='\\'||b[i+2]!='u')return 0;int low=HexUnit(b+i+3);if(low<0xdc00||low>0xdfff)return 0;i+=6;}
   }else {
    unsigned char e=b[i];
    if(e!='"'&&e!='\\'&&e!='/'&&e!='b'&&e!='f'&&e!='n'&&e!='r'&&e!='t')return 0;
   }
   continue;
  }
  if(c=='"'){quote=!quote;continue;}
  if(quote){if(c<32)return 0;continue;}
  if(Space(c))continue;
  if(first){if(c!='{')return 0;first=NO;}
  if(c=='{'||c=='['){if(++depth>3)return 0;}
  else if(c=='}'||c==']'){if(!depth||last==',')return 0;depth--;}
  else if(c==':')count++;
  else if(c=='-'||Digit(c)){
   NSUInteger j=i;if(c=='-'&&(++j==n||!Digit(b[j])))return 0;
   unsigned long long value=0;
   if(b[j]=='0'&&j+1<n&&Digit(b[j+1]))return 0;
   for(;j<n&&Digit(b[j]);j++){unsigned d=b[j]-'0';if(value>(9007199254740991ULL-d)/10)return 0;value=value*10+d;}
   if(j<n&&!Space(b[j])&&b[j]!=','&&b[j]!=']'&&b[j]!='}')return 0;
   i=j-1;
  }else if(!c)return 0;
  last=c;
 }
 return !quote&&!depth&&last=='}'?count:0;
}
NSDictionary *WDV3Parse(NSData *data,NSError **error){
 if(!data.length||data.length>16*1024*1024||![[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding])return V3Fail(error,@"学习文件不是有效 UTF-8 或超过16 MiB。");
 NSUInteger count=Fields(data);if(!count)return V3Fail(error,@"仅支持 V3：JSON 格式、数字或嵌套错误，V2/未知版本不支持。");
 id raw=[NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
 NSDictionary *validated=WDV3Validate(raw,error);if(!validated)return nil;
 NSUInteger expected=[raw count];for(NSString *table in WDV3Tables())for(NSDictionary *r in raw[table])expected+=r.count;
 return expected==count?validated:V3Fail(error,@"JSON 存在重复字段。");
}
static NSInteger Priority(NSDictionary *r){return [r[@"id"] length]==32?2:[r[@"kind"] isEqual:@"snapshot"]?1:0;}
NSComparisonResult WDV3EventOrder(NSDictionary *a,NSDictionary *b){
 long long x=a[@"at_ms"]==NSNull.null?-1:[a[@"at_ms"] longLongValue],y=b[@"at_ms"]==NSNull.null?-1:[b[@"at_ms"] longLongValue];
 if(x!=y)return x<y?NSOrderedAscending:NSOrderedDescending;
 NSInteger pa=Priority(a),pb=Priority(b);if(pa!=pb)return pa<pb?NSOrderedAscending:NSOrderedDescending;
 return [a[@"id"] compare:b[@"id"] options:NSLiteralSearch];
}
NSDictionary *WDV3Plan(NSDictionary *local,NSDictionary *incoming,NSError **error){
 NSDictionary *a=WDV3Validate(local,error),*b=WDV3Validate(incoming,error);if(!a||!b)return nil;
 NSMutableDictionary *merged=[WDV3Empty() mutableCopy];NSUInteger added=0,updated=0,skipped=0,conflicts=0;
 for(NSString *table in WDV3Tables()){
  NSString *key=WDV3Key(table);NSMutableDictionary *map=[NSMutableDictionary dictionary];for(NSDictionary *r in a[table])map[r[key]]=r;
  for(NSDictionary *r in b[table]){
   NSDictionary *old=map[r[key]];if(!old){map[r[key]]=r;added++;continue;}
   if([r isEqualToDictionary:old]){skipped++;continue;}
   if([table isEqual:@"lookup_baselines"]){if([r[@"count"] longLongValue]>[old[@"count"] longLongValue]){map[r[key]]=r;updated++;}else skipped++;conflicts++;}
   else if([table isEqual:@"sentences"]){
    NSMutableDictionary *x=[old mutableCopy],*y=[r mutableCopy];id xt=x[@"created_at_ms"],yt=y[@"created_at_ms"];x[@"created_at_ms"]=NSNull.null;y[@"created_at_ms"]=NSNull.null;
    if(![x isEqual:y])return V3Fail(error,@"例句存在相同标识但不同内容，整个导入已拒绝。");
    x[@"created_at_ms"]=xt==NSNull.null?yt:yt==NSNull.null?xt:[xt longLongValue]<[yt longLongValue]?xt:yt;
    if([x isEqual:old])skipped++;else updated++;map[r[key]]=x;conflicts++;
   }else return V3Fail(error,@"相同标识具有不同内容，整个导入已拒绝。");
  }
  merged[table]=map.allValues;
 }
 NSDictionary *valid=WDV3Validate(merged,error);if(!valid)return nil;
 NSData *bytes=[NSJSONSerialization dataWithJSONObject:valid options:0 error:NULL];if(!bytes||bytes.length>16*1024*1024)return V3Fail(error,@"合并超出16 MiB。");
 // Count materialized rating/favorite winner conflicts without exposing private content.
 for(NSString *table in @[@"rating_events",@"favorite_events"]){
  NSString *key=[table isEqual:@"rating_events"]?@"term_id":@"sentence_id";
  NSMutableDictionary *one=[NSMutableDictionary dictionary],*two=[NSMutableDictionary dictionary];
  for(NSDictionary *r in a[table])if(!one[r[key]]||WDV3EventOrder(r,one[r[key]])>0)one[r[key]]=r;
  for(NSDictionary *r in b[table])if(!two[r[key]]||WDV3EventOrder(r,two[r[key]])>0)two[r[key]]=r;
  for(NSString *k in one)if(two[k]&&![one[k] isEqual:two[k]])conflicts++;
 }
 // Materialized differences: never report a tombstoned incoming sentence as new.
 added=0;updated=0;skipped=0;NSUInteger removed=0;
 for(NSString *table in WDV3Tables()){
  NSString *key=WDV3Key(table);NSMutableDictionary *before=[NSMutableDictionary dictionary],*after=[NSMutableDictionary dictionary];
  for(NSDictionary *r in a[table])before[r[key]]=r;
  for(NSDictionary *r in valid[table]){after[r[key]]=r;if(!before[r[key]])added++;else if(![before[r[key]] isEqual:r])updated++;}
  for(NSString *k in before)if(!after[k])removed++;
  for(NSDictionary *r in b[table])if(!after[r[key]]||[before[r[key]] isEqual:after[r[key]]])skipped++;
 }
 return @{@"baseline":a,@"merged":valid,@"added":@(added),@"updated":@(updated),@"skipped":@(skipped),@"removed":@(removed),@"conflicts":@(conflicts)};
}
