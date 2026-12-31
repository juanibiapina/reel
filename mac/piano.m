// What the piano mode needs from macOS: the keys pressed on any MIDI piano, a video's sound and pictures out
// of the files, and the network that hears which notes a piano plays.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreMIDI/CoreMIDI.h>
#import <CoreML/CoreML.h>
#include <os/lock.h>
#include <stdint.h>

void reel_wake(void);

static NSString *text_of(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// Keys come on a thread of CoreMIDI's own, and wait here for the window loop. Each is the pitch, and 128 more
// when it goes down.
static os_unfair_lock keys_lock = OS_UNFAIR_LOCK_INIT;
static uint8_t keys[256];
static unsigned keys_in, keys_out;
static MIDIClientRef client;
static MIDIPortRef port;

static void key_moved(uint8_t pitch, bool down) {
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

static uint32_t of_device(AudioObjectID device, AudioObjectPropertySelector what, AudioObjectPropertyScope scope) {
    uint32_t value = 0, size = sizeof value;
    AudioObjectPropertyAddress at = {what, scope, kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyData(device, &at, 0, NULL, &size, &value) == noErr ? value : 0;
}

// How many seconds pass until sound handed to the speakers is heard. Bluetooth takes many times as long as a wire.
double reel_sound_delay(void) {
    AudioObjectID device = of_device(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal);
    double rate = 0;
    uint32_t size = sizeof rate;
    AudioObjectPropertyAddress at = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyData(device, &at, 0, NULL, &size, &rate) != noErr || rate < 1) return 0;
    AudioStreamID streams[8] = {0};
    size = sizeof streams;
    AudioObjectPropertyAddress of = {kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
    AudioObjectGetPropertyData(device, &of, 0, NULL, &size, streams);
    return (of_device(device, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput)
        + of_device(device, kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeOutput)
        + of_device(device, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal)
        + (streams[0] ? of_device(streams[0], kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal) : 0)) / rate;
}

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
