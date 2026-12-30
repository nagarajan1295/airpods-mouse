// The Trackpad, Pointer, Present and Keys tabs.
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, Tab) { TabHome, TabTrackpad, TabPointer, TabPresent, TabKeys };

@interface RemoteView : UIView
@property(nonatomic, copy) void (^send)(NSDictionary *message);
@property(nonatomic, copy) void (^pointing)(BOOL held);  // Present tab's "hold to point"
- (void)showTab:(Tab)tab;
- (void)showNote:(NSString *)note;  // what a volume button just did
@end
