//
//  LCStatusBarManager.m
//  LiveContainer
//
//  Created by Duy Tran on 20/2/26.
//
//  LiveStore Phase 3 Wave L (L3 block (c)): vendored from base
//  `LiveContainerSwiftUI/MultitaskSupport/LCStatusBarManager.m`
//  (57 lines) — the dock calls `lc_setOverridingStatusBarHidden`.
//  Only change: the generated Swift header import is
//  `LiveStore-Swift.h` (was `LiveContainerSwiftUI-Swift.h`);
//  `handleTapAction` reaches the dock through
//  `MultitaskDockManager.shared.windowHostingView`.
//
#import "LCStatusBarManager.h"
#import "LiveStore-Swift.h"
#import "VirtualWindowsHostView.h"
#import <objc/message.h>

@implementation LCStatusBarManager
+ (BOOL)lc_setOverridingStatusBarHidden:(BOOL)hidden {
    BOOL applied = NO;
    SEL plain = NSSelectorFromString(@"_setOverridingStatusBarHidden:");
    SEL animated = NSSelectorFromString(@"_setOverridingStatusBarHidden:animationParameters:");
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIStatusBarManager *manager = ((UIWindowScene *)scene).statusBarManager;
        if (!manager) continue;
        @try {
            // Prefer the unanimated variant: bringing an app to front
            // should not run an extra status bar transition.
            if ([manager respondsToSelector:plain]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(manager, plain, hidden);
                applied = YES;
            } else if ([manager respondsToSelector:animated]) {
                ((void (*)(id, SEL, BOOL, id))objc_msgSend)(manager, animated, hidden, nil);
                applied = YES;
            }
        } @catch (NSException *exception) {
        }
    }
    return applied;
}

- (void)handleTapAction:(UIAction *)action {
    if(self.nativeWindowViewController) {
        [self.nativeWindowViewController handleStatusBarTapAction:action];
        return;
    }
    BOOL handledByVirtualWindow = [MultitaskDockManager.shared.windowHostingView handleStatusBarTapAction:action];
    if(!handledByVirtualWindow) {
        [super handleTapAction:action];
    }
}
@end

@implementation UIApplication(LiveContainer)
+ (Class)_statusBarManagerClass {
    if (@available(iOS 16.0, *)) {
        return LCStatusBarManager.class;
    } else {
        return UIStatusBarManager.class;
    }
}
@end
