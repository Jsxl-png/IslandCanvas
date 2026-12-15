// Authorized source port of NotificationIconFlight by saoqiang.
// Not licensed or relicensed as MIT; see ThirdParty/NotificationIconFlight/NOTICE.md.
// The dispatcher posts the notification before forwarding it to the renderer.
// The preference, overlay, deduplication and all animation work live on the main queue.

FUNC initializer
    ldr x0,.Lslot__dispatch_main_q
    mov x1,#0
    CALLBACK x2,boot
    brcall dispatch_async_f

FUNC boot
    ENTER
    CALL ICNIFTargetAllowed
    cbz w0,.LbootDone
    LOAD x9,booted
    cbnz x9,.LbootDone
    mov x9,#1
    SAVE booted,x9

    STR com.jsxl.islandcanvas.notificationflight/changed
    CALLBACK x1,preferencesNotice
    bl .LobserveDarwin
    STR com.apple.springboard.lockstate
    CALLBACK x1,screenNotice
    bl .LobserveDarwin
    bl .LrefreshPreferences
.LbootDone:
    LEAVE

FUNC observeDarwin
    ENTER
    mov x19,x0
    mov x20,x1
    CALL CFNotificationCenterGetDarwinNotifyCenter
    adr x1,.Lvar_booted
    mov x2,x20
    mov x3,x19
    mov x4,#0
    mov x5,#4
    CALL CFNotificationCenterAddObserver
    LEAVE

FUNC preferencesNotice
    ldr x0,.Lslot__dispatch_main_q
    mov x1,#0
    CALLBACK x2,refreshPreferences
    brcall dispatch_async_f

FUNC screenNotice
    ldr x0,.Lslot__dispatch_main_q
    mov x1,#0
    CALLBACK x2,screenChanged
    brcall dispatch_async_f

FUNC screenChanged
    ENTER
    bl .LscreenOn
    cbnz w0,.LscreenStable
    bl .LhideOverlay
.LscreenStable:
    LEAVE

FUNC refreshPreferences
    ENTER
    sub sp,sp,#16
    STR com.jsxl.islandcanvas.notificationflight
    mov x19,x0
    CALL CFPreferencesAppSynchronize
    cbnz w0,.LreadPreferences
    SAVE enabled,xzr
    SAVE danmuEnabled,xzr
    SAVE islandEnabled,xzr
    b .Ldisabled
.LreadPreferences:
    STR Enabled
    mov x1,x19
    mov x2,#0
    CALL CFPreferencesGetAppBooleanValue
    and w9,w0,#1
    SAVE danmuEnabled,x9
    STR IslandEnabled
    mov x1,x19
    mov x2,sp
    strb wzr,[sp]
    CALL CFPreferencesGetAppBooleanValue
    ldrb w10,[sp]
    cbnz w10,.LislandPreferenceRead
    mov w0,#0
.LislandPreferenceRead:
    and w0,w0,#1
    SAVE islandEnabled,x0
    LOAD x9,danmuEnabled
    LOAD x10,islandEnabled
    orr x9,x9,x10
    adr x15,.Lvar_enabled
    stlr x9,[x15]
    STR FlightTrailEnabledV3
    mov x1,x19
    mov x2,sp
    strb wzr,[sp]
    CALL CFPreferencesGetAppBooleanValue
    ldrb w10,[sp]
    cbnz w10,.LparticlePreferenceRead
    mov w0,#0
.LparticlePreferenceRead:
    and w0,w0,#1
    SAVE particleEnabled,x0
    LOAD x9,enabled
    cbz x9,.Ldisabled
    STR FlightCount
    mov x1,x19
    mov x2,#0
    CALL CFPreferencesGetAppIntegerValue
    cmp x0,#1
    b.lo .LinvalidCount
    cmp x0,#10
    b.ls .LvalidCount
.LinvalidCount:
    mov x0,#3
.LvalidCount:
    SAVE flightCount,x0
    LOAD x9,original
    cbnz x9,.LpreferencesDone
    LOAD x9,recentIDs
    cbnz x9,.LtryInstall
    CLASS NSMutableOrderedSet
    SEND new
    SAVE recentIDs,x0
    bl .LprepareCurves
.LtryInstall:
    SAVE retryCount,xzr
    bl .LinstallWhenReady
    b .LpreferencesDone
.Ldisabled:
    LOAD x0,recentIDs
    SEND removeAllObjects
    bl .LhideOverlay
.LpreferencesDone:
    add sp,sp,#16
    LEAVE

// SpringBoard can finish loading NotificationCenter after the dylib initializer.
FUNC installWhenReady
    ENTER
    LOAD x9,enabled
    cbz x9,.LinstallDone
    LOAD x9,original
    cbnz x9,.LinstallDone
    bl .LinstallHook
    LOAD x9,original
    cbnz x9,.LinstallDone
    LOAD x9,retryCount
    add x9,x9,#1
    SAVE retryCount,x9
    cmp x9,#15
    b.hs .LinstallDone
    mov x0,#0
    movz x1,#0xca00
    movk x1,#0x3b9a,lsl #16
    CALL dispatch_time
    ldr x1,.Lslot__dispatch_main_q
    mov x2,#0
    CALLBACK x3,installWhenReady
    CALL dispatch_after_f
.LinstallDone:
    LEAVE

// The primary entry point receives new notifications. Use the list insertion
// entry point from the original tweak only when the dispatcher is unavailable.
FUNC installHook
    ENTER
    CALL ICNIFTargetAllowed
    cbz w0,.LhookDone
    CLASS NCNotificationDispatcher
    mov x19,x0
    SEL x20,postNotificationWithRequest:
    bl .LcompatibleMethod
    cbnz x0,.LreplaceMethod
    CLASS NCNotificationStructuredListViewController
    mov x19,x0
    SEL x20,insertNotificationRequest:
    bl .LcompatibleMethod
    cbz x0,.LhookDone
.LreplaceMethod:
    // Bridge copies an inherited method onto this exact class, then uses
    // MSHookMessageEx to obtain the previous link (never mutates a superclass).
    mov x0,x19
    mov x1,x20
    CALLBACK x2,observeAlert
    adr x3,.Lvar_original
    CALL ICNIFInstallHook
.LhookDone:
    LEAVE

// Only wrap the one-object-argument ABI with a void, boolean or object result.
FUNC compatibleMethod
    ENTER
    mov x0,x19
    mov x1,x20
    CALL class_getInstanceMethod
    mov x21,x0
    cbz x0,.LmethodRejected
    CALL method_getNumberOfArguments
    cmp w0,#3
    b.ne .LmethodRejected
    mov x0,x21
    CALL method_getTypeEncoding
    cbz x0,.LmethodRejected
    ldrb w9,[x0]
    cmp w9,#'v'
    b.eq .LmethodAccepted
    cmp w9,#'B'
    b.eq .LmethodAccepted
    cmp w9,#'c'
    b.eq .LmethodAccepted
    cmp w9,#'@'
    b.ne .LmethodRejected
.LmethodAccepted:
    sub sp,sp,#16
    str xzr,[sp]
    mov x0,x21
    mov w1,#2
    mov x2,sp
    mov x3,#16
    CALL method_getArgumentType
    ldrb w9,[sp]
    add sp,sp,#16
    cmp w9,#'@'
    csel x0,x21,xzr,eq
    LEAVE
.LmethodRejected:
    mov x0,#0
    LEAVE

FUNC observeAlert
    adr x15,.Lvar_enabled
    ldar x9,[x15]
    cbz x9,.LforwardAlert
    cbz x2,.LforwardAlert
    ENTER
    mov x21,x0
    mov x22,x1
    mov x0,x2
    CALL objc_retain
    mov x19,x0
    mov x2,x19
    mov x0,x21
    mov x1,x22
    LOAD x16,original
    CALLIMP x16
    mov x20,x0
    ldr x0,.Lslot__dispatch_main_q
    mov x1,x19
    CALLBACK x2,notificationVisuals
    CALL dispatch_async_f
    mov x0,x20
    LEAVE
.LforwardAlert:
    LOAD x16,original
    JUMPIMP x16

FUNC notificationVisuals
    ENTER
    mov x19,x0
    LOAD x9,enabled
    cbz x9,.LreleaseRequest
    bl .LscreenOn
    cbz w0,.LreleaseRequest
    mov x0,x19
    bl .Larrived
.LreleaseRequest:
    mov x0,x19
    CALL objc_release
    LEAVE

FUNC screenOn
    ENTER
    CLASS SBBacklightController
    MAYBE sharedInstance
    CHECK_AND_KEEP screenIsOn
    cbz x0,.LunknownScreen
    SEND screenIsOn
    LEAVE
.LunknownScreen:
    mov w0,#1
    LEAVE

FUNC arrived
    ENTER
    mov x19,x0
    bl .LnotificationIsFresh
    cbz w0,.LarrivedDone
    mov x0,x19
    MAYBE sectionIdentifier
    cbnz x0,.LgotSender
    mov x0,x19
    MAYBE bulletin
    MAYBE sectionID
.LgotSender:
    mov x20,x0
    CLASS NSString
    mov x2,x0
    mov x0,x20
    SEND isKindOfClass:
    cbz w0,.LarrivedDone
    mov x0,x20
    SEND length
    cbz x0,.LarrivedDone
    mov x0,x19
    MAYBE notificationIdentifier
    cbz x0,.LfindIcon
    mov x21,x0
    LOAD x0,recentIDs
    mov x2,x21
    SEND containsObject:
    cbnz w0,.LarrivedDone
    LOAD x0,recentIDs
    mov x2,x21
    SEND addObject:
    LOAD x0,recentIDs
    SEND count
    cmp x0,#64
    b.ls .LfindIcon
    LOAD x0,recentIDs
    mov x2,#0
    SEND removeObjectAtIndex:
.LfindIcon:
    CLASS UIScreen
    SEND mainScreen
    SEND scale
    fmov x21,d0
    CLASS UIImage
    CHECK_AND_KEEP _applicationIconImageForBundleIdentifier:format:scale:
    cbz x0,.LarrivedDone
    mov x2,x20
    mov x3,#0
    fmov d0,x21
    SEND _applicationIconImageForBundleIdentifier:format:scale:
    cbz x0,.LarrivedDone
    CALL objc_retain
    mov x23,x0
    SEND CGImage
    mov x24,x0
    mov x22,#0
    mov x25,#0
    cbz x24,.LreleaseIcon
    LOAD x9,danmuEnabled
    cbz x9,.LshowSender
    DANMUPATH
    cbz x0,.LnoText
    mov x25,x0
    CLASS UIImage
    CHECK_AND_KEEP imageWithContentsOfFile:
    cbz x0,.LnoText
    mov x2,x25
    SEND imageWithContentsOfFile:
    cbz x0,.LnoText
    CALL objc_retain
    mov x22,x0
    SEND CGImage
    mov x25,x0
    b .LshowSender
.LnoText:
    mov x25,#0
.LshowSender:
    LOAD x9,islandEnabled
    cbz x9,.LislandAnimationDone
    LOAD x0,stage
    cbnz x0,.LislandStageReady
    bl .LopenOverlay
    LOAD x0,stage
    cbz x0,.LislandAnimationDone
.LislandStageReady:
    mov x1,x24
    fmov d0,x21
    LOAD w2,particleEnabled
    ISLANDANIM
    bl .LscheduleIconCleanup
.LislandAnimationDone:
    cbz x25,.LreleaseText
    mov x0,x24
    mov x1,x25
    fmov d0,x21
    bl .LshowBurst
.LreleaseText:
    cbz x22,.LreleaseIcon
    mov x0,x22
    CALL objc_release
.LreleaseIcon:
    mov x0,x23
    CALL objc_release
.LarrivedDone:
    LEAVE

FUNC notificationIsFresh
    ENTER
    MAYBE timestamp
    CHECK_AND_KEEP timeIntervalSinceNow
    cbz x0,.LageCurrent
    SEND timeIntervalSinceNow
    REAL d1,-12
    fcmp d0,d1
    b.lt .LageExpired
.LageCurrent:
    mov w0,#1
    LEAVE
.LageExpired:
    mov w0,#0
    LEAVE

// Configured copies start below the sensor area. A layer per notification lets
// cleanup or a preference change remove the entire burst in one operation.
// x0 is the app CGImage, x1 the optional text CGImage, d0 the icon scale.
FUNC showBurst
    ENTER
    sub sp,sp,#64
    str x1,[sp,#40]
    mov x19,x0
    fmov x20,d0
    LOAD x21,stage
    cbnz x21,.LstageAvailable
    bl .LopenOverlay
    LOAD x21,stage
    cbz x21,.LburstDone
.LstageAvailable:
    mov x0,x21
    SEND sublayers
    SEND count
    mov x9,#8
    cmp x0,x9
    b.hs .LburstDone
    CLASS CATransaction
    SEND begin
    CLASS CATransaction
    mov w2,#1
    SEND setDisableActions:
    LOAD x0,window
    SEND bounds
    stp d2,d3,[sp]
    fmov d0,xzr
    fmov d1,xzr
    ldp d2,d3,[sp]
    mov x0,x21
    SEND setFrame:

    LOAD x0,window
    SEND safeAreaInsets
    fmov d1,#20.0
    fmax d0,d0,d1
    mov x9,#2
    scvtf d1,x9
    REAL d2,14
    fmadd d0,d1,d2,d0
    ldr d3,[sp,#8]
    REAL d2,20
    fsub d3,d3,d2
    fmov d2,xzr
    fmax d3,d3,d2
    fmin d0,d0,d3
    str d0,[sp,#16]
    CLASS CALayer
    SEND layer
    mov x22,x0
    fmov d0,xzr
    fmov d1,xzr
    ldp d2,d3,[sp]
    SEND setFrame:
    mov x0,x21
    mov x2,x22
    SEND addSublayer:
    CALL CACurrentMediaTime
    mov x0,x22
    mov x2,#0
    SEND convertTime:fromLayer:
    str d0,[sp,#24]
    mov x23,#0
.Lcopies:
    CLASS CALayer
    SEND layer
    mov x24,x0
    ldr x9,[sp,#40]
    cbz x9,.LiconOnly
    fmov d0,xzr
    fmov d1,xzr
    REAL d2,122
    REAL d3,28
    SEND setBounds:
    // A single animated parent keeps icon and label together.
    CLASS CALayer
    SEND layer
    mov x25,x0
    mov x2,x19
    SEND setContents:
    mov x0,x25
    fmov d0,x20
    SEND setContentsScale:
    mov x0,x25
    fmov d0,xzr
    REAL d1,1
    REAL d2,26
    fmov d3,d2
    SEND setFrame:
    mov x0,x25
    REAL d0,6
    SEND setCornerRadius:
    mov x0,x25
    mov w2,#1
    SEND setMasksToBounds:
    mov x0,x24
    mov x2,x25
    SEND addSublayer:
    CLASS CALayer
    SEND layer
    mov x25,x0
    ldr x2,[sp,#40]
    SEND setContents:
    mov x0,x25
    REAL d0,3
    SEND setContentsScale:
    mov x0,x25
    REAL d0,32
    fmov d1,xzr
    REAL d2,90
    REAL d3,28
    SEND setFrame:
    mov x0,x24
    mov x2,x25
    SEND addSublayer:
    b .LcopyOpacity
.LiconOnly:
    mov x2,x19
    SEND setContents:
    mov x0,x24
    fmov d0,x20
    SEND setContentsScale:
    mov x0,x24
    fmov d0,xzr
    fmov d1,xzr
    REAL d2,26
    fmov d3,d2
    SEND setBounds:
    mov x0,x24
    fmov d0,#6.0
    SEND setCornerRadius:
    mov x0,x24
    mov w2,#1
    SEND setMasksToBounds:
 .LcopyOpacity:
    mov x0,x24
    fmov s0,wzr
    SEND setOpacity:
    mov x0,x22
    mov x2,x24
    SEND addSublayer:

    ldr d0,[sp,#24]
    scvtf d1,x23
    REAL d2,0.22
    fmadd d0,d1,d2,d0
.LcopyStartReady:
    str d0,[sp,#32]
    ldp d0,d2,[sp]
    ldr d1,[sp,#16]
    and w0,w23,#1
.LdanmuPath:
    // Three lanes, shared by up to ten copies. Cap lane offset in short windows.
    mov x9,#3
    udiv x10,x23,x9
    msub x10,x10,x9,x23
    ucvtf d4,x10
    REAL d5,28
    fmul d4,d4,d5
    REAL d5,26
    fsub d5,d2,d5
    fmov d6,xzr
    fsub d5,d5,d1
    fmax d5,d5,d6
    fmin d4,d4,d5
    fadd d1,d1,d4
    mov w0,#0
    and w0,w23,#1
.LdanmuDirReady:
    bl .LmakeSenderPath
.LsenderPathReady:
    mov x25,x0
    STR position
    bl .Lkeyframes
    mov x26,x0
    mov x2,x25
    SEND setPath:
    STR paced
    mov x2,x0
    mov x0,x26
    SEND setCalculationMode:
.LpositionModeReady:
    mov x0,x26
    mov x1,x24
    ldr d0,[sp,#32]
    bl .LaddFlightAnimation
    mov x0,x25
    CALL CGPathRelease

    STR opacity
    bl .Lkeyframes
    LOAD x1,fadeValues
    LOAD x2,fadeTimes
    mov x3,x24
    ldr d0,[sp,#32]
    // Existing keyframe values hold opacity at 1 through 78%, then fade out.
    // Keep the same local start as motion; both animations use the same fixed duration.
    bl .LaddValueAnimation
.LcopyDone:
    add x23,x23,#1
    LOAD x9,flightCount
    cmp x23,x9
    b.lo .Lcopies
    CLASS CATransaction
    SEND commit

    mov x0,x22
    CALL objc_retain
    mov x19,x0
    mov x0,#0
    // 12s covers the 8.5s flight and up to 9 stagger intervals.
    movz x1,#0x7800
    movk x1,#0x2cb4,lsl #16
    movk x1,#2,lsl #32
    CALL dispatch_time
    ldr x1,.Lslot__dispatch_main_q
    mov x2,x19
    CALLBACK x3,finishBurst
    CALL dispatch_after_f
.LburstDone:
    add sp,sp,#64
    LEAVE

// Island-only batches finish within 4.65s. Capture the stage, not a raw weak
// pointer; a late callback may not close a replacement stage.
FUNC scheduleIconCleanup
    ENTER
    LOAD x0,stage
    cbz x0,.LiconCleanupScheduled
    CALL objc_retain
    mov x19,x0
    mov x0,#0
    // 6,000,000,000 ns, beyond the longest six-icon flight + stagger.
    movz x1,#0xbc00
    movk x1,#0x65a0,lsl #16
    movk x1,#1,lsl #32
    CALL dispatch_time
    ldr x1,.Lslot__dispatch_main_q
    mov x2,x19
    CALLBACK x3,finishIconStage
    CALL dispatch_after_f
.LiconCleanupScheduled:
    LEAVE

FUNC finishIconStage
    ENTER
    mov x19,x0
    LOAD x20,stage
    cmp x19,x20
    b.ne .LreleaseIconStage
    mov x0,x20
    SEND sublayers
    SEND count
    cbnz x0,.LreleaseIconStage
    bl .LhideOverlay
.LreleaseIconStage:
    mov x0,x19
    CALL objc_release
    LEAVE

FUNC finishBurst
    ENTER
    mov x19,x0
    SEND superlayer
    LOAD x20,stage
    cbz x20,.LreleaseBurst
    cmp x0,x20
    b.ne .LreleaseBurst
    mov x0,x19
    SEND removeFromSuperlayer
    mov x0,x20
    SEND sublayers
    SEND count
    cbnz x0,.LreleaseBurst
    bl .LhideOverlay
.LreleaseBurst:
    mov x0,x19
    CALL objc_release
    LEAVE

// Ten independent icon trajectories. The manually interpreted poses approximate
// reference keyframes at 4s..8s; the sixth point is an outward scatter endpoint.
// Each row is six (x/width,y/height) points: f4, f5, f6, f7, f8, scatter.
// Build the horizontal danmu trajectory.
FUNC makeSenderPath
    ENTER
    sub sp,sp,#64
    REAL d3,12
    fadd d1,d1,d3
    fsub d2,d2,d1
    REAL d3,166
    fmin d2,d2,d3
    fmov d3,xzr
    fmax d2,d2,d3
.LdanmuProject:
    // x coordinates are normalized to stage width, offset by icon half-width.
    // Screen coordinates are unmirrored regardless of generic direction.
    REAL d16,-66
    REAL d17,132
    fadd d18,d0,d17
    REAL d19,0.65
    fdiv d18,d18,d19
    cbz w0,.LdanmuSignReady
    fneg d18,d18
    fmov d16,d0
    REAL d17,66
    fadd d16,d16,d17
.LdanmuSignReady:
    fmov d19,#0.5
    adr x9,.LdanmuRoute
    mov x10,sp
    mov x11,#4
.LprojectRoute:
    ldp d4,d5,[x9],#16
    fsub d4,d4,d19
    fmadd d4,d4,d18,d16
    fmadd d5,d5,d2,d1
    stp d4,d5,[x10],#16
    subs x11,x11,#1
    b.ne .LprojectRoute
    CALL CGPathCreateMutable
    mov x19,x0
    mov x1,#0
    ldp d0,d1,[sp]
    CALL CGPathMoveToPoint
.LsmoothPath:
    mov x0,x19
    mov x1,#0
    ldp d0,d1,[sp,#16]
    ldp d2,d3,[sp,#32]
    ldp d4,d5,[sp,#48]
    CALL CGPathAddCurveToPoint
.LpathDone:
    mov x0,x19
    add sp,sp,#64
    LEAVE

FUNC keyframes
    ENTER
    mov x19,x0
    CLASS CAKeyframeAnimation
    mov x2,x19
    SEND animationWithKeyPath:
    LEAVE

// x0 animation, x1 layer, d0 layer-local start time.
FUNC addFlightAnimation
    ENTER
    mov x19,x0
    mov x20,x1
    SEND setBeginTime:
    mov x0,x19
    REAL d0,8.50
    SEND setDuration:
    mov x0,x20
    mov x2,x19
    mov x3,#0
    SEND addAnimation:forKey:
    LEAVE

// x0 animation, x1 values, x2 key times, x3 layer, d0 start time.
FUNC addValueAnimation
    ENTER
    mov x19,x0
    mov x20,x2
    mov x21,x3
    fmov x22,d0
    mov x2,x1
    SEND setValues:
    mov x0,x19
    mov x2,x20
    SEND setKeyTimes:
    mov x0,x19
    mov x1,x21
    fmov d0,x22
    bl .LaddFlightAnimation
    LEAVE

FUNC prepareCurves
    ENTER
    adr x0,.LopacityTimes
    mov x1,#6
    bl .Lnumbers
    CALL objc_retain
    SAVE fadeTimes,x0
    adr x0,.LsenderOpacity
    mov x1,#6
    bl .Lnumbers
    CALL objc_retain
    SAVE fadeValues,x0
    LEAVE

FUNC numbers
    ENTER
    mov x19,x0
    mov x20,x1
    CLASS NSMutableArray
    SEND array
    mov x21,x0
.LnextNumber:
    CLASS NSNumber
    ldr d0,[x19],#8
    SEND numberWithDouble:
    mov x2,x0
    mov x0,x21
    SEND addObject:
    subs x20,x20,#1
    b.ne .LnextNumber
    mov x0,x21
    LEAVE

.balign 8
.LdanmuRoute:
    .double .5,0,.68,0,.86,0,1.15,0
.LopacityTimes:
    .double 0,.075,.78,.86,.93,1
.LsenderOpacity:
    .double 1,1,1,.80,.28,0
// Use the source tweak's scene selection and external window registration,
// with a distinct window class and no dependency on SpringBoard Plus.
FUNC openOverlay
    ENTER
    CLASS UIApplication
    SEND sharedApplication
    mov x22,x0
    cbz x22,.LopenDone
    LOAD x9,windowClass
    cbnz x9,.LchooseScene
    CLASS UIWindow
    cbz x0,.LopenDone
    CSTR x1,ICNIFOverlayWindow
    mov x2,#0
    CALL objc_allocateClassPair
    cbz x0,.LopenDone
    mov x19,x0
    ADDMETHOD _ignoresHitTest,yes,B@:
    ADDMETHOD canBecomeKeyWindow,no,B@:
    ADDMETHOD hitTest:withEvent:,no,@@:{CGPoint=dd}@
    mov x0,x19
    CALL objc_registerClassPair
    SAVE windowClass,x19
.LchooseScene:
    CLASS UIScreen
    SEND mainScreen
    mov x25,x0
    mov x0,x22
    SEND connectedScenes
    SEND objectEnumerator
    mov x23,x0
    mov x19,#0
.LnextScene:
    mov x0,x23
    SEND nextObject
    cbz x0,.LsceneChosen
    mov x24,x0
    CLASS UIWindowScene
    mov x2,x0
    mov x0,x24
    SEND isKindOfClass:
    cbz w0,.LnextScene
    CLASS SBAccessoryWindowScene
    cbz x0,.LtestAperture
    mov x2,x0
    mov x0,x24
    SEND isKindOfClass:
    cbnz w0,.LnextScene
.LtestAperture:
    CLASS SBSystemApertureWindowScene
    cbz x0,.LtestScreen
    mov x2,x0
    mov x0,x24
    SEND isKindOfClass:
    cbnz w0,.LnextScene
.LtestScreen:
    mov x0,x24
    SEND screen
    cmp x0,x25
    b.ne .LnextScene
    mov x0,x24
    SEND activationState
    cbz x0,.LactiveScene
    cmp x0,#1
    csel x19,x24,x19,eq
    b .LnextScene
.LactiveScene:
    mov x19,x24
.LsceneChosen:
    cbnz x19,.LcreateWindow
    mov x0,x22
    SEND keyWindow
    SEND windowScene
    mov x19,x0
.LcreateWindow:
    LOAD x0,windowClass
    SEND alloc
    mov x20,x0
    cbz x19,.LlegacyWindow
    mov x2,x19
    SEND initWithWindowScene:
    mov x20,x0
    mov x0,x19
    SEND coordinateSpace
    SEND bounds
    mov x0,x20
    SEND setFrame:
    mov x0,x20
    b .LwindowCreated
.LlegacyWindow:
    mov x0,x25
    SEND bounds
    mov x0,x20
    SEND initWithFrame:
.LwindowCreated:
    cbz x0,.LopenDone
    mov x19,x0
    SAVE window,x19
    CHECK_AND_KEEP _setIgnoresHitTest:
    cbz x0,.LwindowFlags
    mov w2,#1
    SEND _setIgnoresHitTest:
.LwindowFlags:
    mov x0,x19
    mov w2,#0
    SEND setUserInteractionEnabled:
    mov x0,x19
    mov w2,#0
    SEND setOpaque:
    mov x0,x19
    mov w2,#1
    SEND setAccessibilityElementsHidden:
    mov x0,x19
    REAL d0,4594
    SEND setWindowLevel:
    CLASS UIColor
    SEND clearColor
    mov x21,x0
    mov x0,x19
    mov x2,x21
    SEND setBackgroundColor:
    CLASS UIViewController
    SEND new
    mov x22,x0
    mov x0,x19
    mov x2,x22
    SEND setRootViewController:
    mov x0,x22
    SEND view
    mov x23,x0
    mov x2,x21
    SEND setBackgroundColor:
    mov x0,x23
    SEND layer
    mov x24,x0
    CLASS CALayer
    SEND layer
    mov x25,x0
    mov x0,x19
    SEND bounds
    mov x0,x25
    SEND setFrame:
    SAVE stage,x25
    mov x2,x25
    mov x0,x24
    SEND addSublayer:
    mov x0,x19
    mov w2,#0
    SEND setHidden:
    mov x0,x19
    SEND layoutIfNeeded
    bl .LhostWindow
    mov x0,x22
    CALL objc_release
.LopenDone:
    LEAVE

FUNC yes
    mov w0,#1
    ret
FUNC no
    mov w0,#0
    ret

FUNC hostWindow
    ENTER
    CLASS SBSAccessibilityWindowHostingController
    cbz x0,.LhostDone
    SEND new
    mov x19,x0
    CHECK unregisterWindowWithContextID:
    cbz w0,.LreleaseHost
    mov x0,x19
    CHECK registerWindowWithContextID:atLevel:
    cbz w0,.LreleaseHost
    LOAD x0,window
    MAYBE _contextId
    mov w20,w0
    cbz w20,.LreleaseHost
    SEL x2,registerWindowWithContextID:atLevel:
    mov x0,x19
    SEND methodSignatureForSelector:
    mov x2,#3
    SEND getArgumentTypeAtIndex:
    cbz x0,.LreleaseHost
    ldrb w9,[x0]
    cmp w9,#'f'
    b.ne .LdoubleLevel
    REAL d0,4594
    fcvt s0,d0
    b .LregisterContext
.LdoubleLevel:
    cmp w9,#'d'
    b.ne .LreleaseHost
    REAL d0,4594
.LregisterContext:
    mov x0,x19
    mov w2,w20
    SEND registerWindowWithContextID:atLevel:
    SAVE hosting,x19
    SAVE hostedContext,x20
    b .LhostDone
.LreleaseHost:
    mov x0,x19
    CALL objc_release
.LhostDone:
    LEAVE

FUNC cleanupEmptyOverlay
    ENTER
    mov x19,x0
    LOAD x20,stage
    cbz x20,.LemptyCleanupDone
    cmp x19,x20
    b.ne .LemptyCleanupDone
    mov x0,x20
    SEND sublayers
    SEND count
    cbnz x0,.LemptyCleanupDone
    bl .LhideOverlay
.LemptyCleanupDone:
    LEAVE

FUNC hideOverlay
    ENTER
    LOAD x19,window
    cbz x19,.LhideDone
    SAVE window,xzr
    LOAD x0,stage
    SAVE stage,xzr
    SEND removeFromSuperlayer
    LOAD x20,hosting
    cbz x20,.LhideWindow
    LOAD w2,hostedContext
    mov x0,x20
    SEND unregisterWindowWithContextID:
    SAVE hosting,xzr
    SAVE hostedContext,xzr
    mov x0,x20
    CALL objc_release
.LhideWindow:
    mov x0,x19
    mov w2,#1
    SEND setHidden:
    mov x0,x19
    CALL objc_release
.LhideDone:
    LEAVE
