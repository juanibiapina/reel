// What reel needs from macOS besides its picture: the display's clock, HTTPS, and the window's
// frame. The main thread belongs to Blood, so no pool empties behind these calls, and each one that
// touches Objective-C brings its own.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <unistd.h>

// AppKit lets a window without a title bar keep the keyboard, but not take it back.
static NSWindow *bare;
static void let_bare_window_have_keys(void) {
    for (NSString *name in @[@"canBecomeKeyWindow", @"canBecomeMainWindow"]) {
        SEL which = NSSelectorFromString(name);
        Method m = class_getInstanceMethod(NSWindow.class, which);
        BOOL (*usual)(id, SEL) = (BOOL (*)(id, SEL))method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^BOOL(NSWindow *w) { return w == bare || usual(w, which); }));
    }
}

// The copy that ./app.sh --test starts is launched hidden. It shows itself without focus, with one column of
// its window on the display, as a window manager may take seconds to put it out of the way.
static void stay_out_of_the_way(NSWindow *w) {
    for (NSScreen *s in NSScreen.screens) {
        NSRect there = NSMakeRect(NSMaxX(s.frame) - 1, NSMinY(s.frame), w.frame.size.width, w.frame.size.height);
        bool clear = true;
        for (NSScreen *other in NSScreen.screens) if (other != s && NSIntersectsRect(there, other.frame)) clear = false;
        if (clear) { [w setFrameOrigin:there.origin]; break; }
    }
    [NSApp unhideWithoutActivation];
}

// Takes the title bar, its buttons and the round corners off the main window; 0 until there is one.
uint64_t reel_undecorate(void) {
    @autoreleasepool {
        bool silent = getenv("REEL_SILENT");
        for (NSWindow *w in NSApp.windows) {
            if ([w isKindOfClass:NSPanel.class] || (silent ? ![w.title isEqualToString:@"reel"] : !w.visible)) continue;
            bare = w;
            let_bare_window_have_keys();
            NSRect frame = w.frame;
            NSResponder *focus = w.firstResponder;
            w.styleMask = NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable |
                          NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView;
            [w setFrame:frame display:YES];
            [w makeFirstResponder:focus];
            if (silent) stay_out_of_the_way(w);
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

void reel_sign(NSMutableURLRequest *r);
void reel_keep_login(NSHTTPURLResponse *answer);

// One HTTPS request, blocking, from a worker thread. A signed one is in the name of the page's login. Holds the answer until reel_fetch_free.
uint64_t reel_fetch(const uint8_t *url, size_t url_len, const uint8_t *body, size_t body_len,
                    uint64_t is_signed, uint64_t *status, uint64_t *len) {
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
        if (is_signed) reel_sign(r);
        __block NSData *answer = nil;
        __block NSInteger code = 0;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
            if (!e) { answer = d; code = ((NSHTTPURLResponse *)resp).statusCode; if (is_signed) reel_keep_login((NSHTTPURLResponse *)resp); }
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

void reel_copy(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
        if (!s) return;
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:s forType:NSPasteboardTypeString];
    }
}

// Turns the main run loop once; a window does this by itself, the windowless preview must not forget.
void reel_turn(void) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]]; }

void reel_tick_drain(void) { char b[8]; while (read(tick_pipe[0], b, sizeof b) > 0) {} }

void reel_cursor_hidden(uint64_t hidden) { [NSCursor setHiddenUntilMouseMoves:hidden != 0]; }
