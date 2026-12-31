// What the piano mode needs from macOS: the keys pressed on any MIDI piano, a video's sound and pictures out
// of the files, and the network that hears which notes a piano plays.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreMIDI/CoreMIDI.h>
#import <CoreML/CoreML.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdint.h>
#include <sys/socket.h>
#include <unistd.h>

void reel_wake(void);

static NSString *text_of(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// Keys come on a thread of CoreMIDI's own, and wait here for the window loop. Each is the pitch, and 128 more
// when it goes down.
static os_unfair_lock keys_lock = OS_UNFAIR_LOCK_INIT;
static uint8_t keys[256];
static unsigned keys_in, keys_out;
static MIDIClientRef client;
static MIDIPortRef port;

// The phones that listen, each by a connection that stays open. They hear of a key from CoreMIDI's own thread, as
// it matters how soon. Everything about them happens on one queue.
static int phones[4], phone_count;
static atomic_bool phone_plays;
static NSString *phone_piano;

static dispatch_queue_t phone_line(void) {
    static dispatch_queue_t line;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ line = dispatch_queue_create("reel.phones", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return line;
}

static bool tell_phone(int fd, NSString *text) {
    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    return send(fd, d.bytes, d.length, MSG_DONTWAIT) == (ssize_t)d.length;
}

static void tell_phones(NSString *text) {
    for (int i = phone_count - 1; i >= 0; i--) {
        if (tell_phone(phones[i], text)) continue;
        close(phones[i]);
        phones[i] = phones[--phone_count];
    }
}

static void key_moved(uint8_t pitch, bool down) {
    dispatch_async(phone_line(), ^{ if (phone_count) tell_phones([NSString stringWithFormat:@"data: %d\n\n", pitch | (down ? 128 : 0)]); });
    // Somebody playing by the phone doesn't want the video on the Mac to play along. A key that goes up is still told,
    // or it would stay down there.
    if (down && phone_plays) return;
    os_unfair_lock_lock(&keys_lock);
    if (keys_in - keys_out < sizeof keys) keys[keys_in++ % sizeof keys] = pitch | (down ? 128 : 0);
    os_unfair_lock_unlock(&keys_lock);
}

// Connecting a source again is harmless, so every change of the setup connects them all.
static void connect_all(void) {
    for (ItemCount i = 0; i < MIDIGetNumberOfSources(); i++) MIDIPortConnectSource(port, MIDIGetSource(i), NULL);
}

// Listens to every MIDI device there is, and to those plugged in later.
void reel_midi_open(void) {
    @autoreleasepool {
        if (client) return;
        MIDIClientCreateWithBlock(CFSTR("reel"), &client, ^(const MIDINotification *n) {
            if (n->messageID != kMIDIMsgSetupChanged) return;
            connect_all();
            reel_wake();
        });
        MIDIInputPortCreateWithProtocol(client, CFSTR("keys"), kMIDIProtocol_1_0, &port, ^(const MIDIEventList *list, void *from) {
            (void)from;
            bool any = false;
            const MIDIEventPacket *p = &list->packet[0];
            for (UInt32 i = 0; i < list->numPackets; i++, p = MIDIEventPacketNext(p)) {
                for (UInt32 w = 0; w < p->wordCount; w++) {
                    uint32_t m = p->words[w];
                    if (m >> 28 != 2) continue;
                    uint32_t what = m >> 20 & 15, pitch = m >> 8 & 127, force = m & 127;
                    if (what != 9 && what != 8) continue;
                    // Many pianos let a key go by striking it with no force.
                    key_moved((uint8_t)pitch, what == 9 && force > 0);
                    any = true;
                }
            }
            if (any) reel_wake();
        });
        connect_all();
    }
}

// The next key that moved, or 256 when there is none.
uint64_t reel_midi_next(void) {
    os_unfair_lock_lock(&keys_lock);
    uint64_t k = keys_in == keys_out ? 256 : keys[keys_out++ % sizeof keys];
    os_unfair_lock_unlock(&keys_lock);
    return k;
}

// The name of the piano, or nothing when none is plugged in.
uint64_t reel_midi_name(uint8_t *out, size_t n) {
    @autoreleasepool {
        for (ItemCount i = 0; i < MIDIGetNumberOfSources(); i++) {
            MIDIEndpointRef source = MIDIGetSource(i);
            SInt32 offline = 0;
            MIDIObjectGetIntegerProperty(source, kMIDIPropertyOffline, &offline);
            CFStringRef name = NULL;
            if (offline || MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name) != noErr || !name) continue;
            NSString *s = CFBridgingRelease(name);
            NSUInteger used = 0;
            [s getBytes:out maxLength:n usedLength:&used encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, s.length) remainingRange:NULL];
            if (used) return used;
        }
        return 0;
    }
}

static NSString *piano_line(void) {
    uint8_t name[256];
    uint64_t n = reel_midi_name(name, sizeof name);
    return [NSString stringWithFormat:@"event: piano\ndata: %@\n\n", [text_of(name, n) stringByReplacingOccurrencesOfString:@"\n" withString:@" "]];
}

// Tells a phone of every key from now on, over a connection that is open already. The caller may close its own end.
void reel_phone_listen(int32_t fd) {
    int own = dup(fd), on = 1;
    if (own < 0) return;
    setsockopt(own, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    // CoreMIDI tells of pianos coming and going on the thread that asked first, which has to be the main one.
    dispatch_async(dispatch_get_main_queue(), ^{ reel_midi_open(); });
    dispatch_async(phone_line(), ^{
        static dispatch_source_t beat;
        static id<NSObject> awake;
        // The oldest is most likely a phone that left without a word.
        if (phone_count == 4) { close(phones[0]); memmove(phones, phones + 1, 3 * sizeof *phones); phone_count--; }
        phones[phone_count++] = own;
        phone_plays = true;
        phone_piano = nil;
        if (beat) return;
        awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical reason:@"A phone listens to the piano"];
        beat = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, phone_line());
        // A phone's Wi-Fi dozes off within a moment and then hands things over late, so this keeps it up.
        dispatch_source_set_timer(beat, DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC, 10 * NSEC_PER_MSEC);
        __block int beats = 0;
        dispatch_source_set_event_handler(beat, ^{
            @autoreleasepool {
                if (beats++ % 10 == 0 || !phone_piano) {
                    NSString *line = piano_line();
                    if (![line isEqualToString:phone_piano]) { phone_piano = line; tell_phones(line); }
                }
                tell_phones(@"data: .\n\n");
                if (phone_count) return;
                phone_plays = false;
                dispatch_source_cancel(beat);
                beat = nil;
                [NSProcessInfo.processInfo endActivity:awake];
                awake = nil;
            }
        });
        dispatch_resume(beat);
    });
}

// Tells the phones that their songs are not what they were.
void reel_phone_songs(void) { dispatch_async(phone_line(), ^{ tell_phones(@"event: songs\ndata: .\n\n"); }); }

// The whole sound of a file, one channel at 16 kHz as the network wants it. Holds it until reel_fetch_free.
uint64_t reel_sound(const uint8_t *path, size_t len, uint64_t *count) {
    @autoreleasepool {
        *count = 0;
        ExtAudioFileRef file = NULL;
        if (ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:text_of(path, len)], &file) != noErr) return 0;
        // The converter would drop the right channel, and with it half of a piano recorded from both ends.
        AudioStreamBasicDescription form = {
            .mSampleRate = 16000, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
            .mBytesPerPacket = 8, .mFramesPerPacket = 1, .mBytesPerFrame = 8, .mChannelsPerFrame = 2, .mBitsPerChannel = 32,
        };
        NSMutableData *sound = [NSMutableData new];
        OSStatus bad = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof form, &form);
        while (!bad) {
            float both[8192], one[4096];
            AudioBufferList into = {.mNumberBuffers = 1, .mBuffers = {{.mNumberChannels = 2, .mDataByteSize = sizeof both, .mData = both}}};
            UInt32 n = 4096;
            bad = ExtAudioFileRead(file, &n, &into);
            if (bad || !n) break;
            for (UInt32 i = 0; i < n; i++) one[i] = (both[2 * i] + both[2 * i + 1]) / 2;
            [sound appendBytes:one length:n * sizeof(float)];
        }
        ExtAudioFileDispose(file);
        if (bad || !sound.length) return 0;
        *count = sound.length / sizeof(float);
        return (uint64_t)(uintptr_t)CFBridgingRetain(sound);
    }
}

void reel_sound_copy(uint64_t sound, uint64_t from, float *out, size_t n) {
    NSData *d = (__bridge NSData *)(void *)(uintptr_t)sound;
    memset(out, 0, n * sizeof(float));
    size_t have = d.length / sizeof(float);
    if (from < have) memcpy(out, (const float *)d.bytes + from, MIN(n, have - from) * sizeof(float));
}

// What the network hears in ten seconds of sound: for each hundredth of a second and each of the 88 keys how
// sure it is that the key was struck, then that it is held, then how hard. 0 when it can't run.
uint64_t reel_hear(const float *sound, size_t n, float *out, size_t m) {
    @autoreleasepool {
        static MLModel *network;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSURL *package = [NSBundle.mainBundle URLForResource:@"Piano" withExtension:@"mlpackage"];
            if (!package) return;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            __block NSURL *ready = nil;
            [MLModel compileModelAtURL:package completionHandler:^(NSURL *u, NSError *e) { (void)e; ready = u; dispatch_semaphore_signal(done); }];
            dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
            if (!ready) return;
            network = [MLModel modelWithContentsOfURL:ready error:nil];
            [NSFileManager.defaultManager removeItemAtURL:ready error:nil];
        });
        if (!network) return 0;
        MLMultiArray *in = [[MLMultiArray alloc] initWithDataPointer:(void *)sound shape:@[@1, @(n)] dataType:MLMultiArrayDataTypeFloat32
                                                              strides:@[@(n), @1] deallocator:nil error:nil];
        MLDictionaryFeatureProvider *given = in ? [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"sound": in} error:nil] : nil;
        id<MLFeatureProvider> said = given ? [network predictionFromFeatures:given error:nil] : nil;
        MLMultiArray *heard = [said featureValueForName:@"heard"].multiArrayValue;
        if (!heard || (size_t)heard.count != m) return 0;
        [heard getBytesWithHandler:^(const void *bytes, NSInteger size) {
            (void)size;
            const float *p = bytes;
            NSInteger a = heard.strides[0].integerValue, b = heard.strides[1].integerValue, c = heard.strides[2].integerValue;
            NSInteger x = heard.shape[0].integerValue, y = heard.shape[1].integerValue, z = heard.shape[2].integerValue;
            size_t k = 0;
            for (NSInteger i = 0; i < x; i++) for (NSInteger j = 0; j < y; j++) for (NSInteger l = 0; l < z; l++) out[k++] = p[i * a + j * b + l * c];
        }];
        return 1;
    }
}

// The pictures of a file, 640 wide, as blue, green, red and a byte to skip.
@interface ReelSight : NSObject
@property(strong) AVURLAsset *asset;
@property(strong) AVAssetTrack *track;
@property(strong) AVAssetReader *reader;
@property(strong) AVAssetReaderTrackOutput *output;
@property size_t height;
@property double last;
@end
@implementation ReelSight
@end

uint64_t reel_sight_open(const uint8_t *path, size_t len, uint64_t *height) {
    @autoreleasepool {
        ReelSight *s = [ReelSight new];
        s.asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:text_of(path, len)] options:nil];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [s.asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *all, NSError *e) {
            (void)e;
            s.track = all.firstObject;
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (!s.track) return 0;
        CGSize size = s.track.naturalSize;
        if (size.width < 1 || size.height < 1) return 0;
        s.height = (size_t)(640 * size.height / size.width / 2) * 2;
        s.last = -1;
        *height = s.height;
        return (uint64_t)(uintptr_t)CFBridgingRetain(s);
    }
}

// The next picture, at most 30 in a second, and when it is shown. Below 0 after the last.
double reel_sight_next(uint64_t sight, uint8_t *out, size_t n) {
    @autoreleasepool {
        ReelSight *s = (__bridge ReelSight *)(void *)(uintptr_t)sight;
        if (n != 640 * 4 * s.height) return -1;
        if (!s.reader) {
            s.reader = [AVAssetReader assetReaderWithAsset:s.asset error:nil];
            s.output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:s.track outputSettings:@{
                (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey: @640, (id)kCVPixelBufferHeightKey: @(s.height)}];
            s.output.alwaysCopiesSampleData = NO;
            if (![s.reader canAddOutput:s.output]) return -1;
            [s.reader addOutput:s.output];
            [s.reader startReading];
        }
        CMSampleBufferRef sample;
        while ((sample = [s.output copyNextSampleBuffer])) {
            double t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample));
            CVPixelBufferRef picture = CMSampleBufferGetImageBuffer(sample);
            bool wanted = picture && t - s.last > 0.03;
            if (wanted) {
                CVPixelBufferLockBaseAddress(picture, kCVPixelBufferLock_ReadOnly);
                const uint8_t *from = CVPixelBufferGetBaseAddress(picture);
                size_t row = CVPixelBufferGetBytesPerRow(picture), rows = MIN(s.height, CVPixelBufferGetHeight(picture));
                for (size_t y = 0; y < rows; y++) memcpy(out + y * 640 * 4, from + y * row, MIN(640 * 4, row));
                CVPixelBufferUnlockBaseAddress(picture, kCVPixelBufferLock_ReadOnly);
                s.last = t;
            }
            CFRelease(sample);
            if (wanted) return t;
        }
        return -1;
    }
}
