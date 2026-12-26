// DuoShim (rotate-to-fill v28 final, release build: full-screen + rotation fix)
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
// v21 changes (v20: rotating the inner display while the game is running made
// touch completely dead (only restarting the game helped) and the picture
// sometimes misplaced; main menu / battle / city still had left/right bars):
//   * touch heal: SDL's stored leftFingerDown pointer is also cleared when the
//     same UITouch address re-appears in Began phase (UIKit recycles UITouch
//     objects; a touch that was cancelled by the rotation could otherwise make
//     SDL skip every later mouse-down forever).
//   * window/scene sync: every fit now re-attaches the window to a connected
//     scene if its windowScene went away, and didUpdateCoordinateSpace refits
//     again on the next runloop turn / after 0.15s so the final room wins.
//   * root-view geometry: DuoApplyFit measures the actual superview bounds;
//     the pinned subclass also guards setTransform: and layoutSubviews.
//   * SDL_uikitopenglview -layoutSubviews no longer rebuilds the renderbuffer
//     (updateFrame) when the drawable size did not change - rotation layout
//     passes used to delete/recreate the GL renderbuffer mid-game.
//   * diagnostics: small on-screen status strip + Documents/duoshim.log so
//     the runtime rotation failure can be observed directly.
//
// v22 changes (v21 observations from the field log + screenshots):
//   * v21 log showed the game runs a single SDL view at 951x669 and the
//     adventure map fills it, but the menu / town / battle screens are drawn
//     as a 1024x768 UI layer scaled to 0.9 (921.6 x 691.2) anchored top-left,
//     clipped at the bottom - and the map frame underneath shows through on
//     the right/bottom. Hypothesis: the game derives that UI scale from the
//     screen/window size it was given and its resolution "step" is 0.1
//     (669/768 = 0.871 -> 0.9; 951/1024 = 0.929 -> 0.9). If the canvas it
//     sees is >= 1024x768 it uses scale 1.0 and every screen fills it.
//     v22 therefore reports a 1024x768 (landscape, 4:3) UIScreen bounds to
//     SDL instead of the raw 951x669; the SDL view is created 1024x768 and
//     DuoApplyFit stretches it to the real 951x669 room (non-uniform kx/ky,
//     as v20 already did for other sizes). Overridable at runtime with
//     Documents/duo.cfg line "canvas=auto" or "canvas=WxH" (relaunch).
//   * rotation crash of geometry: v21 blindly copied scene.coordinateSpace
//     bounds into the window frame and measured the fit against the live
//     superview bounds. During a display rotation the scene briefly reports
//     a transient rect (v21 screenshot matches room = {0,198,951,471}), the
//     window was resized to it, the picture got squashed/shifted and touches
//     outside that rect never reached the window again (dead touch).
//     v22 validates scene bounds against the real (unswizzled) UIScreen size
//     (must be exactly the live screen, or the live screen rotated 90 deg,
//     origin 0,0); anything else is logged and ignored. Fits use the
//     validated scene rect, never raw superview bounds. A 1 s watchdog
//     refits, re-attaches the window to the live scene and keeps it key.
//   * lost touch-up: after the last finger of an event is lifted, if SDL
//     still holds a finger / mouse button after the event was processed, the
//     state is healed on the next runloop turn (only if no new touch event
//     arrived in between), so a cancelled/undelivered end can no longer glue
//     the input shut.
//   * HUD was invisible: DuoUpdateHud used DuoSDLViewForWindow() (which falls
//     back to OTHER windows of the scene), so it picked the first window of
//     the scene (not the game window). It now resolves the window by the SDL
//     view's own window, adds the label there, keeps it on top and refreshes
//     it from the watchdog too.
//   * the log is opened in append mode with a per-launch header, so a
//     relaunch no longer wipes the previous session.
//
// Build (iOS SDK 16.0+):
//   SDK=$(xcrun -sdk iphoneos --show-sdk-path)
//   xcrun -sdk iphoneos clang -arch arm64 -dynamiclib -fobjc-arc \
//     -isysroot "$SDK" -miphoneos-version-min=16.0 \
//     -install_name @executable_path/DuoShim.dylib \
//     -o DuoShim.dylib DuoShim_locked.m \
//     -framework UIKit -framework Foundation -framework CoreGraphics
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// v24 changes (revert of the v23 screen-size lock):
//   v23 locked the "base screen size" for the process lifetime and only
//   re-sampled it on scene connect / foreground. The field log shows that a
//   real fold / unfold between the inner (951x669) and outer (678x466) display
//   changes the scene coordinate space WITHOUT any scene lifecycle callback:
//     13.783  coordspace now=678x466   (fold)   -> v23 rejected it
//     33.498  coordspace now=951x669   (unfold) -> v23 rejected it
//     85.793  fold / 107.756 unfold             -> rejected again
//   So the window followed the new display (UIKit resizes it), while the SDL
//   view kept the old transform (e.g. window 951x669 but picture scaled to
//   678x466 in the top-left, or a 90-degree-rotated picture on the 678x466
//   window) until the screen was turned off/on and sceneDidBecomeActive
//   re-sampled the base.
//   The 78.724 event that motivated v23 was in fact a normal fold onto the
//   outer display (taps there reached SDL normally afterwards), not a bogus
//   size report. v24 therefore restores v22's live screen-size validation:
//   every scene rect is checked against the live -[UIScreen bounds] (both
//   orientations) so fold / unfold / rotation are followed immediately, while
//   transient rects ({0,198,...} origins, {469,669} startup shapes, etc.) are
//   still rejected. Everything else is unchanged from v22.
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// v24 final (release build):
//   Same behaviour as v22 / v24 (1024x768 UI canvas, validated scene rects,
//   live screen-size check, watchdog refit, touch heal, duo.cfg canvas=auto).
//   All field diagnostics are compiled OUT for the release:
//     * no on-screen status strip (HUD label is never created),
//     * no Documents/duoshim.log and no NSLog (DUO_DIAG 0),
//     * no diagnostic string formatting on the touch hot path.
//   To re-enable diagnostics for a debug build, set DUO_DIAG to 1 below.
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// v25 (release build):
//   Based on v24 final (same as v22 logic), only the inner-portrait geometry
//   changes:
//     * outer display (678x466): ALWAYS landscape, stretched to fill the
//       outer panel (if the system ever reports it portrait as 466x678, the
//       picture is rotated 90 deg and still fills the panel).
//     * inner display landscape (951x669): unchanged, normal landscape
//       stretch-fill.
//     * inner display portrait (669x951): the picture is vertical (rotated
//       90 deg like before) but is NOT stretched and does NOT fill the
//       screen: ONE uniform scale (aspect fit) centred in the room => 669 x
//       ~892 pt, ~30 pt black bars above and below. Taps on the bars are
//       ignored (not forwarded as out-of-bounds SDL touches).
//   Diagnostics stay compiled out (DUO_DIAG 0, no status strip, no log).
// ---------------------------------------------------------------------------
// v26 (release build):
//   Based on v25. ONLY the rotation direction for the inner display held
//   portrait (room 669x951) is flipped to the other 90-degree direction:
//     * v22/v24/v25 rotated the 1024x768 design 90 degrees clockwise
//       ({0, +s, -s, 0}); on the phone held upright that showed up rotated
//       by 180 degrees (the opposite landscape orientation).
//     * v26 rotates it 90 degrees counter-clockwise instead
//       ({0, -s, +s, 0}) - same uniform scale / aspect-fit (669x892, ~30 pt
//       black bars top+bottom), only the orientation is the other direction.
//     * Outer display (678x466) and inner display landscape (951x669) are
//       unchanged from v25.
//   Diagnostics stay compiled out (no status strip, no log).
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// v27 (release build):
//   Based on v26. ONLY the inner display held portrait (room 669x951) changes:
//     * v27 keeps the landscape picture UPRIGHT (no rotation at all) and
//       aspect-fits it with ONE uniform scale, centred:
//       1024x768 -> 669x501 pt, ~225 pt black bars above and below.
//       (The player holds the phone upright and reads the normal upright
//       landscape picture in the middle of the screen.)
//     * Taps on the black bars are ignored; taps on the picture work as
//       usual (UIKit converts them through the scale transform).
//     * Outer display (678x466): unchanged, always landscape fill.
//     * Inner display landscape (951x669): unchanged, full-screen stretch.
//   Diagnostics stay compiled out (no status strip, no log).
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// v28 (release build):
//   Based on v27 (inner-portrait upright aspect-fit 669x501 stays). Fixes the
//   inner portrait <-> landscape rotation switch:
//     * geometry writes run inside performWithoutAnimation and are committed
//       immediately with setNeedsLayout/layoutIfNeeded on the superview and
//       window (gInFit guards the nested callbacks);
//     * on a room (orientation/size) change the touch state is reset:
//       forwarding set cleared, orphaned SDL leftFingerDown cleared, stuck
//       mouse button released;
//     * extra delayed refits (0.35s / 0.9s) after every coordinate-space
//       change and scene activation, on top of the 0.5s / 1.5s ones.
//   Display rules unchanged: inner landscape fill, inner portrait upright
//   aspect-fit 669x501 centred (~225pt bars), outer display landscape fill.
//   Diagnostics stay compiled out.
// ---------------------------------------------------------------------------
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <string.h>
#import <stdio.h>
#import <stdarg.h>
#import <mach-o/dyld.h>
#import <math.h>

static void duo_touch_began(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void duo_touch_ended(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void duo_touch_cancelled(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void duo_touch_moved(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event);
static void DuoFitWindow(UIWindow *w);

static NSHashTable<UIWindow *> *gPendingWindows;
static UIWindowScene *gScene;
static const void *kCreateKey = &kCreateKey;   /* v20: size SDL passed to initWithFrame: */
static const void *kDrawableKey = &kDrawableKey; /* v21: size the renderbuffer was built for */

// ---- v21 diagnostics -------------------------------------------------------------------
static FILE *gLog;
static NSString *gLogPath;
static UILabel *gHud;
static CFAbsoluteTime gLaunchTime;
static unsigned long gTouchEvents, gTouchBegans, gFwdCount, gHealTotal, gFitCount, gCoordCount;
static int gLastHit;          /* 0 none, 1 SDL view, 2 window/other, 3 forwarded */
static int gFfFlag, gBtnState;
static NSString *gHudLastText;
static int gCanvasW, gCanvasH;        /* v22: canvas reported to SDL; 0 = real bounds */
static BOOL gCfgLoaded;
static unsigned long gTouchEventSeq;  /* v22: bumped for every touch event */
static BOOL gInHud;                   /* v22: reentrancy guard for DuoUpdateHud */
static long gLastLoggedOrientation;

// v24 final: release build turns diagnostics off. With DUO_DIAG 0 every
// DuoLog(...) call site compiles to ((void)0) -- arguments are NOT evaluated,
// so there is no NSLog, no file writing and no string formatting at all.
#define DUO_DIAG 0
#if DUO_DIAG
static void DuoLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[DuoShim] %@", msg);
    if (!gLog) {
        NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        if (dirs.count) {
            gLogPath = [dirs[0] stringByAppendingPathComponent:@"duoshim.log"];
            gLog = fopen(gLogPath.fileSystemRepresentation, "a");
        }
    }
    if (gLog) {
        NSString *line = [NSString stringWithFormat:@"%.3f %@\n", CFAbsoluteTimeGetCurrent() - gLaunchTime, msg];
        fputs(line.UTF8String, gLog);
        fflush(gLog);
    }
}
#else
#define DuoLog(...) ((void)0)
#endif

// Release marker kept in the binary so the dylib can always be identified.
static const char kDuoVersionMarker[] __attribute__((used)) = "rotate-to-fill v28 final (release)";

static UIView *DuoSDLViewForWindow(UIWindow *w);
static void DuoRefitAll(void);
static void DuoUpdateHud(void);

// v22: runtime override file Documents/duo.cfg (optional):
//   canvas=auto        use the real screen bounds for SDL (951x669)
//   canvas=1024x768    report this 4:3 canvas to SDL instead (default)
static void DuoLoadConfig(void) {
    if (gCfgLoaded) return;
    gCfgLoaded = YES;
    gCanvasW = 1024;
    gCanvasH = 768;
    NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (!dirs.count) return;
    NSString *p = [dirs[0] stringByAppendingPathComponent:@"duo.cfg"];
    NSString *txt = [NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil];
    if (txt.length == 0) return;
    NSCharacterSet *nl = [NSCharacterSet newlineCharacterSet];
    for (NSString *raw in [txt componentsSeparatedByCharactersInSet:nl]) {
        NSString *l = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![l hasPrefix:@"canvas="]) continue;
        NSString *v = [l substringFromIndex:7];
        if ([v isEqualToString:@"auto"]) {
            gCanvasW = 0;
            gCanvasH = 0;
        } else {
            NSArray<NSString *> *wh = [v componentsSeparatedByString:@"x"];
            if (wh.count == 2) {
                int w = [wh[0] intValue], h = [wh[1] intValue];
                if (w >= 320 && h >= 240) { gCanvasW = w; gCanvasH = h; }
            }
        }
    }
}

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

static void duo_post_finish_impl(id self, SEL _cmd) {
    if (gPostRan) return;
    if (!gScene && (CFAbsoluteTimeGetCurrent() - gLaunchTime) < 1.5) {
        if (!gPostPending) {
            gPostPending = YES;
            DuoLog(@"postFinishLaunch deferred until scene connects");
        }
        __weak id ws = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (gPostRan) return;
            id s = ws;
            if (!s) return;
            if (gScene || (CFAbsoluteTimeGetCurrent() - gLaunchTime) >= 1.5) {
                gPostRan = YES;
                gPostPending = NO;
                DuoLog(@"postFinishLaunch running (scene=%@)", gScene ? @"yes" : @"no");
                ((void (*)(id, SEL))gOrigPostFinish)(s, _cmd);
            } else {
                duo_post_finish_impl(s, _cmd);
            }
        });
        return;
    }
    gPostRan = YES;
    gPostPending = NO;
    DuoLog(@"postFinishLaunch running (scene=%@)", gScene ? @"yes" : @"no");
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
        DuoLog(@"SDL view %@ created %.0fx%.0f (scene=%@)", NSStringFromClass([v class]),
               f.size.width, f.size.height,
               gScene ? NSStringFromCGRect(gScene.coordinateSpace.bounds) : @"nil");
    }
    return v;
}

static void DuoAttach(UIWindow *w) {
    UIWindowScene *scene = DuoCurrentScene();
    if (!scene) { [gPendingWindows addObject:w]; return; }
    if (w.windowScene != scene) {
        w.windowScene = scene;
        DuoLog(@"attached window %@ frame=%@ scene=%@ screen=%@", NSStringFromClass(w.class),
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
    // v22: report the 1024x768 UI canvas instead of the raw 951x669 bounds
    // (see header). r above is always the real, unmodified screen bounds.
    if (gCanvasW >= 1 && gCanvasH >= 1) {
        return CGRectMake(0, 0, gCanvasW, gCanvasH);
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

// v22: the real (unswizzled) screen size, landscape-normalized. After the
// swizzle above, selector -duo_bounds holds the ORIGINAL -[UIScreen bounds]
// implementation, so calling it returns the true display bounds regardless of
// the canvas override.
static CGSize DuoRealScreenSize(void) {
    UIWindowScene *sc = DuoCurrentScene();
    UIScreen *scr = sc ? sc.screen : UIScreen.mainScreen;
    if (!scr) return CGSizeZero;
    CGRect r = [scr duo_bounds];
    if (r.size.width < r.size.height) { CGFloat t = r.size.width; r.size.width = r.size.height; r.size.height = t; }
    return r.size;
}

// v25: is the panel currently in use the OUTER display (678x466) rather than
// the inner one (951x669)? DuoRealScreenSize() is landscape-normalized.
static BOOL DuoIsOuterScreen(void) {
    CGSize real = DuoRealScreenSize();
    return fabs(real.width - 678.0) <= 4.0 && fabs(real.height - 466.0) <= 4.0;
}

// A scene coordinate space is only trusted when it is exactly the live screen
// (either orientation, origin 0,0). During a display rotation the system can
// report transient rects (e.g. {0,198,951,471}); those must never reach the
// window frame or the fit math.
static BOOL DuoValidSceneRect(CGRect r) {
    if (r.size.width < 1 || r.size.height < 1) return NO;
    if (r.origin.x != 0 || r.origin.y != 0) return NO;
    CGSize real = DuoRealScreenSize();
    if (real.width < 1 || real.height < 1) return YES;
    const CGFloat e = 2.0;
    BOOL same = fabs(r.size.width - real.width) <= e && fabs(r.size.height - real.height) <= e;
    BOOL swapped = fabs(r.size.width - real.height) <= e && fabs(r.size.height - real.width) <= e;
    return same || swapped;
}

// Validated room rect of the current scene; CGRectZero when the scene is
// missing or reports a transient shape.
static CGRect DuoSceneRoom(void) {
    UIWindowScene *sc = DuoCurrentScene();
    if (!sc) return CGRectZero;
    CGRect sb = sc.coordinateSpace.bounds;
    if (!DuoValidSceneRect(sb)) return CGRectZero;
    return sb;
}

// ---- Fold / unfold + rotate-to-fill --------------------------------------------------------
// The game picks its resolution once at startup and cannot re-layout. So its view keeps the
// size it started with (the landscape "design size") and is scaled/rotated to fill whatever
// space the window has now. UIKit converts touches through the transform automatically.
static BOOL gFitting;
static BOOL gInFit;
static CGSize gLastFitRoom;   /* v28: last room actually applied by DuoApplyFit */
static const void *kDesignKey = &kDesignKey;

static void DuoApplyFit(UIView *v) {
    if (gInFit) return;
    NSValue *d = objc_getAssociatedObject(v, kDesignKey);
    if (!d || !v.superview) return;
    UIWindow *win = v.window;
    if (!win) return;
    if (!v.userInteractionEnabled) v.userInteractionEnabled = YES;

    CGSize design = d.CGSizeValue;
    // v22: measure the room from the validated scene rect; fall back to the
    // superview only when there is no scene yet. If a scene exists but reports
    // a transient rect (display rotation in flight), keep the current
    // geometry until the real rect arrives.
    UIView *parent = v.superview;
    CGRect sceneRoom = DuoSceneRoom();
    CGSize room;
    CGPoint c;
    if (sceneRoom.size.width >= 1 && sceneRoom.size.height >= 1) {
        room = sceneRoom.size;
        c = CGPointMake(CGRectGetMidX(sceneRoom), CGRectGetMidY(sceneRoom));
    } else if (DuoCurrentScene() != nil) {
        return;
    } else {
        room = parent.bounds.size;
        c = CGPointMake(CGRectGetMidX(parent.bounds), CGRectGetMidY(parent.bounds));
    }
    if (design.width < 1 || design.height < 1 || room.width < 1 || room.height < 1) return;

    // Decide purely from the relationship between the design (what SDL actually
    // rendered) and the room (current window shape), so a portrait drawable is
    // NEVER stretched as if it were landscape:
    //   same orientation   -> independent X/Y scale, fills edge to edge
    //   opposite orientation -> rotate 90 degrees clockwise
    // v25:
    //   * outer display (678x466): ALWAYS landscape, filling the panel
    //     (rotated 90 and filled if it is ever reported portrait 466x678).
    //   * inner display held vertical (669x951): vertical picture, aspect fit
    //     with ONE uniform scale, centred -> ~30pt black bars top and bottom,
    //     no stretching, no full-screen expansion.
    //   * inner display landscape (951x669): unchanged stretch fill.
    BOOL designLandscape = design.width >= design.height;
    BOOL roomLandscape = room.width >= room.height;
    BOOL outer = DuoIsOuterScreen();
    CGAffineTransform t;
    if (designLandscape == roomLandscape) {
        t = (CGAffineTransform){ room.width / design.width, 0, 0, room.height / design.height, 0, 0 };
    } else if (outer) {
        // Outer panel: rotate 90 degrees clockwise, then fill the viewport:
        //   x' = -sx * y   (design height -> room width)
        //   y' =  sy * x   (design width  -> room height)
        CGFloat sx = room.width / design.height;
        CGFloat sy = room.height / design.width;
        t = (CGAffineTransform){ 0, sy, -sx, 0, 0, 0 };
    } else {
        // v27: inner display held vertical (room 669x951): do NOT rotate the
        // picture. Keep the normal upright landscape picture, uniformly
        // scaled down to fit the portrait room and centred:
        //   1024x768 -> 669x501 pt, ~225 pt black bars above and below.
        // Taps on the bars are rejected in DuoForwardTouches (locationInView:
        // falls outside the 1024x768 canvas).
        CGFloat s = MIN(room.width / design.width, room.height / design.height);
        t = (CGAffineTransform){ s, 0, 0, s, 0, 0 };
    }
    // (v22: centre c is computed above from the validated room)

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
        // v28: write + lay out with animations disabled so no rotation
        // residue / snapshot of the old geometry is left behind.
        [UIView performWithoutAnimation:^{
            v.transform = (CGAffineTransform){ 1, 0, 0, 1, 0, 0 };
            v.bounds = (CGRect){{0, 0}, design};
            v.center = c;
            v.transform = t;
            gFitting = NO;
            // gInFit is still YES so the nested DuoApplyFit calls are no-ops.
            if (parent) { [parent setNeedsLayout]; [parent layoutIfNeeded]; }
            if (win) { [win setNeedsLayout]; [win layoutIfNeeded]; }
        }];
        gInFit = NO;
        gLastFitRoom = room;
        gFitCount++;
        UIWindowScene *sc = DuoCurrentScene();
        DuoLog(@"fit #%lu room=%.0fx%.0f design=%.0fx%.0f %@ | scene=%@ o=%ld win=%@ sup=%@",
               gFitCount, room.width, room.height, design.width, design.height,
               designLandscape == roomLandscape ? @"SCALE" : @"ROT90",
               sc ? NSStringFromCGRect(sc.coordinateSpace.bounds) : @"nil",
               sc ? (long)sc.interfaceOrientation : 0L,
               NSStringFromCGRect(win.frame), NSStringFromCGRect(parent.bounds));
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
// v21: UIKit must not reset our transform either (e.g. during a scene
// rotation it lays the root view out again); keep the fit geometry.
static void duo_pinned_setTransform(UIView *self, SEL _cmd, CGAffineTransform t) {
    if (gFitting) { struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
        ((void (*)(struct objc_super *, SEL, CGAffineTransform))objc_msgSendSuper)(&sup, _cmd, t); return; }
    DuoApplyFit(self);
}
static void duo_pinned_layoutSubviews(UIView *self, SEL _cmd) {
    struct objc_super sup = {self, class_getSuperclass(object_getClass(self))};
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);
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
        class_addMethod(sub, @selector(setTransform:), (IMP)duo_pinned_setTransform, "v@:{CGAffineTransform=dddddd}");
        class_addMethod(sub, @selector(layoutSubviews), (IMP)duo_pinned_layoutSubviews, "v@:");
        class_addMethod(sub, @selector(touchesBegan:withEvent:), (IMP)duo_touch_began, "v@:@@");
        class_addMethod(sub, @selector(touchesEnded:withEvent:), (IMP)duo_touch_ended, "v@:@@");
        class_addMethod(sub, @selector(touchesCancelled:withEvent:), (IMP)duo_touch_cancelled, "v@:@@");
        class_addMethod(sub, @selector(touchesMoved:withEvent:), (IMP)duo_touch_moved, "v@:@@");
        objc_registerClassPair(sub);
    }
    object_setClass(v, sub);
    v.superview.backgroundColor = UIColor.blackColor;
    DuoLog(@"pinned %@ design=%@ creation=%@ win=%@ super=%@", NSStringFromClass(base),
           NSStringFromCGSize(z),
           cv ? NSStringFromCGSize(cv.CGSizeValue) : @"nil",
           NSStringFromCGRect(v.window.frame), NSStringFromClass(v.superview.class));
}

// v18: keep the window frame equal to the live scene geometry before the fit
// measures the room. A window attached after the scene geometry settled (e.g.
// the SDL window created at postFinishLaunch on a portrait inner display) never
// receives another didUpdateCoordinateSpace callback, so its landscape init
// frame would otherwise stay on a portrait scene and the picture gets clipped.
// Only writes when it actually differs, so after startup it is a no-op.
// v21: if the window's scene is gone (or was never set), bind it to the
// connected scene again - otherwise the window sits on a dead scene: touches
// stop arriving and the picture is not laid out on the live display.
static void DuoEnsureScene(UIWindow *w) {
    if (!w) return;
    UIApplication *app = UIApplication.sharedApplication;
    UIScene *cur = w.windowScene;
    if (cur && [app.connectedScenes containsObject:cur]) return;
    UIWindowScene *sc = DuoCurrentScene();
    if (!sc) return;
    w.windowScene = sc;
    DuoLog(@"window re-attached to scene %@ (old=%@)", NSStringFromCGRect(sc.coordinateSpace.bounds),
           cur ? NSStringFromClass(cur.class) : @"nil");
}

static BOOL gWarnedBadScene;

static void DuoSyncWindowToScene(UIWindow *w) {
    DuoEnsureScene(w);
    UIWindowScene *sc = nil;
    if ([w.windowScene isKindOfClass:UIWindowScene.class]) sc = (UIWindowScene *)w.windowScene;
    else sc = DuoCurrentScene();
    if (!sc) return;
    CGRect sb = sc.coordinateSpace.bounds;
    if (!DuoValidSceneRect(sb)) {
        // v22: transient / bogus scene rect during a display rotation - never
        // copy it into the window (that used to squash the picture and kill
        // touch delivery outside the shrunken rect).
        if (!gWarnedBadScene) {
            gWarnedBadScene = YES;
            DuoLog(@"ignored transient scene rect %@ (real=%.0fx%.0f)", NSStringFromCGRect(sb),
                   DuoRealScreenSize().width, DuoRealScreenSize().height);
        }
        return;
    }
    gWarnedBadScene = NO;
    CGRect wf = w.frame;
    if (wf.origin.x == sb.origin.x && wf.origin.y == sb.origin.y &&
        wf.size.width == sb.size.width && wf.size.height == sb.size.height) return;
    w.frame = sb;
    DuoLog(@"window frame %@ -> scene %@", NSStringFromCGRect(wf), NSStringFromCGRect(sb));
}

static void DuoFitWindow(UIWindow *w) {
    DuoEnsureScene(w);
    UIView *v = w.rootViewController.viewIfLoaded;
    if (!v || v.window != w) { DuoUpdateHud(); return; }
    DuoPinIfNeeded(v);
    if (!objc_getAssociatedObject(v, kDesignKey)) { DuoUpdateHud(); return; }
    DuoSyncWindowToScene(w);
    DuoApplyFit(v);
    DuoUpdateHud();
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
// v21: a touch that appears in Began phase can never be the previously held
// finger - if the stored pointer equals it, UIKit recycled the UITouch object
// while SDL still held a stale pointer (touch cancelled by a rotation). That
// must be healed, otherwise SDL skips mouse-down for every later tap forever.
static BOOL DuoFingerHeldInEvent(void *ff, UIEvent *event) {
    if (!ff) return NO;
    for (UITouch *t in event.allTouches) {
        if ((__bridge void *)t == ff) {
            UITouchPhase ph = t.phase;
            return ph == UITouchPhaseMoved || ph == UITouchPhaseStationary;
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
    gHealTotal++;
    DuoLog(@"healed orphaned touch ff=%d btn=%d", ff != NULL ? 1 : 0, btn);
}

// v28: after an orientation / room change the fingers held before it are gone
// (UIKit cancels them during rotation). Clear our forwarding bookkeeping and
// any orphaned SDL press so the very next tap starts from a clean state.
static void DuoResetTouchState(void) {
    if (gFwdTouches) [gFwdTouches removeAllObjects];
    UIWindowScene *sc = DuoCurrentScene();
    if (sc) {
        for (UIWindow *w in sc.windows) {
            UIView *sv = DuoSDLViewInTree(w);
            if (sv) DuoClearStoredFinger(sv);
        }
    }
    DuoForceMouseUp();
    gHealTotal++;
}

// v22: after the last finger of a touch event is lifted, SDL must hold neither
// a stored finger nor a pressed mouse button. If it still does (the matching
// end was cancelled by the system / a display rotation / never delivered),
// release it on the next runloop turn - but only when no new touch event
// arrived in between, so a fresh touch that already re-armed SDL is untouched.
static void DuoHealIdle(UIView *v) {
    if (!v) return;
    unsigned long seq = gTouchEventSeq;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gTouchEventSeq != seq) return;
        UIView *cur = v;
        if (!cur || !DuoIsSDLView(cur)) return;
        void *ff = DuoStoredFinger(cur);
        int btn = DuoMouseButtonState();
        BOOL stuck = (btn > 0) && ((btn & 1) != 0);
        if (!ff && !stuck) return;
        if (stuck) DuoForceMouseUp();
        if (ff) DuoClearStoredFinger(cur);
        gHealTotal++;
        DuoLog(@"idle heal after last finger up ff=%d btn=%d", ff != NULL ? 1 : 0, btn);
    });
}

// ---- Deliver touches to the SDL view when UIKit's hit-test misses it -----------------------
// When the hit-test at the touch point does not land on (or inside) the SDL view,
// the touch phases are delivered to the SDL view directly; the touch stays
// forwarded for moved / ended / cancelled. Normal delivery is untouched.
static void DuoForwardTouches(UIWindow *w, UIEvent *event) {
    if (event.type != UIEventTypeTouches) return;
    UIView *sv = DuoSDLViewForWindow(w);
    if (!sv) {
        for (UITouch *t in event.allTouches) {
            if (t.phase == UITouchPhaseBegan) DuoLog(@"touch began but NO SDL view in window");
        }
        return;
    }
    NSMutableSet *began = nil, *moved = nil, *ended = nil, *cancelled = nil;
    BOOL anyDown = NO;
    for (UITouch *t in event.allTouches) {
        NSValue *key = [NSValue valueWithPointer:(__bridge void *)t];
        BOOL fwd = [gFwdTouches containsObject:key];
        UITouchPhase ph = t.phase;
        if (ph != UITouchPhaseEnded && ph != UITouchPhaseCancelled) anyDown = YES;
        if (ph == UITouchPhaseBegan) {
            CGPoint p = [t locationInView:w];
            UIView *hv = [w hitTest:p withEvent:event];
            gTouchBegans++;
            if (DuoIsSDLViewOrInside(hv)) {
                fwd = NO;
                gLastHit = 1;
                [gFwdTouches removeObject:key];
            } else {
                // v25: if the point is outside the SDL view itself (e.g. the
                // black letterbox bar above/below the vertical picture on the
                // inner display in portrait), ignore it instead of forwarding
                // an out-of-bounds touch to SDL.
                CGPoint lp = [t locationInView:sv];
                CGSize vsz = sv.bounds.size;
                BOOL inView = (lp.x >= 0 && lp.y >= 0 && lp.x <= vsz.width && lp.y <= vsz.height);
                if (!inView) {
                    fwd = NO;
                    gLastHit = 0;
                    [gFwdTouches removeObject:key];
                } else {
                    fwd = YES;
                    gLastHit = (hv == w) ? 2 : 3;
                    gFwdCount++;
                    [gFwdTouches addObject:key];
                }
            }
            if (fwd) { if (!began) began = [NSMutableSet set]; [began addObject:t]; }
            DuoLog(@"touch began @%.0f,%.0f hit=%@ fwd=%d ff=%d btn=%d | scene=%@ o=%ld win=%@ vframe=%@ vb=%.0fx%.0f vc=%.0f,%.0f vT=%.2f,%.2f,%.2f,%.2f",
                   p.x, p.y, hv ? NSStringFromClass(hv.class) : @"nil", fwd,
                   gFfFlag, gBtnState,
                   gScene ? NSStringFromCGRect(gScene.coordinateSpace.bounds) : @"nil",
                   gScene ? (long)gScene.interfaceOrientation : 0L,
                   NSStringFromCGRect(w.frame), w.rootViewController.viewIfLoaded ? NSStringFromCGRect(w.rootViewController.viewIfLoaded.frame) : @"nil",
                   sv.bounds.size.width, sv.bounds.size.height, sv.center.x, sv.center.y,
                   sv.transform.a, sv.transform.b, sv.transform.c, sv.transform.d);
        } else if (ph == UITouchPhaseMoved) {
            if (fwd) { if (!moved) moved = [NSMutableSet set]; [moved addObject:t]; }
        } else if (ph == UITouchPhaseEnded) {
            if (fwd) { if (!ended) ended = [NSMutableSet set]; [ended addObject:t]; }
            [gFwdTouches removeObject:key];
            DuoLog(@"touch ended (%@) ff=%d btn=%d", fwd ? @"fwd" : @"normal", gFfFlag, gBtnState);
        } else if (ph == UITouchPhaseCancelled) {
            if (fwd) { if (!cancelled) cancelled = [NSMutableSet set]; [cancelled addObject:t]; }
            [gFwdTouches removeObject:key];
            DuoLog(@"touch cancelled (%@) ff=%d btn=%d", fwd ? @"fwd" : @"normal", gFfFlag, gBtnState);
        }
    }
    if (began.count) [sv touchesBegan:began withEvent:event];
    if (moved.count) [sv touchesMoved:moved withEvent:event];
    if (ended.count) [sv touchesEnded:ended withEvent:event];
    if (cancelled.count) [sv touchesCancelled:cancelled withEvent:event];
    if (!anyDown) DuoHealIdle(sv);
}

// ---- SDL view touch overrides (installed on the pinned subclass) -----------------------------
static void duo_call_super_touch(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    struct objc_super sup = { self, class_getSuperclass(object_getClass(self)) };
    ((void (*)(struct objc_super *, SEL, NSSet *, UIEvent *))objc_msgSendSuper)(&sup, _cmd, touches, event);
}

static void duo_touch_began(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    DuoHealTouch(self, event);
    DuoLog(@"SDL view touchesBegan n=%lu ff=%d btn=%d", (unsigned long)touches.count, gFfFlag, gBtnState);
    duo_call_super_touch(self, _cmd, touches, event);
}

static void duo_touch_ended(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    duo_call_super_touch(self, _cmd, touches, event);
    DuoLog(@"SDL view touchesEnded n=%lu", (unsigned long)touches.count);
    DuoHealTouch(self, event);
}

static void duo_touch_cancelled(UIView *self, SEL _cmd, NSSet *touches, UIEvent *event) {
    duo_call_super_touch(self, _cmd, touches, event);
    DuoLog(@"SDL view touchesCancelled n=%lu", (unsigned long)touches.count);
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
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DuoRefitAll();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DuoRefitAll();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DuoRefitAll();
    });
}

// ---- v21 on-screen diagnostics ------------------------------------------------------------
static NSString *DuoGeomString(void) {
    UIWindowScene *sc = DuoCurrentScene();
    UIWindow *w = nil;
    UIView *v = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *x in ((UIWindowScene *)s).windows) {
            if (DuoSDLViewInTree(x)) { w = x; break; }
        }
        if (w) break;
    }
    if (!w && sc) w = sc.windows.firstObject;
    if (w) v = DuoSDLViewInTree(w);
    CGRect sb = sc ? sc.coordinateSpace.bounds : CGRectZero;
    UIInterfaceOrientation io = sc ? sc.interfaceOrientation : 0;
    NSMutableString *s = [NSMutableString stringWithFormat:@"v28 S%.0fx%.0f o%ld W%.0f,%.0f,%.0fx%.0f C%d,%d",
                          sb.size.width, sb.size.height, (long)io,
                          w ? w.frame.origin.x : -1.0, w ? w.frame.origin.y : -1.0,
                          w ? w.frame.size.width : -1.0, w ? w.frame.size.height : -1.0,
                          gCanvasW, gCanvasH];
    if (v) {
        NSValue *d = objc_getAssociatedObject(v, kDesignKey);
        CGSize dz = d ? d.CGSizeValue : CGSizeZero;
        BOOL dl = dz.width >= dz.height;
        BOOL rl = w ? (w.bounds.size.width >= w.bounds.size.height) : YES;
        [s appendFormat:@" V%.0fx%.0f c%.0f,%.0f T%.2f,%.2f,%.2f,%.2f D%.0fx%.0f %@",
         v.bounds.size.width, v.bounds.size.height, v.center.x, v.center.y,
         v.transform.a, v.transform.b, v.transform.c, v.transform.d,
         dz.width, dz.height, (dl == rl) ? @"SC" : @"R9"];
    } else {
        [s appendString:@" V-"];
    }
    return s;
}

static void DuoUpdateHud(void) {
    // v24 final: no on-screen status strip in the release build.
    (void)gInHud;
    (void)gHud;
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
        gTouchEvents++;
        gTouchEventSeq++;
        UIView *svAll = DuoSDLViewForWindow(self);
        if (svAll) {
            gFfFlag = DuoFingerIvar() && DuoStoredFinger(svAll) ? 1 : 0;
        }
        gBtnState = DuoMouseButtonState();
        BOOL hadBegan = NO;
        for (UITouch *t in event.allTouches) {
            if (t.phase == UITouchPhaseBegan) { hadBegan = YES; break; }
        }
        if (hadBegan) {
            if (svAll) DuoHealTouch(svAll, event);
        }
        DuoForwardTouches(self, event);
        DuoUpdateHud();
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
    DuoLog(@"scene connected bounds=%@ screen=%@ scale=%.1f o=%ld",
           NSStringFromCGRect(gScene.coordinateSpace.bounds),
           NSStringFromCGRect(gScene.screen.bounds), gScene.screen.scale,
           (long)gScene.interfaceOrientation);
    for (UIWindow *w in gPendingWindows.allObjects) {
        BOOL wasHidden = w.hidden;
        DuoAttach(w);
        if (!wasHidden) [w duo_makeKeyAndVisible];
    }
    [gPendingWindows removeAllObjects];
    // v21: if a new scene appeared (display switch), pull any window whose scene
    // is no longer connected onto this one and refit everything.
    DuoRefitAll();
    dispatch_async(dispatch_get_main_queue(), ^{ DuoRefitAll(); });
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
- (void)sceneDidBecomeActive:(UIScene *)s {
    DuoLog(@"sceneDidBecomeActive bounds=%@",
           [s isKindOfClass:UIWindowScene.class] ? NSStringFromCGRect(((UIWindowScene *)s).coordinateSpace.bounds) : @"n/a");
    [self forward:@selector(applicationDidBecomeActive:)];
    DuoRefitAll();
    DuoScheduleRefit();
}
- (void)sceneWillResignActive:(UIScene *)s {
    DuoLog(@"sceneWillResignActive");
    [self forward:@selector(applicationWillResignActive:)];
}
- (void)sceneDidEnterBackground:(UIScene *)s {
    DuoLog(@"sceneDidEnterBackground");
    [self forward:@selector(applicationDidEnterBackground:)];
}
- (void)sceneWillEnterForeground:(UIScene *)s {
    DuoLog(@"sceneWillEnterForeground");
    [self forward:@selector(applicationWillEnterForeground:)];
    DuoRefitAll();
    DuoScheduleRefit();
}
- (void)sceneDidDisconnect:(UIScene *)s {
    DuoLog(@"sceneDidDisconnect %@", NSStringFromClass(s.class));
}
- (void)windowScene:(UIWindowScene *)ws didUpdateCoordinateSpace:(id<UICoordinateSpace>)prev
        interfaceOrientation:(UIInterfaceOrientation)o traitCollection:(UITraitCollection *)t {
    gCoordCount++;
    CGRect sb = ws.coordinateSpace.bounds;
    CGSize real = DuoRealScreenSize();
    BOOL ok = DuoValidSceneRect(sb);
    DuoLog(@"coordspace #%lu prev=%@ now=%@ o=%ld real=%.0fx%.0f valid=%d windows=%lu", gCoordCount,
           prev ? NSStringFromCGRect(prev.bounds) : @"nil", NSStringFromCGRect(sb), (long)o,
           real.width, real.height, ok ? 1 : 0, (unsigned long)ws.windows.count);
    gLastLoggedOrientation = (long)o;
    BOOL roomChanged = ok && (fabs(sb.size.width - gLastFitRoom.width) > 2.0 ||
                              fabs(sb.size.height - gLastFitRoom.height) > 2.0);
    if (ok) {
        [UIView performWithoutAnimation:^{
            for (UIWindow *w in ws.windows) {
                // v22: only use the validated rect; DuoFitWindow re-syncs + refits.
                DuoFitWindow(w);
            }
        }];
        if (roomChanged) {
            // v28: clean up the input state left over from the old orientation
            // and force UIKit to lay the windows out in the new room without
            // any rotation-residue snapshot.
            DuoResetTouchState();
            [UIView performWithoutAnimation:^{
                for (UIWindow *w in ws.windows) {
                    [w setNeedsLayout];
                    [w layoutIfNeeded];
                }
            }];
        }
    }
    // v21/v22: UIKit may still be finishing its own layout/animation when this
    // callback fires; refit again on the next runloop turn and shortly after,
    // so the last geometry write always reflects the final room.
    dispatch_async(dispatch_get_main_queue(), ^{ DuoRefitAll(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DuoRefitAll();
        DuoLog(@"post-rotation refit done | %@", DuoGeomString());
    });
    DuoScheduleRefit();
}
@end

static void DuoSwizzle(Class c, SEL a, SEL b) {
    method_exchangeImplementations(class_getInstanceMethod(c, a), class_getInstanceMethod(c, b));
}

// v21: SDL_uikitopenglview -layoutSubviews does [EAGLContext setCurrentContext:]
// followed by [self updateFrame], which deletes and recreates the GL
// renderbuffer from the CAEAGLLayer. UIKit runs layout passes on the root view
// whenever the scene rotates; rebuilding the renderbuffer while the game is
// rendering is pointless here (our pinned view's bounds - and therefore the
// drawable size - never change) and a likely source of the scrambled picture.
// Only call into SDL when the drawable size actually differs from the size the
// buffers were built for.
static IMP gOrigGLViewLayout;
static void duo_glview_layoutSubviews(UIView *self, SEL _cmd) {
    CGSize now = self.bounds.size;
    NSValue *last = objc_getAssociatedObject(self, kDrawableKey);
    if (last && CGSizeEqualToSize(last.CGSizeValue, now)) {
        return;
    }
    DuoLog(@"GL view layout: drawable %.0fx%.0f -> build", now.width, now.height);
    ((void (*)(id, SEL))gOrigGLViewLayout)(self, _cmd);
    objc_setAssociatedObject(self, kDrawableKey, [NSValue valueWithCGSize:now], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// v22: once per second: refit against the validated room, keep the game
// window attached to the live scene and key, refresh the HUD. Self-heals any
// state that a cancelled/undelivered rotation callback left behind.
static void DuoTick(void) {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    UIWindowScene *sc = DuoCurrentScene();
    if (sc && (long)sc.interfaceOrientation != gLastLoggedOrientation) {
        gLastLoggedOrientation = (long)sc.interfaceOrientation;
        DuoLog(@"tick: interfaceOrientation -> %ld (scene=%@ real=%.0fx%.0f)",
               gLastLoggedOrientation, NSStringFromCGRect(sc.coordinateSpace.bounds),
               DuoRealScreenSize().width, DuoRealScreenSize().height);
    }
    DuoRefitAll();
    if (sc) {
        for (UIWindow *w in sc.windows) {
            UIView *sv = DuoSDLViewInTree(w);
            if (!sv) continue;
            if (w.windowScene != sc) {
                w.windowScene = sc;
                DuoLog(@"tick: game window re-attached to live scene");
                DuoSyncWindowToScene(w);
            }
            if (!w.isHidden && !w.isKeyWindow && sc.keyWindow == nil) {
                [w makeKeyWindow];
                DuoLog(@"tick: game window re-keyed (no key window)");
            }
            DuoUpdateHud();
            break;
        }
    }
}

__attribute__((constructor)) static void DuoShimInit(void) {
    gPendingWindows = [NSHashTable weakObjectsHashTable];
    gFwdTouches = [NSMutableSet set];
    gLaunchTime = CFAbsoluteTimeGetCurrent();
    DuoLoadConfig();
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
    // v21: avoid needless renderbuffer rebuilds in -[SDL_uikitopenglview layoutSubviews].
    Class glView = NSClassFromString(@"SDL_uikitopenglview");
    if (glView) {
        Method m = class_getInstanceMethod(glView, @selector(layoutSubviews));
        if (m) {
            gOrigGLViewLayout = method_getImplementation(m);
            method_setImplementation(m, (IMP)duo_glview_layoutSubviews);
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
    DuoLog(@"===== loaded (rotate-to-fill v28 final) canvas=%dx%d =====", gCanvasW, gCanvasH);
    static dispatch_source_t watchdog;
    watchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (watchdog) {
        dispatch_source_set_timer(watchdog, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                                  (int64_t)(1.0 * NSEC_PER_SEC), (int64_t)(100 * NSEC_PER_MSEC));
        dispatch_source_set_event_handler(watchdog, ^{ DuoTick(); });
        dispatch_resume(watchdog);
    }
}
