#import <UIKit/UIKit.h>
#import <VLCKit/VLCKit.h>
#import <VLCKit/VLCDrawable.h>
NS_ASSUME_NONNULL_BEGIN
@interface AvSurface : UIView <VLCDrawable, VLCPictureInPictureDrawable, VLCPictureInPictureMediaControlling>
@property(nonatomic,weak) VLCMediaPlayer *engine;
@property(nonatomic,weak,nullable) id<VLCPictureInPictureWindowControlling> windowController;
@property(nonatomic,copy,nullable) void (^changed)(BOOL);
@end
NS_ASSUME_NONNULL_END
