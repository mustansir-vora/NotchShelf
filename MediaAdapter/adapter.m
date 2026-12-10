// NotchShelf media adapter.
//
// Since macOS 15.4 the private MediaRemote framework only reports "Now Playing"
// information to Apple-signed processes. This tiny dylib is loaded into the
// system's /usr/bin/perl (an Apple platform binary) by adapter.pl, so it can
// read now-playing info and send transport commands on our behalf.
//
// Protocol:
//   stdout: one JSON object per line describing the current now-playing state.
//   stdin : one command per line: play | pause | toggle | next | prev | seek <seconds>
// The process exits when stdin reaches EOF (i.e. when NotchShelf quits).

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetIsPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRRegisterFn)(dispatch_queue_t);
typedef Boolean (*MRSendCommandFn)(int, NSDictionary *);
typedef void (*MRSetElapsedFn)(double);
typedef void (*MRGetClientFn)(dispatch_queue_t, void (^)(id));
typedef NSString *(*MRClientStringFn)(id);

static MRGetInfoFn MRGetInfo;
static MRGetIsPlayingFn MRGetIsPlaying;
static MRRegisterFn MRRegister;
static MRSendCommandFn MRSendCommand;
static MRSetElapsedFn MRSetElapsed;
static MRGetClientFn MRGetClient;
static MRClientStringFn MRClientBundleID;
static MRClientStringFn MRClientParentBundleID;

static NSData *lastArtwork = nil;
static NSString *lastPayload = nil;

static NSString *MRKey(void *handle, const char *name) {
    CFStringRef *ptr = (CFStringRef *)dlsym(handle, name);
    if (ptr && *ptr) return (__bridge NSString *)*ptr;
    return [NSString stringWithUTF8String:name];
}

static void *mrHandle;

static void emit(NSDictionary *obj) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!data) return;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void publishState(void) {
    MRGetInfo(dispatch_get_main_queue(), ^(NSDictionary *info) {
        MRGetIsPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
            void (^finish)(NSString *) = ^(NSString *bundle) {
                NSMutableDictionary *out = [NSMutableDictionary dictionary];
                out[@"type"] = @"state";
                out[@"playing"] = @(playing ? YES : NO);
                out[@"bundle"] = bundle ?: @"";
                if (info.count == 0) {
                    out[@"empty"] = @YES;
                } else {
                    id title = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoTitle")];
                    id artist = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoArtist")];
                    id album = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoAlbum")];
                    id duration = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoDuration")];
                    id elapsed = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoElapsedTime")];
                    id rate = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoPlaybackRate")];
                    id timestamp = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoTimestamp")];
                    id artwork = info[MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoArtworkData")];
                    if ([title isKindOfClass:NSString.class]) out[@"title"] = title;
                    if ([artist isKindOfClass:NSString.class]) out[@"artist"] = artist;
                    if ([album isKindOfClass:NSString.class]) out[@"album"] = album;
                    if ([duration isKindOfClass:NSNumber.class]) out[@"duration"] = duration;
                    if ([elapsed isKindOfClass:NSNumber.class]) out[@"elapsed"] = elapsed;
                    if ([rate isKindOfClass:NSNumber.class]) out[@"rate"] = rate;
                    if ([timestamp isKindOfClass:NSDate.class]) {
                        out[@"timestamp"] = @([(NSDate *)timestamp timeIntervalSince1970]);
                    }
                    NSData *art = [artwork isKindOfClass:NSData.class] ? artwork : nil;
                    if (!((art == nil && lastArtwork == nil) || [art isEqualToData:lastArtwork])) {
                        lastArtwork = art;
                        out[@"artwork"] = art ? [art base64EncodedStringWithOptions:0] : @"";
                    }
                }
                // Avoid spamming identical payloads (artwork excluded from the comparison).
                NSMutableDictionary *cmp = [out mutableCopy];
                [cmp removeObjectForKey:@"artwork"];
                NSData *cmpData = [NSJSONSerialization dataWithJSONObject:cmp options:NSJSONWritingSortedKeys error:nil];
                NSString *cmpString = [[NSString alloc] initWithData:cmpData encoding:NSUTF8StringEncoding];
                if (out[@"artwork"] == nil && [cmpString isEqualToString:lastPayload]) return;
                lastPayload = cmpString;
                emit(out);
            };
            if (MRGetClient && MRClientBundleID) {
                MRGetClient(dispatch_get_main_queue(), ^(id client) {
                    NSString *bundle = nil;
                    if (client) {
                        if (MRClientParentBundleID) bundle = MRClientParentBundleID(client);
                        if (bundle.length == 0) bundle = MRClientBundleID(client);
                    }
                    finish(bundle);
                });
            } else {
                finish(nil);
            }
        });
    });
}

static void handleCommand(NSString *line) {
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
    NSString *cmd = parts.firstObject;
    if ([cmd isEqualToString:@"play"]) MRSendCommand(0, nil);
    else if ([cmd isEqualToString:@"pause"]) MRSendCommand(1, nil);
    else if ([cmd isEqualToString:@"toggle"]) MRSendCommand(2, nil);
    else if ([cmd isEqualToString:@"next"]) MRSendCommand(4, nil);
    else if ([cmd isEqualToString:@"prev"]) MRSendCommand(5, nil);
    else if ([cmd isEqualToString:@"seek"] && parts.count > 1 && MRSetElapsed) MRSetElapsed(parts[1].doubleValue);
    else if ([cmd isEqualToString:@"refresh"]) { lastPayload = nil; lastArtwork = nil; }
    publishState();
}

// Called from perl via DynaLoader::dl_install_xsub. The two pointer arguments are
// perl's interpreter and CV; we ignore them. This function never returns.
__attribute__((visibility("default")))
void notchshelf_adapter_main(void *interp, void *cv) {
    (void)interp; (void)cv;
    @autoreleasepool {
        mrHandle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        if (!mrHandle) { emit(@{@"type": @"error", @"message": @"MediaRemote unavailable"}); exit(1); }
        MRGetInfo = (MRGetInfoFn)dlsym(mrHandle, "MRMediaRemoteGetNowPlayingInfo");
        MRGetIsPlaying = (MRGetIsPlayingFn)dlsym(mrHandle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        MRRegister = (MRRegisterFn)dlsym(mrHandle, "MRMediaRemoteRegisterForNowPlayingNotifications");
        MRSendCommand = (MRSendCommandFn)dlsym(mrHandle, "MRMediaRemoteSendCommand");
        MRSetElapsed = (MRSetElapsedFn)dlsym(mrHandle, "MRMediaRemoteSetElapsedTime");
        MRGetClient = (MRGetClientFn)dlsym(mrHandle, "MRMediaRemoteGetNowPlayingClient");
        MRClientBundleID = (MRClientStringFn)dlsym(mrHandle, "MRNowPlayingClientGetBundleIdentifier");
        MRClientParentBundleID = (MRClientStringFn)dlsym(mrHandle, "MRNowPlayingClientGetParentAppBundleIdentifier");
        if (!MRGetInfo || !MRGetIsPlaying || !MRRegister || !MRSendCommand) {
            emit(@{@"type": @"error", @"message": @"MediaRemote symbols missing"});
            exit(1);
        }

        MRRegister(dispatch_get_main_queue());
        NSArray *names = @[
            MRKey(mrHandle, "kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
            MRKey(mrHandle, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"),
            MRKey(mrHandle, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification"),
            MRKey(mrHandle, "kMRMediaRemoteNowPlayingApplicationClientStateDidChange"),
        ];
        for (NSString *name in names) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                (void)note;
                publishState();
            }];
        }

        // Read commands on a background thread; exit when the parent closes our stdin.
        [NSThread detachNewThreadWithBlock:^{
            char buffer[512];
            while (fgets(buffer, sizeof buffer, stdin)) {
                NSString *line = [[NSString stringWithUTF8String:buffer]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (line.length == 0) continue;
                dispatch_async(dispatch_get_main_queue(), ^{ handleCommand(line); });
            }
            exit(0);
        }];

        emit(@{@"type": @"ready"});
        publishState();
        // Periodic safety refresh: some players don't post change notifications reliably.
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), 3 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
        dispatch_source_set_event_handler(timer, ^{ publishState(); });
        dispatch_resume(timer);
        CFRunLoopRun();
    }
    exit(0);
}
