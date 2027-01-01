#import <CoreAudio/CoreAudio.h>
#import "SongID.h"

// Local NetEase playback when macOS no longer supplies other apps' Now Playing metadata.
// Runs on a serial worker. No audio tap, microphone, accessibility or system settings changes.
static BOOL processIsPlaying(pid_t pid) {
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyTranslatePIDToProcessObject,
                                          kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectID object = 0;
    UInt32 size = sizeof(object), running = 0;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof(pid), &pid,
                                   &size, &object) || !object) return NO;
    address.mSelector = kAudioProcessPropertyIsRunningOutput;
    return !AudioObjectGetPropertyData(object, &address, 0, NULL, &size, &running) && running;
}

// Both queries are keyed by the actual open song. History supplies a start time, never an ID.
static NSDictionary *localTrack(NSString *dbPath, NSString *songID) {
    sqlite3 *db = NULL;
    if (!numericID(songID)) return nil;
    if (sqlite3_open_v2(dbPath.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return nil;
    }
    sqlite3_busy_timeout(db, 100);
    NSDictionary *meta = nil;
    for (NSString *query in @[@"SELECT jsonStr,playtime FROM historyTracks WHERE id=?",
                              @"SELECT jsonStr,0 FROM dbTrack WHERE id=?"]) {
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db,query.UTF8String,-1,&stmt,NULL) != SQLITE_OK) continue;
        sqlite3_bind_text(stmt,1,songID.UTF8String,-1,SQLITE_TRANSIENT);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            int length = sqlite3_column_bytes(stmt,0);
            if (length > 0 && length < 2*1024*1024) {
                NSData *data = [NSData dataWithBytes:sqlite3_column_blob(stmt,0) length:length];
                id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([obj isKindOfClass:NSDictionary.class] && [numericID(obj[@"id"]) isEqual:songID] &&
                    canonical(obj[@"name"]).length && [obj[@"artists"] isKindOfClass:NSArray.class] &&
                    [obj[@"duration"] respondsToSelector:@selector(doubleValue)]) {
                    NSMutableArray *names = [NSMutableArray array];
                    for (id a in obj[@"artists"]) {
                        if ([a isKindOfClass:NSDictionary.class] && canonical(a[@"name"]).length)
                            [names addObject:a[@"name"]];
                    }
                    id album = [obj[@"album"] isKindOfClass:NSDictionary.class] ? obj[@"album"][@"name"] : nil;
                    double duration = [obj[@"duration"] doubleValue] / 1000.0;
                    if (names.count && duration > 0 && isfinite(duration)) {
                        meta = @{@"title":obj[@"name"], @"artist":[names componentsJoinedByString:@" / "],
                                 @"album":canonical(album).length ? album : @"", @"duration":@(duration),
                                 @"start":@(sqlite3_column_int64(stmt,1)/1000.0)};
                    }
                }
            }
        }
        sqlite3_finalize(stmt);
        if (meta) break;
    }
    sqlite3_close(db);
    return meta;
}

typedef struct {
    BOOL initialized, output, moving;
    double position, lastTick, lastRead, previousCursor, lead, stallWindow;
} HBClock;

// Apply a successful local transport command in the same queue as the next sample.
// A new read or an output restart can subsequently correct the predicted state.
static void clockCommand(HBClock *c, BOOL resume, double now) {
    if (!c->initialized) return;
    c->moving = resume;
    c->lastTick = now;
    c->lastRead = resume ? now : -1e9;
}

// Model the prefetch window instead of snapping the lyric to each buffered block.
static void advanceClock(HBClock *c, double now, double age, double duration, NSArray *cursor, BOOL output) {
    double offset = [cursor[0] doubleValue], length = [cursor[1] doubleValue];
    double kbps = [cursor[2] doubleValue];
    double nominal = (kbps >= 32 && kbps <= 512) ? kbps * 125 : 0;
    double bytesPerSecond = length / duration;
    // A partially downloaded file has a misleading length.
    if (nominal && bytesPerSecond < 0.50 * nominal) bytesPerSecond = nominal;
    if (bytesPerSecond <= 0) { *c=(HBClock){0}; return; }
    double readTime = offset / bytesPerSecond;
    double block = 65536 / bytesPerSecond;
    if (!offset || length<=0) { *c=(HBClock){0}; return; }
    double estimate = MAX(0,readTime - (c->lead>0 ? c->lead : 3.1 + block/2));
    double elapsed = now - c->lastTick;
    BOOL advanced = c->previousCursor != offset;
    BOOL changed = !c->initialized || elapsed>3 || elapsed<0;
    BOOL atEnd = readTime >= duration-0.15;
    if (changed) {
        c->position = (age >= 0 && age <= duration && fabs(age-estimate)<MAX(3.0,block)) ? age : estimate;
        c->lastRead = now;
    } else {
        if (c->moving && output) c->position += elapsed;
        // Seek, repeat, or a prolonged pause. Keep the estimate continuous between reads.
        if (advanced) {
            // Nominal bitrate is not exact for variable-rate tracks. Only treat
            // a discontinuous byte jump as a seek, not gradual encoder drift.
            double jump = (offset - c->previousCursor) / bytesPerSecond;
            if (jump < 0 || (jump > MAX(3.0,1.8*block) && fabs(c->position-estimate)>2.0))
                c->position = estimate;
            else if (!atEnd && output && c->moving && elapsed<1.0) {
                // Re-estimate the read-ahead per stream at block boundaries.
                double lead = readTime - c->position;
                if (lead>1.0 && lead<10.0)
                    c->lead = c->lead>0 ? 0.8*c->lead+0.2*lead : lead;
            }
            c->lastRead = now;
        }
        if (output && !c->output) c->lastRead = now;
    }
    c->position = MIN(duration,MAX(0,c->position));
    c->stallWindow = MAX(2.0,block+0.9);
    c->moving = output && c->position<duration &&
        ((atEnd && c->lastRead>=0) || now-c->lastRead<c->stallWindow);
    c->initialized = YES;
    c->output = output;
    c->lastTick = now;
    c->previousCursor = offset;
}

@interface HBLocalPlayer : NSObject {
    HBClock _clock;
    NSString *_song;
    NSDictionary *_track;
    pid_t _pid;
    double _firstSeen;
}
- (NSDictionary *)snapshot:(pid_t)pid;
- (void)commandForSong:(NSString *)song resume:(BOOL)resume at:(double)now;
@end

@implementation HBLocalPlayer
- (void)commandForSong:(NSString *)song resume:(BOOL)resume at:(double)now {
    if ([_song isEqual:song]) clockCommand(&_clock,resume,now);
}
- (NSDictionary *)snapshot:(pid_t)pid {
    if (!pid) return nil;
    NSString *root = [@"~/Library/Application Support/com.netease.163music" stringByExpandingTildeInPath];
    NSDictionary *cursors = playbackCursors(pid,root);
    if (cursors.count != 1) return nil;
    NSString *song = cursors.allKeys.firstObject;
    double t=NSProcessInfo.processInfo.systemUptime;
    if (pid!=_pid || ![song isEqual:_song]) {
        _firstSeen=t;
        _track=nil;
    }
    if (!_track) {
        _pid = pid;
        _song = song;
        _track = localTrack([root stringByAppendingPathComponent:@"Documents/storage/sqlite_storage.sqlite3"],song);
        _clock = (HBClock){0};
    }
    if (!_track) return nil;
    double age = NSDate.date.timeIntervalSince1970 - [_track[@"start"] doubleValue];
    if ((age < 0 || age>[_track[@"duration"] doubleValue]) && t-_firstSeen<1.2) {
        // The client can publish the new file before committing its playback timestamp.
        _track=nil;
        return nil;
    }
    advanceClock(&_clock,t,age,[_track[@"duration"] doubleValue],
                 cursors[song],processIsPlaying(pid));
    if (!_clock.initialized) return nil;
    return @{@"HBStallWindow":@(_clock.stallWindow),
             @"kMRMediaRemoteNowPlayingInfoTitle":_track[@"title"],
             @"kMRMediaRemoteNowPlayingInfoArtist":_track[@"artist"],
             @"kMRMediaRemoteNowPlayingInfoAlbum":_track[@"album"],
             @"kMRMediaRemoteNowPlayingInfoDuration":_track[@"duration"],
             @"kMRMediaRemoteNowPlayingInfoContentItemIdentifier":song,
             @"kMRMediaRemoteNowPlayingInfoElapsedTime":@(_clock.position),
             @"kMRMediaRemoteNowPlayingInfoPlaybackRate":@(_clock.moving ? 1 : 0),
             @"kMRMediaRemoteNowPlayingInfoTimestamp":NSDate.date};
}
@end
