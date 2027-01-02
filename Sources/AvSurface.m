#import "AvSurface.h"
@implementation AvSurface
- (id<VLCPictureInPictureMediaControlling>)mediaController { return self; }
- (void (^)(id<VLCPictureInPictureWindowControlling>))pictureInPictureReady {
    __weak AvSurface *surface = self;
    return ^(id<VLCPictureInPictureWindowControlling> window) {
        window.stateChangeEventHandler = ^(BOOL active) {
            dispatch_async(dispatch_get_main_queue(), ^{
                AvSurface *view = surface;
                if (view.changed) view.changed(active);
            });
        };
        dispatch_async(dispatch_get_main_queue(), ^{ surface.windowController = window; });
    };
}
- (void)play { [self.engine play]; }
- (void)pause { [self.engine pause]; }
- (void)seekBy:(int64_t)offset completion:(dispatch_block_t)completion {
    if (![self.engine jumpWithOffset:(int)MAX(INT_MIN, MIN(INT_MAX,offset)) completion:completion]) completion();
}
- (int64_t)mediaLength { return self.engine.media.length.intValue; }
- (int64_t)mediaTime { return self.engine.time.intValue; }
- (BOOL)isMediaSeekable { return self.engine.isSeekable; }
- (BOOL)isMediaPlaying { return self.engine.isPlaying; }
@end
