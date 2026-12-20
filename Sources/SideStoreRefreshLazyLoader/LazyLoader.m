#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const kSSREnabledKey = @"sidestore.refresh.enabled";
static NSString *const kSSRAppleIDKey = @"sidestore.refresh.ui.apple_id";
static NSString *const kSSRItemIdentifier = @"sidestore.refresh.entry";

static IMP gOrigSectionDataArrayIMP = NULL;
static void *gDylibHandle = NULL;
static BOOL gHookInstalled = NO;
static NSTimeInterval gLastShakeTime = 0;

static UIWindow *ssr_active_key_window(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow) return w;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (!w.isHidden && w.rootViewController) return w;
        }
    }
    return nil;
}

static UIViewController *ssr_top_view_controller(UIViewController *base) {
    UIViewController *root = base ?: ssr_active_key_window().rootViewController;
    if ([root isKindOfClass:[UINavigationController class]]) {
        return ssr_top_view_controller(((UINavigationController *)root).visibleViewController);
    }
    if ([root isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)root).selectedViewController;
        if (selected) return ssr_top_view_controller(selected);
    }
    if (root.presentedViewController) {
        return ssr_top_view_controller(root.presentedViewController);
    }
    return root;
}

static void *ssr_load_core_dylib(NSString **outError) {
    if (gDylibHandle) return gDylibHandle;

    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    [candidates addObject:@"@rpath/SideStoreRefreshDylib.dylib"];
    [candidates addObject:@"@executable_path/Frameworks/SideStoreRefreshDylib.dylib"];
    NSString *fwDir = [NSBundle mainBundle].privateFrameworksPath;
    if (fwDir.length > 0) {
        [candidates addObject:[fwDir stringByAppendingPathComponent:@"SideStoreRefreshDylib.dylib"]];
    }
    NSString *bundleDir = [NSBundle mainBundle].bundlePath;
    if (bundleDir.length > 0) {
        [candidates addObject:[bundleDir stringByAppendingPathComponent:@"SideStoreRefreshDylib.dylib"]];
    }

    NSString *lastErr = nil;
    for (NSString *path in candidates) {
        void *h = dlopen(path.UTF8String, RTLD_NOW);
        if (h) {
            gDylibHandle = h;
            return h;
        }
        const char *err = dlerror();
        if (err) {
            lastErr = [NSString stringWithUTF8String:err];
        }
    }
    if (outError) {
        *outError = lastErr ?: @"unknown dlopen error";
    }
    return NULL;
}

static void ssr_open_panel(void) {
    NSString *errMsg = nil;
    void *handle = ssr_load_core_dylib(&errMsg);
    if (!handle) {
        NSLog(@"[SideStoreRefresh] dlopen failed: %@", errMsg);
        UIViewController *topVC = ssr_top_view_controller(nil);
        if (topVC) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:@"SideStore 续签加载失败"
                                 message:[NSString stringWithFormat:@"未能加载 SideStoreRefreshDylib.dylib，请确认它与 OpenSSL.framework 已放入 Frameworks/。\n\n%@", errMsg ?: @""]
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [topVC presentViewController:alert animated:YES completion:nil];
        }
        return;
    }
    void (*presentFn)(void) = (void (*)(void))dlsym(handle, "sidestore_refresh_present_panel");
    if (presentFn) {
        presentFn();
    }
}

@interface UIWindow (SSRShakeTrigger)
- (void)ssr_motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event;
@end

@implementation UIWindow (SSRShakeTrigger)

- (void)ssr_motionEnded:(UIEventSubtype)motion withEvent:(UIEvent *)event {
    [self ssr_motionEnded:motion withEvent:event];
    if (motion != UIEventSubtypeMotionShake) return;
    // Keep Douyin's own shake features untouched when its native Settings entry is installed.
    if (gHookInstalled) return;

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now - gLastShakeTime < 1.2) return;
    gLastShakeTime = now;

    dispatch_async(dispatch_get_main_queue(), ^{
        ssr_open_panel();
    });
}

@end

static void ssr_install_shake_hook_if_needed(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class cls = [UIWindow class];
        SEL origSel = @selector(motionEnded:withEvent:);
        SEL swizzledSel = @selector(ssr_motionEnded:withEvent:);
        Method origMethod = class_getInstanceMethod(cls, origSel);
        Method swizzledMethod = class_getInstanceMethod(cls, swizzledSel);
        if (!origMethod || !swizzledMethod) return;

        BOOL didAdd = class_addMethod(
            cls,
            origSel,
            method_getImplementation(swizzledMethod),
            method_getTypeEncoding(swizzledMethod)
        );
        if (didAdd) {
            class_replaceMethod(
                cls,
                swizzledSel,
                method_getImplementation(origMethod),
                method_getTypeEncoding(origMethod)
            );
        } else {
            method_exchangeImplementations(origMethod, swizzledMethod);
        }
    });
}

static NSString *ssr_status_detail(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL enabled = [defaults boolForKey:kSSREnabledKey];
    if (!enabled) {
        return @"未开启";
    }
    NSString *appleID = [defaults stringForKey:kSSRAppleIDKey];
    return (appleID.length > 0) ? @"已开启" : @"未登录";
}

static UIImage *ssr_row_icon(void) {
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightRegular];
    UIImage *img = [UIImage systemImageNamed:@"arrow.triangle.2.circlepath.circle" withConfiguration:cfg];
    if (@available(iOS 13.0, *)) {
        return [img imageWithTintColor:[UIColor labelColor] renderingMode:UIImageRenderingModeAlwaysOriginal];
    }
    return img;
}

static BOOL ssr_array_has_entry(NSArray *sections) {
    for (id sec in sections) {
        if (![sec respondsToSelector:@selector(itemArray)]) continue;
        NSArray *items = ((NSArray *(*)(id, SEL))objc_msgSend)(sec, @selector(itemArray));
        for (id item in items) {
            if (![item respondsToSelector:@selector(identifier)]) continue;
            NSString *ident = ((NSString *(*)(id, SEL))objc_msgSend)(item, @selector(identifier));
            if ([ident isEqualToString:kSSRItemIdentifier]) {
                return YES;
            }
        }
    }
    return NO;
}

static NSArray *ssr_sectionDataArray(id self, SEL _cmd) {
    NSArray *orig = nil;
    if (gOrigSectionDataArrayIMP) {
        orig = ((NSArray *(*)(id, SEL))gOrigSectionDataArrayIMP)(self, _cmd);
    }
    if (!orig) {
        orig = @[];
    }
    if (ssr_array_has_entry(orig)) {
        return orig;
    }

    Class sectionCls = NSClassFromString(@"AWESettingSectionModel");
    Class itemCls = NSClassFromString(@"AWESettingItemModel");
    if (!sectionCls || !itemCls) {
        return orig;
    }

    id item = [[itemCls alloc] init];
    if ([item respondsToSelector:@selector(setIdentifier:)]) {
        ((void (*)(id, SEL, NSString *))objc_msgSend)(item, @selector(setIdentifier:), kSSRItemIdentifier);
    }
    if ([item respondsToSelector:@selector(setTitle:)]) {
        ((void (*)(id, SEL, NSString *))objc_msgSend)(item, @selector(setTitle:), @"SideStore 续签");
    }
    if ([item respondsToSelector:@selector(setDetail:)]) {
        ((void (*)(id, SEL, NSString *))objc_msgSend)(item, @selector(setDetail:), ssr_status_detail());
    }
    if ([item respondsToSelector:@selector(setIconImage:)]) {
        ((void (*)(id, SEL, UIImage *))objc_msgSend)(item, @selector(setIconImage:), ssr_row_icon());
    }
    if ([item respondsToSelector:@selector(setCellType:)]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(item, @selector(setCellType:), 0);
    }
    if ([item respondsToSelector:@selector(setCellTappedBlock:)]) {
        void (^tapBlock)(void) = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                ssr_open_panel();
            });
        };
        ((void (*)(id, SEL, id))objc_msgSend)(item, @selector(setCellTappedBlock:), tapBlock);
    }

    id section = [[sectionCls alloc] init];
    if ([section respondsToSelector:@selector(setSectionHeaderTitle:)]) {
        ((void (*)(id, SEL, NSString *))objc_msgSend)(section, @selector(setSectionHeaderTitle:), @"SideStore");
    }
    if ([section respondsToSelector:@selector(setItemArray:)]) {
        ((void (*)(id, SEL, NSArray *))objc_msgSend)(section, @selector(setItemArray:), @[item]);
    }

    NSMutableArray *updated = [orig mutableCopy];
    // Place right below DYins section if present at top, otherwise at index 0.
    NSUInteger insertIdx = 0;
    if (updated.count > 0) {
        id firstSec = updated[0];
        if ([firstSec respondsToSelector:@selector(sectionHeaderTitle)]) {
            NSString *header = ((NSString *(*)(id, SEL))objc_msgSend)(firstSec, @selector(sectionHeaderTitle));
            if ([header isEqualToString:@"DYins"]) {
                insertIdx = 1;
            }
        }
    }
    [updated insertObject:section atIndex:insertIdx];
    return [updated copy];
}

static void ssr_install_settings_hook_if_needed(void) {
    if (gHookInstalled) return;
    Class vmCls = NSClassFromString(@"AWESettingsViewModel");
    if (!vmCls) return;

    Method m = class_getInstanceMethod(vmCls, @selector(sectionDataArray));
    if (!m) return;

    gOrigSectionDataArrayIMP = method_getImplementation(m);
    method_setImplementation(m, (IMP)ssr_sectionDataArray);
    gHookInstalled = YES;
}

__attribute__((constructor))
static void ssr_lazy_loader_init(void) {
    ssr_install_settings_hook_if_needed();
    ssr_install_shake_hook_if_needed();
    if (!gHookInstalled) {
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        ssr_install_settings_hook_if_needed();
                    }];
    }
}
