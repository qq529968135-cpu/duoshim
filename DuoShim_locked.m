// DuoShim (rotate-to-fill v20, release build - no diagnostics)
// ---------------------------------------------------------------------------
// Based on the upstream DuoShim.m from thearchitected/heroes3-duo-patch.
//
// Heroes III HD is a landscape-only SDL 2.0.3 game. On iPhone Duo (iOS 27) the
// system refuses to rotate the outer display on request, so the window scene
// can be portrait when the game is launched upright or after folding. This
// build keeps every layer self-consistent without relying on system locks:
//
//   1. statusBarOrientation always reports LandscapeRight and
//      -[UIScreen bounds] is normalized to landscape, so SDL builds a
//      landscape window / view / GL viewport from the very first frame
//      (before the UIScene even connects).
//   2. The SDL view's design size is pinned once and normalized to landscape.
//   3. DuoApplyFit adapts the pinned design to the current window shape:
//        - same orientation -> independent kx/ky scale, fills edge to edge
//          (also removes the ~2mm black bars on the outer display);
//        - opposite orientation -> rotate 90 degrees and scale to fill.
//      UIKit converts touches through the view transform automatically, and
//      the game reads touches as [touch locationInView:view] normalized by the
//      view bounds, so input stays aligned in both branches.
//
// v9 changes (touch sometimes unresponsive after a portrait launch, plus
// diagnostics removed):
//   The v8 fit pass rewrote the view's transform/bounds/center (and forced the
//   window frame + layoutIfNeeded) on EVERY layout pass and again from 0.5s /
//   1.5s timers, even when nothing had changed. Rewriting geometry while UIKit
//   is tracking a touch (or right before hit-testing) can leave the tap mapped
//   against stale geometry, so a tap was occasionally swallowed. v9:
//     * DuoApplyFit is strictly idempotent - it only writes transform/bounds/
//       center when the computed values actually differ from the current ones;
//     * no forced window.frame / layoutIfNeeded inside the fit pass;
//     * the fit is refreshed right before every UIWindow sendEvent: so touch
//       hit-testing always sees up-to-date geometry;
//     * the on-screen debug label / marker strings are gone.
//
// v10 changes (one-off dead touch when unfolding the phone during the launch
// splash):
//   SDL_uikitview keeps the first finger's UITouch* in an ivar and only sends
//   mouse down/up (which the game's UI uses) while that pointer is NULL; it is
//   cleared only in touchesEnded:/touchesCancelled:. If a touch is interrupted
//   by a display/fold transition and UIKit never delivers the matching end to
//   the SDL view, that pointer stays set forever and every later tap is
//   swallowed. v10 adds a stale-touch guard in the UIWindow sendEvent: hook:
//   if the stored UITouch* is not among the live touches of the current touch
//   event, it is cleared, so the next tap is delivered normally.
//
// v11 changes (dead touch after tapping while the app opens):
//   v10 only cleared the stored `leftFingerDown` pointer from the window's
//   sendEvent: hook. v11 repairs SDL's input state from the SDL view's own
//   touch callbacks and also releases SDL's internal mouse button (out through
//   SDL_SendMouseButton, so the game receives the missing release):
//     * before touchesBegan: if the stored finger is not genuinely held in
//       this event, emit the missing mouse-up and clear the stored finger,
//       so SDL_uikitview emits a clean motion + press for this tap;
//     * after touchesEnded/Cancelled: same cleanup if a stored finger survived;
//     * before touchesBegan with no stored finger: if SDL's buttonstate is
//       still down, release it (can never stick again).
//   A small diagnostic strip (ev.. b.. e.. m.. ff. btn. fc. H. s.) is shown
//   at the window's top-left for this build.
//
// v12 changes (v11 crashed a few seconds after launch, during the splash):
//   Crash log of v11:
//     EXC_BAD_ACCESS at 0x20
//     _class_lookUpIvar <- object_getIvar <- DuoStoredFinger
//       <- DuoOverlayRefresh <- __DuoShimInit_block_invoke
//   Reading SDL_uikitview's `leftFingerDown` ivar with object_getIvar crashes
//   in the iOS 27 runtime when the view's isa is our dynamically created
//   pinned subclass (DuoPinned_*): _class_lookUpIvar cannot handle the ivar
//   of a runtime-allocated subclass. v12 never calls object_getIvar /
//   object_setIvar any more: it reads and clears the ivar slot directly at
//   ivar_getOffset() from class_getInstanceVariable(SDL_uikitview,
//   "leftFingerDown") (offset 16), by raw pointer copy only - the stored
//   pointer is never dereferenced and never retained.
//   In addition the diagnostic strip is now event-driven (no repeating
//   NSTimer re-picking windows / rewriting frames every tick); it refreshes
//   only from the touch callbacks, the window sendEvent: hook and the startup
//   refit, is pinned to the first game window and only writes when changed.
//
// v15 changes (v14 strip read: w123 tb0 te0 pr0 k2 fo1 st0 b0 H0 m0,0):
//   The window received every touch event, but UIKit's hit-test on the window
//   returned the window itself (k=2) and the SDL view's touchesBegan: was never
//   called (tb=0) - so touches never reached the game, and the leftFingerDown
//   heal could not run either (its callbacks never fired). v15 keeps UIKit's
//   normal delivery whenever the hit-test lands on the SDL view, and otherwise
//   delivers the touch phases to the SDL view directly from the UIWindow
//   sendEvent: hook (DuoForwardTouches); a forwarded touch stays forwarded for
//   its moved / ended / cancelled phases. The SDL view also gets
//   userInteractionEnabled forced on in the fit. The strip shows a second line:
//   tw (touch window is the strip window) vw (SDL view found) wn (# windows)
//   ui (interaction enabled) hd (hidden) hc (hit kind at window centre)
//   fr (SDL view frame) bd (bounds size) F (forwarded touches).
////
// v16 changes (release build):
//   The on-screen diagnostic strip is removed completely (no overlay label, no
//   counters, no hit-test on every event). v15's behaviour is unchanged:
//   forwarding fallback for touches that miss the SDL view, touch-state repair,
//   rotate-to-fill, constant landscape. Tested with v15: strip read
//   "v15 w93 tb43 te44 pr43 k2 fo1 st0 b0 H0 F44" - every tap was forwarded to
//   the SDL view (F=tb=pr=43) and the "tap right after launch kills touch"
//   problem no longer reproduces (the touch window was not even the game's
//   window: tw0 wn4).
//
// v18 changes (inner display launched while held portrait showed only part of
// the picture; outer display, and inner display launched landscape, were fine):
//   SDL creates its UIWindow with the swizzled landscape -[UIScreen bounds]
//   (951x669 on the inner display) and attaches it to the live scene. When the
//   inner display is held portrait the scene's coordinateSpace.bounds is
//   portrait (669x951), but a window attached AFTER the scene shape has
//   already settled never gets another -windowScene:didUpdateCoordinateSpace:
//   callback, so its frame stayed 951x669. DuoApplyFit then measured a
//   landscape "room" (win.bounds), skipped ROT90, and the portrait scene
//   clipped the landscape canvas - only part of the picture was visible.
//   (v8 used to rewrite win.frame on every fit pass, which masked this; v9
//   removed that to make the fit idempotent for touch, exposing it again.)
//   Fix: DuoFitWindow syncs the window frame to the live scene
//   coordinateSpace.bounds before measuring the room, and only writes when it
//   actually differs (so it is a one-time change, never per-layout churn);
//   makeKeyAndVisible also runs one fit right after showing. Rotate-to-fill and
//   every touch fix from v9-v16 are unchanged.
//
// v19 changes (v18: main menu and battle screen letterboxed while the adventure
// map filled the screen; only happened when the inner display was launched
// portrait):
//   v18 synced the window to the portrait scene, so SDL's ORIGINAL bounds
//   (-[UIScreen bounds]) was already swizzled to landscape (951x669) but
//   -[UIScreen applicationFrame] was NOT: in portrait UIKit insets the
//   application frame by the status bar / safe area (669 x 873), which SDL's
//   SetupWindowData orients to a 873x669 logical window. The game then
//   aspect-fits its fixed menu/battle UI (873x669, ratio 1.3046) into the real
//   951x669 GL drawable, leaving ~39pt black bars on the left and right (seen
//   top/bottom when the view is rotated 90 degrees on a portrait display).
//   The adventure map renders at the native drawable size, so it filled.
//   Fix: swizzle -[UIScreen applicationFrame] to return the same normalized
//   landscape full-screen bounds as -[UIScreen bounds], so SDL's window, GL
//   view and the game's logical resolution are 951x669 from the start.
//
// v20 changes (v18/v19: launching the inner display held portrait sometimes
// showed a scrambled / misplaced picture; not every launch):
//   Two timing races made the pinned "design" size (what SDL actually renders,
//   i.e. its GL viewport) disagree with the view's real SDL logical size:
//   1. SDL learns its logical size from +[UIScreen mainScreen] at SDL_Init.
//      SDL_main runs from -[SDLUIKitDelegate postFinishLaunch], scheduled with
//      afterDelay:0 right at didFinishLaunching. Depending on whether the
//      UIScene connects before that timer fires, the mainScreen swizzle fell
//      back to the SYSTEM main screen (on iPhone Duo possibly the other
//      display), giving SDL a different logical size than the real display.
//      v20 defers the first postFinishLaunch until the scene is connected
//      (self-rescheduling every 30ms, hard timeout 1.5s) so SDL always sees
//      the scene's screen / normalized bounds / applicationFrame.
//   2. DuoPinIfNeeded used to pin the view's bounds at whatever moment it first
//      ran. If UIKit had already autoresized the SDL view to a portrait window
//      (669x951), the size was normalized to landscape 951x669 - which only
//      matches SDL when SDL's logical viewport is indeed 951x669. In v18 SDL's
//      logical window was 873x669 (inset applicationFrame), so a pin taken
//      after the autoresize locked a 951x669 design onto an 873x669 GL
//      viewport: the fit stretched the view, resize-buffer followed, but the
//      frozen glViewport did not -> scrambled / offset picture (intermittent,
//      depending on whether pin ran before or after the autoresize).
//      v20 swizzles -[SDL_uikitview initWithFrame:] (also used by
//      SDL_uikitopenglview's super init) and records the exact size SDL itself
//      passed when creating the view. That size IS the GL logical size /
//      viewport; the pin uses it verbatim (no landscape normalization) when
//      available, falling back to the old behaviour only if no creation size
//      was captured.
//   Everything else (v17 binary patch untouched, v19 applicationFrame,
//   rotate-to-fill, v9-v16 touch fixes) is unchanged.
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
#import <string.h>
#import <stdio.h>
#import <mach-o/dyld.h>

static void duo_touch_began(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void duo_touch_ended(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void duo_touch_cancelled(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void duo_touch_moved(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void DuoFitWindow(UIWindow *w);

static NSHashTable<UIWindow *> *gPendingWindows;
static UIWindowScene *gScene;
static const void *kCreateKey = &kCreateKey;   /* v20: size SDL passed to initWithFrame: */

static UIWindowScene *DuoCurrentScene(void) {
    UIApplication *app = UIApplication.sharedApplication;
    if (gScene && [app.connectedScenes containsObject:gScene]) return gScene;
    gScene = nil;
    for (UIScene *s in app.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class]) { gScene = (UIWindowScene *)s; break; }
    }
    return gScene;
}

// ---- v20: defer SDL_main until the UIScene has connected --------------------------------
// SDLUIKitDelegate schedules -postFinishLaunch (which runs SDL_main -> SDL_Init ->
// UIKit_AddDisplay / UIKit_CreateWindow) with performSelector:afterDelay:0 inside
// application:didFinishLaunchingWithOptions:. If that timer fires before the UIScene
// connects, +[UIScreen mainScreen] has no scene to point at and SDL picks up the
// system main screen (on iPhone Duo possibly the other display), freezing a different
// logical size / GL viewport than the display the game is really shown on.
// Reschedule the first call a few milliseconds later until the scene is connected.
static IMP gOrigPostFinish;
static BOOL gPostRan;
static BOOL gPostPending;
static CFAbsoluteTime gLaunchTime;

static void duo_post_finish_impl(id self, SEL _cmd) {
    if (gPostRan) return;
    if (!gScene && (CFAbsoluteTimeGetCurrent() - gLaunchTime) < 1.5) {
        if (!gPostPending) {
            gPostPending = YES;
            NSLog(@"[DuoShim] postFinishLaunch deferred until scene connects");
        }
        __weak id ws = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (gPostRan) return;
            id s = ws;
            if (!s) return;
            if (gScene || (CFAbsoluteTimeGetCurrent() - gLaunchTime) >= 1.5) {
                gPostRan = YES;
                gPostPending = NO;
                NSLog(@"[DuoShim] postFinishLaunch running (scene=%@)", gScene ? @"yes" : @"no");
                ((void (*)(id, SEL))gOrigPostFinish)(s, _cmd);
            } else {
                duo_post_finish_impl(s, _cmd);
            }
        });
        return;
    }
    gPostRan = YES;
    gPostPending = NO;
    ((void (*)(id, SEL))gOrigPostFinish)(self, _cmd);
}

// ---- v20: record the exact view size SDL itself creates ----------------------------------
// -[SDL_uikitopenglview initWithFrame:scale:...] calls [super initWithFrame:] on
// SDL_uikitview, so hooking SDL_uikitview's initWithFrame: catches both the plain
// SDL view and the GL view with the frame SDL chose (window->w x window->h = the
// size its GL viewport is set to). Stored per view; the pin uses it as the design.
static IMP gOrigSDLViewInit;

static id duo_sdlview_initWithFrame(id self, SEL _cmd, CGRect f) {
    id v = ((id (*)(id, SEL, CGRect))gOrigSDLViewInit)(self, _cmd, f);
    if (v && f.size.width >= 1 && f.size.height >= 1) {
        objc_setAssociatedObject(v, kCreateKey, [NSValue valueWithCGSize:f.size],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"[DuoShim] SDL view %@ created %.0fx%.0f", NSStringFromClass([v class]),
              f.size.width, f.size.height);
    }
    return v;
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
    DuoFitWindow(self);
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
- (CGRect)duo_applicationFrame;
@end
@implementation UIScreen (DuoShimBounds)
// SDL 2.0.3 sizes its window/renderer/viewport from +[UIScreen mainScreen].bounds
// at launch. Report the bounds normalized to landscape so SDL's window, view
// and GL viewport are all landscape from the very first frame.
- (CGRect)duo_bounds {
    CGRect r = [self duo_bounds];
    if (r.size.width < r.size.height) {
        CGFloat t = r.size.width; r.size.width = r.size.height; r.size.height = t;
    }
    return r;
}
// v19: SDL also reads -[UIScreen applicationFrame] (SetupWindowData /
// UIKit_GL_CreateContext when the window is not flagged fullscreen). In a
// portrait launch UIKit insets it by the status bar / safe area, giving SDL a
// smaller logical window (e.g. 873x669); the game then letterboxes menus and
// battle inside the real 951x669 drawable. Answer with the same normalized
// landscape full-screen bounds as -bounds (which is our duo_bounds IMP after
// the swizzle below).
- (CGRect)duo_applicationFrame {
    return [self bounds];
}
@end

// Always report landscape so SDL builds a landscape canvas regardless of the
// scene's physical shape. DuoApplyFit handles the portrait-window case by
// rotating the finished landscape picture 90 degrees.
@interface UIApplication (DuoShim)
@end
@implementation UIApplication (DuoShim)
// IMPORTANT: must return landscape unconditionally, even before any scene is
// connected. SDL creates its display/window/view during
// application:didFinishLaunching, i.e. BEFORE the UIScene connects. Falling
// back to the system's real orientation there (portrait) while -[UIScreen
// bounds] already reports landscape made SDL's orientation-consistency check
// swap the window size to portrait -> GL viewport frozen at portrait size and
// the picture drawn into only part of the screen.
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

static void DuoApplyFit(UIView *v) {
    if (gInFit) return;
    NSValue *d = objc_getAssociatedObject(v, kDesignKey);
    if (!d || !v.superview) return;
    UIWindow *win = v.window;
    if (!win) return;
    if (!v.userInteractionEnabled) v.userInteractionEnabled = YES;

    CGSize design = d.CGSizeValue;
    CGSize room = win.bounds.size;
    if (design.width < 1 || design.height < 1 || room.width < 1 || room.height < 1) return;

    // Decide purely from the relationship between the design (what SDL actually
    // rendered) and the room (current window shape), so a portrait drawable is
    // NEVER stretched as if it were landscape:
    //   same orientation   -> independent X/Y scale, fills edge to edge
    //   opposite orientation -> rotate 90 degrees clockwise, then scale to fill
    BOOL designLandscape = design.width >= design.height;
    BOOL roomLandscape = room.width >= room.height;
    CGAffineTransform t;
    if (designLandscape == roomLandscape) {
        t = (CGAffineTransform){ room.width / design.width, 0, 0, room.height / design.height, 0, 0 };
    } else {
        // Rotate 90 degrees clockwise, then fill the viewport:
        //   x' = -sx * y   (design height -> room width)
        //   y' =  sy * x   (design width  -> room height)
        CGFloat sx = room.width / design.height;
        CGFloat sy = room.height / design.width;
        t = (CGAffineTransform){ 0, sy, -sx, 0, 0, 0 };
    }
    CGPoint c = CGPointMake(room.width / 2, room.height / 2);

    // Idempotent: only touch the view when something actually changed, so we
    // never rewrite geometry while UIKit is tracking / hit-testing a touch.
    if (v.bounds.origin.x != 0 || v.bounds.origin.y != 0 ||
        v.bounds.size.width != design.width || v.bounds.size.height != design.height ||
        v.center.x != c.x || v.center.y != c.y ||
        v.transform.a != t.a || v.transform.b != t.b ||
        v.transform.c != t.c || v.transform.d != t.d ||
        v.transform.tx != 0 || v.transform.ty != 0) {
        gInFit = YES;
        gFitting = YES;
        v.transform = (CGAffineTransform){ 1, 0, 0, 1, 0, 0 };
        v.bounds = (CGRect){{0, 0}, design};
        v.center = c;
        v.transform = t;
        gFitting = NO;
        gInFit = NO;
        NSLog(@"[DuoShim] fit room=%.0fx%.0f design=%.0fx%.0f %@",
              room.width, room.height, design.width, design.height,
              designLandscape == roomLandscape ? @"SCALE" : @"ROT90");
    }
}

static void duo_pinned_setFrame(UIView *self, SEL _cmd, CGRect f) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, f); return; }
    DuoApplyFit(self);
}
static void duo_pinned_setBounds(UIView *self, SEL _cmd, CGRect f) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, f); return; }
    DuoApplyFit(self);
}
static void duo_pinned_setCenter(UIView *self, SEL _cmd, CGPoint c) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGPoint))objc_msgSendSuper)(&sup, _cmd, c); return; }
    DuoApplyFit(self);
}

static void DuoPinIfNeeded(UIView *v) {
    if (!v || objc_getAssociatedObject(v, kDesignKey)) return;
    if (![NSStringFromClass(v.class) hasPrefix:@"SDL_"]) return;
    CGSize z = v.bounds.size;
    if (z.width < 1 || z.height < 1) return;
    // v20: prefer the size SDL itself passed to -[SDL_uikitview initWithFrame:].
    // That is the logical size SDL's GL viewport is frozen at; it must be used
    // verbatim, never re-derived from UIKit's (possibly autoresized) bounds.
    NSValue *cv = objc_getAssociatedObject(v, kCreateKey);
    BOOL authoritative = NO;
    if (cv && cv.CGSizeValue.width >= 1 && cv.CGSizeValue.height >= 1) {
        z = cv.CGSizeValue;
        authoritative = YES;
    }
    // Legacy fallback (no creation size captured): normalize the design size to
    // landscape (SDL's logical viewport is landscape because statusBarOrientation
    // is always LandscapeRight).
    if (!authoritative && z.width < z.height) { CGFloat t = z.width; z.width = z.height; z.height = t; }
    objc_setAssociatedObject(v, kDesignKey, [NSValue valueWithCGSize:z], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    Class base = object_getClass(v);
    NSString *name = [@"DuoPinned_" stringByAppendingString:NSStringFromClass(base)];
    Class sub = NSClassFromString(name);
    if (!sub) {
        sub = objc_allocateClassPair(base, name.UTF8String, 0);
        class_addMethod(sub, @selector(setFrame:), (IMP)duo_pinned_setFrame, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        class_addMethod(sub, @selector(setBounds:), (IMP)duo_pinned_setBounds, "v@:{CGRect={CGPoint=dd}{CGSize=dd}}");
        class_addMethod(sub, @selector(setCenter:), (IMP)duo_pinned_setCenter, "v@:{CGPoint=dd}");
        class_addMethod(sub, @selector(touchesBegan:withEvent:), (IMP)duo_touch_began, "v@:@@");
        class_addMethod(sub, @selector(touchesEnded:withEvent:), (IMP)duo_touch_ended, "v@:@@");
        class_addMethod(sub, @selector(touchesCancelled:withEvent:), (IMP)duo_touch_cancelled, "v@:@@");
        class_addMethod(sub, @selector(touchesMoved:withEvent:), (IMP)duo_touch_moved, "v@:@@");
        objc_registerClassPair(sub);
    }
    object_setClass(v, sub);
    v.superview.backgroundColor = UIColor.blackColor;
    NSLog(@"[DuoShim] pinned %@ at design size %@", NSStringFromClass(base), NSStringFromCGSize(z));
}

// v18: keep the window frame equal to the live scene geometry before the fit
// measures the room. A window attached after the scene geometry settled (e.g.
// the SDL window created at postFinishLaunch on a portrait inner display) never
// receives another didUpdateCoordinateSpace callback, so its landscape init
// frame would otherwise stay on a portrait scene and the picture gets clipped.
// Only writes when it actually differs, so after startup it is a no-op.
static void DuoSyncWindowToScene(UIWindow *w) {
    UIWindowScene *sc = nil;
    if ([w.windowScene isKindOfClass:UIWindowScene.class]) sc = (UIWindowScene *)w.windowScene;
    else sc = DuoCurrentScene();
    if (!sc) return;
    CGRect sb = sc.coordinateSpace.bounds;
    if (sb.size.width < 1 || sb.size.height < 1) return;
    CGRect wf = w.frame;
    if (wf.origin.x == sb.origin.x && wf.origin.y == sb.origin.y &&
        wf.size.width == sb.size.width && wf.size.height == sb.size.height) return;
    w.frame = sb;
    NSLog(@"[DuoShim] window frame %@ -> scene %@", NSStringFromCGRect(wf), NSStringFromCGRect(sb));
}

static void DuoFitWindow(UIWindow *w) {
    UIView *v = w.rootViewController.viewIfLoaded;
    if (!v || v.window != w) return;
    DuoPinIfNeeded(v);
    if (!objc_getAssociatedObject(v, kDesignKey)) return;
    DuoSyncWindowToScene(w);
    DuoApplyFit(v);
}

// ---- Touch state repair ---------------------------------------------------------------------
// SDL_uikitview (2.0.3) keeps the first finger's UITouch* in the ivar
// `leftFingerDown` (type @"UITouch") and only emits mouse down/up while it is
// non-NULL; it is cleared only in touchesEnded:/touchesCancelled:. SDL's
// SDL_SendMouseButton() in turn drops a press while its own buttonstate already
// has the button down. A touch that begins while the app is still launching
// and is then cancelled/lost by the system leaves BOTH stuck: no further mouse
// press is ever emitted and taps stay dead until the app is relaunched.
//
// We repair that state from the SDL view's own touch callbacks:
//   * before touchesBegan: if the stored finger is not genuinely held in this
//     event (absent, already ended/cancelled, or it IS the touch beginning
//     now), release SDL's button if stuck and clear the stored finger, so
//     SDL's touchesBegan emits a clean motion + press for this tap;
//   * after touchesEnded/Cancelled: same cleanup if a stored finger survived;
//   * the SDL globals live in the main executable at fixed offsets for this
//     build; the address is validated against the known prologue bytes of
//     SDL_SendMouseButton() first, otherwise only the ivar is cleared.
#define DUO_SDL_MOUSE        0x1004cd250UL   /* SDL_mouse (__bss)          */
#define DUO_SDL_FOCUS        0x40UL          /* SDL_Mouse.focus            */
#define DUO_SDL_BTNSTATE     0x60UL          /* SDL_Mouse.buttonstate      */
#define DUO_SDL_BUTTONS      0x70UL          /* SDL_Mouse.buttons          */
#define DUO_SDL_SEND_BUTTON  0x10021f740UL   /* SDL_SendMouseButton        */

static unsigned long gHealCount;
// v15 forwarding
static NSMutableSet *gFwdTouches;

static uintptr_t DuoSlide(void) {
    static uintptr_t slide;
    static int state = -1;
    if (state < 0) {
        slide = _dyld_get_image_vmaddr_slide(0);
        const unsigned char *code = (const unsigned char *)(slide + DUO_SDL_SEND_BUTTON);
        static const unsigned char sig[8] = { 0xfc, 0x6f, 0xba, 0xa9, 0xfa, 0x67, 0x01, 0xa9 };
        state = (code && memcmp(code, sig, 8) == 0) ? 1 : 0;
    }
    return state == 1 ? slide : 0;
}

static int DuoMouseButtonState(void) {
    uintptr_t s = DuoSlide();
    if (!s) return -1;
    return *(volatile int *)(s + DUO_SDL_MOUSE + DUO_SDL_BTNSTATE);
}


// Emit the missing mouse-up through SDL itself (so the game sees the release)
// and make sure SDL's buttonstate can no longer stay down.
static void DuoForceMouseUp(void) {
    uintptr_t s = DuoSlide();
    if (!s) return;
    volatile int *btn = (volatile int *)(s + DUO_SDL_MOUSE + DUO_SDL_BTNSTATE);
    if (!(*btn & 1)) return;
    void *buttons = *(void **)(s + DUO_SDL_MOUSE + DUO_SDL_BUTTONS);
    if (buttons) {
        typedef int (*DuoSendButtonFn)(void *, int, int, int);
        DuoSendButtonFn fn = (DuoSendButtonFn)(s + DUO_SDL_SEND_BUTTON);
        fn(NULL, -1, 0, 1);   /* SDL_SendMouseButton(NULL, -1, SDL_RELEASED, LEFT) */
    }
    *btn &= ~1;
}

// SDL_uikitview declares `UITouch *leftFingerDown` at offset 16 (type
// @"UITouch"). The ivar slot is read / cleared directly with ivar_getOffset
// and a raw pointer copy: object_getIvar crashes inside _class_lookUpIvar on
// iOS 27 when the view's isa is the runtime-allocated pinned subclass. The
// stored pointer is never dereferenced and never retained - only compared by
// value against the live touches of the current event.
static Ivar DuoFingerIvar(void) {
    static Ivar cached;
    static BOOL checked;
    if (checked) return cached;
    checked = YES;
    Class base = NSClassFromString(@"SDL_uikitview");
    if (base) {
        cached = class_getInstanceVariable(base, "leftFingerDown");
        if (!cached) {
            unsigned int n = 0;
            Ivar *list = class_copyIvarList(base, &n);
            for (unsigned int i = 0; i < n; i++) {
                const char *ty = ivar_getTypeEncoding(list[i]);
                if (ty && ty[0] == '@' && strstr(ty, "UITouch")) { cached = list[i]; break; }
            }
            free(list);
        }
    }
    return cached;
}

static BOOL DuoIsSDLView(UIView *v) {
    Class base = NSClassFromString(@"SDL_uikitview");
    return (base && v && [v isKindOfClass:base]) ? YES : NO;
}

static UIView *DuoSDLViewInTree(UIWindow *w) {
    UIView *v = w.rootViewController.viewIfLoaded;
    if (DuoIsSDLView(v)) return v;
    NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:w];
    NSUInteger guard = 0;
    while (q.count && guard++ < 256) {
        UIView *u = q[0];
        [q removeObjectAtIndex:0];
        if (u != w && DuoIsSDLView(u)) return u;
        [q addObjectsFromArray:u.subviews];
    }
    return nil;
}

static UIView *DuoSDLViewForWindow(UIWindow *w) {
    if (!w) return nil;
    UIView *v = DuoSDLViewInTree(w);
    if (v) return v;
    // Fallback: the SDL view may live in another window of the same scene.
    UIWindowScene *sc = DuoCurrentScene();
    if (sc) {
        for (UIWindow *x in sc.windows) {
            if (x == w) continue;
            v = DuoSDLViewInTree(x);
            if (v) return v;
        }
    }
    return nil;
}

static BOOL DuoIsSDLViewOrInside(UIView *hv) {
    for (UIView *v = hv; v; v = v.superview) {
        if (DuoIsSDLView(v)) return YES;
    }
    return NO;
}

// Raw value of SDL_uikitview.leftFingerDown, or NULL. Never dereferenced.
static void *DuoStoredFinger(UIView *v) {
    Ivar iv = DuoFingerIvar();
    if (!iv || !DuoIsSDLView(v)) return NULL;
    ptrdiff_t off = ivar_getOffset(iv);
    if (off <= 0) return NULL;
    void *p = NULL;
    memcpy(&p, (uint8_t *)(__bridge void *)v + off, sizeof p);
    return p;
}

static void DuoClearStoredFinger(UIView *v) {
    Ivar iv = DuoFingerIvar();
    if (!iv || !DuoIsSDLView(v)) return;
    ptrdiff_t off = ivar_getOffset(iv);
    if (off <= 0) return;
    void *p = NULL;
    memcpy((uint8_t *)(__bridge void *)v + off, &p, sizeof p);
}

// YES only when the stored finger is still genuinely held in this event.
static BOOL DuoFingerHeldInEvent(void *ff, UIEvent *event) {
    if (!ff) return NO;
    for (UITouch *t in event.allTouches) {
        if ((__bridge void *)t == ff) {
            UITouchPhase ph = t.phase;
            return ph == UITouchPhaseBegan || ph == UITouchPhaseMoved || ph == UITouchPhaseStationary;
        }
    }
    return NO;
}

// Make sure SDL has neither an orphaned press nor an orphaned stored finger.
static void DuoHealTouch(UIView *v, UIEvent *event) {
    void *ff = DuoStoredFinger(v);
    int btn = DuoMouseButtonState();
    BOOL stuck = (btn > 0) && ((btn & 1) != 0);
    if (ff && DuoFingerHeldInEvent(ff, event)) return;   /* genuine multi-touch */
    if (!ff && !stuck) return;
    if (stuck) DuoForceMouseUp();
    if (ff) DuoClearStoredFinger(v);
    gHealCount++;
    NSLog(@"[DuoShim] healed orphaned touch ff=%d btn=%d", ff != NULL ? 1 : 0, btn);
}

// ---- Deliver touches to the SDL view when UIKit's hit-test misses it -----------------------
// When the hit-test at the touch point does not land on (or inside) the SDL view,
// the touch phases are delivered to the SDL view directly; the touch stays
// forwarded for moved / ended / cancelled. Normal delivery is untouched.
static void DuoForwardTouches(UIWindow *w, UIEvent *event) {
    if (event.type != UIEventTypeTouches) return;
    UIView *sv = DuoSDLViewForWindow(w);
    if (!sv) return;
    NSMutableSet *began = nil, *moved = nil, *ended = nil, *cancelled = nil;
    for (UITouch *t in event.allTouches) {
        NSValue *key = [NSValue valueWithPointer:(__bridge void *)t];
        BOOL fwd = [gFwdTouches containsObject:key];
        UITouchPhase ph = t.phase;
        if (ph == UITouchPhaseBegan) {
            CGPoint p = [t locationInView:w];
            UIView *hv = [w hitTest:p withEvent:event];
            if (DuoIsSDLViewOrInside(hv)) {
                fwd = NO;
                [gFwdTouches removeObject:key];
            } else {
                fwd = YES;
                [gFwdTouches addObject:key];
            }
            if (fwd) { if (!began) began = [NSMutableSet set]; [began addObject:t]; }
        } else if (ph == UITouchPhaseMoved) {
            if (fwd) { if (!moved) moved = [NSMutableSet set]; [moved addObject:t]; }
        } else if (ph == UITouchPhaseEnded) {
            if (fwd) { if (!ended) ended = [NSMutableSet set]; [ended addObject:t]; }
            [gFwdTouches removeObject:key];
        } else if (ph == UITouchPhaseCancelled) {
            if (fwd) { if (!cancelled) cancelled = [NSMutableSet set]; [cancelled addObject:t]; }
            [gFwdTouches removeObject:key];
        }
    }
    if (began.count) [sv touchesBegan:began withEvent:event];
    if (moved.count) [sv touchesMoved:moved withEvent:event];
    if (ended.count) [sv touchesEnded:ended withEvent:event];
    if (cancelled.count) [sv touchesCancelled:cancelled withEvent:event];
}

// ---- SDL view touch overrides (installed on the pinned subclass) -----------------------------
static void duo_call_super_touch(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    struct objc_super sup = { self, class_getSuperclass(object_getClass(self)) };
    ((void (*)(struct objc_super *, SEL, NSSet *, UIEvent *))objc_msgSendSuper)(&sup, _cmd, touches, event);
}

static void duo_touch_began(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    DuoHealTouch(self, event);
    duo_call_super_touch(self, _cmd, touches, event);
}

static void duo_touch_ended(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    duo_call_super_touch(self, _cmd, touches, event);
    DuoHealTouch(self, event);
}

static void duo_touch_cancelled(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    duo_call_super_touch(self, _cmd, touches, event);
    DuoHealTouch(self, event);
}

static void duo_touch_moved(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    duo_call_super_touch(self, _cmd, touches, event);
}

static void DuoRefitAll(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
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
// Refresh the fit right before UIKit hit-tests a touch event, so a tap is
// never evaluated against geometry from before the last fold / rotation.
- (void)duo_sendEvent:(UIEvent *)event {
    DuoFitWindow(self);
    if (event.type == UIEventTypeTouches) {
        BOOL hadBegan = NO;
        for (UITouch *t in event.allTouches) {
            if (t.phase == UITouchPhaseBegan) { hadBegan = YES; break; }
        }
        if (hadBegan) {
            UIView *sv = DuoSDLViewForWindow(self);
            if (sv) DuoHealTouch(sv, event);
        }
        DuoForwardTouches(self, event);
    }
    [self duo_sendEvent:event];
}
@end

@interface DuoSceneDelegate : UIResponder <UIWindowSceneDelegate>
@end
@implementation DuoSceneDelegate
// Scene-level orientation declaration (iOS 16+). iOS 27 uses the scene delegate's
// answer for the outer display; the inner display may still rotate natively, which
// DuoApplyFit handles via rotate-to-fill.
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
    if (sb.size.width >= 1 && sb.size.height >= 1) {
        for (UIWindow *w in ws.windows) {
            CGRect wf = w.frame;
            if (wf.origin.x != sb.origin.x || wf.origin.y != sb.origin.y ||
                wf.size.width != sb.size.width || wf.size.height != sb.size.height)
                w.frame = sb;
            DuoFitWindow(w);
        }
    }
    DuoScheduleRefit();
}
@end

static void DuoSwizzle(Class c, SEL a, SEL b) {
    method_exchangeImplementations(class_getInstanceMethod(c, a), class_getInstanceMethod(c, b));
}

__attribute__((constructor)) static void DuoShimInit(void) {
    gPendingWindows = [NSHashTable weakObjectsHashTable];
    gFwdTouches = [NSMutableSet set];
    gLaunchTime = CFAbsoluteTimeGetCurrent();
    // v20: hold SDL_main until the UIScene connected (so UIScreen swizzles see the scene).
    Class sdlDel = NSClassFromString(@"SDLUIKitDelegate");
    if (sdlDel) {
        Method m = class_getInstanceMethod(sdlDel, sel_registerName("postFinishLaunch"));
        if (m) {
            gOrigPostFinish = method_getImplementation(m);
            method_setImplementation(m, (IMP)duo_post_finish_impl);
        }
    }
    // v20: capture the authoritative SDL logical view size at view creation.
    Class sdlView = NSClassFromString(@"SDL_uikitview");
    if (sdlView) {
        Method m = class_getInstanceMethod(sdlView, @selector(initWithFrame:));
        if (m) {
            gOrigSDLViewInit = method_getImplementation(m);
            method_setImplementation(m, (IMP)duo_sdlview_initWithFrame);
        }
    }
    DuoSwizzle(UIWindow.class, @selector(initWithFrame:), @selector(duo_initWithFrame:));
    DuoSwizzle(UIWindow.class, @selector(makeKeyAndVisible), @selector(duo_makeKeyAndVisible));
    DuoSwizzle(UIWindow.class, @selector(layoutSubviews), @selector(duo_layoutSubviews));
    DuoSwizzle(UIWindow.class, @selector(sendEvent:), @selector(duo_sendEvent:));
    DuoSwizzle(object_getClass(UIScreen.class), @selector(mainScreen), @selector(duo_mainScreen));
    DuoSwizzle(object_getClass(UIScreen.class), @selector(screens), @selector(duo_screens));
    DuoSwizzle(UIScreen.class, @selector(bounds), @selector(duo_bounds));
    DuoSwizzle(UIScreen.class, @selector(applicationFrame), @selector(duo_applicationFrame));
    DuoSwizzle(UIApplication.class, @selector(statusBarOrientation), @selector(duo_statusBarOrientation));
    NSLog(@"[DuoShim] loaded (rotate-to-fill v20)");
}
