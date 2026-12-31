#import "SongID.h"
#import "Lyrics.h"

static inline NSArray *timedRows(NSDictionary *payload, NSString *key, NSArray *meta, double duration) {
    if (![payload isKindOfClass:NSDictionary.class] || ![payload[@"code"] isEqual:@200]) return @[];
    id section = payload[key];
    if (![section isKindOfClass:NSDictionary.class]) return @[];
    NSString *lrc = section[@"lyric"];
    if (![lrc isKindOfClass:NSString.class] || !lrc.length || lrc.length > 512*1024) return @[];
    NSArray *lines = parseLRC(lrc, meta[0], meta[1], duration);
    if (duration > 0 && [lines.lastObject[0] doubleValue] > duration+5) return @[];
    return lines;
}

static inline NSInteger rowIndex(NSArray *lines, double time) {
    NSInteger lo = 0, hi = lines.count;
    while (lo < hi) {
        NSInteger mid = lo + (hi-lo)/2;
        if ([lines[mid][0] doubleValue] <= time) lo = mid+1;
        else hi = mid;
    }
    return lo-1;
}

static inline NSString *lineAt(NSArray *lines, double time) {
    NSInteger i=rowIndex(lines,time);
    return i<0 ? @"" : lines[i][1];
}

// Translations sometimes skip instrumental sections or untranslated verses.
static inline NSString *captionAt(NSArray *lines, NSArray *translation, double time) {
    NSInteger i=rowIndex(lines,time);
    if (i<0) return @"";
    NSString *original=lines[i][1];
    if (!translation.count || !original.length) return original;
    double start=[lines[i][0] doubleValue];
    NSInteger t=rowIndex(translation,MIN(time,start+0.35));
    if (t>=0 && fabs([translation[t][0] doubleValue]-start)<=0.35 &&
        [translation[t][1] length]) return translation[t][1];
    return original;
}

// A lookup belongs to exactly one playback item. The UI releases it on a track or PID change.
// All state changes are serialized on the main queue. Background jobs capture only a weak owner.
@interface HBLyrics : NSObject
@property(copy) NSString *songID;
@property(copy) NSString *status;
@property(copy) NSArray *original;
@property(copy) NSArray *translated;
@property(strong) NSURLSessionDataTask *task;
@property BOOL resolving, finished;
@property double nextAttempt;
@property NSUInteger attempts;
- (void)tick:(pid_t)pid meta:(NSArray *)meta duration:(double)duration identifier:(id)identifier;
@end

@implementation HBLyrics
- (void)dealloc { [_task cancel]; }

+ (NSURLSession *)session {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.HTTPShouldSetCookies = NO;
        config.HTTPCookieStorage = nil;
        config.URLCredentialStorage = nil;
        config.URLCache = nil;
        config.timeoutIntervalForRequest = 8;
        config.timeoutIntervalForResource = 12;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

+ (NSCache *)cache {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 32; });
    return cache;
}

- (void)load:(NSArray *)meta duration:(double)duration {
    NSString *key = self.songID;
    NSArray *cached = [HBLyrics.cache objectForKey:key];
    if (cached) {
        self.original = cached[0];
        self.translated = cached[1];
        self.finished = YES;
        self.status = @"网易云 · 内存缓存";
        return;
    }
    self.status = @"正在获取同步歌词";
    NSString *url = [@"https://music.163.com/api/song/lyric?lv=-1&tv=-1&kv=-1&id=" stringByAppendingString:key];
    __weak HBLyrics *owner = self;
    self.task = [HBLyrics.session dataTaskWithURL:[NSURL URLWithString:url]
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
        BOOL ok = !error && [(NSHTTPURLResponse *)resp statusCode] == 200 &&
                  [resp.URL.host isEqual:@"music.163.com"] && data.length && data.length < 2*1024*1024;
        id payload = ok ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        BOOL valid = [payload isKindOfClass:NSDictionary.class] && [payload[@"code"] isEqual:@200];
        NSArray *original = timedRows(payload, @"lrc", meta, duration);
        NSArray *translation = timedRows(payload, @"tlyric", meta, duration);
        dispatch_async(dispatch_get_main_queue(), ^{
            HBLyrics *item = owner;
            if (!item) return;
            item.task = nil;
            if (!valid) {
                item.attempts++;
                item.nextAttempt = NSProcessInfo.processInfo.systemUptime + (item.attempts == 1 ? 5 : 30);
                item.status = @"在线请求失败";
                return;
            }
            item.finished = YES;
            item.original = original;
            item.translated = translation;
            item.status = original.count ? @"网易云 · 同步歌词" : @"网易云 · 无同步歌词";
            if (original.count) {
                [HBLyrics.cache setObject:@[original, translation] forKey:key];
                NSLog(@"HyggeBar: timed lyrics ready (%lu lines)", (unsigned long)original.count);
            }
        });
    }];
    [self.task resume];
}

- (void)tick:(pid_t)pid meta:(NSArray *)meta duration:(double)duration identifier:(id)identifier {
    if (self.finished || self.task || self.resolving || duration <= 0 ||
        NSProcessInfo.processInfo.systemUptime < self.nextAttempt) return;
    if (self.songID) { [self load:meta duration:duration]; return; }
    self.resolving = YES;
    self.status = @"核对网易云歌曲 ID";
    __weak HBLyrics *owner = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *match = currentID(pid, meta, duration, identifier);
            dispatch_async(dispatch_get_main_queue(), ^{
                HBLyrics *item = owner;
                if (!item) return;
                item.resolving = NO;
                if (!match) {
                    item.status = @"未确认歌曲 ID";
                    item.nextAttempt = NSProcessInfo.processInfo.systemUptime + 2;
                    return;
                }
                item.songID = match;
                [item load:meta duration:duration];
            });
        }
    });
}
@end
