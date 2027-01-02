// YouTube's own page in a WebKit view that belongs to reel. The login lives in reel's own WebKit
// store, apart from Safari and every other browser.
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <QuartzCore/QuartzCore.h>
#include <CommonCrypto/CommonCrypto.h>
#include <stdint.h>

void reel_wake(void);

// Google refuses to sign in inside a view that doesn't say which browser it is.
static NSString *const kAgent = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";

static void with_login(void (^then)(BOOL in)) {
    [WKWebsiteDataStore.defaultDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
        BOOL in = NO;
        for (NSHTTPCookie *c in all) {
            if ([c.name isEqualToString:@"SAPISID"] && [c.domain hasSuffix:@"youtube.com"]) in = YES;
        }
        then(in);
    }];
}

// The page's login, for what reel itself asks YouTube. WebKit only tells the main thread, and the workers ask.
static NSString *login_cookies, *login_key;
static NSObject *login_lock;
static NSString *const kSite = @"https://www.youtube.com";

static void read_login(void (^then)(void)) {
    [WKWebsiteDataStore.defaultDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *all) {
        NSMutableArray *ours = [NSMutableArray new];
        NSString *key = nil;
        for (NSHTTPCookie *c in all) {
            if (![c.domain isEqualToString:@".youtube.com"] && ![c.domain isEqualToString:@"www.youtube.com"]) continue;
            [ours addObject:[NSString stringWithFormat:@"%@=%@", c.name, c.value]];
            if ([c.name isEqualToString:@"SAPISID"]) key = c.value;
        }
        @synchronized(login_lock) { login_key = key; login_cookies = [ours componentsJoinedByString:@"; "]; }
        if (then) then();
    }];
}

@interface ReelCookies : NSObject <WKHTTPCookieStoreObserver>
@end
@implementation ReelCookies
- (void)cookiesDidChangeInCookieStore:(WKHTTPCookieStore *)store { (void)store; read_login(nil); }
@end

// Reads the login, and keeps up with it from then on: Google changes the cookies as the page plays.
uint64_t reel_login(void) {
    @autoreleasepool {
        static ReelCookies *watcher;
        if (!watcher) {
            login_lock = [NSObject new];
            watcher = [ReelCookies new];
            [WKWebsiteDataStore.defaultDataStore.httpCookieStore addObserver:watcher];
        }
        __block BOOL known = NO;
        read_login(^{ known = YES; });
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
        while (!known && end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        return login_key != nil;
    }
}

// Signs a request the way YouTube's page signs its own. Without a login it stays as it is.
void reel_sign(NSMutableURLRequest *r) {
    r.HTTPShouldHandleCookies = NO;
    NSString *key, *cookies;
    @synchronized(login_lock) { key = login_key; cookies = login_cookies; }
    if (!key) return;
    long now = time(NULL);
    NSData *text = [[NSString stringWithFormat:@"%ld %@ %@", now, key, kSite] dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char sum[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(text.bytes, (CC_LONG)text.length, sum);
    NSMutableString *hash = [NSMutableString new];
    for (size_t i = 0; i < sizeof sum; i++) [hash appendFormat:@"%02x", sum[i]];
    [r setValue:[NSString stringWithFormat:@"SAPISIDHASH %ld_%@", now, hash] forHTTPHeaderField:@"Authorization"];
    [r setValue:cookies forHTTPHeaderField:@"Cookie"];
    [r setValue:kSite forHTTPHeaderField:@"Origin"];
    [r setValue:kSite forHTTPHeaderField:@"X-Origin"];
    [r setValue:@"0" forHTTPHeaderField:@"X-Goog-AuthUser"];
}

// Google changes the cookies in its answers too, and the page has to know the new ones.
void reel_keep_login(NSHTTPURLResponse *answer) {
    NSArray<NSHTTPCookie *> *fresh = [NSHTTPCookie cookiesWithResponseHeaderFields:answer.allHeaderFields forURL:answer.URL];
    if (!fresh.count) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        // Signed out in the meantime.
        if (!login_key) return;
        for (NSHTTPCookie *c in fresh) [WKWebsiteDataStore.defaultDataStore.httpCookieStore setCookie:c completionHandler:nil];
    });
}

@interface ReelLogin : NSObject <WKUIDelegate, WKNavigationDelegate, NSWindowDelegate>
@property(strong) NSWindow *window;
@property(strong) WKWebView *view;
@property BOOL finished;
@property BOOL signedIn;
@property BOOL onlyArrive;
@end

@implementation ReelLogin
// YouTube coming up is all that was wanted, so it gets no time to play anything.
- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    (void)navigation;
    if (!self.onlyArrive || ![view.URL.host hasSuffix:@"youtube.com"]) return;
    [view stopLoading];
    self.signedIn = YES;
    self.finished = YES;
}
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    (void)navigation;
    if (self.onlyArrive || ![view.URL.host hasSuffix:@"youtube.com"]) return;
    with_login(^(BOOL in) {
        if (!in) return;
        self.signedIn = YES;
        self.finished = YES;
    });
}
- (WKWebView *)webView:(WKWebView *)view createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
           forNavigationAction:(WKNavigationAction *)action windowFeatures:(WKWindowFeatures *)features {
    (void)configuration; (void)features;
    [view loadRequest:action.request];
    return nil;
}
- (void)windowWillClose:(NSNotification *)note { (void)note; self.finished = YES; }
@end

// Shows a page to the person and waits. With `arrive` it is over once YouTube itself comes up,
// otherwise once there is a login. 0 when the window was closed instead.
static uint64_t ask_person(NSString *title, NSString *address, BOOL arrive) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        bool alone = NSApp.mainMenu == nil;
        NSMenu *menu = NSApp.mainMenu;
        NSWindow *before = NSApp.keyWindow;
        for (NSWindow *w in NSApp.windows) if (!before && ![w isKindOfClass:NSPanel.class] && w.visible) before = w;
        NSResponder *focus = before.firstResponder;
        if (alone) [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        // Paste and select all come from a menu, and passwords get pasted.
        NSMenu *bar = [NSMenu new], *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
        [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
        [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
        [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
        [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
        [bar addItem:[NSMenuItem new]];
        NSMenuItem *item = [NSMenuItem new];
        item.submenu = edit;
        [bar addItem:item];
        NSApp.mainMenu = bar;

        ReelLogin *login = [ReelLogin new];
        login.onlyArrive = arrive;
        WKWebViewConfiguration *c = [WKWebViewConfiguration new];
        login.view = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 520, 720) configuration:c];
        login.view.customUserAgent = kAgent;
        login.view.UIDelegate = login;
        login.view.navigationDelegate = login;
        login.window = [[NSWindow alloc] initWithContentRect:login.view.frame
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                                                     backing:NSBackingStoreBuffered defer:NO];
        login.window.releasedWhenClosed = NO;
        login.window.title = title;
        login.window.contentView = login.view;
        login.window.delegate = login;
        [login.window center];
        [login.window makeKeyAndOrderFront:nil];
        if (alone) [NSApp finishLaunching];
        [NSApp activate];
        [login.view loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:address]]];
        while (!login.finished) {
            @autoreleasepool {
                NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.2] inMode:NSDefaultRunLoopMode dequeue:YES];
                if (e) [NSApp sendEvent:e];
            }
        }
        // WebKit writes its cookies a moment later.
        if (login.signedIn) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2]];
        login.window.delegate = nil;
        [login.view removeFromSuperview];
        [login.window close];
        // The keyboard goes back to where it was.
        if (menu) NSApp.mainMenu = menu;
        [before makeKeyAndOrderFront:nil];
        [before makeFirstResponder:focus];
        return login.signedIn;
    }
}


uint64_t reel_web_signin(void) {
    uint64_t in = ask_person(@"Sign in to YouTube for reel",
        @"https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Ddesktop%26next%3D%252F", NO);
    return in && reel_login();
}

// What runs in the page. Kept as JavaScript in page.js, which the build puts here.
static NSString *page_script(void) {
    static const char code[] = {
#embed "page.js"
        , 0};
    return @(code);
}

// The view is as large as the display at all times, so YouTube always sends the best picture, and
// only a layer transform puts it in its place. Growing to full screen never lays the page out again.
@interface ReelSurface : NSView
@end
@implementation ReelSurface
- (NSView *)hitTest:(NSPoint)point { (void)point; return nil; }
- (BOOL)isFlipped { return YES; }
@end

@interface ReelPage : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@end

static WKWebView *page;
static ReelSurface *surface;
static ReelPage *ears;
static NSString *wanted;
static NSDictionary *heard;
static double heard_at;
static bool pictured, over, stopped;
static int volume = 100, most_lines, captions, opened;

@implementation ReelPage
// Now and then Google puts a page of its own in the way, to see that a person is there.
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    (void)navigation;
    if (!wanted || !view.URL.host || [view.URL.host hasSuffix:@"youtube.com"]) return;
    stopped = true;
    reel_wake();
}
- (void)userContentController:(WKUserContentController *)c didReceiveScriptMessage:(WKScriptMessage *)m {
    (void)c;
    NSDictionary *said = m.body;
    if (!wanted || ![said isKindOfClass:NSDictionary.class]) return;
    // The page before this one may still have something to say.
    if ([said[@"n"] intValue] != opened) return;
    NSString *id_ = said[@"id"];
    if (id_.length && ![id_ isEqualToString:wanted]) {
        // YouTube went on to a video nobody asked for.
        if (pictured && !over) { over = true; reel_wake(); }
        [page evaluateJavaScript:@"__reel.play(false)" completionHandler:nil];
        return;
    }
    if (!id_.length && ![said[@"status"] length]) return;
    // Between two streams the player knows neither time nor length, and the place to go on from would be lost.
    if (pictured && [said[@"ready"] intValue] == 0) return;
    heard = said;
    heard_at = CACurrentMediaTime();
    if ([said[@"ready"] intValue] >= 2 && [said[@"h"] intValue] > 0 && ![said[@"ad"] boolValue]) pictured = true;
    // What the page said just before it was told to play again can arrive after, and media keys start it over too.
    if ([said[@"ended"] boolValue]) over = true;
    else if (pictured && ![said[@"paused"] boolValue] && [said[@"ready"] intValue] >= 3) over = false;
    reel_wake();
}
@end

static void tell_page(NSString *code) { [page evaluateJavaScript:code completionHandler:nil]; }

static void make_page(void) {
    if (page) return;
    WKWebViewConfiguration *c = [WKWebViewConfiguration new];
    c.mediaTypesRequiringUserActionForPlayback = WKAudiovisualMediaTypeNone;
    c.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    ears = [ReelPage new];
    [c.userContentController addScriptMessageHandler:ears name:@"reel"];
    NSSize size = NSScreen.mainScreen.frame.size;
    for (NSWindow *w in NSApp.windows) if (![w isKindOfClass:NSPanel.class] && w.visible && w.screen) size = w.screen.frame.size;
    page = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) configuration:c];
    page.customUserAgent = kAgent;
    page.navigationDelegate = ears;
    page.underPageBackgroundColor = NSColor.blackColor;
    surface = [[ReelSurface alloc] initWithFrame:page.frame];
    surface.wantsLayer = YES;
    surface.layer.masksToBounds = YES;
    surface.alphaValue = 0;
    [surface addSubview:page];
}

void reel_open(const uint8_t *id_, size_t len, double start, uint64_t play) {
    @autoreleasepool {
        make_page();
        wanted = [[NSString alloc] initWithBytes:id_ length:len encoding:NSUTF8StringEncoding];
        heard = nil;
        pictured = over = stopped = false;
        WKUserContentController *c = page.configuration.userContentController;
        [c removeAllUserScripts];
        NSString *settings = [NSString stringWithFormat:@"window.__reelStart={n:%d,id:'%@',at:%d,volume:%d,most:%d,captions:%s,paused:%s,silent:%s};", ++opened, wanted, (int)start, volume, most_lines, captions ? "true" : "false", play ? "false" : "true", getenv("REEL_SILENT") ? "true" : "false"];
        [c addUserScript:[[WKUserScript alloc] initWithSource:[settings stringByAppendingString:page_script()]
                                                injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES]];
        NSString *url = [NSString stringWithFormat:@"https://www.youtube.com/watch?v=%@&t=%ds", wanted, (int)start];
        [page loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
    }
}

// The picture of a moment, above the page. Its sheets are kept decoded, at about 2 MB each.
static ReelSurface *glimpse;
static NSCache<NSString *, id> *sheets;
static bool fetching[2];

// One sheet of each size at a time: a sweep along the line passes dozens. When it is there reel asks again, for
// wherever the pointer is by then.
static id sheet(int size, const uint8_t *url_, size_t len) {
    NSString *url = [[NSString alloc] initWithBytes:url_ length:len encoding:NSUTF8StringEncoding];
    id known = [sheets objectForKey:url];
    if (known) return known == NSNull.null ? nil : known;
    if (fetching[size]) return nil;
    fetching[size] = true;
    [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:url] completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
        (void)r; (void)e;
        id image = nil;
        CGImageSourceRef source = data ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
        if (source) {
            image = CFBridgingRelease(CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCacheImmediately: @YES}));
            CFRelease(source);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            fetching[size] = false;
            // One that can't be had isn't asked for again while this video is open.
            [sheets setObject:image ?: NSNull.null forKey:url];
            reel_wake();
        });
    }] resume];
    return nil;
}

void reel_glimpse_off(void) {
    if (!glimpse || glimpse.hidden) return;
    glimpse.hidden = YES;
    glimpse.layer.contents = nil;
}

void reel_glimpse(const uint8_t *sharp, size_t sharp_len, const uint8_t *coarse, size_t coarse_len, const double *spots, size_t n) {
    if (n < 12 || !surface.superview) return;
    @autoreleasepool {
        if (!glimpse) {
            sheets = [NSCache new];
            sheets.countLimit = 24;
            glimpse = [ReelSurface new];
            glimpse.wantsLayer = YES;
            glimpse.hidden = YES;
            glimpse.layer.cornerRadius = 6;
            glimpse.layer.masksToBounds = YES;
            glimpse.layer.borderWidth = 1;
            glimpse.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.2].CGColor;
        }
        const double *s = spots, *at = spots + 8;
        id from = sheet(0, sharp, sharp_len);
        if (!from) { from = sheet(1, coarse, coarse_len); s = spots + 4; }
        id part = from ? CFBridgingRelease(CGImageCreateWithImageInRect((__bridge CGImageRef)from, CGRectMake(s[0], s[1], s[2], s[3]))) : nil;
        // Until either is there the last one stays, which flickers less than nothing.
        if (!part && glimpse.hidden) return;
        NSView *home = surface.superview;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (home.subviews.lastObject != glimpse) [home addSubview:glimpse];
        glimpse.frame = NSMakeRect(at[0], home.flipped ? at[1] : home.bounds.size.height - at[1] - at[3], at[2], at[3]);
        if (part) glimpse.layer.contents = part;
        glimpse.hidden = NO;
        [CATransaction commit];
    }
}

void reel_close(void) {
    @autoreleasepool {
        if (!page) return;
        reel_glimpse_off();
        [sheets removeAllObjects];
        wanted = nil;
        heard = nil;
        pictured = over = stopped = false;
        surface.alphaValue = 0;
        tell_page(@"__reel.play(false)");
        [page loadHTMLString:@"" baseURL:nil];
    }
}

void reel_play(uint64_t on) {
    @autoreleasepool {
        if (on) over = false;
        tell_page(on ? @"__reel.play(true)" : @"__reel.play(false)");
    }
}

void reel_seek(double seconds) {
    @autoreleasepool {
        over = false;
        tell_page([NSString stringWithFormat:@"__reel.seek(%.3f)", seconds < 0 ? 0 : seconds]);
    }
}

void reel_volume(uint64_t n) {
    @autoreleasepool {
        volume = (int)n;
        tell_page([NSString stringWithFormat:@"__reel.volume=%d", volume]);
    }
}

void reel_max_lines(uint64_t n) {
    @autoreleasepool {
        most_lines = (int)n;
        tell_page([NSString stringWithFormat:@"__reel.most=%d", most_lines]);
    }
}

void reel_captions(uint64_t on) {
    @autoreleasepool {
        captions = on != 0;
        tell_page(captions ? @"__reel.caption(true)" : @"__reel.caption(false)");
    }
}

// Stops the video at a time until the next call. Below 0 it doesn't stop.
void reel_hold(double at) {
    @autoreleasepool { tell_page(at < 0 ? @"__reel.hold=null" : [NSString stringWithFormat:@"__reel.hold=%.3f", at]); }
}

void reel_pace(double times) {
    @autoreleasepool { tell_page([NSString stringWithFormat:@"__reel.pace=%.2f", times]); }
}

// time, duration, paused, over, has a picture, width, height, frames shown, must sign in, refused, Google
// wants to see a person first, held for the piano
void reel_state(double *out, size_t n) {
    if (n < 12) return;
    @autoreleasepool {
        for (size_t i = 0; i < n; i++) out[i] = 0;
        out[2] = 1;
        out[10] = stopped;
        if (!heard) return;
        bool paused = [heard[@"paused"] boolValue];
        double t = [heard[@"t"] doubleValue], d = [heard[@"d"] doubleValue];
        // The page speaks four times a second; between that the clock runs on here.
        bool held = [heard[@"held"] boolValue];
        if (!paused && !held && pictured && [heard[@"ready"] intValue] >= 3) t += MIN(CACurrentMediaTime() - heard_at, 0.5) * [heard[@"pace"] doubleValue];
        NSString *status = heard[@"status"];
        out[0] = d > 0 ? MIN(t, d) : t;
        out[1] = d;
        out[2] = paused;
        out[3] = over;
        out[4] = pictured;
        out[5] = [heard[@"w"] doubleValue];
        out[6] = [heard[@"h"] doubleValue];
        out[7] = [heard[@"frames"] doubleValue];
        out[8] = !pictured && [status isEqualToString:@"LOGIN_REQUIRED"];
        out[9] = !pictured && status.length && ![status isEqualToString:@"OK"] && ![status isEqualToString:@"LOGIN_REQUIRED"];
        out[11] = held;
    }
}

// Shows the person what Google wants to know, for the video that was asked for.
uint64_t reel_web_check(void) {
    if (!wanted) return 0;
    return ask_person(@"Sign in check from Google", [@"https://www.youtube.com/watch?v=" stringByAppendingString:wanted], YES);
}

// 0 the title, 1 the channel, 2 why YouTube won't play it, 3 where its moments' pictures are. Returns the length, cut to fit.
uint64_t reel_words(uint64_t which, uint8_t *out, size_t n) {
    @autoreleasepool {
        NSString *s = heard[@[@"title", @"author", @"reason", @"boards"][which]] ?: @"";
        NSUInteger used = 0;
        [s getBytes:out maxLength:n usedLength:&used encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, s.length) remainingRange:NULL];
        return used;
    }
}

// Posts a comment on the open video, or an answer to one, in the name of the page's login. How it went is
// for reel_posted: 0 not known yet, 1 posted, 2 refused, 3 nobody is signed in to the page.
static uint64_t posted;
static NSString *text_of(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }
void reel_post(uint64_t answers, const uint8_t *about, size_t about_len, const uint8_t *text, size_t text_len) {
    @autoreleasepool {
        posted = 0;
        NSDictionary *body = @{answers ? @"createReplyParams" : @"createCommentParams": text_of(about, about_len), @"commentText": text_of(text, text_len)};
        [page callAsyncJavaScript:@"return await __reel.post(way, body)"
                        arguments:@{@"way": answers ? @"comment/create_comment_reply" : @"comment/create_comment", @"body": body}
                          inFrame:nil inContentWorld:WKContentWorld.pageWorld
                completionHandler:^(id said, NSError *e) {
            posted = e ? 2 : [said isEqual:@"ok"] ? 1 : [said isEqual:@"signin"] ? 3 : 2;
            reel_wake();
        }];
    }
}

uint64_t reel_posted(void) {
    uint64_t how = posted;
    posted = 0;
    return how;
}

// Puts the picture at x, y, w, h (points from the top left) of the main window, or of the window
// that covers the display. Moving between the two happens in one step, where both show the same.
void reel_surface(uint64_t cover, double x, double y, double w, double h) {
    if (!page || w < 1 || h < 1) return;
    @autoreleasepool {
        NSWindow *home = nil;
        for (NSWindow *win in NSApp.windows) {
            if (!win.visible) continue;
            bool covers = [win isKindOfClass:NSPanel.class] && win.level == NSScreenSaverWindowLevel;
            if (cover ? covers : ![win isKindOfClass:NSPanel.class]) { home = win; break; }
        }
        if (!home) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (surface.window != home) {
            surface.frame = home.contentView.bounds;
            surface.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [home.contentView addSubview:surface];
        }
        // The page takes the picture's own shape, so there are no bars inside it to hide.
        NSSize full = home.screen ? home.screen.frame.size : page.frame.size;
        double shape = w / h;
        NSSize fit = full.width / full.height > shape ? NSMakeSize(round(full.height * shape), full.height) : NSMakeSize(full.width, round(full.width / shape));
        if (fabs(fit.width - page.frame.size.width) > 1 || fabs(fit.height - page.frame.size.height) > 1) [page setFrame:NSMakeRect(0, 0, fit.width, fit.height)];
        double k = w / page.frame.size.width;
        NSRect b = surface.bounds;
        CATransform3D move = CATransform3DMakeScale(k, k, 1);
        double cx = b.size.width * surface.layer.anchorPoint.x, cy = b.size.height * surface.layer.anchorPoint.y;
        // Layers of a flipped view still measure from the top here, and turn about the anchor.
        move.m41 = k * cx + x - cx;
        move.m42 = k * cy + y - cy;
        surface.layer.sublayerTransform = move;
        surface.alphaValue = pictured ? 1 : 0;
        [CATransaction commit];
    }
}

void reel_web_signout(void) {
    @autoreleasepool {
        @synchronized(login_lock) { login_key = login_cookies = nil; }
        [WKWebsiteDataStore.defaultDataStore removeDataOfTypes:WKWebsiteDataStore.allWebsiteDataTypes
                                                 modifiedSince:NSDate.distantPast completionHandler:^{}];
    }
}
