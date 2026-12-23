// The part of reel that has to speak Objective-C: AVPlayer decodes, and hands Blood one BGRA pixel
// buffer per new frame. Everything runs on the main thread, which belongs to Blood: no pool empties behind these
// calls, so each one that touches Objective-C brings its own.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <MediaPlayer/MediaPlayer.h>
#import <VideoToolbox/VideoToolbox.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <unistd.h>

// Serves the playlists Blood writes. The video itself streams straight from YouTube.
@interface ReelPlaylists : NSObject <AVAssetResourceLoaderDelegate>
@end
static NSMutableDictionary<NSString *, NSData *> *playlists;

@implementation ReelPlaylists
- (BOOL)resourceLoader:(AVAssetResourceLoader *)loader shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)request {
    (void)loader;
    NSData *text;
    @synchronized([ReelPlaylists class]) { text = playlists[request.request.URL.path]; }
    if (!text) return NO;
    request.contentInformationRequest.contentType = @"public.m3u-playlist";
    request.contentInformationRequest.contentLength = (long long)text.length;
    AVAssetResourceLoadingDataRequest *want = request.dataRequest;
    NSUInteger from = MIN((NSUInteger)want.currentOffset, text.length);
    NSUInteger n = want.requestsAllDataToEndOfResource ? text.length - from : MIN((NSUInteger)want.requestedLength, text.length - from);
    [want respondWithData:[text subdataWithRange:NSMakeRange(from, n)]];
    [request finishLoading];
    return YES;
}
@end
static ReelPlaylists *server;

// From any thread. Holds the last handful of videos.
void reel_playlist(const uint8_t *path, size_t path_len, const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *name = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        @synchronized([ReelPlaylists class]) {
            if (!playlists) playlists = [NSMutableDictionary new];
            if (playlists.count > 60) [playlists removeAllObjects];
            playlists[name] = [NSData dataWithBytes:text length:len];
        }
    }
}

uint64_t reel_av1(void) { return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1); }

static AVPlayer *player;
static AVPlayerItemVideoOutput *output;
static CVPixelBufferRef held;
static double max_lines;

static void drop_held(void) {
    if (held) { CVPixelBufferRelease(held); held = NULL; }
}

// Plays url from start seconds in, so the first picture and sound are already the right ones.
uint64_t reel_open(const uint8_t *url, size_t len, double start) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:url length:len encoding:NSUTF8StringEncoding];
        NSURL *u = s ? ([s hasPrefix:@"/"] ? [NSURL fileURLWithPath:s] : [NSURL URLWithString:s]) : nil;
        if (!u) return 0;
        output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (id)kCVPixelBufferMetalCompatibilityKey: @YES,
        }];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:u options:nil];
        if (!server) server = [ReelPlaylists new];
        [asset.resourceLoader setDelegate:server queue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)];
        AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:asset];
        [item addOutput:output];
        if (max_lines > 0) item.preferredMaximumResolution = CGSizeMake(max_lines * 4, max_lines);
        if (!player) {
            player = [AVPlayer new];
            player.preventsDisplaySleepDuringVideoPlayback = YES;
        }
        [player replaceCurrentItemWithPlayerItem:item];
        if (start > 0) {
            CMTime slack = CMTimeMakeWithSeconds(0.5, 600);
            [player seekToTime:CMTimeMakeWithSeconds(start, 600) toleranceBefore:slack toleranceAfter:slack];
        }
        [player play];
        return 1;
    }
}

void reel_close(void) {
    @autoreleasepool {
        [player replaceCurrentItemWithPlayerItem:nil];
        output = nil;
        drop_held();
    }
}

void reel_play(uint64_t on) {
    @autoreleasepool {
        if (on) [player play]; else [player pause];
    }
}

void reel_volume(float v) {
    @autoreleasepool {
        player.volume = v;
    }
}

// Takes effect at once, and for every video after.
void reel_max_lines(double lines) {
    @autoreleasepool {
        max_lines = lines;
        player.currentItem.preferredMaximumResolution = lines > 0 ? CGSizeMake(lines * 4, lines) : CGSizeZero;
    }
}

void reel_seek(double seconds) {
    @autoreleasepool {
        CMTime t = CMTimeMakeWithSeconds(seconds < 0 ? 0 : seconds, 600);
        CMTime slack = CMTimeMakeWithSeconds(0.1, 600);
        [player seekToTime:t toleranceBefore:slack toleranceAfter:slack];
    }
}

// time, duration, waiting (1 while buffering), failed, width and height of the picture now streaming
void reel_state(double *out, size_t n) {
    @autoreleasepool {
        if (n < 6) return;
        AVPlayerItem *item = player.currentItem;
        double t = item ? CMTimeGetSeconds(item.currentTime) : 0;
        double d = item ? CMTimeGetSeconds(item.duration) : 0;
        CGSize size = item ? item.presentationSize : CGSizeZero;
        out[0] = isfinite(t) ? t : 0;
        out[1] = isfinite(d) ? d : 0;
        out[2] = item && player.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate;
        out[3] = item && item.status == AVPlayerItemStatusFailed;
        out[4] = size.width;
        out[5] = size.height;
    }
}

// The newest frame due on screen, or 0 when it is still the last one. Valid until the next call.
uint64_t reel_frame(void) {
    @autoreleasepool {
        if (!output) return 0;
        CMTime t = [output itemTimeForHostTime:CACurrentMediaTime()];
        if (![output hasNewPixelBufferForItemTime:t]) return 0;
        CVPixelBufferRef pb = [output copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
        if (!pb) return 0;
        drop_held();
        held = pb;
        return (uint64_t)(uintptr_t)pb;
    }
}

// Takes the title bar, its buttons and the round corners off the main window; 0 until there is one.
// A window that can be resized may still take the keyboard without a title bar.
uint64_t reel_undecorate(void) {
    @autoreleasepool {
        for (NSWindow *w in NSApp.windows) {
            if ([w isKindOfClass:NSPanel.class] || !w.visible) continue;
            NSRect frame = w.frame;
            NSResponder *focus = w.firstResponder;
            w.styleMask = NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable |
                          NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView;
            [w setFrame:frame display:YES];
            [w makeFirstResponder:focus];
            return 1;
        }
        return 0;
    }
}

// The main window's content rect, then its screen's frame, in AppKit screen points.
uint64_t reel_geometry(double *out, size_t n) {
    @autoreleasepool {
        if (n < 8) return 0;
        for (NSWindow *w in NSApp.windows) {
            if ([w isKindOfClass:NSPanel.class] || !w.visible || !w.screen) continue;
            NSRect c = [w contentRectForFrameRect:w.frame], s = w.screen.frame;
            double v[8] = {c.origin.x, c.origin.y, c.size.width, c.size.height,
                           s.origin.x, s.origin.y, s.size.width, s.size.height};
            memcpy(out, v, sizeof v);
            return 1;
        }
        return 0;
    }
}

// One byte arrives on the returned descriptor at every refresh of the window's display while the
// link runs. The pipe holds one byte at most, so a slow frame is skipped rather than queued.
@interface ReelTick : NSObject
@end
static int tick_pipe[2] = {-1, -1};
static CADisplayLink *tick_link;
static ReelTick *ticker;

@implementation ReelTick
- (void)tick:(CADisplayLink *)link {
    (void)link;
    int waiting = 0;
    if (ioctl(tick_pipe[0], FIONREAD, &waiting) == 0 && waiting == 0) (void)!write(tick_pipe[1], "t", 1);
}
@end

int32_t reel_tick_fd(void) {
    if (tick_pipe[0] < 0 && pipe(tick_pipe) == 0) {
        fcntl(tick_pipe[0], F_SETFL, O_NONBLOCK);
        fcntl(tick_pipe[1], F_SETFL, O_NONBLOCK);
        ticker = [ReelTick new];
    }
    return tick_pipe[0];
}

void reel_tick_run(uint64_t run) {
    @autoreleasepool {
        if (!tick_link && run) {
            for (NSWindow *w in NSApp.windows) {
                if ([w isKindOfClass:NSPanel.class] || !w.visible) continue;
                tick_link = [w displayLinkWithTarget:ticker selector:@selector(tick:)];
                tick_link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
                [tick_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
                break;
            }
        }
        tick_link.paused = run == 0;
    }
}

// Wakes the window loop from any thread.
void reel_wake(void) { (void)!write(tick_pipe[1], "w", 1); }

// One HTTPS request, blocking, from a worker thread. Holds the answer until reel_fetch_free.
uint64_t reel_fetch(const uint8_t *url, size_t url_len, const uint8_t *body, size_t body_len,
                    const uint8_t *token, size_t token_len, uint64_t *status, uint64_t *len) {
    @autoreleasepool {
        *status = 0;
        *len = 0;
        NSString *(^text)(const uint8_t *, size_t) = ^(const uint8_t *p, size_t n) {
            return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
        };
        NSURL *u = [NSURL URLWithString:text(url, url_len) ?: @""];
        if (!u) return 0;
        NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestUseProtocolCachePolicy timeoutInterval:20];
        [r setValue:@"Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version" forHTTPHeaderField:@"User-Agent"];
        if (body_len) {
            r.HTTPMethod = @"POST";
            r.HTTPBody = [NSData dataWithBytes:body length:body_len];
            [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        }
        if (token_len) [r setValue:[@"Bearer " stringByAppendingString:text(token, token_len)] forHTTPHeaderField:@"Authorization"];
        __block NSData *answer = nil;
        __block NSInteger code = 0;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
            if (!e) { answer = d; code = ((NSHTTPURLResponse *)resp).statusCode; }
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (!answer) return 0;
        *status = (uint64_t)code;
        *len = answer.length;
        return (uint64_t)(uintptr_t)CFBridgingRetain(answer);
    }
}

void reel_fetch_copy(uint64_t answer, uint8_t *out, size_t n) {
    [(__bridge NSData *)(void *)(uintptr_t)answer getBytes:out length:n];
}

void reel_fetch_free(uint64_t answer) { if (answer) CFRelease((void *)(uintptr_t)answer); }

// Replaces the file at `path` with bytes only this user can read, never readable by others in between.
uint64_t reel_keep(const uint8_t *path, size_t path_len, const uint8_t *bytes, size_t len) {
    @autoreleasepool {
        NSString *to = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (!to) return 0;
        [NSFileManager.defaultManager createDirectoryAtPath:to.stringByDeletingLastPathComponent
                                withIntermediateDirectories:YES
                                                 attributes:@{NSFilePosixPermissions: @0700}
                                                      error:nil];
        NSString *part = [to stringByAppendingString:@".part"];
        unlink(part.fileSystemRepresentation);
        int fd = open(part.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
        if (fd < 0) return 0;
        bool ok = write(fd, bytes, len) == (ssize_t)len;
        ok = close(fd) == 0 && ok;
        ok = ok && rename(part.fileSystemRepresentation, to.fileSystemRepresentation) == 0;
        if (!ok) unlink(part.fileSystemRepresentation);
        return ok;
    }
}

void reel_browser(const uint8_t *url, size_t len) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:url length:len encoding:NSUTF8StringEncoding];
        if (s) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:s]];
    }
}

// Turns the main run loop once; a window does this by itself, the windowless preview must not forget.
void reel_turn(void) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]]; }

// The media keys, headphones and Control Center. macOS sends these to whichever app last said it
// plays, so reel says so while a video is open. What was pressed waits here for the window loop.
enum { PRESS_TOGGLE = 1, PRESS_PLAY, PRESS_PAUSE, PRESS_GO, PRESS_ON, PRESS_BACK };
static int pressed;
static double pressed_at;

static MPRemoteCommandHandlerStatus press(int what, double at) {
    pressed = what;
    pressed_at = at;
    reel_wake();
    return MPRemoteCommandHandlerStatusSuccess;
}

static void hear_media_keys(void) {
    static bool heard;
    if (heard) return;
    heard = true;
    MPRemoteCommandCenter *c = MPRemoteCommandCenter.sharedCommandCenter;
    [c.togglePlayPauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { (void)e; return press(PRESS_TOGGLE, 0); }];
    [c.playCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { (void)e; return press(PRESS_PLAY, 0); }];
    [c.pauseCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { (void)e; return press(PRESS_PAUSE, 0); }];
    [c.nextTrackCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { (void)e; return press(PRESS_ON, 0); }];
    [c.previousTrackCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) { (void)e; return press(PRESS_BACK, 0); }];
    [c.changePlaybackPositionCommand addTargetWithHandler:^(MPRemoteCommandEvent *e) {
        return press(PRESS_GO, ((MPChangePlaybackPositionCommandEvent *)e).positionTime);
    }];
}

// 0 when nothing was pressed since the last call.
uint64_t reel_pressed(double *at, size_t n) {
    int what = pressed;
    if (n > 0) at[0] = pressed_at;
    pressed = 0;
    return (uint64_t)what;
}

void reel_now_playing(const uint8_t *title, size_t title_len, const uint8_t *channel, size_t channel_len, double length, double at, uint64_t playing) {
    @autoreleasepool {
        hear_media_keys();
        NSString *(^text)(const uint8_t *, size_t) = ^(const uint8_t *p, size_t n) {
            return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
        };
        MPNowPlayingInfoCenter *center = MPNowPlayingInfoCenter.defaultCenter;
        center.nowPlayingInfo = @{
            MPMediaItemPropertyTitle: text(title, title_len),
            MPMediaItemPropertyArtist: text(channel, channel_len),
            MPMediaItemPropertyPlaybackDuration: @(length),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: @(at),
            MPNowPlayingInfoPropertyPlaybackRate: @(playing ? 1.0 : 0.0),
            MPNowPlayingInfoPropertyMediaType: @(MPNowPlayingInfoMediaTypeVideo),
        };
        center.playbackState = playing ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
    }
}

void reel_not_playing(void) {
    @autoreleasepool {
        MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = nil;
        MPNowPlayingInfoCenter.defaultCenter.playbackState = MPNowPlayingPlaybackStateStopped;
    }
}

void reel_tick_drain(void) { char b[8]; while (read(tick_pipe[0], b, sizeof b) > 0) {} }

void reel_cursor_hidden(uint64_t hidden) { [NSCursor setHiddenUntilMouseMoves:hidden != 0]; }
