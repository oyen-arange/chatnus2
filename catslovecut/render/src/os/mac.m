// The Mac's and iOS's media: AVFoundation reads and writes the files, VideoToolbox behind it
// decodes and encodes. Called from mac.rs; times are in µs. Every object handed out is retained
// until its `_close` or `_finish`.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>

#if TARGET_OS_SIMULATOR
#import <Metal/Metal.h>
#import <objc/runtime.h>

// wgpu tries an indirect command buffer when it opens the GPU and does without if it gets none.
// The Simulator's Metal ends the app instead of refusing, so refuse for it.
__attribute__((constructor)) static void refuse_indirect_buffers(void) {
    id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
    Method m = class_getInstanceMethod(object_getClass(gpu), @selector(newIndirectCommandBufferWithDescriptor:maxCommandCount:options:));
    if (m) method_setImplementation(m, imp_implementationWithBlock(^id(id self, id descriptor, NSUInteger count, MTLResourceOptions options) { return nil; }));
}
#endif

static int64_t us(CMTime t) {
    return CMTimeConvertScale(t, 1000000, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
}

static AVURLAsset *asset(const char *path) {
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
    return [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey : @YES}];
}

static AVAssetTrack *track(AVAsset *a, AVMediaType kind) {
    return [a tracksWithMediaType:kind].firstObject;
}

/// Clockwise degrees to turn the track's picture for display.
static int rotation(AVAssetTrack *t) {
    CGAffineTransform m = t.preferredTransform;
    return ((int)lround(atan2(m.b, m.a) * 180 / M_PI) + 360) % 360;
}

static int by_time(const void *a, const void *b) {
    return CMTimeCompare(*(const CMTime *)a, *(const CMTime *)b);
}

/// The time each frame of the first video track shows at, in order, edit list applied. The caller
/// frees `*out`.
size_t am_mac_video_times(const char *path, int64_t **out) {
    @autoreleasepool {
        AVAssetTrack *t = track(asset(path), AVMediaTypeVideo);
        AVSampleCursor *c = [t makeSampleCursorAtFirstSampleInDecodeOrder];
        if (!c) return 0;
        NSMutableData *all = [NSMutableData data];
        do {
            CMTime p = c.presentationTimeStamp;
            [all appendBytes:&p length:sizeof p];
        } while ([c stepInDecodeOrderByCount:1] == 1);
        CMTime *raw = all.mutableBytes;
        size_t n = all.length / sizeof *raw, count = 0;
        qsort(raw, n, sizeof *raw, by_time);
        NSMutableData *times = [NSMutableData data];
        for (AVAssetTrackSegment *s in t.segments) {
            if (s.empty) continue;
            CMTimeMapping m = s.timeMapping;
            CMTime end = CMTimeRangeGetEnd(m.source);
            for (size_t i = 0; i < n; i++) {
                BOOL before = CMTimeCompare(raw[i], m.source.start) < 0;
                // A frame that began before the cut still shows from it.
                BOOL covers = before && i + 1 < n && CMTimeCompare(raw[i + 1], m.source.start) > 0;
                if ((before && !covers) || CMTimeCompare(raw[i], end) >= 0) continue;
                int64_t at = us(covers ? m.target.start : CMTimeMapTimeFromRangeToRange(raw[i], m.source, m.target));
                [times appendBytes:&at length:sizeof at];
                count++;
            }
        }
        if (!count) return 0;
        *out = malloc(times.length);
        memcpy(*out, times.bytes, times.length);
        return count;
    }
}

/// The file's display size (0x0 for a sound) and length in ms; false when it cannot be played.
bool am_mac_probe(const char *path, int32_t *width, int32_t *height, int64_t *ms) {
    @autoreleasepool {
        AVURLAsset *a = asset(path);
        AVAssetTrack *v = track(a, AVMediaTypeVideo);
        if (!v && !track(a, AVMediaTypeAudio)) return false;
        CGSize s = v ? v.naturalSize : CGSizeMake(0, 0);
        bool turned = v && rotation(v) % 180 == 90;
        *width = (int32_t)lround(turned ? s.height : s.width);
        *height = (int32_t)lround(turned ? s.width : s.height);
        *ms = CMTIME_IS_NUMERIC(a.duration) ? (us(a.duration) + 500) / 1000 : -1;
        return true;
    }
}

@interface AmVideo : NSObject
@property AVAssetReader *reader;
@property AVAssetReaderTrackOutput *output;
@property int rotation;
@property bool bt709, fullRange;
/// The frame last handed out, locked.
@property CMSampleBufferRef held;
@end
@implementation AmVideo
- (void)releaseHeld {
    if (!self.held) return;
    CVPixelBufferUnlockBaseAddress(CMSampleBufferGetImageBuffer(self.held), kCVPixelBufferLock_ReadOnly);
    CFRelease(self.held);
    self.held = NULL;
}
- (void)dealloc {
    [self releaseHeld];
    [_reader cancelReading];
}
@end

/// Decodes the first video track in order from the frame shown at `from`.
void *am_mac_video_open(const char *path, int64_t from) {
    @autoreleasepool {
        AVURLAsset *a = asset(path);
        AVAssetTrack *t = track(a, AVMediaTypeVideo);
        AmVideo *v = [AmVideo new];
        v.reader = t ? [AVAssetReader assetReaderWithAsset:a error:nil] : nil;
        if (!v.reader) return NULL;
        v.rotation = rotation(t);
        CMFormatDescriptionRef f = (__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject;
        // shortcut: untagged video is taken as BT.601; Android may guess BT.709 for HD.
        id matrix = (__bridge id)CMFormatDescriptionGetExtension(f, kCMFormatDescriptionExtension_YCbCrMatrix);
        v.bt709 = [matrix isEqual:(__bridge id)kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2];
        id full = (__bridge id)CMFormatDescriptionGetExtension(f, kCMFormatDescriptionExtension_FullRangeVideo);
        v.fullRange = [full boolValue];
        // The file's own range, so nothing is converted.
        OSType format = v.fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        v.output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey : @(format)}];
        v.output.alwaysCopiesSampleData = NO;
        if (![v.reader canAddOutput:v.output]) return NULL;
        [v.reader addOutput:v.output];
        // Inside the frame: from just before it the reader would begin with the one before.
        v.reader.timeRange = CMTimeRangeMake(CMTimeMake(from + 100, 1000000), kCMTimePositiveInfinity);
        return [v.reader startReading] ? (void *)CFBridgingRetain(v) : NULL;
    }
}

typedef struct {
    const uint8_t *y, *uv;
    size_t width, height, y_stride, uv_stride;
    int32_t rotation;
    bool bt709, full_range;
} AmFrame;

/// Decodes on to the frame shown at `pts`. Its planes stay valid until the next call.
bool am_mac_video_until(void *video, int64_t pts, AmFrame *out) {
    @autoreleasepool {
        AmVideo *v = (__bridge AmVideo *)video;
        [v releaseHeld];
        CMSampleBufferRef b;
        while ((b = [v.output copyNextSampleBuffer])) {
            CVPixelBufferRef p = CMSampleBufferGetImageBuffer(b);
            if (!p || us(CMSampleBufferGetOutputPresentationTimeStamp(b)) + 100 < pts) {
                CFRelease(b);
                continue;
            }
            if (CVPixelBufferLockBaseAddress(p, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
                CFRelease(b);
                return false;
            }
            v.held = b;
            *out = (AmFrame){
                .y = CVPixelBufferGetBaseAddressOfPlane(p, 0),
                .uv = CVPixelBufferGetBaseAddressOfPlane(p, 1),
                .width = CVPixelBufferGetWidth(p),
                .height = CVPixelBufferGetHeight(p),
                .y_stride = CVPixelBufferGetBytesPerRowOfPlane(p, 0),
                .uv_stride = CVPixelBufferGetBytesPerRowOfPlane(p, 1),
                .rotation = v.rotation,
                .bt709 = v.bt709,
                .full_range = v.fullRange,
            };
            return true;
        }
        return false;
    }
}

void am_mac_close(void *object) {
    @autoreleasepool {
        CFBridgingRelease(object);
    }
}

/// The packets of an AAC track, for the converter to read.
typedef struct {
    const char *data;
    AudioStreamPacketDescription *packets;
    UInt32 channels;
    size_t at, count;
} AmPackets;

static OSStatus next_packets(__unused AudioConverterRef c, UInt32 *n, AudioBufferList *data, AudioStreamPacketDescription **described, void *user) {
    AmPackets *p = user;
    *n = (UInt32)MIN(*n, p->count - p->at);
    if (!*n) return noErr;
    AudioStreamPacketDescription *first = p->packets + p->at, *last = first + *n - 1;
    int64_t start = first->mStartOffset;
    data->mBuffers[0] = (AudioBuffer){p->channels, (UInt32)(last->mStartOffset + last->mDataByteSize - start), (void *)(p->data + start)};
    for (AudioStreamPacketDescription *d = first; d <= last; d++) d->mStartOffset -= start;
    if (described) *described = first;
    p->at += *n;
    return noErr;
}

/// Every sample of an AAC track, encoder delay and all, from its packets in the file. AVFoundation's
/// own reader also drops 44 to 118 ms from files that do not state their delay, which Android and
/// AM keep.
static NSMutableData *aac(const char *path, AVSampleCursor *s, CMAudioFormatDescriptionRef f, AudioStreamBasicDescription *pcm) {
    NSMutableData *data = [NSMutableData data], *packets = [NSMutableData data], *out = [NSMutableData data];
    FILE *file = fopen(path, "rb");
    if (!file) return nil;
    do {
        AVSampleCursorStorageRange r = s.currentSampleStorageRange;
        size_t start = data.length;
        // A file cut short still plays up to there.
        if (r.length <= 0 || r.length > 1 << 20 || fseeko(file, r.offset, SEEK_SET)) break;
        data.length += r.length;
        if (fread((char *)data.mutableBytes + start, r.length, 1, file) != 1) break;
        AudioStreamPacketDescription d = {start, 0, (UInt32)r.length};
        [packets appendBytes:&d length:sizeof d];
    } while ([s stepInDecodeOrderByCount:1] == 1);
    fclose(file);
    // The richest format: HE-AAC at its full rate and channels.
    const AudioFormatListItem *rich = CMAudioFormatDescriptionGetRichestDecodableFormat(f);
    const AudioStreamBasicDescription *in = rich ? &rich->mASBD : CMAudioFormatDescriptionGetStreamBasicDescription(f);
    UInt32 channels = in->mChannelsPerFrame;
    *pcm = (AudioStreamBasicDescription){in->mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, channels * 2, 1, channels * 2, channels, 16, 0};
    AudioConverterRef c;
    if (AudioConverterNew(in, pcm, &c) != noErr) return nil;
    size_t size = 0;
    const void *cookie = CMAudioFormatDescriptionGetMagicCookie(f, &size);
    if (cookie) AudioConverterSetProperty(c, kAudioConverterDecompressionMagicCookie, (UInt32)size, cookie);
    UInt32 none = kConverterPrimeMethod_None;
    AudioConverterSetProperty(c, kAudioConverterPrimeMethod, sizeof none, &none);
    AmPackets p = {data.bytes, packets.mutableBytes, channels, 0, packets.length / sizeof(AudioStreamPacketDescription)};
    NSMutableData *part = [NSMutableData dataWithLength:32768 * channels * 2];
    for (;;) {
        UInt32 frames = 32768;
        AudioBufferList list = {1, {{channels, (UInt32)part.length, part.mutableBytes}}};
        OSStatus status = AudioConverterFillComplexBuffer(c, next_packets, &p, &frames, &list, NULL);
        [out appendBytes:part.bytes length:frames * channels * 2];
        if (status != noErr || !frames) break;
    }
    AudioConverterDispose(c);
    return out;
}

/// The first audio track as interleaved 16-bit samples at its own rate and channel count. Returns
/// how many; the caller frees `*out`. `*whole` when they are all the track has, its edit list not
/// applied.
size_t am_mac_audio(const char *path, uint32_t *rate, uint32_t *channels, bool *whole, int16_t **out) {
    @autoreleasepool {
        AVURLAsset *a = asset(path);
        AVAssetTrack *t = track(a, AVMediaTypeAudio);
        CMAudioFormatDescriptionRef f = (__bridge CMAudioFormatDescriptionRef)t.formatDescriptions.firstObject;
        if (!f) return 0;
        FourCharCode codec = CMFormatDescriptionGetMediaSubType(f);
        bool is_aac = codec == kAudioFormatMPEG4AAC || codec == kAudioFormatMPEG4AAC_HE || codec == kAudioFormatMPEG4AAC_HE_V2;
        AVSampleCursor *cursor = is_aac ? [t makeSampleCursorAtFirstSampleInDecodeOrder] : nil;
        AudioStreamBasicDescription d = {0};
        NSMutableData *data = cursor ? aac(path, cursor, f, &d) : nil;
        *whole = data.length > 0;
        // Other codecs, and AAC whose packets the cursor cannot place (a bare .aac file).
        if (!*whole) {
            data = [NSMutableData data];
            AVAssetReader *r = [AVAssetReader assetReaderWithAsset:a error:nil];
            AVAssetReaderTrackOutput *o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t
                                                                                     outputSettings:@{
                                                                                         AVFormatIDKey : @(kAudioFormatLinearPCM),
                                                                                         AVLinearPCMBitDepthKey : @16,
                                                                                         AVLinearPCMIsFloatKey : @NO,
                                                                                         AVLinearPCMIsBigEndianKey : @NO,
                                                                                         AVLinearPCMIsNonInterleaved : @NO,
                                                                                     }];
            if (![r canAddOutput:o]) return 0;
            [r addOutput:o];
            if (![r startReading]) return 0;
            CMSampleBufferRef b;
            while ((b = [o copyNextSampleBuffer])) {
                CMBlockBufferRef block = CMSampleBufferGetDataBuffer(b);
                size_t len = block ? CMBlockBufferGetDataLength(block) : 0, start = data.length;
                if (len) {
                    d = *CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(b));
                    data.length += len;
                    CMBlockBufferCopyDataBytes(block, 0, len, (char *)data.mutableBytes + start);
                }
                CFRelease(b);
            }
        }
        if (!data.length) return 0;
        *rate = (uint32_t)d.mSampleRate;
        *channels = d.mChannelsPerFrame;
        *out = malloc(data.length);
        memcpy(*out, data.bytes, data.length);
        return data.length / 2;
    }
}

@interface AmExport : NSObject
@property AVAssetWriter *writer;
@property AVAssetWriterInput *video, *audio;
@property AVAssetWriterInputPixelBufferAdaptor *frames;
@property CMAudioFormatDescriptionRef pcm;
@property int32_t fphs;
@property int64_t videoFrames;
/// Sound the writer had no room for yet, and whether that is the last of it.
@property NSMutableArray *waiting;
@property bool soundGiven, soundDone;
@end
@implementation AmExport
- (void)dealloc {
    if (_writer.status == AVAssetWriterStatusWriting) [_writer cancelWriting];
    if (_pcm) CFRelease(_pcm);
}
@end

static bool fail(NSString *why, NSError *error, char *message, size_t size) {
    strlcpy(message, [NSString stringWithFormat:@"%@: %@", why, error.localizedDescription ?: @"no reason given"].UTF8String, size);
    return false;
}

/// The bitrate nearest `wanted` that the system's AAC encoder takes for `pcm`.
static NSNumber *aac_bitrate(int32_t wanted, AVAudioFormat *pcm) {
    AVAudioFormat *aac = [[AVAudioFormat alloc] initWithSettings:@{
        AVFormatIDKey : @(kAudioFormatMPEG4AAC),
        AVSampleRateKey : @(pcm.sampleRate),
        AVNumberOfChannelsKey : @(pcm.channelCount),
    }];
    NSNumber *best = nil;
    for (NSNumber *n in [[AVAudioConverter alloc] initFromFormat:pcm toFormat:aac].applicableEncodeBitRates) {
        if (!best || abs(n.intValue - wanted) < abs(best.intValue - wanted)) best = n;
    }
    return best ?: @(wanted);
}

/// An MP4 at `path`: H.264 or H.265 at `fphs` frames per 100 s, a key frame every 2 s, BT.709
/// limited range, and `rate` Hz stereo AAC.
void *am_mac_export_open(const char *path, int32_t width, int32_t height, int32_t fphs, int32_t video_bitrate, int32_t audio_bitrate, bool hevc, int32_t rate, char *message, size_t size) {
    @autoreleasepool {
        AmExport *e = [AmExport new];
        e.fphs = fphs;
        e.waiting = [NSMutableArray array];
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        // The writer refuses a file that exists.
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        NSError *error = nil;
        e.writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeMPEG4 error:&error];
        if (!e.writer) {
            fail(@"could not write the video", error, message, size);
            return NULL;
        }
        e.writer.shouldOptimizeForNetworkUse = YES;
        NSMutableDictionary *codec = [@{
            AVVideoAverageBitRateKey : @(video_bitrate),
            AVVideoMaxKeyFrameIntervalKey : @(MAX(fphs / 50, 1)),
            AVVideoExpectedSourceFrameRateKey : @(MAX(fphs / 100, 1)),
            AVVideoAllowFrameReorderingKey : @NO,
        } mutableCopy];
        if (!hevc) codec[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel;
        AVAudioFormat *pcm = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16 sampleRate:rate channels:2 interleaved:YES];
        e.pcm = (CMAudioFormatDescriptionRef)CFRetain(pcm.formatDescription);
        // AVFoundation raises an exception for settings the encoder refuses.
        @try {
            e.video = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                                         outputSettings:@{
                                                             AVVideoCodecKey : hevc ? AVVideoCodecTypeHEVC : AVVideoCodecTypeH264,
                                                             AVVideoWidthKey : @(width),
                                                             AVVideoHeightKey : @(height),
                                                             AVVideoCompressionPropertiesKey : codec,
                                                             AVVideoColorPropertiesKey : @{
                                                                 AVVideoColorPrimariesKey : AVVideoColorPrimaries_ITU_R_709_2,
                                                                 AVVideoTransferFunctionKey : AVVideoTransferFunction_ITU_R_709_2,
                                                                 AVVideoYCbCrMatrixKey : AVVideoYCbCrMatrix_ITU_R_709_2,
                                                             },
                                                         }];
            e.audio = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio
                                                         outputSettings:@{
                                                             AVFormatIDKey : @(kAudioFormatMPEG4AAC),
                                                             AVSampleRateKey : @(rate),
                                                             AVNumberOfChannelsKey : @2,
                                                             AVEncoderBitRateKey : aac_bitrate(audio_bitrate, pcm),
                                                         }];
            // Whole frames at the export rate, 100 / fphs s each.
            e.video.mediaTimeScale = fphs;
            e.frames = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:e.video
                                                                                       sourcePixelBufferAttributes:@{
                                                                                           (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                                                                                           (id)kCVPixelBufferWidthKey : @(width),
                                                                                           (id)kCVPixelBufferHeightKey : @(height),
                                                                                       }];
            [e.writer addInput:e.video];
            [e.writer addInput:e.audio];
        } @catch (NSException *x) {
            strlcpy(message, x.reason.UTF8String ?: "the encoder refused the settings", size);
            return NULL;
        }
        if (![e.writer startWriting]) {
            fail(@"could not start the encoder", e.writer.error, message, size);
            return NULL;
        }
        [e.writer startSessionAtSourceTime:kCMTimeZero];
        return (void *)CFBridgingRetain(e);
    }
}

/// Gives the writer the waiting sound it has room for, and tells it when that was all: it may hold
/// frames back until it has sound from after them or knows there is none.
static void pump(AmExport *e) {
    while (e.waiting.count && e.audio.readyForMoreMediaData) {
        // A refused buffer fails the writer, which the next call reports.
        [e.audio appendSampleBuffer:(__bridge CMSampleBufferRef)e.waiting.firstObject];
        [e.waiting removeObjectAtIndex:0];
    }
    if (e.soundGiven && !e.soundDone && !e.waiting.count) {
        [e.audio markAsFinished];
        e.soundDone = true;
    }
}

/// Waits until `done`, the sound going on meanwhile; false when the writer failed or 30 s passed.
static bool wait_until(AmExport *e, BOOL (^done)(void)) {
    for (int i = 0; i < 30000 && e.writer.status == AVAssetWriterStatusWriting; i++) {
        pump(e);
        if (done()) return true;
        usleep(1000);
    }
    return false;
}

/// The next frame, as packed NV12.
bool am_mac_export_video(void *export, const uint8_t *nv12, char *message, size_t size) {
    @autoreleasepool {
        AmExport *e = (__bridge AmExport *)export;
        CVPixelBufferRef p = NULL;
        bool room = wait_until(e, ^{
            return e.video.readyForMoreMediaData;
        });
        if (!room || CVPixelBufferPoolCreatePixelBuffer(NULL, e.frames.pixelBufferPool, &p) != kCVReturnSuccess) {
            return fail(@"the encoder stopped", e.writer.error, message, size);
        }
        CVPixelBufferLockBaseAddress(p, 0);
        size_t width = CVPixelBufferGetWidth(p);
        for (int plane = 0; plane < 2; plane++) {
            uint8_t *to = CVPixelBufferGetBaseAddressOfPlane(p, plane);
            size_t stride = CVPixelBufferGetBytesPerRowOfPlane(p, plane), rows = CVPixelBufferGetHeightOfPlane(p, plane);
            for (size_t r = 0; r < rows; r++, nv12 += width) memcpy(to + r * stride, nv12, width);
        }
        CVPixelBufferUnlockBaseAddress(p, 0);
        CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(p, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(p, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        bool ok = [e.frames appendPixelBuffer:p withPresentationTime:CMTimeMake(e.videoFrames++ * 100, e.fphs)];
        CVPixelBufferRelease(p);
        return ok || fail(@"could not encode a frame", e.writer.error, message, size);
    }
}

/// All the sound, `count` stereo frames, in one call. It waits here until the writer takes it.
bool am_mac_export_audio(void *export, const int16_t *samples, size_t count, char *message, size_t size) {
    @autoreleasepool {
        AmExport *e = (__bridge AmExport *)export;
        int32_t rate = (int32_t)CMAudioFormatDescriptionGetStreamBasicDescription(e.pcm)->mSampleRate;
        // In buffers of a second.
        for (size_t at = 0; at < count; at += rate) {
            size_t n = MIN(count - at, (size_t)rate);
            CMBlockBufferRef block = NULL;
            CMSampleBufferRef b = NULL;
            bool ok = CMBlockBufferCreateWithMemoryBlock(NULL, NULL, n * 4, NULL, NULL, 0, n * 4, kCMBlockBufferAssureMemoryNowFlag, &block) == noErr
                && CMBlockBufferReplaceDataBytes(samples + at * 2, block, 0, n * 4) == noErr
                && CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, e.pcm, n, CMTimeMake(at, rate), NULL, &b) == noErr;
            if (block) CFRelease(block);
            if (!ok) return fail(@"could not encode the sound", nil, message, size);
            [e.waiting addObject:CFBridgingRelease(b)];
        }
        e.soundGiven = true;
        pump(e);
        return true;
    }
}

/// Completes the file. The export is still to be closed.
bool am_mac_export_finish(void *export, char *message, size_t size) {
    @autoreleasepool {
        AmExport *e = (__bridge AmExport *)export;
        if (e.writer.status != AVAssetWriterStatusWriting) return fail(@"the encoder stopped", e.writer.error, message, size);
        [e.video markAsFinished];
        e.soundGiven = true;
        bool sent = wait_until(e, ^{
            return (BOOL)e.soundDone;
        });
        if (!sent) return fail(@"the encoder stopped", e.writer.error, message, size);
        [e.writer endSessionAtSourceTime:CMTimeMake(e.videoFrames * 100, e.fphs)];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [e.writer finishWritingWithCompletionHandler:^{
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        return e.writer.status == AVAssetWriterStatusCompleted || fail(@"could not finish the video", e.writer.error, message, size);
    }
}
