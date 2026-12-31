#import <Cocoa/Cocoa.h>
#import <dlfcn.h>
#import "Lyrics.h"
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
static NSArray *rows;
static pid_t player;
static BOOL playing,shown,otherPlayers;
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
    if(length>w)x=-MIN(length-w,MAX(0,fmod(NSDate.timeIntervalSinceReferenceDate-_since,3+(length-w)/42)-1)*42);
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
        rows=parseLRC(text,[now.representedObject firstObject],[now.representedObject lastObject],duration);
        if(rows.count)break;
    }
}
static void update(NSDictionary *d){
    NSString *title=field(d,@"Title"),*artist=field(d,@"Artist")?:@"";
    if(!title.length){hide();playing=NO;return;}
    double rate=[field(d,@"PlaybackRate") doubleValue],duration=[field(d,@"Duration") doubleValue];
    double pos=[field(d,@"ElapsedTime") doubleValue]-rate*[field(d,@"Timestamp") timeIntervalSinceNow];
    double clock=NSDate.timeIntervalSinceReferenceDate;
    NSString *name=[NSString stringWithFormat:@"%@ - %@",title,artist];
    BOOL changed=![track isEqual:name];
    if(changed){
        track=name;adjustment=0;now.representedObject=@[title,artist];lastRead=0;
        art=nil;cover.image=[NSImage imageWithSystemSymbolName:@"music.note" accessibilityDescription:@"音乐"];
    }
    NSData *image=field(d,@"ArtworkData");
    if(image.length && ![art isEqual:image]){
        art=image;cover.image=[[NSImage alloc] initWithData:image];
    }
    trackDuration=duration;
    if(clock-lastRead>2){
        readRows(duration);lastRead=clock;
        now.title=[track stringByAppendingString:rows.count?@"  ·  同步歌词":@"  ·  暂无匹配歌词"];
    }
    NSString *line=track;
    for(NSArray *row in rows.reverseObjectEnumerator){
        if([row[0] doubleValue]<=pos+adjustment){if([row[1] length])line=row[1];break;}
    }
    if(![strip.line isEqual:line]){strip.line=line;strip.since=clock;}
    strip.progress=duration>0?MIN(1,MAX(0,pos/duration)):0;
    strip.needsDisplay=YES;
    BOOL live=rate>0 && !(duration>0 && pos>duration+2);
    if(live && (!playing || changed))show();
    if(!live && playing)pausedAt=clock;
    if(!live && clock-pausedAt>12 && shown)hide();
    playing=live;
    play.image=[NSImage imageWithSystemSymbolName:live?@"pause.fill":@"play.fill" accessibilityDescription:live?@"暂停":@"播放"];
}
static void poll(void){
    getPID(dispatch_get_main_queue(),^(pid_t pid){
        NSString *bid=[NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
        BOOL allowed=[bid isEqual:@"com.netease.163music"] || (otherPlayers && ( [bid isEqual:@"com.apple.Music"] || [bid isEqual:@"com.spotify.client"] ));
        if(!allowed || player!=pid){
            if(player)hide();
            playing=NO;track=nil;player=0;now.title=@"等待音乐播放";
        }
        if(!allowed)return;
        player=pid;
        getInfo(dispatch_get_main_queue(),^(NSDictionary *d){if(player==pid)update(d);});
    });
}
@interface Controller:NSObject <NSApplicationDelegate>
@end
@implementation Controller
- (void)command:(NSButton *)sender{
    pid_t expected=player;
    getPID(dispatch_get_main_queue(),^(pid_t pid){
        if(pid && pid==expected && pid==player)sendCommand((int)sender.tag,nil);
    });
}
- (void)toggle:(id)sender{if(shown)hide();else show();}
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
    sender.menu.title=[NSString stringWithFormat:@"时间修正 %+.1f 秒",adjustment];
}
- (void)loadLyrics:(id)sender{
    if(!track)return;
    NSString *selected=track;
    NSOpenPanel *panel=[NSOpenPanel openPanel];
    panel.message=[@"为当前歌曲选择 UTF-8 格式的 LRC 或 LRCX 文件：" stringByAppendingString:selected];
    [NSApp activateIgnoringOtherApps:YES];
    if([panel runModal]!=NSModalResponseOK || ![selected isEqual:track])return;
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
        if([alert runModal]!=NSAlertSecondButtonReturn || ![selected isEqual:track])return;
    }
    [NSFileManager.defaultManager createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *err=nil;
    if(![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]){
        [[NSAlert alertWithError:err] runModal];
    }
    lastRead=0;
}
- (void)files:(id)sender{
    [NSFileManager.defaultManager createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:nil];
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:folder()]];
}
- (void)applicationWillTerminate:(NSNotification *)n{hide();}
- (void)applicationDidFinishLaunching:(NSNotification *)n{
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
    status.button.image=[NSImage imageWithSystemSymbolName:@"waveform.circle" accessibilityDescription:@"HyggeBar"];
    status.button.toolTip=@"HyggeBar";
    NSMenu *menu=[NSMenu new];
    now=[menu addItemWithTitle:@"等待音乐播放" action:nil keyEquivalent:@""];
    [menu addItemWithTitle:@"显示或收起 Touch Bar" action:@selector(toggle:) keyEquivalent:@""].target=self;
    spectrum=[menu addItemWithTitle:@"实时频谱（当前播放器音频）" action:@selector(audio:) keyEquivalent:@""];
    spectrum.target=self;
    NSMenuItem *extra=[menu addItemWithTitle:@"同时支持 Apple Music 和 Spotify" action:@selector(others:) keyEquivalent:@""];
    extra.target=self;extra.state=otherPlayers=[NSUserDefaults.standardUserDefaults boolForKey:@"otherPlayers"];
    [menu addItemWithTitle:@"为当前歌曲导入歌词…" action:@selector(loadLyrics:) keyEquivalent:@""].target=self;
    NSMenu *timing=[[NSMenu alloc] initWithTitle:@"歌词时间"];
    for(NSNumber *n in @[@1,@(-1),@0]){
        NSMenuItem *m=[timing addItemWithTitle:@{@1:@"提前 0.5 秒",@(-1):@"延后 0.5 秒",@0:@"恢复原始时间"}[n] action:@selector(adjust:) keyEquivalent:@""];
        m.tag=n.intValue;m.target=self;
    }
    [menu addItemWithTitle:@"歌词时间" action:nil keyEquivalent:@""].submenu=timing;
    [menu addItemWithTitle:@"打开本地歌词目录" action:@selector(files:) keyEquivalent:@""].target=self;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"退出 HyggeBar" action:@selector(terminate:) keyEquivalent:@"q"];
    status.menu=menu;
    poll();
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t){poll();}];
    [NSTimer scheduledTimerWithTimeInterval:0.06 repeats:YES block:^(NSTimer *t){
        if(shown && (tap || strip.line.length>20))strip.needsDisplay=YES;
    }];
}
@end
int main(int argc,char **argv){@autoreleasepool{
    void *mr=dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",RTLD_LAZY);
    if(!mr)return 1;
    getPID=dlsym(mr,"MRMediaRemoteGetNowPlayingApplicationPID");
    getInfo=dlsym(mr,"MRMediaRemoteGetNowPlayingInfo");
    sendCommand=dlsym(mr,"MRMediaRemoteSendCommand");
    if(!getPID||!getInfo||!sendCommand||![NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:systemTrayItemIdentifier:)])return 2;
    [NSApplication sharedApplication];
    Controller * __attribute__((objc_precise_lifetime)) c=[Controller new];
    NSApp.delegate=c;[NSApp run];return 0;
}}
