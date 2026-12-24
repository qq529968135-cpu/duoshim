// DuoShim (locked-landscape build)
// ---------------------------------------------------------------------------
// Based on the upstream DuoShim.m from thearchitected/heroes3-duo-patch, with
// two targeted changes for Heroes III HD on iPhone Duo:
//
//   1. LOCK LANDSCAPE ORIENTATION at the system (UIWindowScene) level.
//      The upstream shim lets the scene follow the device's physical
//      orientation, so opening the game while held portrait makes SDL lay out
//      the game in portrait, and rotating only aspect-fits the pinned design
//      size without changing its orientation.
//
//      Here we ask iOS 16+ to lock the window scene's geometry to landscape
//      (requestGeometryUpdateWithPreferences + supportedInterfaceOrientations
//      ForWindowScene). Once the scene's coordinateSpace is always landscape,
//      every layer agrees:
//        - coordinateSpace.bounds   -> landscape (e.g. 951 x 669)
//        - statusBarOrientation     -> landscape (forced to 3 = LandscapeRight)
//        - UIScreen.bounds (always portrait) + landscape orientation -> SDL
//          swaps W/H and creates a landscape canvas that matches the scene
//        - window.frame             -> landscape
//        - pinned design size       -> landscape
//      Rotating the device no longer changes any of these, so the picture stays
//      landscape and does not jump or get cropped (unlike forcing only
//      statusBarOrientation, which desyncs SDL from the window and half-crops).
//
//   2. FILL THE VIEWPORT (remove the thin black bars).
//      Upstream uses aspect-fit: k = MIN(room.w/design.w, room.h/design.h).
//      When the design (landscape) and the display viewport differ slightly in
//      aspect ratio (e.g. the Duo outer screen), a ~2mm bar remains on two
//      edges. We scale X and Y independently (kx, ky), i.e. a <=2% stretch that
//      is imperceptible, so the picture fills the screen edge to edge.
//
// Build (Mac + Xcode, iOS SDK 16.0+):
//   SDK=$(xcrun -sdk iphoneos --show-sdk-path)
//   xcrun -sdk iphoneos clang -arch arm64 -dynamiclib -fobjc-arc \
//       -isysroot "$SDK" -miphoneos-version-min=15.0 \
//       -o DuoShim.dylib DuoShim_locked.m \
//       -framework UIKit -framework Foundation
//   codesign -f -s "Apple Development: <your name>" DuoShim.dylib
// (Then replace Payload/Heroes III HD.app/DuoShim.dylib in the 30fps IPA and
//  re-sign the whole app with 全能签 / Xcode.)
//
// IMPORTANT: The orientation lock and the forced landscape statusBarOrientation
// MUST be used together. Forcing statusBarOrientation alone (without locking the
// scene geometry) desyncs SDL from UIKit and produces a half-cropped/garbled
// picture. Do not apply that half-measure.
// ---------------------------------------------------------------------------
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSHashTable<UIWindow *> *gPendingWindows;
static UIWindowScene *gScene;
static BOOL gGeometryRequested;   // avoid spamming requestGeometryUpdate

static UIWindowScene *DuoCurrentScene(void) {
    if (gScene) return gScene;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) { gScene = (UIWindowScene *)s; break; }
    }
    return gScene;
}

// Ask iOS to lock the scene's geometry to landscape (iOS 16+).
static void DuoLockLandscape(UIWindowScene *ws) {
    if (!ws) return;
    if (@available(iOS 16.0, *)) {
        UIWindowSceneGeometryPreferencesIOS *prefs =
            [[UIWindowSceneGeometryPreferencesIOS alloc]
                initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
        [ws requestGeometryUpdateWithPreferences:prefs
                                    errorHandler:^(NSError * _Nonnull error) {
            NSLog(@"[DuoShim] geometry lock error: %@", error);
        }];
    }
}

static void DuoAttach(UIWindow *w) {
    UIWindowScene *scene = DuoCurrentScene();
    if (!scene) { [gPendingWindows addObject:w]; return; }
    if (w.windowScene != scene) {
        w.windowScene = scene;
        NSLog(@"[DuoShim] attached window %@ frame=%@ scene=%@ screen=%@", w.class,
              NSStringFromCGRect(w.frame), NSStringFromCGRect(scene.coordinateSpace.bounds),
              NSStringFromCGRect(scene.screen.bounds));
    }
}

@interface UIWindow (DuoShim)
@end
@implementation UIWindow (DuoShim)
- (instancetype)duo_initWithFrame:(CGRect)frame {
    UIWindow *w = [self duo_initWithFrame:frame];
    if (w) DuoAttach(w);
    return w;
}
- (void)duo_makeKeyAndVisible {
    DuoAttach(self);
    [self duo_makeKeyAndVisible];
}
@end

// Old game code asks a view's superview for -rootViewController, assuming it is the window.
// With the scene-era view hierarchy there are wrapper views in between, so answer for any view.
@interface UIView (DuoShimRootVC)
@end
@implementation UIView (DuoShimRootVC)
- (UIViewController *)rootViewController { return self.window.rootViewController; }
- (void)setRootViewController:(UIViewController *)vc { self.window.rootViewController = vc; }
@end

// The game (SDL 2.0.3) sizes itself from +[UIScreen mainScreen], which on iPhone Duo can be the
// other display. Point it at the screen our scene is actually on.
@interface UIScreen (DuoShim)
@end
@implementation UIScreen (DuoShim)
+ (UIScreen *)duo_mainScreen {
    UIWindowScene *s = DuoCurrentScene();
    return s ? s.screen : [self duo_mainScreen];
}
+ (NSArray<UIScreen *> *)duo_screens {
    UIWindowScene *s = DuoCurrentScene();
    return s ? @[s.screen] : [self duo_screens];
}
@end

// SDL decides landscape/portrait from the status bar orientation. Because the scene is locked
// to landscape (see DuoLockLandscape), we always report LandscapeRight. UIScreen.bounds stays
// portrait, so SDL swaps W/H -> landscape canvas matching the landscape coordinateSpace.
@interface UIApplication (DuoShim)
@end
@implementation UIApplication (DuoShim)
- (UIInterfaceOrientation)duo_statusBarOrientation {
    UIWindowScene *s = DuoCurrentScene();
    if (!s) return [self duo_statusBarOrientation];
    return UIInterfaceOrientationLandscapeRight;
}
@end

// ---- Fold / unfold + viewport fill handling -----------------------------------------------
// The game picks its resolution once at startup and cannot re-layout. So its view keeps the
// size it started with ("design size", always landscape here) and is scaled to FILL whatever
// space the window has now. UIKit converts touches through the transform automatically.
static BOOL gFitting;
static const void *kDesignKey = &kDesignKey;

static void DuoFitView(UIView *v) {
    NSValue *d = objc_getAssociatedObject(v, kDesignKey);
    UIView *host = v.superview;
    if (!d || !host) return;
    CGSize design = d.CGSizeValue, room = host.bounds.size;
    if (design.width < 1 || design.height < 1 || room.width < 1 || room.height < 1) return;
    // Independent X/Y scale fills the viewport edge to edge (removes thin black bars).
    // Design and room are both landscape, so kx and ky differ by only ~1-2%.
    CGFloat kx = room.width / design.width;
    CGFloat ky = room.height / design.height;
    gFitting = YES;
    // Inline struct literals instead of CoreGraphics helper symbols: avoids
    // depending on CGAffineTransformIdentity / CGPointZero /
    // CGAffineTransformMakeScale being exported by a specific SDK framework.
    v.transform = (CGAffineTransform){1, 0, 0, 1, 0, 0};
    v.bounds = (CGRect){{0, 0}, design};
    v.center = CGPointMake(room.width / 2, room.height / 2);
    v.transform = (CGAffineTransform){kx, 0, 0, ky, 0, 0};
    gFitting = NO;
}

static void duo_pinned_setFrame(UIView *self, SEL _cmd, CGRect f) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, f); return; }
    DuoFitView(self);
}
static void duo_pinned_setBounds(UIView *self, SEL _cmd, CGRect f) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, f); return; }
    DuoFitView(self);
}
static void duo_pinned_setCenter(UIView *self, SEL _cmd, CGPoint c) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGPoint))objc_msgSendSuper)(&sup, _cmd, c); return; }
    DuoFitView(self);
}

static void DuoPinIfNeeded(UIView *v) {
    if (!v || objc_getAssociatedObject(v, kDesignKey)) return;
    if (![NSStringFromClass(v.class) hasPrefix:@"SDL_"]) return;
    CGSize z = v.bounds.size;
    if (z.width < 1 || z.height < 1) return;
    // Normalize design size to landscape: if the view was briefly created portrait,
    // swap W/H so the pinned design is always a landscape canvas.
    if (z.width < z.height) { CGFloat t = z.width; z.width = z.height; z.height = t; }
    objc_setAssociatedObject(v, kDesignKey, [NSValue valueWithCGSize:z], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    Class base = object_getClass(v);
    NSString *name = [@"DuoPinned_" stringByAppendingString:NSStringFromClass(base)];
    Class sub = NSClassFromString(name);
    if (!sub) {
        sub = objc_allocateClassPair(base, name.UTF8String, 0);
        class_addMethod(sub, @selector(setFrame:), (IMP)duo_pinned_setFrame, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        class_addMethod(sub, @selector(setBounds:), (IMP)duo_pinned_setBounds, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        class_addMethod(sub, @selector(setCenter:), (IMP)duo_pinned_setCenter, "v@:{CGPoint=dd}");
        objc_registerClassPair(sub);
    }
    object_setClass(v, sub);
    v.superview.backgroundColor = UIColor.blackColor;
    NSLog(@"[DuoShim] pinned %@ at design size %@", NSStringFromClass(base), NSStringFromCGSize(z));
}

static void DuoFitWindow(UIWindow *w) {
    UIView *v = w.rootViewController.viewIfLoaded;
    if (!v || v.window != w) return;
    DuoPinIfNeeded(v);
    DuoFitView(v);
}

@interface UIWindow (DuoShimLayout)
@end
@implementation UIWindow (DuoShimLayout)
- (void)duo_layoutSubviews {
    [self duo_layoutSubviews];
    DuoFitWindow(self);
}
@end

@interface DuoSceneDelegate : UIResponder <UIWindowSceneDelegate>
@end
@implementation DuoSceneDelegate
// Tell iOS this scene only supports landscape (iOS 16+).
- (UIInterfaceOrientationMask)windowScene:(UIWindowScene *)windowScene
    supportedInterfaceOrientationsForWindowScene:(UITraitCollection *)traitCollection
    API_AVAILABLE(ios(16.0)) {
    return UIInterfaceOrientationMaskLandscape;
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    gScene = (UIWindowScene *)scene;
    NSLog(@"[DuoShim] scene connected bounds=%@ screen=%@ scale=%.1f", NSStringFromCGRect(gScene.coordinateSpace.bounds),
          NSStringFromCGRect(gScene.screen.bounds), gScene.screen.scale);
    DuoLockLandscape(gScene);
    for (UIWindow *w in gPendingWindows.allObjects) {
        BOOL wasHidden = w.hidden;
        DuoAttach(w);
        if (!wasHidden) [w duo_makeKeyAndVisible];
    }
    [gPendingWindows removeAllObjects];
}
// Forward scene lifecycle to the old app-delegate callbacks SDL relies on.
- (void)forward:(SEL)sel {
    UIApplication *app = UIApplication.sharedApplication;
    id d = app.delegate;
    if ([d respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [d performSelector:sel withObject:app];
#pragma clang diagnostic pop
    }
}
- (void)sceneDidBecomeActive:(UIScene *)s { [self forward:@selector(applicationDidBecomeActive:)]; }
- (void)sceneWillResignActive:(UIScene *)s { [self forward:@selector(applicationWillResignActive:)]; }
- (void)sceneDidEnterBackground:(UIScene *)s { [self forward:@selector(applicationDidEnterBackground:)]; }
- (void)sceneWillEnterForeground:(UIScene *)s { [self forward:@selector(applicationWillEnterForeground:)]; }
- (void)windowScene:(UIWindowScene *)ws didUpdateCoordinateSpace:(id<UICoordinateSpace>)prev
        interfaceOrientation:(UIInterfaceOrientation)o traitCollection:(UITraitCollection *)t {
    CGSize z = ws.coordinateSpace.bounds.size;
    // If the system ever hands us a portrait geometry (e.g. right after fold/unfold or rotation),
    // re-request landscape so the scene snaps back and all layers stay in sync.
    if (z.width < z.height) {
        NSLog(@"[DuoShim] got portrait bounds %@, re-locking landscape", NSStringFromCGSize(z));
        DuoLockLandscape(ws);
    } else if (!gGeometryRequested) {
        gGeometryRequested = YES;
        DuoLockLandscape(ws);
    }
    CGRect sb = ws.coordinateSpace.bounds;
    for (UIWindow *w in ws.windows) {
        CGRect wf = w.frame;
        if (wf.origin.x != sb.origin.x || wf.origin.y != sb.origin.y ||
            wf.size.width != sb.size.width || wf.size.height != sb.size.height)
            w.frame = sb;
        [w setNeedsLayout]; [w layoutIfNeeded];
        DuoFitWindow(w);
    }
    static CGSize last;
    if (z.width != last.width || z.height != last.height) {
        last = z; NSLog(@"[DuoShim] scene size %@", NSStringFromCGSize(z));
    }
}
@end

static void DuoSwizzle(Class c, SEL a, SEL b) {
    method_exchangeImplementations(class_getInstanceMethod(c, a), class_getInstanceMethod(c, b));
}

__attribute__((constructor)) static void DuoShimInit(void) {
    gPendingWindows = [NSHashTable weakObjectsHashTable];
    DuoSwizzle(UIWindow.class, @selector(initWithFrame:), @selector(duo_initWithFrame:));
    DuoSwizzle(UIWindow.class, @selector(makeKeyAndVisible), @selector(duo_makeKeyAndVisible));
    DuoSwizzle(UIWindow.class, @selector(layoutSubviews), @selector(duo_layoutSubviews));
    DuoSwizzle(object_getClass(UIScreen.class), @selector(mainScreen), @selector(duo_mainScreen));
    DuoSwizzle(object_getClass(UIScreen.class), @selector(screens), @selector(duo_screens));
    DuoSwizzle(UIApplication.class, @selector(statusBarOrientation), @selector(duo_statusBarOrientation));
    NSLog(@"[DuoShim] loaded (locked-landscape build)");
}
