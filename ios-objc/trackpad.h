// A touch surface that behaves like a laptop trackpad.
#import <UIKit/UIKit.h>

@interface TrackpadView : UIView
@property(nonatomic, copy) void (^send)(NSDictionary *message);
@end
