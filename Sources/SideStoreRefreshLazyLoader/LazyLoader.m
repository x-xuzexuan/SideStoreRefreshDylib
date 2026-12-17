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

static void ssr_open_panel(void) {
    if (!gDylibHandle) {
        gDylibHandle = dlopen("@executable_path/Frameworks/SideStoreRefreshDylib.dylib", RTLD_NOW);
    }
    if (!gDylibHandle) {
        const char *err = dlerror();
        NSLog(@"[SideStoreRefresh] dlopen failed: %s", err ? err : "unknown");
        return;
    }
    void (*presentFn)(void) = (void (*)(void))dlsym(gDylibHandle, "sidestore_refresh_present_panel");
    if (presentFn) {
        presentFn();
    }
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
