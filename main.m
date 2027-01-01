#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import "OnlineLyrics.h"
#import "LocalPlayback.h"
#import "Transport.h"
#import "Spectrum.h"

@interface NSTouchBar (Presentation)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)bar systemTrayItemIdentifier:(NSString *)identifier;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)bar;
@end
static void (*getPID)(dispatch_queue_t,void(^)(pid_t));
static void (*getInfo)(dispatch_queue_t,void(^)(NSDictionary *));
static BOOL (*sendCommand)(int,id);
static id field(NSDictionary *d,NSString *key){
    return d[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
}
static NSString *folder(void){return [@"~/Music/LyricsX" stringByExpandingTildeInPath];}
static NSString *track;
static NSArray *identity;
static HBLyrics *online;
static BOOL netease, onlineEnabled, translated, desktopEnabled, menuLyrics, preferImported;
static NSPanel *desktop;
static NSTextField *desktopText;
static NSMenuItem *source, *timingItem;
static NSUInteger pollGeneration;
static BOOL localMode;
static pid_t localPID;
static double lastSnapshot, retrySystemAt;
static dispatch_queue_t playbackQueue;
static HBLocalPlayer *localPlayer;
static BOOL sampling, awaitingSystem;
static NSArray *rows;
static pid_t player;
static BOOL playing,shown,otherPlayers;
static HBTransport transport;
static double feedbackTimeout;

static NSTouchBar *bar;
static NSStatusItem *status;
static NSButton *play;
static NSImageView *cover;
static NSMenuItem *spectrum,*now;
static double lastRead,pausedAt,trackDuration,adjustment;
static NSData *art;

@interface Strip:NSView
@property(copy) NSString *line;
@property double progress;
@property double since;
@end
@implementation Strip
- (NSSize)intrinsicContentSize{return NSMakeSize(380,30);}
- (void)drawRect:(NSRect)rect {
    CGFloat width=self.bounds.size.width;
    CGFloat w=width-(tap?56:0);
    NSDictionary *style=@{NSFontAttributeName:[NSFont systemFontOfSize:14 weight:NSFontWeightMedium],NSForegroundColorAttributeName:NSColor.whiteColor};
    CGFloat length=[_line sizeWithAttributes:style].width;
    CGFloat x=(w-length)/2;
    if (length>w) {
        double elapsed=NSDate.timeIntervalSinceReferenceDate-_since;
        x=-MIN(length-w,MAX(0,elapsed-0.65)*48);
    }
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(0,2,w,28));
    [_line drawAtPoint:NSMakePoint(x,7) withAttributes:style];
    [NSGraphicsContext restoreGraphicsState];
    [NSColor.darkGrayColor setFill];NSRectFill(NSMakeRect(0,1,w,1));
    [NSColor.systemPinkColor setFill];NSRectFill(NSMakeRect(0,1,w*_progress,1.5));
    if(tap)for(int i=0;i<8;i++){
        CGFloat h=2+24*bands[i];
        [[NSColor colorWithHue:0.93-i*0.035 saturation:0.68 brightness:1 alpha:1] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(w+8+i*6,15-h/2,4,h) xRadius:2 yRadius:2] fill];
    }
}
@end
static Strip *strip;
static void hide(void){
    if(shown)[NSTouchBar dismissSystemModalTouchBar:bar];
    shown=NO;
    stopAudio();spectrum.state=0;
}
static void show(void){
    if(!shown && player){
        [NSTouchBar presentSystemModalTouchBar:bar systemTrayItemIdentifier:nil];
        shown=YES;
        NSLog(@"HyggeBar presented");
    }
}
static void readRows(double duration){
    NSString *stem=[track stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    rows=@[];
    for(NSString *ext in @[@"lrc",@"lrcx"]){
        NSString *path=[[folder() stringByAppendingPathComponent:stem] stringByAppendingPathExtension:ext];
        NSString *text=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if(!text)continue;
        rows=parseLRC(text,[now.representedObject firstObject],now.representedObject[1],duration);
        if(rows.count)break;
    }
}
static void setCaption(NSString *line) {
    if (![strip.line isEqual:line]) {
        strip.line = line;
        strip.since = NSDate.timeIntervalSinceReferenceDate;
    }
    strip.needsDisplay = YES;
    NSString *small = @"";
    if (menuLyrics && playing && line.length) {
        NSRange range = [line rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,MIN(line.length,18))];
        small = [@" " stringByAppendingString:[line substringWithRange:range]];
        if (NSMaxRange(range)<line.length) small = [small stringByAppendingString:@"…"];
    }
    if (![status.button.title isEqual:small]) {
        status.length = small.length ? NSVariableStatusItemLength : NSSquareStatusItemLength;
        status.button.title = small;
    }
    if (desktopEnabled && playing && line.length) {
        desktopText.stringValue = line;
        if (!desktop.isVisible) {
            NSRect frame = NSScreen.mainScreen.visibleFrame;
            [desktop setFrameOrigin:NSMakePoint(NSMidX(frame)-NSWidth(desktop.frame)/2, NSMinY(frame)+55)];
            [desktop orderFrontRegardless];
        }
    } else if (desktop.isVisible) [desktop orderOut:nil];
}

static void renderPlayback(BOOL live) {
    NSString *label=live?@"暂停":@"播放";
    play.image=[NSImage imageWithSystemSymbolName:live?@"pause.fill":@"play.fill" accessibilityDescription:label];
    play.accessibilityLabel=label;
    play.needsDisplay=YES;
}

static void clearItem(void) {
    transport=(HBTransport){0};
    online=nil;
    track=nil;
    identity=nil;
    rows=nil;
    playing=NO;
    now.title=@"等待音乐播放";
    now.representedObject=nil;
    source.title=@"暂无歌词";
    [timingItem setTitle:@"歌词时间"];
    setCaption(@"");
    hide();
}

static void update(NSDictionary *d) {
    NSString *title=field(d,@"Title"), *artist=field(d,@"Artist")?:@"", *album=field(d,@"Album")?:@"";
    if (!title.length) { if (track) clearItem(); return; }
    double rate=[field(d,@"PlaybackRate") doubleValue], duration=[field(d,@"Duration") doubleValue];
    double pos=[field(d,@"ElapsedTime") doubleValue]-rate*[field(d,@"Timestamp") timeIntervalSinceNow];
    double clock=NSDate.timeIntervalSinceReferenceDate;
    id mediaID=field(d,@"ContentItemIdentifier")?:@"";
    NSArray *key=@[title,artist,album,mediaID,@(llround(duration))];
    BOOL changed=![identity isEqual:key];
    if (changed) {
        identity=key;
        transport=(HBTransport){0};
        track=artist.length?[NSString stringWithFormat:@"%@ - %@",title,artist]:title;
        adjustment=0;
        timingItem.title=@"歌词时间";
        now.representedObject=@[title,artist,album];
        now.title=track;
        rows=nil;
        online=nil;
        preferImported=NO;
        lastRead=0;
        art=nil;
        cover.image=[NSImage imageWithSystemSymbolName:@"music.note" accessibilityDescription:@"音乐"];
    }
    NSData *image=field(d,@"ArtworkData");
    if (image.length && ![art isEqual:image]) {
        art=image;
        cover.image=[[NSImage alloc] initWithData:image];
    }
    trackDuration=duration;
    feedbackTimeout=localMode ? MAX(1.25,[d[@"HBStallWindow"] doubleValue]+0.55) : 1.25;
    BOOL live=displayedPlayback(&transport,rate>0 && !(duration>0 && pos>duration+2),
                                NSProcessInfo.processInfo.systemUptime);
    if (transport.pending && !live && rate>0) pos=strip.progress*duration;
    if (netease && onlineEnabled && live && !preferImported) {
        if (!online) online=[HBLyrics new];
        [online tick:player meta:now.representedObject duration:duration identifier:mediaID];
    }
    BOOL useCloud=online.original.count && !preferImported;
    if (!useCloud && clock-lastRead>2) {
        readRows(duration);
        lastRead=clock;
    }
    BOOL awaiting=online && !online.finished && !online.attempts &&
                  (online.resolving || online.task);
    NSString *state=preferImported ? @"手动导入" : (online.status ?: @"本地模式");
    if (online.songID) state=[state stringByAppendingFormat:@"  ·  ID %@",online.songID];
    if (!useCloud && !preferImported && !awaiting) state=[state stringByAppendingString:rows.count?@"  ·  本地歌词":@"  ·  显示歌名"];
    if (localMode) state=[@"兼容模式  ·  " stringByAppendingString:state];
    if (![source.title isEqual:state]) source.title=state;
    NSArray *timed=useCloud ? online.original : (awaiting?nil:rows);
    NSString *line=captionAt(timed, useCloud && translated ? online.translated : nil, pos+adjustment);
    strip.progress=duration>0?MIN(1,MAX(0,pos/duration)):0;
    BOOL resumed=live && (!playing || changed);
    if (!live && (playing || changed)) pausedAt=clock;
    if (!live && clock-pausedAt>12 && shown) hide();
    if (changed || live!=playing) renderPlayback(live);
    playing=live;
    setCaption(line.length?line:track);
    if (resumed) show();
}
static pid_t neteasePID(void) {
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.netease.163music"].firstObject.processIdentifier;
}

static void selectPlayer(pid_t pid, BOOL isNetEase, BOOL local) {
    if (player!=pid || localMode!=local) {
        if (player || track) clearItem();
        player=pid;
        localMode=local;
    }
    netease=isNetEase;
}

static void pollLocal(void) {
    if (sampling) return;
    pid_t pid=neteasePID();
    if (!pid) {
        selectPlayer(0,NO,NO);
        localPID=0;
        return;
    }
    if (pid!=localPID) {
        localPID=pid;
        lastSnapshot=0;
        localPlayer=[HBLocalPlayer new];
    }
    HBLocalPlayer *reader=localPlayer;
    sampling=YES;
    dispatch_async(playbackQueue, ^{
        @autoreleasepool {
            NSDictionary *snapshot=[reader snapshot:pid];
            dispatch_async(dispatch_get_main_queue(), ^{
                sampling=NO;
                if (reader!=localPlayer || pid!=neteasePID()) return;
                double t=NSProcessInfo.processInfo.systemUptime;
                if (!snapshot) {
                    // Allow a short gap while NetEase swaps playback descriptors.
                    BOOL paused=localMode && !playing && NSDate.timeIntervalSinceReferenceDate-pausedAt<12;
                    if (!paused && t-lastSnapshot>1.25) selectPlayer(0,NO,NO);
                    return;
                }
                lastSnapshot=t;
                selectPlayer(pid,YES,YES);
                update(snapshot);
            });
        }
    });
}

static void poll(void) {
    if (awaitingSystem) return;
    if (!getPID || !getInfo || NSProcessInfo.processInfo.systemUptime<retrySystemAt) {
        pollLocal();
        return;
    }
    if (sampling) return;
    NSUInteger generation=++pollGeneration;
    // Only poll the system interface when it supplies usable metadata.
    // Fall back on empty results or a callback timeout.
    awaitingSystem=YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,800*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
        if (generation==pollGeneration && awaitingSystem) {
            ++pollGeneration;
            awaitingSystem=NO;
            retrySystemAt=NSProcessInfo.processInfo.systemUptime+10;
            pollLocal();
        }
    });
    getPID(dispatch_get_main_queue(),^(pid_t pid){
        if (generation!=pollGeneration) return;
        NSString *bid=[NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
        BOOL isNetEase=[bid isEqual:@"com.netease.163music"];
        if (pid<=0 || !bid) {
            awaitingSystem=NO;
            retrySystemAt=NSProcessInfo.processInfo.systemUptime+(neteasePID()?20:1);
            pollLocal();
            return;
        }
        if (!isNetEase && !(otherPlayers && ([bid isEqual:@"com.apple.Music"] || [bid isEqual:@"com.spotify.client"]))) {
            awaitingSystem=NO;
            retrySystemAt=0;
            selectPlayer(0,NO,NO);
            return;
        }
        getInfo(dispatch_get_main_queue(),^(NSDictionary *d){
            if (generation!=pollGeneration) return;
            awaitingSystem=NO;
            if (![field(d,@"Title") length] && isNetEase) {
                retrySystemAt=NSProcessInfo.processInfo.systemUptime+20;
                pollLocal();
                return;
            }
            retrySystemAt=0;
            selectPlayer(pid,isNetEase,NO);
            update(d);
        });
    });
}
static void performTransport(int command) {
    if (!sendCommand) return;
    BOOL accepted=sendCommand(command,nil);
    if (!accepted || command!=2) return;
    double t=NSProcessInfo.processInfo.systemUptime;
    BOOL target=!playing;
    requestPlayback(&transport,target,t,feedbackTimeout);
    playing=target;
    if (!target) pausedAt=NSDate.timeIntervalSinceReferenceDate;
    renderPlayback(target);
    if (localMode) {
        HBLocalPlayer *reader=localPlayer;
        NSString *song=identity[3];
        dispatch_async(playbackQueue, ^{ [reader commandForSong:song resume:target at:t]; });
    }
}

@interface Controller:NSObject <NSApplicationDelegate>
@end
@implementation Controller
- (void)command:(NSButton *)sender{
    if (!player || !track) return;
    int command=(int)sender.tag;
    if (localMode) {
        BOOL paused=!playing && NSDate.timeIntervalSinceReferenceDate-pausedAt<12;
        BOOL fresh=NSProcessInfo.processInfo.systemUptime-lastSnapshot<1.0;
        if (player==neteasePID() && ((fresh && playing) || (paused && (fresh || command==2))))
            performTransport(command);
        return;
    }
    pid_t expected=player;
    NSArray *item=identity;
    getPID(dispatch_get_main_queue(),^(pid_t pid){
        if(pid && pid==expected && pid==player && [identity isEqual:item]) performTransport(command);
    });
}
- (void)toggle:(id)sender{if(shown)hide();else if(track)show();}
- (void)option:(NSMenuItem *)sender {
    BOOL value = !sender.state;
    sender.state = value;
    NSString *key = sender.representedObject;
    [NSUserDefaults.standardUserDefaults setBool:value forKey:key];
    if ([key isEqual:@"onlineEnabled"]) {
        onlineEnabled = value;
        online = nil;
        lastRead = 0;
        if (!value) [HBLyrics.cache removeAllObjects];
    }
    if ([key isEqual:@"translated"]) translated=value;
    if ([key isEqual:@"desktop"]) desktopEnabled=value;
    if ([key isEqual:@"menuLyrics"]) menuLyrics=value;
    poll();
}
- (void)retry:(id)sender {
    if (!track) return;
    if (online.songID) [HBLyrics.cache removeObjectForKey:online.songID];
    online=nil;
    preferImported=NO;
    lastRead=0;
    poll();
}
- (void)others:(NSMenuItem *)sender{
    otherPlayers=!otherPlayers;sender.state=otherPlayers;
    [NSUserDefaults.standardUserDefaults setBool:otherPlayers forKey:@"otherPlayers"];
}
- (void)audio:(id)sender{
    if(tap){stopAudio();spectrum.state=0;return;}
    if(player && playing && startAudio(player)){spectrum.state=1;return;}
    NSAlert *alert=[NSAlert new];alert.messageText=@"请先播放音乐，并允许 HyggeBar 访问系统音频。";
    [alert runModal];
}
- (void)adjust:(NSMenuItem *)sender{
    adjustment=sender.tag ? adjustment+sender.tag*0.5 : 0;
    timingItem.title=[NSString stringWithFormat:@"歌词时间  %+.1f 秒",adjustment];
}
- (void)loadLyrics:(id)sender{
    if(!track)return;
    NSString *selected=track;
    NSArray *itemKey=identity;
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    panel.message=[@"为当前歌曲选择 UTF-8 格式的 LRC 或 LRCX 文件：" stringByAppendingString:selected];
    [NSApp activateIgnoringOtherApps:YES];
    if([panel runModal]!=NSModalResponseOK || ![itemKey isEqual:identity])return;
    NSString *text=[NSString stringWithContentsOfURL:panel.URL encoding:NSUTF8StringEncoding error:nil];
    NSArray *meta=now.representedObject;
    NSAlert *alert=[NSAlert new];
    if(!parseLRC(text,meta[0],meta[1],trackDuration).count){
        alert.messageText=@"未找到时间戳，或歌名、歌手、时长不匹配。";
        [alert runModal];return;
    }
    NSString *stem=[selected stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    NSString *path=[[folder() stringByAppendingPathComponent:stem] stringByAppendingPathExtension:@"lrc"];
    if([NSFileManager.defaultManager fileExistsAtPath:path]){
        alert.messageText=@"替换这首歌已有的 .lrc 文件？";
        [alert addButtonWithTitle:@"取消"];[alert addButtonWithTitle:@"替换"];
        if([alert runModal]!=NSAlertSecondButtonReturn || ![itemKey isEqual:identity])return;
    }
    [NSFileManager.defaultManager createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *err=nil;
    if(![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]){
        [[NSAlert alertWithError:err] runModal];return;
    }
    preferImported=YES;online=nil;lastRead=0;poll();
}
- (void)files:(id)sender{
    [NSFileManager.defaultManager createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:nil];
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:folder()]];
}
- (void)applicationWillTerminate:(NSNotification *)n{hide();}
- (void)applicationDidFinishLaunching:(NSNotification *)n{
    NSUserDefaults *prefs=NSUserDefaults.standardUserDefaults;
    [prefs registerDefaults:@{@"onlineEnabled":@YES}];
    onlineEnabled=[prefs boolForKey:@"onlineEnabled"];
    translated=[prefs boolForKey:@"translated"];
    desktopEnabled=[prefs boolForKey:@"desktop"];
    menuLyrics=[prefs boolForKey:@"menuLyrics"];
    desktop=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,668,60)
        styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    desktop.opaque=NO;
    desktop.backgroundColor=NSColor.clearColor;
    desktop.level=NSFloatingWindowLevel;
    desktop.ignoresMouseEvents=YES;
    desktop.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|NSWindowCollectionBehaviorFullScreenAuxiliary;
    desktop.hidesOnDeactivate=NO;
    desktop.contentView.wantsLayer=YES;
    desktop.contentView.layer.cornerRadius=18;
    desktop.contentView.layer.backgroundColor=[NSColor colorWithWhite:0.06 alpha:0.78].CGColor;
    desktopText=[NSTextField labelWithString:@""];
    desktopText.frame=NSMakeRect(16,14,636,33);
    desktopText.font=[NSFont systemFontOfSize:23 weight:NSFontWeightSemibold];
    desktopText.textColor=NSColor.whiteColor;
    desktopText.alignment=NSTextAlignmentCenter;
    desktopText.lineBreakMode=NSLineBreakByTruncatingTail;
    [desktop.contentView addSubview:desktopText];
    bar=[NSTouchBar new];strip=[[Strip alloc] initWithFrame:NSMakeRect(0,0,380,30)];
    cover=[NSImageView new];cover.imageScaling=NSImageScaleProportionallyUpOrDown;
    [cover.widthAnchor constraintEqualToConstant:29].active=YES;
    [cover.heightAnchor constraintEqualToConstant:29].active=YES;
    cover.wantsLayer=YES;cover.layer.cornerRadius=5;cover.layer.masksToBounds=YES;
    NSMutableArray *views=[NSMutableArray arrayWithObject:cover];
    for(NSNumber *cmd in @[@5,@2,@4]){
        NSString *symbol=@{@5:@"backward.end.fill",@2:@"play.fill",@4:@"forward.end.fill"}[cmd];
        NSButton *btn=[NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] target:self action:@selector(command:)];
        btn.tag=cmd.intValue;
        if(btn.tag==2)play=btn;
        [btn.widthAnchor constraintEqualToConstant:46].active=YES;
        [views addObject:btn];
    }
    [views addObject:strip];
    NSCustomTouchBarItem *item=[[NSCustomTouchBarItem alloc] initWithIdentifier:@"local.hyggebar.player"];
    item.view=[NSStackView stackViewWithViews:views];
    bar.templateItems=[NSSet setWithObject:item];bar.defaultItemIdentifiers=@[item.identifier];
    status=[NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSImage *badge=[NSApp.applicationIconImage copy];
    badge.size=NSMakeSize(21,21);
    status.button.image=badge;
    status.button.imagePosition=NSImageLeft;
    status.button.accessibilityLabel=@"HyggeBar";
    status.button.toolTip=@"HyggeBar";
    NSMenu *menu=[NSMenu new];
    now=[menu addItemWithTitle:@"等待音乐播放" action:nil keyEquivalent:@""];
    source=[menu addItemWithTitle:@"暂无歌词" action:nil keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"显示或收起 Touch Bar" action:@selector(toggle:) keyEquivalent:@""].target=self;
    spectrum=[menu addItemWithTitle:@"实时频谱（当前播放器音频）" action:@selector(audio:) keyEquivalent:@""];
    spectrum.target=self;
    NSMenuItem *extra=[menu addItemWithTitle:@"同时支持 Apple Music 和 Spotify" action:@selector(others:) keyEquivalent:@""];
    extra.target=self;extra.state=otherPlayers=[NSUserDefaults.standardUserDefaults boolForKey:@"otherPlayers"];
    [menu addItem:NSMenuItem.separatorItem];
    for (NSArray *pair in @[@[@"onlineEnabled",@"按网易云歌曲 ID 获取歌词"],
                              @[@"translated",@"有译文时优先显示译文"],
                              @[@"desktop",@"桌面悬浮歌词"],
                              @[@"menuLyrics",@"菜单栏显示歌词"]]) {
        NSMenuItem *option=[menu addItemWithTitle:pair[1] action:@selector(option:) keyEquivalent:@""];
        option.target=self;
        option.representedObject=pair[0];
        option.state=[prefs boolForKey:pair[0]];
    }
    [menu addItemWithTitle:@"重新匹配当前歌曲" action:@selector(retry:) keyEquivalent:@""].target=self;
    [menu addItemWithTitle:@"为当前歌曲导入歌词…" action:@selector(loadLyrics:) keyEquivalent:@""].target=self;
    NSMenu *timing=[[NSMenu alloc] initWithTitle:@"歌词时间"];
    for(NSNumber *n in @[@1,@(-1),@0]){
        NSMenuItem *m=[timing addItemWithTitle:@{@1:@"提前 0.5 秒",@(-1):@"延后 0.5 秒",@0:@"恢复原始时间"}[n] action:@selector(adjust:) keyEquivalent:@""];
        m.tag=n.intValue;m.target=self;
    }
    timingItem=[menu addItemWithTitle:@"歌词时间" action:nil keyEquivalent:@""];
    timingItem.submenu=timing;
    [menu addItemWithTitle:@"打开本地歌词目录" action:@selector(files:) keyEquivalent:@""].target=self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 HyggeBar" action:@selector(terminate:) keyEquivalent:@"q"];
    status.menu=menu;
    playbackQueue=dispatch_queue_create("local.hyggebar.playback",DISPATCH_QUEUE_SERIAL);
    poll();
    NSTimer *refresh=[NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t){poll();}];
    [NSRunLoop.mainRunLoop addTimer:refresh forMode:NSRunLoopCommonModes];
    [NSTimer scheduledTimerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *t){
        if(shown && (tap || strip.line.length>20))strip.needsDisplay=YES;
    }];
}
@end
int main(int argc,char **argv){@autoreleasepool{
    void *mr=dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",RTLD_LAZY);
    if(mr){
        getPID=dlsym(mr,"MRMediaRemoteGetNowPlayingApplicationPID");
        getInfo=dlsym(mr,"MRMediaRemoteGetNowPlayingInfo");
        sendCommand=dlsym(mr,"MRMediaRemoteSendCommand");
    }
    if(![NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:systemTrayItemIdentifier:)])return 2;
    [NSApplication sharedApplication];
    Controller * __attribute__((objc_precise_lifetime)) c=[Controller new];
    NSApp.delegate=c;[NSApp run];return 0;
}}
