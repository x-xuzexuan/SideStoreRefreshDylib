#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface SSRGestureBridge : NSObject
+ (instancetype)shared;
- (void)attachIfNeeded;
- (void)handleTripleFingerDoubleTap:(UITapGestureRecognizer *)gesture;
@end

@implementation SSRGestureBridge {
    __weak UIWindow *_attachedWindow;
    void *_dylibHandle;
}

+ (instancetype)shared {
    static SSRGestureBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[SSRGestureBridge alloc] init];
    });
    return instance;
}

- (UIWindow *)activeKeyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow) return w;
        }
    }
    return nil;
}

- (void)attachIfNeeded {
    UIWindow *window = [self activeKeyWindow];
    if (!window || _attachedWindow == window) return;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(handleTripleFingerDoubleTap:)];
    tap.numberOfTouchesRequired = 3;
    tap.numberOfTapsRequired = 2;
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesBegan = NO;
    tap.delaysTouchesEnded = NO;
    [window addGestureRecognizer:tap];
    _attachedWindow = window;
}

- (void)handleTripleFingerDoubleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    if (!_dylibHandle) {
        _dylibHandle = dlopen("@executable_path/Frameworks/SideStoreRefreshDylib.dylib", RTLD_NOW);
    }
    if (!_dylibHandle) return;

    void (*presentFn)(void) = (void (*)(void))dlsym(_dylibHandle, "sidestore_refresh_present_panel");
    if (presentFn) {
        presentFn();
    }
}

@end

__attribute__((constructor))
static void ssr_lazy_loader_init(void) {
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
                    [[SSRGestureBridge shared] attachIfNeeded];
                }];
}
