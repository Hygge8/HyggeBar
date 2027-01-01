#import <Cocoa/Cocoa.h>
#import "OnlineLyrics.h"
#import "LocalPlayback.h"
#import "Transport.h"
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
    // The live playback ID must win over the most recent history row.
    assert(sqlite3_exec(db,"CREATE TABLE historyTracks AS SELECT id,jsonStr,123456 AS playtime FROM dbTrack WHERE id='303'",NULL,NULL,NULL)==SQLITE_OK);
    sqlite3_close(db);
    NSDictionary *first=localTrack(path,@"301");
    NSDictionary *second=localTrack(path,@"303");
    assert([first[@"duration"] intValue]==100 && [first[@"artist"] isEqual:@"A / B"]);
    assert([first[@"start"] doubleValue]==0 && [second[@"duration"] intValue]==123);
    assert(fabs([second[@"start"] doubleValue]-123.456)<0.001);
    assert(!localTrack(path,@"304"));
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

static void testLocalClock(void) {
    HBClock clock={0};
    NSArray *initial=@[@560000,@4000000,@320]; // 14 s of data read, 10 s actually played.
    advanceClock(&clock,1,10,100,initial,YES);
    assert(clock.moving && clock.position==10);
    advanceClock(&clock,2,11,100,initial,YES);
    assert(clock.position==11);
    advanceClock(&clock,2.25,11.25,100,initial,NO);
    advanceClock(&clock,3,12,100,initial,NO);
    assert(!clock.moving && clock.position==11);
    advanceClock(&clock,4,13,100,initial,YES);
    advanceClock(&clock,5,14,100,initial,YES);
    assert(clock.moving && clock.position==12);
    advanceClock(&clock,5.25,14.25,100,@[@2560000,@4000000,@320],YES);
    assert(fabs(clock.position-60)<1);
    advanceClock(&clock,5.5,14.5,100,@[@360000,@4000000,@320],YES);
    assert(fabs(clock.position-5)<1);
    // Core Audio may keep the device open briefly after pausing.
    for(int i=0;i<18;i++)
        advanceClock(&clock,5.75+i*0.25,15+i*0.25,100,@[@360000,@4000000,@320],YES);
    assert(!clock.moving);
    // Track change: ignore an empty cursor and stale previous-play timestamps.
    clock=(HBClock){0};
    advanceClock(&clock,11,999,100,@[@0,@0,@320],YES);
    assert(!clock.initialized);
    advanceClock(&clock,12,999,100,@[@160000,@4000000,@320],YES);
    assert(clock.moving && clock.position<1);
}

static void testTransport(void) {
    HBTransport intent={0};
    assert(displayedPlayback(&intent,YES,0));
    requestPlayback(&intent,NO,1,3);
    assert(!displayedPlayback(&intent,YES,1.1)); // Stale sample after pause.
    requestPlayback(&intent,YES,1.2,3);          // Rapid second tap.
    assert(displayedPlayback(&intent,NO,1.3));
    assert(displayedPlayback(&intent,YES,1.9) && !intent.pending);
    assert(!displayedPlayback(&intent,NO,2));    // Pause outside the Touch Bar.
    requestPlayback(&intent,YES,3,2);
    assert(!displayedPlayback(&intent,NO,5.1) && !intent.pending);
    HBClock c={0};
    NSArray *cursor=@[@560000,@4000000,@320];
    advanceClock(&c,10,10,100,cursor,YES);
    clockCommand(&c,NO,10.05);
    advanceClock(&c,10.25,10.25,100,cursor,YES);
    assert(!c.moving && c.position==10);        // Audio device still running.
    clockCommand(&c,YES,10.5);
    advanceClock(&c,10.75,10.75,100,cursor,YES);
    assert(c.moving && fabs(c.position-10.25)<0.001);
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
    testLocalClock();
    testTransport();
    testLyrics();
    float x[4800];
    for(int i=0;i<4800;i++) x[i]=0.05*sin(2*M_PI*640*i/48000);
    analyze(x,4800,48000);
    assert(bands[3]>0.4 && bands[2]<0.05);
    puts("Song identity, compatibility playback, transport feedback, pause, seek, lyrics, cache and spectrum tests passed");
}}
