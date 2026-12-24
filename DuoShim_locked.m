// DuoShim (rotate-to-fill v8 debug build)
// ---------------------------------------------------------------------------
// Based on the upstream DuoShim.m from thearchitected/heroes3-duo-patch.
//
// Why this build exists:
//   Heroes III HD is a landscape-only SDL 2.0.3 game. On iPhone Duo (iOS 27),
//   the system refuses to honour requestGeometryUpdateWithPreferences for
//   landscape on the outer display, so the window scene's coordinateSpace is
//   often portrait when the game is launched portrait or when folding/unfolding.
//   Forcing statusBarOrientation alone (without rotating the presentation)
//   desyncs SDL from the window and yields a half-cropped / scrambled picture.
//
// This build makes all layers self-consistent WITHOUT relying on system
// orientation locking:
//   1. statusBarOrientation always reports LandscapeRight, and the SDL view's
//      bounds are normalized to a landscape design size, so SDL always renders a
//      landscape canvas with drawable == viewport (no stretching). In addition
//      the scene delegate answers
//      windowScene:supportedInterfaceOrientationsForWindowScene: with Landscape,
//      asking the system (scene level, iOS 27 / iPhone Duo) to keep the outer
//      display landscape; the inner display may still rotate natively and is
//      handled by step 3.
//   2. The SDL view's design size is pinned once and normalized to landscape.
//   3. DuoFitView adapts the pinned design to the CURRENT window shape:
//        - design and room have the SAME orientation -> independent kx/ky scale,
//          fills edge to edge (removes the ~2mm black bars on the outer display).
//        - design and room have OPPOSITE orientations -> rotate 90 degrees
//          clockwise + scale to fill the viewport. The full picture is shown,
//          never a half-cropped or stretched one.
//      UIKit converts touches through the view transform automatically, so
//      touch coordinates stay aligned with the rotated picture.
//
// v8 changes (root cause of "first launch fine, second launch shows only the
// left 2/3"):
//   SDL 2.0.3 builds its display/window/view during didFinishLaunching, before
//   the UIScene connects. At that moment DuoCurrentScene() was nil, so
//   duo_statusBarOrientation fell back to the real (portrait) orientation while
//   -[UIScreen bounds] already returned landscape. SDL's consistency check then
//   swapped the window to portrait -> GL viewport frozen at portrait 1398x2034
//   while the view/drawable became landscape 2034x1398, so the picture was
//   drawn into only the left 466/678 (68.7%) of the screen.
//   Fix: statusBarOrientation now always returns LandscapeRight.
//
// v7 changes (root cause found from the v5 debug overlay):
//   v5 reported scene=678x466 room=678x466 design=678x466 SCALE yet the picture
//   only filled the left ~68.7% (466/678) of the screen. That is SDL 2.0.3's GL
//   viewport frozen at the launch-time portrait size (466x678): SDL sizes its
//   window/view from +[UIScreen mainScreen].bounds when it is created, and it
//   never re-issues glViewport when we later force the view to landscape.
//   Fix: swizzle -[UIScreen bounds] to report the bounds normalized to
//   landscape, so SDL's window, view and GL viewport are landscape from the
//   very first frame. DuoFitView then rotates that correct landscape picture
//   90 degrees to fill a portrait window.
//
// v6 changes (fixing "confused after switching inner/outer display, then
// relaunching"):
//   * DuoCurrentScene() now validates the cached scene against
//     connectedScenes, so a scene replaced by a display switch is not used.
//   * DuoFitView() first syncs the window frame to the live scene bounds and
//     uses the live window bounds as `room`, so stale geometry captured right
//     after a display switch / relaunch can no longer offset or crop the picture.
//   * Re-entrancy guard (gInFit) around the whole fit pass.
//   * Refit is also scheduled shortly after launch / activation / foreground
//     (0.5s and 1.5s), so a late scene-geometry correction from the system is
//     picked up automatically instead of sticking until the next relaunch.
//   * Debug overlay shows scene / window / room / design / branch.
//
// Build (iOS SDK 16.0+):
//   SDK=$(xcrun -sdk iphoneos --show-sdk-path)
//   xcrun -sdk iphoneos clang -arch arm64 -dynamiclib -fobjc-arc \
//     -isysroot "$SDK" -miphoneos-version-min=16.0 \
//     -install_name @executable_path/DuoShim.dylib \
//     -o DuoShim.dylib DuoShim_locked.m \
//     -framework UIKit -framework Foundation -framework CoreGraphics
// ---------------------------------------------------------------------------
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>

static NSHashTable<UIWindow *> *gPendingWindows;
static UIWindowScene *gScene;

static UIWindowScene *DuoCurrentScene(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (gScene && [app.connectedScenes containsObject:gScene]) return gScene;
    gScene = nil;
    for (UIScene *s in app.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) { gScene = (UIWindowScene *)s; break; }
    }
    return gScene;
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

@interface UIScreen (DuoShimBounds)
- (CGRect)duo_bounds;
@end
@implementation UIScreen (DuoShimBounds)
// SDL 2.0.3 sizes its window/renderer from +[UIScreen mainScreen].bounds at
// launch. If that comes back portrait (outer display held upright), SDL creates
// a portrait GL viewport and never updates it after we force the view
// landscape, so the picture is drawn into the left ~2/3 of the screen.
// Report the bounds normalized to landscape so SDL's window, view and viewport
// are all landscape from the very first frame.
- (CGRect)duo_bounds {
    CGRect r = [self duo_bounds];
    if (r.size.width < r.size.height) {
        CGFloat t = r.size.width; r.size.width = r.size.height; r.size.height = t;
    }
    return r;
}
@end

// Always report landscape so SDL builds a landscape canvas regardless of the
// scene's physical shape. DuoFitView handles the portrait-window case by
// rotating the finished landscape picture 90 degrees.
@interface UIApplication (DuoShim)
@end
@implementation UIApplication (DuoShim)
// Always landscape: this makes SDL use a landscape logical viewport. The outer
// display still hands us a portrait window when the phone is held upright, so we
// also force the SDL view's bounds to a landscape design size (see DuoPinIfNeeded)
// making drawable == viewport, and DuoFitView then rotates that correct landscape
// picture 90 degrees to fill the portrait window. (A dynamically-true-to-the-window
// answer made SDL render a portrait canvas -> vertically stretched picture.)
// IMPORTANT: must return landscape unconditionally, even before any scene is
// connected. SDL creates its display/window/view during
// application:didFinishLaunching, i.e. BEFORE the UIScene connects. Falling
// back to the system's real orientation there (portrait) while -[UIScreen
// bounds] already reports landscape made SDL's orientation-consistency check
// swap the window size to portrait -> GL viewport frozen at 1398x2034, and the
// picture ended up drawn in only the left 68.7% (466/678) of the screen.
- (UIInterfaceOrientation)duo_statusBarOrientation {
    return UIInterfaceOrientationLandscapeRight;
}
@end

// ---- Fold / unfold + rotate-to-fill --------------------------------------------------------
// The game picks its resolution once at startup and cannot re-layout. So its view keeps the
// size it started with (the landscape "design size") and is scaled/rotated to fill whatever
// space the window has now. UIKit converts touches through the transform automatically.
static BOOL gFitting;
static BOOL gInFit;
static const void *kDesignKey = &kDesignKey;
static UILabel *gDbg;
static BOOL gDbgAdded;
static void DuoDbg(NSString *s) {
    if (!gDbgAdded) {
        gDbgAdded = YES;
        UIWindowScene *sc = DuoCurrentScene();
        UIWindow *w = sc.windows.firstObject ?: UIApplication.sharedApplication.windows.firstObject;
        if (!w) { gDbgAdded = NO; return; }
        gDbg = [[UILabel alloc] initWithFrame:CGRectMake(2, 2, 460, 44)];
        gDbg.numberOfLines = 3;
        gDbg.font = [UIFont systemFontOfSize:10];
        gDbg.textColor = UIColor.yellowColor;
        gDbg.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
        gDbg.userInteractionEnabled = NO;
        gDbg.tag = 0xD0D0;
        [w addSubview:gDbg];
    }
    if (gDbg) { gDbg.text = s; [gDbg.superview bringSubviewToFront:gDbg]; }
}

static void DuoFitView(UIView *v) {
    if (gInFit) return;
    NSValue *d = objc_getAssociatedObject(v, kDesignKey);
    UIView *host = v.superview;
    if (!d || !host) return;

    UIWindowScene *sc = DuoCurrentScene();
    UIWindow *win = v.window;
    gInFit = YES;

    // Make sure the window follows the live scene geometry BEFORE measuring room.
    if (sc && win) {
        CGRect sb = sc.coordinateSpace.bounds;
        if (sb.size.width >= 1 && sb.size.height >= 1) {
            CGRect wf = win.frame;
            if (wf.origin.x != sb.origin.x || wf.origin.y != sb.origin.y ||
                wf.size.width != sb.size.width || wf.size.height != sb.size.height) {
                win.frame = sb;
                [win setNeedsLayout];
                [win layoutIfNeeded];
            }
        }
    }

    CGSize design = d.CGSizeValue;
    if (design.width < design.height) { CGFloat t = design.width; design.width = design.height; design.height = t; }
    CGSize room = host.bounds.size;
    if (win && win.bounds.size.width >= 1 && win.bounds.size.height >= 1) room = win.bounds.size;
    if (design.width < 1 || design.height < 1 || room.width < 1 || room.height < 1) { gInFit = NO; return; }

    // Inline identity / transform literals (no CoreGraphics helper symbols).
    // Decide purely from the relationship between the design (what SDL actually
    // rendered) and the room (current window shape), so a portrait drawable is
    // NEVER stretched as if it were landscape:
    //   same orientation   -> independent X/Y scale, fills edge to edge
    //   opposite orientation -> rotate 90 degrees clockwise, then scale to fill
    BOOL designLandscape = design.width >= design.height;
    BOOL roomLandscape = room.width >= room.height;
    CGAffineTransform t;
    if (designLandscape == roomLandscape) {
        CGFloat kx = room.width / design.width;
        CGFloat ky = room.height / design.height;
        t = (CGAffineTransform){kx, 0, 0, ky, 0, 0};
    } else {
        // Rotate 90 degrees clockwise, then fill the viewport:
        //   x' = -sx * y   (design height -> room width)
        //   y' =  sy * x   (design width  -> room height)
        CGFloat sx = room.width / design.height;
        CGFloat sy = room.height / design.width;
        t = (CGAffineTransform){0, sy, -sx, 0, 0, 0};
    }
    gFitting = YES;
    v.transform = (CGAffineTransform){1, 0, 0, 1, 0, 0};
    v.bounds = (CGRect){{0, 0}, design};
    v.center = CGPointMake(room.width / 2, room.height / 2);
    v.transform = t;
    gFitting = NO;

    CGSize sb = sc ? sc.coordinateSpace.bounds.size : CGSizeZero;
    CGSize scr = sc ? sc.screen.bounds.size : CGSizeZero;
    NSString *line = [NSString stringWithFormat:@"v8 scr=%.0fx%.0f scene=%.0fx%.0f win=%.0fx%.0f room=%.0fx%.0f design=%.0fx%.0f %@",
            scr.width, scr.height, sb.width, sb.height,
            win ? win.bounds.size.width : 0, win ? win.bounds.size.height : 0,
            room.width, room.height, design.width, design.height,
            designLandscape == roomLandscape ? @"SCALE" : @"ROT90"];
    DuoDbg(line);
    static NSString *lastLine;
    if (![lastLine isEqualToString:line]) { lastLine = line; NSLog(@"[DuoShim] fit %@", line); }

    gInFit = NO;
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
    // Normalize the design size to landscape (swap W/H if SDL created a portrait
    // one, e.g. when the outer display was launched upright). SDL's logical
    // viewport is landscape (statusBarOrientation is always LandscapeRight), so
    // forcing the view bounds to a landscape size makes drawable == viewport and
    // the game renders undistorted. DuoFitView then rotates 90 degrees when the
    // window itself is portrait.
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

static void DuoRefitAll(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            [w setNeedsLayout];
            [w layoutIfNeeded];
            DuoFitWindow(w);
        }
    }
}

static void DuoScheduleRefit(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DuoRefitAll();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DuoRefitAll();
    });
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
// Scene-level orientation declaration (iOS 16+). iOS 27 uses the scene delegate's
// answer for the outer display; the inner display may still rotate natively, which
// DuoFitView handles via rotate-to-fill.
- (UIInterfaceOrientationMask)windowScene:(UIWindowScene *)windowScene
    supportedInterfaceOrientationsForWindowScene:(UITraitCollection *)traitCollection
    API_AVAILABLE(ios(16.0)) {
    return UIInterfaceOrientationMaskLandscape;
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    gScene = (UIWindowScene *)scene;
    // Drop any saved scene state so a previous (bad) orientation doesn't stick
    // across relaunches.
    session.stateRestorationActivity = nil;
    NSLog(@"[DuoShim] scene connected bounds=%@ screen=%@ scale=%.1f", NSStringFromCGRect(gScene.coordinateSpace.bounds),
          NSStringFromCGRect(gScene.screen.bounds), gScene.screen.scale);
    for (UIWindow *w in gPendingWindows.allObjects) {
        BOOL wasHidden = w.hidden;
        DuoAttach(w);
        if (!wasHidden) [w duo_makeKeyAndVisible];
    }
    [gPendingWindows removeAllObjects];
    DuoScheduleRefit();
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
- (void)sceneDidBecomeActive:(UIScene *)s { [self forward:@selector(applicationDidBecomeActive:)]; DuoScheduleRefit(); }
- (void)sceneWillResignActive:(UIScene *)s { [self forward:@selector(applicationWillResignActive:)]; }
- (void)sceneDidEnterBackground:(UIScene *)s { [self forward:@selector(applicationDidEnterBackground:)]; }
- (void)sceneWillEnterForeground:(UIScene *)s { [self forward:@selector(applicationWillEnterForeground:)]; DuoScheduleRefit(); }
- (void)windowScene:(UIWindowScene *)ws didUpdateCoordinateSpace:(id<UICoordinateSpace>)prev
        interfaceOrientation:(UIInterfaceOrientation)o traitCollection:(UITraitCollection *)t {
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
    CGSize z = sb.size;
    if (z.width != last.width || z.height != last.height) {
        last = z; NSLog(@"[DuoShim] scene size %@ (rotate-to-fill)", NSStringFromCGSize(z));
    }
    DuoScheduleRefit();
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
    DuoSwizzle(UIScreen.class, @selector(bounds), @selector(duo_bounds));
    DuoSwizzle(UIApplication.class, @selector(statusBarOrientation), @selector(duo_statusBarOrientation));
    NSLog(@"[DuoShim] loaded (rotate-to-fill v8 debug build)");
}
