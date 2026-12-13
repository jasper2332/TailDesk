#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <dispatch/dispatch.h>

API_AVAILABLE(macos(12.3))
@interface TDFrameSink : NSObject <SCStreamOutput, SCStreamDelegate>
@property(nonatomic, strong) id latest;
@property(nonatomic, strong) dispatch_semaphore_t ready;
@property(nonatomic) BOOL stopped;
- (void)markStopped;
@end

@implementation TDFrameSink
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    [self markStopped];
}

- (void)markStopped {
    @synchronized (self) {
        self.stopped = YES;
        self.latest = nil;
        if (self.ready) dispatch_semaphore_signal(self.ready);
    }
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample
        ofType:(SCStreamOutputType)type {
    if (type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sample)) return;
    NSArray *attachments = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    NSDictionary *info = attachments.firstObject;
    NSNumber *status = info[SCStreamFrameInfoStatus];
    if (!status || status.integerValue != SCFrameStatusComplete) return;
    CVPixelBufferRef pixels = CMSampleBufferGetImageBuffer(sample);
    if (!pixels) return;
    @synchronized (self) {
        if (self.stopped) return;
        // Keep only the latest complete frame. Lock its pixels on the consumer
        // thread, so slow encodes never queue old IOSurfaces on the callback.
        self.latest = (__bridge id)pixels;
        if (self.ready) dispatch_semaphore_signal(self.ready);
    }
}
@end

API_AVAILABLE(macos(12.3))
@interface TDCapture : NSObject
@property(nonatomic, strong) SCStream *stream;
@property(nonatomic, strong) TDFrameSink *sink;
@property(nonatomic) size_t width;
@property(nonatomic) size_t height;
@end

@implementation TDCapture
- (void)dealloc {
    [_stream stopCaptureWithCompletionHandler:nil];
}
@end

static BOOL TDMatchesImage(CVPixelBufferRef buffer, size_t width, size_t height) {
    return buffer && CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA &&
        CVPixelBufferGetWidth(buffer) == width && CVPixelBufferGetHeight(buffer) == height;
}

static BOOL TDWait(dispatch_semaphore_t semaphore) {
    return dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0;
}

void *td_sck_open(uint32_t displayID, size_t width, size_t height) {
    @autoreleasepool {
        if (@available(macOS 12.3, *)) {
            if ([NSThread isMainThread]) return NULL;
            dispatch_semaphore_t found = dispatch_semaphore_create(0);
            __block SCDisplay *display = nil;
            [SCShareableContent
                getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES
                completionHandler:^(SCShareableContent *content, NSError *error) {
                    for (SCDisplay *candidate in content.displays) {
                        if (candidate.displayID == displayID) {
                            display = candidate;
                            break;
                        }
                    }
                    dispatch_semaphore_signal(found);
                }];
            if (!TDWait(found) || !display) return NULL;
            SCContentFilter *filter = [[SCContentFilter alloc]
                initWithDisplay:display excludingWindows:@[]];
            SCStreamConfiguration *config = [SCStreamConfiguration new];
            config.width = width;
            config.height = height;
            config.pixelFormat = kCVPixelFormatType_32BGRA;
            config.minimumFrameInterval = CMTimeMake(1, 60);
            config.queueDepth = 3;
            config.showsCursor = NO;

            TDCapture *capture = [TDCapture new];
            capture.width = width;
            capture.height = height;
            capture.sink = [TDFrameSink new];
            capture.sink.ready = dispatch_semaphore_create(0);
            capture.stream = [[SCStream alloc]
                initWithFilter:filter configuration:config delegate:capture.sink];
            dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_autorelease_frequency(
                DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
            dispatch_queue_t queue = dispatch_queue_create("io.taildesk.screen", attr);
            if (![capture.stream addStreamOutput:capture.sink type:SCStreamOutputTypeScreen
                              sampleHandlerQueue:queue error:NULL]) return NULL;
            TDFrameSink *sink = capture.sink;
            [capture.stream startCaptureWithCompletionHandler:^(NSError *error) {
                if (error) [sink markStopped];
            }];
            // Fall back to Quartz for a missing display,
            // a rejected configuration or a startup timeout.
            if (!TDWait(sink.ready)) return NULL;
            @synchronized (sink) {
                sink.ready = nil;
                if (sink.stopped ||
                    !TDMatchesImage((__bridge CVPixelBufferRef)sink.latest, width, height)) {
                    return NULL;
                }
            }
            return (__bridge_retained void *)capture;
        }
        return NULL;
    }
}

typedef struct {
    CVPixelBufferRef buffer;
    const uint8_t *pixels;
    size_t stride;
    size_t length;
} TDFrame;

int32_t td_sck_next(void *handle, TDFrame *out) {
    @autoreleasepool {
        if (@available(macOS 12.3, *)) {
            TDCapture *capture = (__bridge TDCapture *)handle;
            TDFrameSink *sink = capture.sink;
            // ARC must keep the buffer alive through the CoreVideo calls below.
            __attribute__((objc_precise_lifetime)) id latest;
            @synchronized (sink) {
                if (sink.stopped) return -1;
                latest = sink.latest;
                sink.latest = nil;
            }
            if (!latest) return 0;
            CVPixelBufferRef buffer = (__bridge CVPixelBufferRef)latest;
            if (!TDMatchesImage(buffer, capture.width, capture.height) ||
                CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
                return -1;
            }
            size_t stride = CVPixelBufferGetBytesPerRow(buffer);
            size_t length = stride * capture.height;
            const uint8_t *pixels = CVPixelBufferGetBaseAddress(buffer);
            if (!pixels || stride < capture.width * 4 || length > CVPixelBufferGetDataSize(buffer)) {
                CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
                return -1;
            }
            CFRetain(buffer);
            *out = (TDFrame){buffer, pixels, stride, length};
            return 1;
        }
        return -1;
    }
}

void td_sck_release(CVPixelBufferRef buffer) {
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    CFRelease(buffer);
}

void td_sck_close(void *handle) {
    @autoreleasepool {
        (void)CFBridgingRelease(handle);
    }
}
