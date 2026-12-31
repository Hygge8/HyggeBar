#import <Cocoa/Cocoa.h>
#import "OnlineLyrics.h"
#import "Spectrum.h"

static void testIdentity(void) {
    assert(!numericID(@"A2A7-17CC"));
    assert(!numericID(@"1&lv=100"));
    assert(!numericID(@"0"));
    assert([numericID(@301) isEqual:@"301"]);
    assert([cacheID(@"/cache/301-_-_320-_-_abcdef.uc!", @"/cache") isEqual:@"301"]);
    assert(!cacheID(@"/other/301-_-_320-_-_abcdef.uc!", @"/cache"));
    assert(!cacheID(@"/cache/301-_-_320-_-_abcdef.idx!", @"/cache"));

    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    sqlite3 *db = NULL;
    assert(sqlite3_open(path.fileSystemRepresentation, &db)==SQLITE_OK);
    assert(sqlite3_exec(db, "CREATE TABLE dbTrack (id TEXT PRIMARY KEY,jsonStr TEXT)", NULL,NULL,NULL)==SQLITE_OK);
    for (NSNumber *n in @[@301,@302,@303]) {
        // Two indistinguishable editions plus a preloaded track with a different duration.
        NSDictionary *record = @{@"id":n, @"name":@"Test", @"album":@{@"name":@"Studio"},
                                 @"artists":@[@{@"name":@"A"},@{@"name":@"B"}],
                                 @"duration":n.intValue==303 ? @123000 : @100000};
        NSData *json = [NSJSONSerialization dataWithJSONObject:record options:0 error:nil];
        sqlite3_stmt *stmt = NULL;
        assert(sqlite3_prepare_v2(db,"INSERT INTO dbTrack VALUES (?,?)",-1,&stmt,NULL)==SQLITE_OK);
        sqlite3_bind_int(stmt,1,n.intValue);
        sqlite3_bind_blob(stmt,2,json.bytes,(int)json.length,SQLITE_TRANSIENT);
        assert(sqlite3_step(stmt)==SQLITE_DONE);
        sqlite3_finalize(stmt);
    }
    sqlite3_close(db);
    NSArray *meta=@[@"Test",@"A / B",@"Studio"];
    NSSet *active=[NSSet setWithArray:@[@"301",@"303"]];
    assert([verifiedID(active,path,meta,100.1) isEqual:@"301"]);
    assert(!verifiedID([active setByAddingObject:@"302"],path,meta,100.1));
    assert(!verifiedID(active,path,@[@"Test",@"A / B",@"Live"],100));
    assert(!verifiedID(active,path,@[@"Test",@"A",@"Studio"],100));
    assert(!verifiedID(active,path,meta,110));
    assert(!verifiedID([NSSet set],path,meta,100));
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

static void testLyrics(void) {
    NSArray *r=parseLRC(@"[ti:T]\n[ar:A]\n[offset:250]\n[00:01.50][00:02]Test",@"T",@"A",10);
    assert(r.count==2 && [r[0][0] doubleValue]==1.25 && [r[1][0] doubleValue]==1.75);
    assert(!parseLRC(@"[ti:X]\n[00:01]Test",@"T",@"A",10).count);
    assert(!parseLRC(@"[ar:X]\n[00:01]Test",@"T",@"A",10).count);
    assert(!parseLRC(@"[length:200]\n[00:01]Test",@"T",@"A",10).count);
    NSDictionary *response=@{@"code":@200, @"lrc":@{@"lyric":@"[00:05]B\n[00:02]A\n[00:07]"},
                             @"tlyric":@{@"lyric":@"[00:02]甲\n[00:05]乙"}};
    NSArray *meta=@[@"T",@"A",@""];
    NSArray *original=timedRows(response,@"lrc",meta,10);
    assert([lineAt(original,0) isEqual:@""]);
    assert([lineAt(original,6) isEqual:@"B"]);
    assert([lineAt(original,2) isEqual:@"A"]);
    assert([lineAt(original,7) isEqual:@""]);
    assert([lineAt(timedRows(response,@"tlyric",meta,10),5) isEqual:@"乙"]);
    NSArray *sparse=@[@[@2,@"甲"]];
    assert([captionAt(original,sparse,2.4) isEqual:@"甲"]);
    assert([captionAt(original,sparse,5.4) isEqual:@"B"]);
    assert([captionAt(original,nil,2.4) isEqual:@"A"]);
    assert(!timedRows(@{@"code":@500},@"lrc",meta,10).count);
    assert(!timedRows(@{@"code":@200,@"lrc":NSNull.null},@"lrc",meta,10).count);
    assert(!timedRows(@{@"code":@200,@"lrc":@{@"lyric":@"[04:01]X"}},@"lrc",meta,10).count);

    // A released playback item can't publish a delayed response into the next one.
    __weak HBLyrics *old;
    @autoreleasepool {
        HBLyrics *a=[HBLyrics new];
        old=a;
        a.original=original;
    }
    HBLyrics *next=[HBLyrics new];
    assert(!old && !next.original.count);
    [HBLyrics.cache setObject:@[original,@[]] forKey:@"301"];
    next.songID=@"301";
    [next tick:0 meta:meta duration:10 identifier:nil];
    assert(next.finished && !next.task && next.original.count==3);
}

int main(void) { @autoreleasepool {
    testIdentity();
    testLyrics();
    float x[4800];
    for(int i=0;i<4800;i++) x[i]=0.05*sin(2*M_PI*640*i/48000);
    analyze(x,4800,48000);
    assert(bands[3]>0.4 && bands[2]<0.05);
    puts("Song identity, lyrics, timing, cache and spectrum tests passed");
}}
