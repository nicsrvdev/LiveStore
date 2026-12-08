// UIView+ViewDelegate.h — LiveStore Phase 3 Wave L (L3 block (c))
//
// Declares the private UIKit `-_viewDelegate` used by the vendored dock
// (`MultitaskDockView.swift`) to find a view's owning view controller.
// Base declares it in the private-header dump `UIKitPrivate.h`
// (`@interface UIView(private)`); only this one method is needed, so
// it gets its own small header instead of importing the whole dump
// into the bridging header.

#import <UIKit/UIKit.h>

@interface UIView (LiveStoreViewDelegate)
- (UIViewController *)_viewDelegate;
@end
