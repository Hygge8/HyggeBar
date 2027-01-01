#import <Foundation/Foundation.h>
#import <libproc.h>
#import <fcntl.h>
#import <sqlite3.h>

// The media item identifier may be a per-play UUID. Never turn digits inside a UUID into a song ID.
static NSString *numericID(id value) {
    if ([value isKindOfClass:NSNumber.class]) value = [value stringValue];
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 19) return nil;
    NSString *s = value;
    if ([s hasPrefix:@"0"] || [s rangeOfCharacterFromSet:
        [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet]].location != NSNotFound)
        return nil;
    return s;
}

static NSString *cacheID(NSString *path, NSString *directory) {
    if (![path.stringByDeletingLastPathComponent isEqual:directory] || ![path.pathExtension isEqual:@"uc!"])
        return nil;
    NSArray *parts = [path.lastPathComponent componentsSeparatedByString:@"-_-_"];
    return parts.count >= 3 ? numericID(parts.firstObject) : nil;
}

// Read descriptor metadata only. Skip the write-only download/preload handles.
// Each value holds the read position, current file length and nominal kbps.
static NSDictionary *playbackCursors(pid_t pid, NSString *root) {
    NSString *directory = [root stringByAppendingPathComponent:@"Caches/online_play_cache"];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (bytes <= 0 || bytes > 16*1024*1024) return @{};
    NSMutableData *buffer = [NSMutableData dataWithLength:bytes*2];
    struct proc_fdinfo *fds = buffer.mutableBytes;
    int length = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, bytes*2);
    NSMutableDictionary *cursors = [NSMutableDictionary dictionary];
    for (int i = 0; i < length/(int)sizeof(*fds); i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath v = {0};
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &v, sizeof v) != sizeof v) continue;
        if (!(v.pfi.fi_openflags & FREAD) || !strstr(v.pvip.vip_path, "/online_play_cache/")) continue;
        NSString *path = [NSString stringWithUTF8String:v.pvip.vip_path];
        NSString *candidate = cacheID(path, directory);
        if (!candidate || v.pfi.fi_offset < 0) continue;
        NSArray *parts = [path.lastPathComponent componentsSeparatedByString:@"-_-_"];
        cursors[candidate] = @[@(v.pfi.fi_offset), @(v.pvip.vip_vi.vi_stat.vst_size), @([parts[1] intValue])];
    }
    return cursors;
}

static NSString *canonical(NSString *s) {
    if (![s isKindOfClass:NSString.class]) return @"";
    return [[[s precomposedStringWithCanonicalMapping] lowercaseString]
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL exactTrack(NSDictionary *json, NSString *songID, NSArray *meta, double duration) {
    if (![json isKindOfClass:NSDictionary.class] || ![numericID(json[@"id"]) isEqual:songID]) return NO;
    if (!canonical(meta[0]).length || ![canonical(json[@"name"]) isEqual:canonical(meta[0])]) return NO;
    if (![json[@"duration"] respondsToSelector:@selector(doubleValue)] || !(duration > 0) ||
        fabs([json[@"duration"] doubleValue]/1000.0 - duration) > 2.0) return NO;
    if (canonical(meta[2]).length && (![json[@"album"] isKindOfClass:NSDictionary.class] ||
        ![canonical(json[@"album"][@"name"]) isEqual:canonical(meta[2])])) return NO;
    if (![json[@"artists"] isKindOfClass:NSArray.class]) return NO;
    NSMutableArray *names = [NSMutableArray array];
    for (id a in json[@"artists"]) {
        if (![a isKindOfClass:NSDictionary.class] || !canonical(a[@"name"]).length) return NO;
        [names addObject:canonical(a[@"name"])];
    }
    NSString *artist = canonical(meta[1]);
    if (!artist.length || !names.count) return NO;
    for (NSString *separator in @[@"/", @" / ", @", ", @"、", @" & ", @",", @"，", @"&", @"; "])
        if ([[names componentsJoinedByString:separator] isEqual:artist]) return YES;
    return NO;
}

// Only look up IDs supplied by the active player. Never pick a result by title or by recency.
static NSString *verifiedID(NSSet *ids, NSString *database, NSArray *meta, double duration) {
    if (!ids.count) return nil;
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(database.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return nil;
    }
    sqlite3_busy_timeout(db, 120);
    NSMutableSet *matches = [NSMutableSet set];
    for (NSString *query in @[@"SELECT jsonStr FROM dbTrack WHERE id=?",
                              @"SELECT jsonStr FROM historyTracks WHERE id=?"]) {
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, query.UTF8String, -1, &stmt, NULL) != SQLITE_OK) continue;
        for (NSString *songID in ids) {
            sqlite3_bind_text(stmt, 1, songID.UTF8String, -1, SQLITE_TRANSIENT);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                const void *bytes = sqlite3_column_blob(stmt, 0);
                int length = sqlite3_column_bytes(stmt, 0);
                if (bytes && length > 0 && length < 2*1024*1024) {
                    NSData *data = [NSData dataWithBytes:bytes length:length];
                    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if (exactTrack(json, songID, meta, duration)) [matches addObject:songID];
                }
            }
            sqlite3_reset(stmt);
        }
        sqlite3_finalize(stmt);
    }
    sqlite3_close(db);
    return matches.count == 1 ? matches.anyObject : nil;
}

static inline NSString *currentID(pid_t pid, NSArray *meta, double duration, id mediaIdentifier) {
    NSString *root = [@"~/Library/Application Support/com.netease.163music" stringByExpandingTildeInPath];
    NSString *db = [root stringByAppendingPathComponent:@"Documents/storage/sqlite_storage.sqlite3"];
    NSString *direct = numericID(mediaIdentifier);
    NSSet *ids = [NSSet setWithArray:playbackCursors(pid, root).allKeys];
    if (!ids.count && direct) ids = [NSSet setWithObject:direct];
    return verifiedID(ids, db, meta, duration);
}
