#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#include <dlfcn.h>

typedef void (*MRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetIsPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetPID)(dispatch_queue_t, void (^)(int));
typedef void (*MRRegister)(dispatch_queue_t);
typedef Boolean (*MRSendCommand)(int, NSDictionary *);
typedef void (*MRSetElapsed)(double);

static MRGetInfo getInfo;
static MRGetIsPlaying getIsPlaying;
static MRGetPID getPID;
static MRSendCommand sendCommand;
static MRSetElapsed setElapsed;
static NSUInteger lastArtworkHash = 0;

static void emit(void) {
    getInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        getIsPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
            getPID(dispatch_get_main_queue(), ^(int pid) {
                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"playing"] = @(playing);
                out[@"pid"] = @(pid);
                NSString *bundle = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
                if (bundle) out[@"bundle"] = bundle;
                id v;
                if ((v = info[@"kMRMediaRemoteNowPlayingInfoTitle"])) out[@"title"] = v;
                if ((v = info[@"kMRMediaRemoteNowPlayingInfoArtist"])) out[@"artist"] = v;
                if ((v = info[@"kMRMediaRemoteNowPlayingInfoAlbum"])) out[@"album"] = v;
                if ((v = info[@"kMRMediaRemoteNowPlayingInfoDuration"])) out[@"duration"] = v;
                if ((v = info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"])) out[@"elapsed"] = v;
                if ((v = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"])) out[@"rate"] = v;
                NSDate *ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                if ([ts isKindOfClass:[NSDate class]]) out[@"timestamp"] = @([ts timeIntervalSince1970]);
                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                if ([art isKindOfClass:[NSData class]] && art.length > 0) {
                    NSUInteger h = art.length ^ [[art subdataWithRange:NSMakeRange(0, MIN(art.length, 2048))] hash];
                    if (h != lastArtworkHash) {
                        lastArtworkHash = h;
                        out[@"artwork"] = [art base64EncodedStringWithOptions:0];
                    }
                } else if (info.count > 0) {
                    lastArtworkHash = 0;
                    out[@"artwork"] = @"";
                }
                NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
                if (json) {
                    fwrite(json.bytes, 1, json.length, stdout);
                    fputc('\n', stdout);
                    fflush(stdout);
                }
            });
        });
    });
}

typedef void *(*MRGetLocalOrigin)(void);
typedef Boolean (*MRSendCommandToApp)(int, NSDictionary *, void *, NSString *, int, dispatch_queue_t, void (^)(int, NSArray *));
static MRGetLocalOrigin getLocalOrigin;
static MRSendCommandToApp sendCommandToApp;

static int commandCode(NSString *verb) {
    NSDictionary *codes = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"previous": @5};
    NSNumber *n = codes[verb];
    return n ? n.intValue : -1;
}

static void handleCommand(NSString *line) {
    line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([line hasPrefix:@"app "]) {
        NSArray *parts = [line componentsSeparatedByString:@" "];
        int code = parts.count == 3 ? commandCode(parts[2]) : -1;
        if (code < 0) return;
        if (sendCommandToApp && getLocalOrigin) {
            NSString *bundle = parts[1];
            sendCommandToApp(code, nil, getLocalOrigin(), bundle, 0, dispatch_get_main_queue(), ^(int err, NSArray *st) {
                printf("{\"ack\":\"%s\",\"bundle\":\"%s\",\"error\":%d}\n", [parts[2] UTF8String], [bundle UTF8String], err);
                fflush(stdout);
            });
        } else {
            sendCommand(code, nil);
        }
        return;
    }
    if ([line isEqualToString:@"play"]) sendCommand(0, nil);
    else if ([line isEqualToString:@"pause"]) sendCommand(1, nil);
    else if ([line isEqualToString:@"toggle"]) sendCommand(2, nil);
    else if ([line isEqualToString:@"next"]) sendCommand(4, nil);
    else if ([line isEqualToString:@"previous"]) sendCommand(5, nil);
    else if ([line hasPrefix:@"seek "] && setElapsed) setElapsed([[line substringFromIndex:5] doubleValue]);
    else if ([line isEqualToString:@"refresh"]) emit();
}

void inlet_mediaremote_stream(void *a, void *b) {
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (!mr) { fprintf(stderr, "MediaRemote unavailable\n"); exit(2); }
    getInfo = (MRGetInfo)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    getIsPlaying = (MRGetIsPlaying)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getPID = (MRGetPID)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
    sendCommand = (MRSendCommand)dlsym(mr, "MRMediaRemoteSendCommand");
    setElapsed = (MRSetElapsed)dlsym(mr, "MRMediaRemoteSetElapsedTime");
    getLocalOrigin = (MRGetLocalOrigin)dlsym(mr, "MRMediaRemoteGetLocalOrigin");
    sendCommandToApp = (MRSendCommandToApp)dlsym(mr, "MRMediaRemoteSendCommandToApp");
    MRRegister reg = (MRRegister)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getIsPlaying || !getPID || !sendCommand || !reg) { fprintf(stderr, "MediaRemote symbols missing\n"); exit(3); }

    reg(dispatch_get_main_queue());
    printf("{\"caps\":{\"perApp\":%s}}\n", (sendCommandToApp && getLocalOrigin) ? "true" : "false");
    fflush(stdout);
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationClientStateDidChange"]) {
        [nc addObserverForName:name object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { emit(); }];
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char buf[512];
        while (fgets(buf, sizeof buf, stdin)) {
            NSString *line = [NSString stringWithUTF8String:buf];
            dispatch_async(dispatch_get_main_queue(), ^{ handleCommand(line); });
        }
        exit(0);
    });

    emit();
    CFRunLoopRun();
}
