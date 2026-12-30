// A touch surface that behaves like a laptop trackpad.
#import <UIKit/UIKit.h>

@interface TrackpadView : UIView
@property(nonatomic, copy) void (^send)(NSDictionary *message);
// If set, resting a finger calls this (YES, then NO on lifting) instead of dragging.
@property(nonatomic, copy) void (^holdAction)(BOOL held);
@end
