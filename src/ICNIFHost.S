#if defined(__arm64e__)
.text
.Linitializer:
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,#0
adrp x2, .Lboot@PAGE
add x2, x2, .Lboot@PAGEOFF
paciza x2
b _dispatch_async_f
.Lboot:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
bl _ICNIFTargetAllowed
cbz w0,.LbootDone
adrp x9, .Lvar_booted@PAGE
ldr x9, [x9, .Lvar_booted@PAGEOFF]
cbnz x9,.LbootDone
mov x9,#1
adrp x15, .Lvar_booted@PAGE
add x15, x15, .Lvar_booted@PAGEOFF
str x9,[x15]
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring1@PAGE
add x2, x2, .Lstring1@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
adrp x1, .LpreferencesNotice@PAGE
add x1, x1, .LpreferencesNotice@PAGEOFF
paciza x1
bl .LobserveDarwin
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring2@PAGE
add x2, x2, .Lstring2@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
adrp x1, .LscreenNotice@PAGE
add x1, x1, .LscreenNotice@PAGEOFF
paciza x1
bl .LobserveDarwin
bl .LrefreshPreferences
.LbootDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LobserveDarwin:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x1
bl _CFNotificationCenterGetDarwinNotifyCenter
adrp x1, .Lvar_booted@PAGE
add x1, x1, .Lvar_booted@PAGEOFF
mov x2,x20
mov x3,x19
mov x4,#0
mov x5,#4
bl _CFNotificationCenterAddObserver
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LpreferencesNotice:
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,#0
adrp x2, .LrefreshPreferences@PAGE
add x2, x2, .LrefreshPreferences@PAGEOFF
paciza x2
b _dispatch_async_f
.LscreenNotice:
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,#0
adrp x2, .LscreenChanged@PAGE
add x2, x2, .LscreenChanged@PAGEOFF
paciza x2
b _dispatch_async_f
.LscreenChanged:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
bl .LscreenOn
cbnz w0,.LscreenStable
bl .LhideOverlay
.LscreenStable:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LrefreshPreferences:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
sub sp,sp,#16
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring3@PAGE
add x2, x2, .Lstring3@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x19,x0
bl _CFPreferencesAppSynchronize
cbnz w0,.LreadPreferences
adrp x15, .Lvar_enabled@PAGE
add x15, x15, .Lvar_enabled@PAGEOFF
str xzr,[x15]
adrp x15, .Lvar_danmuEnabled@PAGE
add x15, x15, .Lvar_danmuEnabled@PAGEOFF
str xzr,[x15]
adrp x15, .Lvar_islandEnabled@PAGE
add x15, x15, .Lvar_islandEnabled@PAGEOFF
str xzr,[x15]
b .Ldisabled
.LreadPreferences:
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring4@PAGE
add x2, x2, .Lstring4@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,#0
bl _CFPreferencesGetAppBooleanValue
and w9,w0,#1
adrp x15, .Lvar_danmuEnabled@PAGE
add x15, x15, .Lvar_danmuEnabled@PAGEOFF
str x9,[x15]
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring5@PAGE
add x2, x2, .Lstring5@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,sp
strb wzr,[sp]
bl _CFPreferencesGetAppBooleanValue
ldrb w10,[sp]
cbnz w10,.LislandPreferenceRead
mov w0,#0
.LislandPreferenceRead:
and w0,w0,#1
adrp x15, .Lvar_islandEnabled@PAGE
add x15, x15, .Lvar_islandEnabled@PAGEOFF
str x0,[x15]
adrp x9, .Lvar_danmuEnabled@PAGE
ldr x9, [x9, .Lvar_danmuEnabled@PAGEOFF]
adrp x10, .Lvar_islandEnabled@PAGE
ldr x10, [x10, .Lvar_islandEnabled@PAGEOFF]
orr x9,x9,x10
adrp x15, .Lvar_enabled@PAGE
add x15, x15, .Lvar_enabled@PAGEOFF
stlr x9,[x15]
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring6@PAGE
add x2, x2, .Lstring6@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,sp
strb wzr,[sp]
bl _CFPreferencesGetAppBooleanValue
ldrb w10,[sp]
cbnz w10,.LparticlePreferenceRead
mov w0,#0
.LparticlePreferenceRead:
and w0,w0,#1
adrp x15, .Lvar_particleEnabled@PAGE
add x15, x15, .Lvar_particleEnabled@PAGEOFF
str x0,[x15]
adrp x9, .Lvar_enabled@PAGE
ldr x9, [x9, .Lvar_enabled@PAGEOFF]
cbz x9,.Ldisabled
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring7@PAGE
add x2, x2, .Lstring7@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,#0
bl _CFPreferencesGetAppIntegerValue
cmp x0,#1
b.lo .LinvalidCount
cmp x0,#10
b.ls .LvalidCount
.LinvalidCount:
mov x0,#3
.LvalidCount:
adrp x15, .Lvar_flightCount@PAGE
add x15, x15, .Lvar_flightCount@PAGEOFF
str x0,[x15]
adrp x9, .Lvar_original@PAGE
ldr x9, [x9, .Lvar_original@PAGEOFF]
cbnz x9,.LpreferencesDone
adrp x9, .Lvar_recentIDs@PAGE
ldr x9, [x9, .Lvar_recentIDs@PAGEOFF]
cbnz x9,.LtryInstall
adrp x0, .Lstring8@PAGE
add x0, x0, .Lstring8@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector1@PAGE
ldr x1, [x1, .Lselector1@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_recentIDs@PAGE
add x15, x15, .Lvar_recentIDs@PAGEOFF
str x0,[x15]
bl .LprepareCurves
.LtryInstall:
adrp x15, .Lvar_retryCount@PAGE
add x15, x15, .Lvar_retryCount@PAGEOFF
str xzr,[x15]
bl .LinstallWhenReady
b .LpreferencesDone
.Ldisabled:
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
adrp x1, .Lselector2@PAGE
ldr x1, [x1, .Lselector2@PAGEOFF]
bl _objc_msgSend
bl .LhideOverlay
.LpreferencesDone:
add sp,sp,#16
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LinstallWhenReady:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x9, .Lvar_enabled@PAGE
ldr x9, [x9, .Lvar_enabled@PAGEOFF]
cbz x9,.LinstallDone
adrp x9, .Lvar_original@PAGE
ldr x9, [x9, .Lvar_original@PAGEOFF]
cbnz x9,.LinstallDone
bl .LinstallHook
adrp x9, .Lvar_original@PAGE
ldr x9, [x9, .Lvar_original@PAGEOFF]
cbnz x9,.LinstallDone
adrp x9, .Lvar_retryCount@PAGE
ldr x9, [x9, .Lvar_retryCount@PAGEOFF]
add x9,x9,#1
adrp x15, .Lvar_retryCount@PAGE
add x15, x15, .Lvar_retryCount@PAGEOFF
str x9,[x15]
cmp x9,#15
b.hs .LinstallDone
mov x0,#0
movz x1,#0xca00
movk x1,#0x3b9a,lsl #16
bl _dispatch_time
adrp x1, __dispatch_main_q@GOTPAGE
ldr x1, [x1, __dispatch_main_q@GOTPAGEOFF]
mov x2,#0
adrp x3, .LinstallWhenReady@PAGE
add x3, x3, .LinstallWhenReady@PAGEOFF
paciza x3
bl _dispatch_after_f
.LinstallDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LinstallHook:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
bl _ICNIFTargetAllowed
cbz w0,.LhookDone
adrp x0, .Lstring9@PAGE
add x0, x0, .Lstring9@PAGEOFF
bl _objc_getClass
mov x19,x0
adrp x20, .Lselector3@PAGE
ldr x20, [x20, .Lselector3@PAGEOFF]
bl .LcompatibleMethod
cbnz x0,.LreplaceMethod
adrp x0, .Lstring10@PAGE
add x0, x0, .Lstring10@PAGEOFF
bl _objc_getClass
mov x19,x0
adrp x20, .Lselector4@PAGE
ldr x20, [x20, .Lselector4@PAGEOFF]
bl .LcompatibleMethod
cbz x0,.LhookDone
.LreplaceMethod:
mov x0,x19
mov x1,x20
adrp x2, .LobserveAlert@PAGE
add x2, x2, .LobserveAlert@PAGEOFF
paciza x2
adrp x3, .Lvar_original@PAGE
add x3, x3, .Lvar_original@PAGEOFF
bl _ICNIFInstallHook
.LhookDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LcompatibleMethod:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x0,x19
mov x1,x20
bl _class_getInstanceMethod
mov x21,x0
cbz x0,.LmethodRejected
bl _method_getNumberOfArguments
cmp w0,#3
b.ne .LmethodRejected
mov x0,x21
bl _method_getTypeEncoding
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
bl _method_getArgumentType
ldrb w9,[sp]
add sp,sp,#16
cmp w9,#'@'
csel x0,x21,xzr,eq
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LmethodRejected:
mov x0,#0
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LobserveAlert:
adrp x15, .Lvar_enabled@PAGE
add x15, x15, .Lvar_enabled@PAGEOFF
ldar x9,[x15]
cbz x9,.LforwardAlert
cbz x2,.LforwardAlert
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x21,x0
mov x22,x1
mov x0,x2
bl _objc_retain
mov x19,x0
mov x2,x19
mov x0,x21
mov x1,x22
adrp x16, .Lvar_original@PAGE
ldr x16, [x16, .Lvar_original@PAGEOFF]
blraaz x16
mov x20,x0
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,x19
adrp x2, .LnotificationVisuals@PAGE
add x2, x2, .LnotificationVisuals@PAGEOFF
paciza x2
bl _dispatch_async_f
mov x0,x20
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LforwardAlert:
adrp x16, .Lvar_original@PAGE
ldr x16, [x16, .Lvar_original@PAGEOFF]
braaz x16
.LnotificationVisuals:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x9, .Lvar_enabled@PAGE
ldr x9, [x9, .Lvar_enabled@PAGEOFF]
cbz x9,.LreleaseRequest
bl .LscreenOn
cbz w0,.LreleaseRequest
mov x0,x19
bl .Larrived
.LreleaseRequest:
mov x0,x19
bl _objc_release
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LscreenOn:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lstring11@PAGE
add x0, x0, .Lstring11@PAGEOFF
bl _objc_getClass
str x0,[sp,#-16]!
adrp x2, .Lselector5@PAGE
ldr x2, [x2, .Lselector5@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector5@PAGE
ldr x1, [x1, .Lselector5@PAGEOFF]
bl _objc_msgSend
str x0,[sp,#-16]!
adrp x2, .Lselector7@PAGE
ldr x2, [x2, .Lselector7@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LunknownScreen
adrp x1, .Lselector7@PAGE
ldr x1, [x1, .Lselector7@PAGEOFF]
bl _objc_msgSend
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LunknownScreen:
mov w0,#1
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Larrived:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
bl .LnotificationIsFresh
cbz w0,.LarrivedDone
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector8@PAGE
ldr x2, [x2, .Lselector8@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector8@PAGE
ldr x1, [x1, .Lselector8@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LgotSender
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector9@PAGE
ldr x2, [x2, .Lselector9@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector9@PAGE
ldr x1, [x1, .Lselector9@PAGEOFF]
bl _objc_msgSend
str x0,[sp,#-16]!
adrp x2, .Lselector10@PAGE
ldr x2, [x2, .Lselector10@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector10@PAGE
ldr x1, [x1, .Lselector10@PAGEOFF]
bl _objc_msgSend
.LgotSender:
mov x20,x0
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
mov x2,x0
mov x0,x20
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbz w0,.LarrivedDone
mov x0,x20
adrp x1, .Lselector12@PAGE
ldr x1, [x1, .Lselector12@PAGEOFF]
bl _objc_msgSend
cbz x0,.LarrivedDone
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector13@PAGE
ldr x2, [x2, .Lselector13@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector13@PAGE
ldr x1, [x1, .Lselector13@PAGEOFF]
bl _objc_msgSend
cbz x0,.LfindIcon
mov x21,x0
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
mov x2,x21
adrp x1, .Lselector14@PAGE
ldr x1, [x1, .Lselector14@PAGEOFF]
bl _objc_msgSend
cbnz w0,.LarrivedDone
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
mov x2,x21
adrp x1, .Lselector15@PAGE
ldr x1, [x1, .Lselector15@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cmp x0,#64
b.ls .LfindIcon
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
mov x2,#0
adrp x1, .Lselector17@PAGE
ldr x1, [x1, .Lselector17@PAGEOFF]
bl _objc_msgSend
.LfindIcon:
adrp x0, .Lstring12@PAGE
add x0, x0, .Lstring12@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector18@PAGE
ldr x1, [x1, .Lselector18@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector19@PAGE
ldr x1, [x1, .Lselector19@PAGEOFF]
bl _objc_msgSend
fmov x21,d0
adrp x0, .Lstring13@PAGE
add x0, x0, .Lstring13@PAGEOFF
bl _objc_getClass
str x0,[sp,#-16]!
adrp x2, .Lselector20@PAGE
ldr x2, [x2, .Lselector20@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LarrivedDone
mov x2,x20
mov x3,#0
fmov d0,x21
adrp x1, .Lselector20@PAGE
ldr x1, [x1, .Lselector20@PAGEOFF]
bl _objc_msgSend
cbz x0,.LarrivedDone
bl _objc_retain
mov x23,x0
adrp x1, .Lselector21@PAGE
ldr x1, [x1, .Lselector21@PAGEOFF]
bl _objc_msgSend
mov x24,x0
mov x22,#0
mov x25,#0
cbz x24,.LreleaseIcon
adrp x9, .Lvar_danmuEnabled@PAGE
ldr x9, [x9, .Lvar_danmuEnabled@PAGEOFF]
cbz x9,.LshowSender
bl .LICNIFDanmuPath
cbz x0,.LnoText
mov x25,x0
adrp x0, .Lstring13@PAGE
add x0, x0, .Lstring13@PAGEOFF
bl _objc_getClass
str x0,[sp,#-16]!
adrp x2, .Lselector22@PAGE
ldr x2, [x2, .Lselector22@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LnoText
mov x2,x25
adrp x1, .Lselector22@PAGE
ldr x1, [x1, .Lselector22@PAGEOFF]
bl _objc_msgSend
cbz x0,.LnoText
bl _objc_retain
mov x22,x0
adrp x1, .Lselector21@PAGE
ldr x1, [x1, .Lselector21@PAGEOFF]
bl _objc_msgSend
mov x25,x0
b .LshowSender
.LnoText:
mov x25,#0
.LshowSender:
adrp x9, .Lvar_islandEnabled@PAGE
ldr x9, [x9, .Lvar_islandEnabled@PAGEOFF]
cbz x9,.LislandAnimationDone
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
cbnz x0,.LislandStageReady
bl .LopenOverlay
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
cbz x0,.LislandAnimationDone
.LislandStageReady:
mov x1,x24
fmov d0,x21
adrp x17, .Lvar_particleEnabled@PAGE
ldr w2, [x17, .Lvar_particleEnabled@PAGEOFF]
bl .LICNIFStartIslandAnimation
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
bl _objc_release
.LreleaseIcon:
mov x0,x23
bl _objc_release
.LarrivedDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LnotificationIsFresh:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
str x0,[sp,#-16]!
adrp x2, .Lselector23@PAGE
ldr x2, [x2, .Lselector23@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector23@PAGE
ldr x1, [x1, .Lselector23@PAGEOFF]
bl _objc_msgSend
str x0,[sp,#-16]!
adrp x2, .Lselector24@PAGE
ldr x2, [x2, .Lselector24@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LageCurrent
adrp x1, .Lselector24@PAGE
ldr x1, [x1, .Lselector24@PAGEOFF]
bl _objc_msgSend
movz x14,#0
movk x14,#49192,lsl #48
fmov d1,x14
fcmp d0,d1
b.lt .LageExpired
.LageCurrent:
mov w0,#1
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LageExpired:
mov w0,#0
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LshowBurst:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
sub sp,sp,#64
str x1,[sp,#40]
mov x19,x0
fmov x20,d0
adrp x21, .Lvar_stage@PAGE
ldr x21, [x21, .Lvar_stage@PAGEOFF]
cbnz x21,.LstageAvailable
bl .LopenOverlay
adrp x21, .Lvar_stage@PAGE
ldr x21, [x21, .Lvar_stage@PAGEOFF]
cbz x21,.LburstDone
.LstageAvailable:
mov x0,x21
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
mov x9,#8
cmp x0,x9
b.hs .LburstDone
adrp x0, .Lstring14@PAGE
add x0, x0, .Lstring14@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector26@PAGE
ldr x1, [x1, .Lselector26@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring14@PAGE
add x0, x0, .Lstring14@PAGEOFF
bl _objc_getClass
mov w2,#1
adrp x1, .Lselector27@PAGE
ldr x1, [x1, .Lselector27@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lvar_window@PAGE
ldr x0, [x0, .Lvar_window@PAGEOFF]
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
stp d2,d3,[sp]
fmov d0,xzr
fmov d1,xzr
ldp d2,d3,[sp]
mov x0,x21
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lvar_window@PAGE
ldr x0, [x0, .Lvar_window@PAGEOFF]
adrp x1, .Lselector30@PAGE
ldr x1, [x1, .Lselector30@PAGEOFF]
bl _objc_msgSend
fmov d1,#20.0
fmax d0,d0,d1
mov x9,#2
scvtf d1,x9
movz x14,#0
movk x14,#16428,lsl #48
fmov d2,x14
fmadd d0,d1,d2,d0
ldr d3,[sp,#8]
movz x14,#0
movk x14,#16436,lsl #48
fmov d2,x14
fsub d3,d3,d2
fmov d2,xzr
fmax d3,d3,d2
fmin d0,d0,d3
str d0,[sp,#16]
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x22,x0
fmov d0,xzr
fmov d1,xzr
ldp d2,d3,[sp]
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x21
mov x2,x22
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
bl _CACurrentMediaTime
mov x0,x22
mov x2,#0
adrp x1, .Lselector33@PAGE
ldr x1, [x1, .Lselector33@PAGEOFF]
bl _objc_msgSend
str d0,[sp,#24]
mov x23,#0
.Lcopies:
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x24,x0
ldr x9,[sp,#40]
cbz x9,.LiconOnly
fmov d0,xzr
fmov d1,xzr
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16478,lsl #48
fmov d2,x14
movz x14,#0
movk x14,#16444,lsl #48
fmov d3,x14
adrp x1, .Lselector34@PAGE
ldr x1, [x1, .Lselector34@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x25,x0
mov x2,x19
adrp x1, .Lselector35@PAGE
ldr x1, [x1, .Lselector35@PAGEOFF]
bl _objc_msgSend
mov x0,x25
fmov d0,x20
adrp x1, .Lselector36@PAGE
ldr x1, [x1, .Lselector36@PAGEOFF]
bl _objc_msgSend
mov x0,x25
fmov d0,xzr
movz x14,#0
movk x14,#16368,lsl #48
fmov d1,x14
movz x14,#0
movk x14,#16442,lsl #48
fmov d2,x14
fmov d3,d2
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x25
movz x14,#0
movk x14,#16408,lsl #48
fmov d0,x14
adrp x1, .Lselector37@PAGE
ldr x1, [x1, .Lselector37@PAGEOFF]
bl _objc_msgSend
mov x0,x25
mov w2,#1
adrp x1, .Lselector38@PAGE
ldr x1, [x1, .Lselector38@PAGEOFF]
bl _objc_msgSend
mov x0,x24
mov x2,x25
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x25,x0
ldr x2,[sp,#40]
adrp x1, .Lselector35@PAGE
ldr x1, [x1, .Lselector35@PAGEOFF]
bl _objc_msgSend
mov x0,x25
movz x14,#0
movk x14,#16392,lsl #48
fmov d0,x14
adrp x1, .Lselector36@PAGE
ldr x1, [x1, .Lselector36@PAGEOFF]
bl _objc_msgSend
mov x0,x25
movz x14,#0
movk x14,#16448,lsl #48
fmov d0,x14
fmov d1,xzr
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16470,lsl #48
fmov d2,x14
movz x14,#0
movk x14,#16444,lsl #48
fmov d3,x14
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x24
mov x2,x25
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
b .LcopyOpacity
.LiconOnly:
mov x2,x19
adrp x1, .Lselector35@PAGE
ldr x1, [x1, .Lselector35@PAGEOFF]
bl _objc_msgSend
mov x0,x24
fmov d0,x20
adrp x1, .Lselector36@PAGE
ldr x1, [x1, .Lselector36@PAGEOFF]
bl _objc_msgSend
mov x0,x24
fmov d0,xzr
fmov d1,xzr
movz x14,#0
movk x14,#16442,lsl #48
fmov d2,x14
fmov d3,d2
adrp x1, .Lselector34@PAGE
ldr x1, [x1, .Lselector34@PAGEOFF]
bl _objc_msgSend
mov x0,x24
fmov d0,#6.0
adrp x1, .Lselector37@PAGE
ldr x1, [x1, .Lselector37@PAGEOFF]
bl _objc_msgSend
mov x0,x24
mov w2,#1
adrp x1, .Lselector38@PAGE
ldr x1, [x1, .Lselector38@PAGEOFF]
bl _objc_msgSend
.LcopyOpacity:
mov x0,x24
fmov s0,wzr
adrp x1, .Lselector39@PAGE
ldr x1, [x1, .Lselector39@PAGEOFF]
bl _objc_msgSend
mov x0,x22
mov x2,x24
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
ldr d0,[sp,#24]
scvtf d1,x23
movz x14,#23593
movk x14,#49807,lsl #16
movk x14,#10485,lsl #32
movk x14,#16332,lsl #48
fmov d2,x14
fmadd d0,d1,d2,d0
.LcopyStartReady:
str d0,[sp,#32]
ldp d0,d2,[sp]
ldr d1,[sp,#16]
and w0,w23,#1
.LdanmuPath:
mov x9,#3
udiv x10,x23,x9
msub x10,x10,x9,x23
ucvtf d4,x10
movz x14,#0
movk x14,#16444,lsl #48
fmov d5,x14
fmul d4,d4,d5
movz x14,#0
movk x14,#16442,lsl #48
fmov d5,x14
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
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring16@PAGE
add x2, x2, .Lstring16@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
bl .Lkeyframes
mov x26,x0
mov x2,x25
adrp x1, .Lselector40@PAGE
ldr x1, [x1, .Lselector40@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring17@PAGE
add x2, x2, .Lstring17@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x2,x0
mov x0,x26
adrp x1, .Lselector41@PAGE
ldr x1, [x1, .Lselector41@PAGEOFF]
bl _objc_msgSend
.LpositionModeReady:
mov x0,x26
mov x1,x24
ldr d0,[sp,#32]
bl .LaddFlightAnimation
mov x0,x25
bl _CGPathRelease
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring18@PAGE
add x2, x2, .Lstring18@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
bl .Lkeyframes
adrp x1, .Lvar_fadeValues@PAGE
ldr x1, [x1, .Lvar_fadeValues@PAGEOFF]
adrp x2, .Lvar_fadeTimes@PAGE
ldr x2, [x2, .Lvar_fadeTimes@PAGEOFF]
mov x3,x24
ldr d0,[sp,#32]
bl .LaddValueAnimation
.LcopyDone:
add x23,x23,#1
adrp x9, .Lvar_flightCount@PAGE
ldr x9, [x9, .Lvar_flightCount@PAGEOFF]
cmp x23,x9
b.lo .Lcopies
adrp x0, .Lstring14@PAGE
add x0, x0, .Lstring14@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector42@PAGE
ldr x1, [x1, .Lselector42@PAGEOFF]
bl _objc_msgSend
mov x0,x22
bl _objc_retain
mov x19,x0
mov x0,#0
movz x1,#0x7800
movk x1,#0x2cb4,lsl #16
movk x1,#2,lsl #32
bl _dispatch_time
adrp x1, __dispatch_main_q@GOTPAGE
ldr x1, [x1, __dispatch_main_q@GOTPAGEOFF]
mov x2,x19
adrp x3, .LfinishBurst@PAGE
add x3, x3, .LfinishBurst@PAGEOFF
paciza x3
bl _dispatch_after_f
.LburstDone:
add sp,sp,#64
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LscheduleIconCleanup:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
cbz x0,.LiconCleanupScheduled
bl _objc_retain
mov x19,x0
mov x0,#0
movz x1,#0xbc00
movk x1,#0x65a0,lsl #16
movk x1,#1,lsl #32
bl _dispatch_time
adrp x1, __dispatch_main_q@GOTPAGE
ldr x1, [x1, __dispatch_main_q@GOTPAGEOFF]
mov x2,x19
adrp x3, .LfinishIconStage@PAGE
add x3, x3, .LfinishIconStage@PAGEOFF
paciza x3
bl _dispatch_after_f
.LiconCleanupScheduled:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LfinishIconStage:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x20, .Lvar_stage@PAGE
ldr x20, [x20, .Lvar_stage@PAGEOFF]
cmp x19,x20
b.ne .LreleaseIconStage
mov x0,x20
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LreleaseIconStage
bl .LhideOverlay
.LreleaseIconStage:
mov x0,x19
bl _objc_release
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LfinishBurst:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x1, .Lselector43@PAGE
ldr x1, [x1, .Lselector43@PAGEOFF]
bl _objc_msgSend
adrp x20, .Lvar_stage@PAGE
ldr x20, [x20, .Lvar_stage@PAGEOFF]
cbz x20,.LreleaseBurst
cmp x0,x20
b.ne .LreleaseBurst
mov x0,x19
adrp x1, .Lselector44@PAGE
ldr x1, [x1, .Lselector44@PAGEOFF]
bl _objc_msgSend
mov x0,x20
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LreleaseBurst
bl .LhideOverlay
.LreleaseBurst:
mov x0,x19
bl _objc_release
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LmakeSenderPath:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
sub sp,sp,#64
movz x14,#0
movk x14,#16424,lsl #48
fmov d3,x14
fadd d1,d1,d3
fsub d2,d2,d1
movz x14,#0
movk x14,#49152,lsl #32
movk x14,#16484,lsl #48
fmov d3,x14
fmin d2,d2,d3
fmov d3,xzr
fmax d2,d2,d3
.LdanmuProject:
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#49232,lsl #48
fmov d16,x14
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16480,lsl #48
fmov d17,x14
fadd d18,d0,d17
movz x14,#52429
movk x14,#52428,lsl #16
movk x14,#52428,lsl #32
movk x14,#16356,lsl #48
fmov d19,x14
fdiv d18,d18,d19
cbz w0,.LdanmuSignReady
fneg d18,d18
fmov d16,d0
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16464,lsl #48
fmov d17,x14
fadd d16,d16,d17
.LdanmuSignReady:
fmov d19,#0.5
adrp x9, .LdanmuRoute@PAGE
add x9, x9, .LdanmuRoute@PAGEOFF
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
bl _CGPathCreateMutable
mov x19,x0
mov x1,#0
ldp d0,d1,[sp]
bl _CGPathMoveToPoint
.LsmoothPath:
mov x0,x19
mov x1,#0
ldp d0,d1,[sp,#16]
ldp d2,d3,[sp,#32]
ldp d4,d5,[sp,#48]
bl _CGPathAddCurveToPoint
.LpathDone:
mov x0,x19
add sp,sp,#64
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lkeyframes:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x0, .Lstring19@PAGE
add x0, x0, .Lstring19@PAGEOFF
bl _objc_getClass
mov x2,x19
adrp x1, .Lselector45@PAGE
ldr x1, [x1, .Lselector45@PAGEOFF]
bl _objc_msgSend
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LaddFlightAnimation:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x1
adrp x1, .Lselector46@PAGE
ldr x1, [x1, .Lselector46@PAGEOFF]
bl _objc_msgSend
mov x0,x19
movz x14,#0
movk x14,#16417,lsl #48
fmov d0,x14
adrp x1, .Lselector47@PAGE
ldr x1, [x1, .Lselector47@PAGEOFF]
bl _objc_msgSend
mov x0,x20
mov x2,x19
mov x3,#0
adrp x1, .Lselector48@PAGE
ldr x1, [x1, .Lselector48@PAGEOFF]
bl _objc_msgSend
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LaddValueAnimation:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x2
mov x21,x3
fmov x22,d0
mov x2,x1
adrp x1, .Lselector49@PAGE
ldr x1, [x1, .Lselector49@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov x2,x20
adrp x1, .Lselector50@PAGE
ldr x1, [x1, .Lselector50@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov x1,x21
fmov d0,x22
bl .LaddFlightAnimation
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LprepareCurves:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .LopacityTimes@PAGE
add x0, x0, .LopacityTimes@PAGEOFF
mov x1,#6
bl .Lnumbers
bl _objc_retain
adrp x15, .Lvar_fadeTimes@PAGE
add x15, x15, .Lvar_fadeTimes@PAGEOFF
str x0,[x15]
adrp x0, .LsenderOpacity@PAGE
add x0, x0, .LsenderOpacity@PAGEOFF
mov x1,#6
bl .Lnumbers
bl _objc_retain
adrp x15, .Lvar_fadeValues@PAGE
add x15, x15, .Lvar_fadeValues@PAGEOFF
str x0,[x15]
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lnumbers:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x1
adrp x0, .Lstring20@PAGE
add x0, x0, .Lstring20@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector51@PAGE
ldr x1, [x1, .Lselector51@PAGEOFF]
bl _objc_msgSend
mov x21,x0
.LnextNumber:
adrp x0, .Lstring21@PAGE
add x0, x0, .Lstring21@PAGEOFF
bl _objc_getClass
ldr d0,[x19],#8
adrp x1, .Lselector52@PAGE
ldr x1, [x1, .Lselector52@PAGEOFF]
bl _objc_msgSend
mov x2,x0
mov x0,x21
adrp x1, .Lselector15@PAGE
ldr x1, [x1, .Lselector15@PAGEOFF]
bl _objc_msgSend
subs x20,x20,#1
b.ne .LnextNumber
mov x0,x21
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.balign 8
.LdanmuRoute:
.double .5,0,.68,0,.86,0,1.15,0
.LopacityTimes:
.double 0,.075,.78,.86,.93,1
.LsenderOpacity:
.double 1,1,1,.80,.28,0
.LopenOverlay:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lstring22@PAGE
add x0, x0, .Lstring22@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector53@PAGE
ldr x1, [x1, .Lselector53@PAGEOFF]
bl _objc_msgSend
mov x22,x0
cbz x22,.LopenDone
adrp x9, .Lvar_windowClass@PAGE
ldr x9, [x9, .Lvar_windowClass@PAGEOFF]
cbnz x9,.LchooseScene
adrp x0, .Lstring23@PAGE
add x0, x0, .Lstring23@PAGEOFF
bl _objc_getClass
cbz x0,.LopenDone
adrp x1, .Lstring24@PAGE
add x1, x1, .Lstring24@PAGEOFF
mov x2,#0
bl _objc_allocateClassPair
cbz x0,.LopenDone
mov x19,x0
adrp x1, .Lselector54@PAGE
ldr x1, [x1, .Lselector54@PAGEOFF]
mov x0,x19
adrp x2, .Lyes@PAGE
add x2, x2, .Lyes@PAGEOFF
paciza x2
adrp x3, .Lstring25@PAGE
add x3, x3, .Lstring25@PAGEOFF
bl _class_addMethod
adrp x1, .Lselector55@PAGE
ldr x1, [x1, .Lselector55@PAGEOFF]
mov x0,x19
adrp x2, .Lno@PAGE
add x2, x2, .Lno@PAGEOFF
paciza x2
adrp x3, .Lstring25@PAGE
add x3, x3, .Lstring25@PAGEOFF
bl _class_addMethod
adrp x1, .Lselector56@PAGE
ldr x1, [x1, .Lselector56@PAGEOFF]
mov x0,x19
adrp x2, .Lno@PAGE
add x2, x2, .Lno@PAGEOFF
paciza x2
adrp x3, .Lstring26@PAGE
add x3, x3, .Lstring26@PAGEOFF
bl _class_addMethod
mov x0,x19
bl _objc_registerClassPair
adrp x15, .Lvar_windowClass@PAGE
add x15, x15, .Lvar_windowClass@PAGEOFF
str x19,[x15]
.LchooseScene:
adrp x0, .Lstring12@PAGE
add x0, x0, .Lstring12@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector18@PAGE
ldr x1, [x1, .Lselector18@PAGEOFF]
bl _objc_msgSend
mov x25,x0
mov x0,x22
adrp x1, .Lselector57@PAGE
ldr x1, [x1, .Lselector57@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector58@PAGE
ldr x1, [x1, .Lselector58@PAGEOFF]
bl _objc_msgSend
mov x23,x0
mov x19,#0
.LnextScene:
mov x0,x23
adrp x1, .Lselector59@PAGE
ldr x1, [x1, .Lselector59@PAGEOFF]
bl _objc_msgSend
cbz x0,.LsceneChosen
mov x24,x0
adrp x0, .Lstring27@PAGE
add x0, x0, .Lstring27@PAGEOFF
bl _objc_getClass
mov x2,x0
mov x0,x24
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbz w0,.LnextScene
adrp x0, .Lstring28@PAGE
add x0, x0, .Lstring28@PAGEOFF
bl _objc_getClass
cbz x0,.LtestAperture
mov x2,x0
mov x0,x24
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbnz w0,.LnextScene
.LtestAperture:
adrp x0, .Lstring29@PAGE
add x0, x0, .Lstring29@PAGEOFF
bl _objc_getClass
cbz x0,.LtestScreen
mov x2,x0
mov x0,x24
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbnz w0,.LnextScene
.LtestScreen:
mov x0,x24
adrp x1, .Lselector60@PAGE
ldr x1, [x1, .Lselector60@PAGEOFF]
bl _objc_msgSend
cmp x0,x25
b.ne .LnextScene
mov x0,x24
adrp x1, .Lselector61@PAGE
ldr x1, [x1, .Lselector61@PAGEOFF]
bl _objc_msgSend
cbz x0,.LactiveScene
cmp x0,#1
csel x19,x24,x19,eq
b .LnextScene
.LactiveScene:
mov x19,x24
.LsceneChosen:
cbnz x19,.LcreateWindow
mov x0,x22
adrp x1, .Lselector62@PAGE
ldr x1, [x1, .Lselector62@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector63@PAGE
ldr x1, [x1, .Lselector63@PAGEOFF]
bl _objc_msgSend
mov x19,x0
.LcreateWindow:
adrp x0, .Lvar_windowClass@PAGE
ldr x0, [x0, .Lvar_windowClass@PAGEOFF]
adrp x1, .Lselector64@PAGE
ldr x1, [x1, .Lselector64@PAGEOFF]
bl _objc_msgSend
mov x20,x0
cbz x19,.LlegacyWindow
mov x2,x19
adrp x1, .Lselector65@PAGE
ldr x1, [x1, .Lselector65@PAGEOFF]
bl _objc_msgSend
mov x20,x0
mov x0,x19
adrp x1, .Lselector66@PAGE
ldr x1, [x1, .Lselector66@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
mov x0,x20
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x20
b .LwindowCreated
.LlegacyWindow:
mov x0,x25
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
mov x0,x20
adrp x1, .Lselector67@PAGE
ldr x1, [x1, .Lselector67@PAGEOFF]
bl _objc_msgSend
.LwindowCreated:
cbz x0,.LopenDone
mov x19,x0
adrp x15, .Lvar_window@PAGE
add x15, x15, .Lvar_window@PAGEOFF
str x19,[x15]
str x0,[sp,#-16]!
adrp x2, .Lselector68@PAGE
ldr x2, [x2, .Lselector68@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LwindowFlags
mov w2,#1
adrp x1, .Lselector68@PAGE
ldr x1, [x1, .Lselector68@PAGEOFF]
bl _objc_msgSend
.LwindowFlags:
mov x0,x19
mov w2,#0
adrp x1, .Lselector69@PAGE
ldr x1, [x1, .Lselector69@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov w2,#0
adrp x1, .Lselector70@PAGE
ldr x1, [x1, .Lselector70@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov w2,#1
adrp x1, .Lselector71@PAGE
ldr x1, [x1, .Lselector71@PAGEOFF]
bl _objc_msgSend
mov x0,x19
movz x14,#0
movk x14,#61952,lsl #32
movk x14,#16561,lsl #48
fmov d0,x14
adrp x1, .Lselector72@PAGE
ldr x1, [x1, .Lselector72@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring30@PAGE
add x0, x0, .Lstring30@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector73@PAGE
ldr x1, [x1, .Lselector73@PAGEOFF]
bl _objc_msgSend
mov x21,x0
mov x0,x19
mov x2,x21
adrp x1, .Lselector74@PAGE
ldr x1, [x1, .Lselector74@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring31@PAGE
add x0, x0, .Lstring31@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector1@PAGE
ldr x1, [x1, .Lselector1@PAGEOFF]
bl _objc_msgSend
mov x22,x0
mov x0,x19
mov x2,x22
adrp x1, .Lselector75@PAGE
ldr x1, [x1, .Lselector75@PAGEOFF]
bl _objc_msgSend
mov x0,x22
adrp x1, .Lselector76@PAGE
ldr x1, [x1, .Lselector76@PAGEOFF]
bl _objc_msgSend
mov x23,x0
mov x2,x21
adrp x1, .Lselector74@PAGE
ldr x1, [x1, .Lselector74@PAGEOFF]
bl _objc_msgSend
mov x0,x23
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x24,x0
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x25,x0
mov x0,x19
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
mov x0,x25
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_stage@PAGE
add x15, x15, .Lvar_stage@PAGEOFF
str x25,[x15]
mov x2,x25
mov x0,x24
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov w2,#0
adrp x1, .Lselector77@PAGE
ldr x1, [x1, .Lselector77@PAGEOFF]
bl _objc_msgSend
mov x0,x19
adrp x1, .Lselector78@PAGE
ldr x1, [x1, .Lselector78@PAGEOFF]
bl _objc_msgSend
bl .LhostWindow
mov x0,x22
bl _objc_release
.LopenDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lyes:
mov w0,#1
ret
.Lno:
mov w0,#0
ret
.LhostWindow:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lstring32@PAGE
add x0, x0, .Lstring32@PAGEOFF
bl _objc_getClass
cbz x0,.LhostDone
adrp x1, .Lselector1@PAGE
ldr x1, [x1, .Lselector1@PAGEOFF]
bl _objc_msgSend
mov x19,x0
str x0,[sp,#-16]!
adrp x2, .Lselector79@PAGE
ldr x2, [x2, .Lselector79@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
cbz w0,.LreleaseHost
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector80@PAGE
ldr x2, [x2, .Lselector80@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
cbz w0,.LreleaseHost
adrp x0, .Lvar_window@PAGE
ldr x0, [x0, .Lvar_window@PAGEOFF]
str x0,[sp,#-16]!
adrp x2, .Lselector81@PAGE
ldr x2, [x2, .Lselector81@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector81@PAGE
ldr x1, [x1, .Lselector81@PAGEOFF]
bl _objc_msgSend
mov w20,w0
cbz w20,.LreleaseHost
adrp x2, .Lselector80@PAGE
ldr x2, [x2, .Lselector80@PAGEOFF]
mov x0,x19
adrp x1, .Lselector82@PAGE
ldr x1, [x1, .Lselector82@PAGEOFF]
bl _objc_msgSend
mov x2,#3
adrp x1, .Lselector83@PAGE
ldr x1, [x1, .Lselector83@PAGEOFF]
bl _objc_msgSend
cbz x0,.LreleaseHost
ldrb w9,[x0]
cmp w9,#'f'
b.ne .LdoubleLevel
movz x14,#0
movk x14,#61952,lsl #32
movk x14,#16561,lsl #48
fmov d0,x14
fcvt s0,d0
b .LregisterContext
.LdoubleLevel:
cmp w9,#'d'
b.ne .LreleaseHost
movz x14,#0
movk x14,#61952,lsl #32
movk x14,#16561,lsl #48
fmov d0,x14
.LregisterContext:
mov x0,x19
mov w2,w20
adrp x1, .Lselector80@PAGE
ldr x1, [x1, .Lselector80@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_hosting@PAGE
add x15, x15, .Lvar_hosting@PAGEOFF
str x19,[x15]
adrp x15, .Lvar_hostedContext@PAGE
add x15, x15, .Lvar_hostedContext@PAGEOFF
str x20,[x15]
b .LhostDone
.LreleaseHost:
mov x0,x19
bl _objc_release
.LhostDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LcleanupEmptyOverlay:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x20, .Lvar_stage@PAGE
ldr x20, [x20, .Lvar_stage@PAGEOFF]
cbz x20,.LemptyCleanupDone
cmp x19,x20
b.ne .LemptyCleanupDone
mov x0,x20
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LemptyCleanupDone
bl .LhideOverlay
.LemptyCleanupDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LhideOverlay:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x19, .Lvar_window@PAGE
ldr x19, [x19, .Lvar_window@PAGEOFF]
cbz x19,.LhideDone
adrp x15, .Lvar_window@PAGE
add x15, x15, .Lvar_window@PAGEOFF
str xzr,[x15]
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
adrp x15, .Lvar_stage@PAGE
add x15, x15, .Lvar_stage@PAGEOFF
str xzr,[x15]
adrp x1, .Lselector44@PAGE
ldr x1, [x1, .Lselector44@PAGEOFF]
bl _objc_msgSend
adrp x20, .Lvar_hosting@PAGE
ldr x20, [x20, .Lvar_hosting@PAGEOFF]
cbz x20,.LhideWindow
adrp x17, .Lvar_hostedContext@PAGE
ldr w2, [x17, .Lvar_hostedContext@PAGEOFF]
mov x0,x20
adrp x1, .Lselector79@PAGE
ldr x1, [x1, .Lselector79@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_hosting@PAGE
add x15, x15, .Lvar_hosting@PAGEOFF
str xzr,[x15]
adrp x15, .Lvar_hostedContext@PAGE
add x15, x15, .Lvar_hostedContext@PAGEOFF
str xzr,[x15]
mov x0,x20
bl _objc_release
.LhideWindow:
mov x0,x19
mov w2,#1
adrp x1, .Lselector77@PAGE
ldr x1, [x1, .Lselector77@PAGEOFF]
bl _objc_msgSend
mov x0,x19
bl _objc_release
.LhideDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lbootstrap:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x19, .LselectorNames@PAGE
add x19, x19, .LselectorNames@PAGEOFF
mov x20,x19
adrp x21, .LselectorSlots@PAGE
add x21, x21, .LselectorSlots@PAGEOFF
mov w22,#84
.LbindSelector:
ldrsw x0,[x20],#4
add x0,x19,x0
bl _sel_registerName
str x0,[x21],#8
subs w22,w22,#1
b.ne .LbindSelector
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
b .Linitializer
.balign 4
.LselectorNames:
.long .Lstring33-.LselectorNames
.long .Lstring34-.LselectorNames
.long .Lstring35-.LselectorNames
.long .Lstring36-.LselectorNames
.long .Lstring37-.LselectorNames
.long .Lstring38-.LselectorNames
.long .Lstring39-.LselectorNames
.long .Lstring40-.LselectorNames
.long .Lstring41-.LselectorNames
.long .Lstring42-.LselectorNames
.long .Lstring43-.LselectorNames
.long .Lstring44-.LselectorNames
.long .Lstring45-.LselectorNames
.long .Lstring46-.LselectorNames
.long .Lstring47-.LselectorNames
.long .Lstring48-.LselectorNames
.long .Lstring49-.LselectorNames
.long .Lstring50-.LselectorNames
.long .Lstring51-.LselectorNames
.long .Lstring52-.LselectorNames
.long .Lstring53-.LselectorNames
.long .Lstring54-.LselectorNames
.long .Lstring55-.LselectorNames
.long .Lstring56-.LselectorNames
.long .Lstring57-.LselectorNames
.long .Lstring58-.LselectorNames
.long .Lstring59-.LselectorNames
.long .Lstring60-.LselectorNames
.long .Lstring61-.LselectorNames
.long .Lstring62-.LselectorNames
.long .Lstring63-.LselectorNames
.long .Lstring64-.LselectorNames
.long .Lstring65-.LselectorNames
.long .Lstring66-.LselectorNames
.long .Lstring67-.LselectorNames
.long .Lstring68-.LselectorNames
.long .Lstring69-.LselectorNames
.long .Lstring70-.LselectorNames
.long .Lstring71-.LselectorNames
.long .Lstring72-.LselectorNames
.long .Lstring73-.LselectorNames
.long .Lstring74-.LselectorNames
.long .Lstring75-.LselectorNames
.long .Lstring76-.LselectorNames
.long .Lstring77-.LselectorNames
.long .Lstring78-.LselectorNames
.long .Lstring79-.LselectorNames
.long .Lstring80-.LselectorNames
.long .Lstring81-.LselectorNames
.long .Lstring82-.LselectorNames
.long .Lstring83-.LselectorNames
.long .Lstring84-.LselectorNames
.long .Lstring85-.LselectorNames
.long .Lstring86-.LselectorNames
.long .Lstring87-.LselectorNames
.long .Lstring88-.LselectorNames
.long .Lstring89-.LselectorNames
.long .Lstring90-.LselectorNames
.long .Lstring91-.LselectorNames
.long .Lstring92-.LselectorNames
.long .Lstring93-.LselectorNames
.long .Lstring94-.LselectorNames
.long .Lstring95-.LselectorNames
.long .Lstring96-.LselectorNames
.long .Lstring97-.LselectorNames
.long .Lstring98-.LselectorNames
.long .Lstring99-.LselectorNames
.long .Lstring100-.LselectorNames
.long .Lstring101-.LselectorNames
.long .Lstring102-.LselectorNames
.long .Lstring103-.LselectorNames
.long .Lstring104-.LselectorNames
.long .Lstring105-.LselectorNames
.long .Lstring106-.LselectorNames
.long .Lstring107-.LselectorNames
.long .Lstring108-.LselectorNames
.long .Lstring109-.LselectorNames
.long .Lstring110-.LselectorNames
.long .Lstring111-.LselectorNames
.long .Lstring112-.LselectorNames
.long .Lstring113-.LselectorNames
.long .Lstring114-.LselectorNames
.long .Lstring115-.LselectorNames
.long .Lstring116-.LselectorNames




























native_end:
strings_start:
.Lstring0:
.asciz "NSString"
.Lstring1:
.asciz "com.jsxl.islandcanvas.notificationflight/changed"
.Lstring2:
.asciz "com.apple.springboard.lockstate"
.Lstring3:
.asciz "com.jsxl.islandcanvas.notificationflight"
.Lstring4:
.asciz "Enabled"
.Lstring5:
.asciz "IslandEnabled"
.Lstring6:
.asciz "FlightTrailEnabledV3"
.Lstring7:
.asciz "FlightCount"
.Lstring8:
.asciz "NSMutableOrderedSet"
.Lstring9:
.asciz "NCNotificationDispatcher"
.Lstring10:
.asciz "NCNotificationStructuredListViewController"
.Lstring11:
.asciz "SBBacklightController"
.Lstring12:
.asciz "UIScreen"
.Lstring13:
.asciz "UIImage"
.Lstring14:
.asciz "CATransaction"
.Lstring15:
.asciz "CALayer"
.Lstring16:
.asciz "position"
.Lstring17:
.asciz "paced"
.Lstring18:
.asciz "opacity"
.Lstring19:
.asciz "CAKeyframeAnimation"
.Lstring20:
.asciz "NSMutableArray"
.Lstring21:
.asciz "NSNumber"
.Lstring22:
.asciz "UIApplication"
.Lstring23:
.asciz "UIWindow"
.Lstring24:
.asciz "ICNIFOverlayWindow"
.Lstring25:
.asciz "B@:"
.Lstring26:
.asciz "@@:{CGPoint=dd}@"
.Lstring27:
.asciz "UIWindowScene"
.Lstring28:
.asciz "SBAccessoryWindowScene"
.Lstring29:
.asciz "SBSystemApertureWindowScene"
.Lstring30:
.asciz "UIColor"
.Lstring31:
.asciz "UIViewController"
.Lstring32:
.asciz "SBSAccessibilityWindowHostingController"
.Lstring33:
.asciz "stringWithUTF8String:"
.Lstring34:
.asciz "new"
.Lstring35:
.asciz "removeAllObjects"
.Lstring36:
.asciz "postNotificationWithRequest:"
.Lstring37:
.asciz "insertNotificationRequest:"
.Lstring38:
.asciz "sharedInstance"
.Lstring39:
.asciz "respondsToSelector:"
.Lstring40:
.asciz "screenIsOn"
.Lstring41:
.asciz "sectionIdentifier"
.Lstring42:
.asciz "bulletin"
.Lstring43:
.asciz "sectionID"
.Lstring44:
.asciz "isKindOfClass:"
.Lstring45:
.asciz "length"
.Lstring46:
.asciz "notificationIdentifier"
.Lstring47:
.asciz "containsObject:"
.Lstring48:
.asciz "addObject:"
.Lstring49:
.asciz "count"
.Lstring50:
.asciz "removeObjectAtIndex:"
.Lstring51:
.asciz "mainScreen"
.Lstring52:
.asciz "scale"
.Lstring53:
.asciz "_applicationIconImageForBundleIdentifier:format:scale:"
.Lstring54:
.asciz "CGImage"
.Lstring55:
.asciz "imageWithContentsOfFile:"
.Lstring56:
.asciz "timestamp"
.Lstring57:
.asciz "timeIntervalSinceNow"
.Lstring58:
.asciz "sublayers"
.Lstring59:
.asciz "begin"
.Lstring60:
.asciz "setDisableActions:"
.Lstring61:
.asciz "bounds"
.Lstring62:
.asciz "setFrame:"
.Lstring63:
.asciz "safeAreaInsets"
.Lstring64:
.asciz "layer"
.Lstring65:
.asciz "addSublayer:"
.Lstring66:
.asciz "convertTime:fromLayer:"
.Lstring67:
.asciz "setBounds:"
.Lstring68:
.asciz "setContents:"
.Lstring69:
.asciz "setContentsScale:"
.Lstring70:
.asciz "setCornerRadius:"
.Lstring71:
.asciz "setMasksToBounds:"
.Lstring72:
.asciz "setOpacity:"
.Lstring73:
.asciz "setPath:"
.Lstring74:
.asciz "setCalculationMode:"
.Lstring75:
.asciz "commit"
.Lstring76:
.asciz "superlayer"
.Lstring77:
.asciz "removeFromSuperlayer"
.Lstring78:
.asciz "animationWithKeyPath:"
.Lstring79:
.asciz "setBeginTime:"
.Lstring80:
.asciz "setDuration:"
.Lstring81:
.asciz "addAnimation:forKey:"
.Lstring82:
.asciz "setValues:"
.Lstring83:
.asciz "setKeyTimes:"
.Lstring84:
.asciz "array"
.Lstring85:
.asciz "numberWithDouble:"
.Lstring86:
.asciz "sharedApplication"
.Lstring87:
.asciz "_ignoresHitTest"
.Lstring88:
.asciz "canBecomeKeyWindow"
.Lstring89:
.asciz "hitTest:withEvent:"
.Lstring90:
.asciz "connectedScenes"
.Lstring91:
.asciz "objectEnumerator"
.Lstring92:
.asciz "nextObject"
.Lstring93:
.asciz "screen"
.Lstring94:
.asciz "activationState"
.Lstring95:
.asciz "keyWindow"
.Lstring96:
.asciz "windowScene"
.Lstring97:
.asciz "alloc"
.Lstring98:
.asciz "initWithWindowScene:"
.Lstring99:
.asciz "coordinateSpace"
.Lstring100:
.asciz "initWithFrame:"
.Lstring101:
.asciz "_setIgnoresHitTest:"
.Lstring102:
.asciz "setUserInteractionEnabled:"
.Lstring103:
.asciz "setOpaque:"
.Lstring104:
.asciz "setAccessibilityElementsHidden:"
.Lstring105:
.asciz "setWindowLevel:"
.Lstring106:
.asciz "clearColor"
.Lstring107:
.asciz "setBackgroundColor:"
.Lstring108:
.asciz "setRootViewController:"
.Lstring109:
.asciz "view"
.Lstring110:
.asciz "setHidden:"
.Lstring111:
.asciz "layoutIfNeeded"
.Lstring112:
.asciz "unregisterWindowWithContextID:"
.Lstring113:
.asciz "registerWindowWithContextID:atLevel:"
.Lstring114:
.asciz "_contextId"
.Lstring115:
.asciz "methodSignatureForSelector:"
.Lstring116:
.asciz "getArgumentTypeAtIndex:"
strings_end:
.section __DATA,__data
.p2align 3
.Lvar_enabled:
.quad 0
.Lvar_booted:
.quad 0
.Lvar_original:
.quad 0
.Lvar_retryCount:
.quad 0
.Lvar_recentIDs:
.quad 0
.Lvar_window:
.quad 0
.Lvar_stage:
.quad 0
.Lvar_hosting:
.quad 0
.Lvar_hostedContext:
.quad 0
.Lvar_windowClass:
.quad 0
.Lvar_flightCount:
.quad 0
.Lvar_fadeTimes:
.quad 0
.Lvar_fadeValues:
.quad 0
.Lvar_particleEnabled:
.quad 0
.Lvar_danmuEnabled:
.quad 0
.Lvar_islandEnabled:
.quad 0
.LselectorSlots:
.Lselector0:
.quad 0
.Lselector1:
.quad 0
.Lselector2:
.quad 0
.Lselector3:
.quad 0
.Lselector4:
.quad 0
.Lselector5:
.quad 0
.Lselector6:
.quad 0
.Lselector7:
.quad 0
.Lselector8:
.quad 0
.Lselector9:
.quad 0
.Lselector10:
.quad 0
.Lselector11:
.quad 0
.Lselector12:
.quad 0
.Lselector13:
.quad 0
.Lselector14:
.quad 0
.Lselector15:
.quad 0
.Lselector16:
.quad 0
.Lselector17:
.quad 0
.Lselector18:
.quad 0
.Lselector19:
.quad 0
.Lselector20:
.quad 0
.Lselector21:
.quad 0
.Lselector22:
.quad 0
.Lselector23:
.quad 0
.Lselector24:
.quad 0
.Lselector25:
.quad 0
.Lselector26:
.quad 0
.Lselector27:
.quad 0
.Lselector28:
.quad 0
.Lselector29:
.quad 0
.Lselector30:
.quad 0
.Lselector31:
.quad 0
.Lselector32:
.quad 0
.Lselector33:
.quad 0
.Lselector34:
.quad 0
.Lselector35:
.quad 0
.Lselector36:
.quad 0
.Lselector37:
.quad 0
.Lselector38:
.quad 0
.Lselector39:
.quad 0
.Lselector40:
.quad 0
.Lselector41:
.quad 0
.Lselector42:
.quad 0
.Lselector43:
.quad 0
.Lselector44:
.quad 0
.Lselector45:
.quad 0
.Lselector46:
.quad 0
.Lselector47:
.quad 0
.Lselector48:
.quad 0
.Lselector49:
.quad 0
.Lselector50:
.quad 0
.Lselector51:
.quad 0
.Lselector52:
.quad 0
.Lselector53:
.quad 0
.Lselector54:
.quad 0
.Lselector55:
.quad 0
.Lselector56:
.quad 0
.Lselector57:
.quad 0
.Lselector58:
.quad 0
.Lselector59:
.quad 0
.Lselector60:
.quad 0
.Lselector61:
.quad 0
.Lselector62:
.quad 0
.Lselector63:
.quad 0
.Lselector64:
.quad 0
.Lselector65:
.quad 0
.Lselector66:
.quad 0
.Lselector67:
.quad 0
.Lselector68:
.quad 0
.Lselector69:
.quad 0
.Lselector70:
.quad 0
.Lselector71:
.quad 0
.Lselector72:
.quad 0
.Lselector73:
.quad 0
.Lselector74:
.quad 0
.Lselector75:
.quad 0
.Lselector76:
.quad 0
.Lselector77:
.quad 0
.Lselector78:
.quad 0
.Lselector79:
.quad 0
.Lselector80:
.quad 0
.Lselector81:
.quad 0
.Lselector82:
.quad 0
.Lselector83:
.quad 0
state_end:
.text
.p2align 2
.LICNIFDanmuPath:
b _ICNIFDanmuPath

.text
.p2align 2
.LICNIFStartIslandAnimation:
b _ICNIFStartIslandAnimation

.text
.globl _ICNIFCleanupEmptyOverlayNative
_ICNIFCleanupEmptyOverlayNative:
b .LcleanupEmptyOverlay

.section __DATA,__mod_init_func,mod_init_funcs
.p2align 3
.quad _ICNIFNotificationFlightModuleInit

.text
.globl _ICNIFNotificationFlightModuleInit
_ICNIFNotificationFlightModuleInit:
b .Lbootstrap
#else
.text
.Linitializer:
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,#0
adrp x2, .Lboot@PAGE
add x2, x2, .Lboot@PAGEOFF
b _dispatch_async_f
.Lboot:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
bl _ICNIFTargetAllowed
cbz w0,.LbootDone
adrp x9, .Lvar_booted@PAGE
ldr x9, [x9, .Lvar_booted@PAGEOFF]
cbnz x9,.LbootDone
mov x9,#1
adrp x15, .Lvar_booted@PAGE
add x15, x15, .Lvar_booted@PAGEOFF
str x9,[x15]
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring1@PAGE
add x2, x2, .Lstring1@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
adrp x1, .LpreferencesNotice@PAGE
add x1, x1, .LpreferencesNotice@PAGEOFF
bl .LobserveDarwin
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring2@PAGE
add x2, x2, .Lstring2@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
adrp x1, .LscreenNotice@PAGE
add x1, x1, .LscreenNotice@PAGEOFF
bl .LobserveDarwin
bl .LrefreshPreferences
.LbootDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LobserveDarwin:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x1
bl _CFNotificationCenterGetDarwinNotifyCenter
adrp x1, .Lvar_booted@PAGE
add x1, x1, .Lvar_booted@PAGEOFF
mov x2,x20
mov x3,x19
mov x4,#0
mov x5,#4
bl _CFNotificationCenterAddObserver
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LpreferencesNotice:
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,#0
adrp x2, .LrefreshPreferences@PAGE
add x2, x2, .LrefreshPreferences@PAGEOFF
b _dispatch_async_f
.LscreenNotice:
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,#0
adrp x2, .LscreenChanged@PAGE
add x2, x2, .LscreenChanged@PAGEOFF
b _dispatch_async_f
.LscreenChanged:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
bl .LscreenOn
cbnz w0,.LscreenStable
bl .LhideOverlay
.LscreenStable:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LrefreshPreferences:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
sub sp,sp,#16
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring3@PAGE
add x2, x2, .Lstring3@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x19,x0
bl _CFPreferencesAppSynchronize
cbnz w0,.LreadPreferences
adrp x15, .Lvar_enabled@PAGE
add x15, x15, .Lvar_enabled@PAGEOFF
str xzr,[x15]
adrp x15, .Lvar_danmuEnabled@PAGE
add x15, x15, .Lvar_danmuEnabled@PAGEOFF
str xzr,[x15]
adrp x15, .Lvar_islandEnabled@PAGE
add x15, x15, .Lvar_islandEnabled@PAGEOFF
str xzr,[x15]
b .Ldisabled
.LreadPreferences:
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring4@PAGE
add x2, x2, .Lstring4@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,#0
bl _CFPreferencesGetAppBooleanValue
and w9,w0,#1
adrp x15, .Lvar_danmuEnabled@PAGE
add x15, x15, .Lvar_danmuEnabled@PAGEOFF
str x9,[x15]
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring5@PAGE
add x2, x2, .Lstring5@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,sp
strb wzr,[sp]
bl _CFPreferencesGetAppBooleanValue
ldrb w10,[sp]
cbnz w10,.LislandPreferenceRead
mov w0,#0
.LislandPreferenceRead:
and w0,w0,#1
adrp x15, .Lvar_islandEnabled@PAGE
add x15, x15, .Lvar_islandEnabled@PAGEOFF
str x0,[x15]
adrp x9, .Lvar_danmuEnabled@PAGE
ldr x9, [x9, .Lvar_danmuEnabled@PAGEOFF]
adrp x10, .Lvar_islandEnabled@PAGE
ldr x10, [x10, .Lvar_islandEnabled@PAGEOFF]
orr x9,x9,x10
adrp x15, .Lvar_enabled@PAGE
add x15, x15, .Lvar_enabled@PAGEOFF
stlr x9,[x15]
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring6@PAGE
add x2, x2, .Lstring6@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,sp
strb wzr,[sp]
bl _CFPreferencesGetAppBooleanValue
ldrb w10,[sp]
cbnz w10,.LparticlePreferenceRead
mov w0,#0
.LparticlePreferenceRead:
and w0,w0,#1
adrp x15, .Lvar_particleEnabled@PAGE
add x15, x15, .Lvar_particleEnabled@PAGEOFF
str x0,[x15]
adrp x9, .Lvar_enabled@PAGE
ldr x9, [x9, .Lvar_enabled@PAGEOFF]
cbz x9,.Ldisabled
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring7@PAGE
add x2, x2, .Lstring7@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x1,x19
mov x2,#0
bl _CFPreferencesGetAppIntegerValue
cmp x0,#1
b.lo .LinvalidCount
cmp x0,#10
b.ls .LvalidCount
.LinvalidCount:
mov x0,#3
.LvalidCount:
adrp x15, .Lvar_flightCount@PAGE
add x15, x15, .Lvar_flightCount@PAGEOFF
str x0,[x15]
adrp x9, .Lvar_original@PAGE
ldr x9, [x9, .Lvar_original@PAGEOFF]
cbnz x9,.LpreferencesDone
adrp x9, .Lvar_recentIDs@PAGE
ldr x9, [x9, .Lvar_recentIDs@PAGEOFF]
cbnz x9,.LtryInstall
adrp x0, .Lstring8@PAGE
add x0, x0, .Lstring8@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector1@PAGE
ldr x1, [x1, .Lselector1@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_recentIDs@PAGE
add x15, x15, .Lvar_recentIDs@PAGEOFF
str x0,[x15]
bl .LprepareCurves
.LtryInstall:
adrp x15, .Lvar_retryCount@PAGE
add x15, x15, .Lvar_retryCount@PAGEOFF
str xzr,[x15]
bl .LinstallWhenReady
b .LpreferencesDone
.Ldisabled:
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
adrp x1, .Lselector2@PAGE
ldr x1, [x1, .Lselector2@PAGEOFF]
bl _objc_msgSend
bl .LhideOverlay
.LpreferencesDone:
add sp,sp,#16
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LinstallWhenReady:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x9, .Lvar_enabled@PAGE
ldr x9, [x9, .Lvar_enabled@PAGEOFF]
cbz x9,.LinstallDone
adrp x9, .Lvar_original@PAGE
ldr x9, [x9, .Lvar_original@PAGEOFF]
cbnz x9,.LinstallDone
bl .LinstallHook
adrp x9, .Lvar_original@PAGE
ldr x9, [x9, .Lvar_original@PAGEOFF]
cbnz x9,.LinstallDone
adrp x9, .Lvar_retryCount@PAGE
ldr x9, [x9, .Lvar_retryCount@PAGEOFF]
add x9,x9,#1
adrp x15, .Lvar_retryCount@PAGE
add x15, x15, .Lvar_retryCount@PAGEOFF
str x9,[x15]
cmp x9,#15
b.hs .LinstallDone
mov x0,#0
movz x1,#0xca00
movk x1,#0x3b9a,lsl #16
bl _dispatch_time
adrp x1, __dispatch_main_q@GOTPAGE
ldr x1, [x1, __dispatch_main_q@GOTPAGEOFF]
mov x2,#0
adrp x3, .LinstallWhenReady@PAGE
add x3, x3, .LinstallWhenReady@PAGEOFF
bl _dispatch_after_f
.LinstallDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LinstallHook:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
bl _ICNIFTargetAllowed
cbz w0,.LhookDone
adrp x0, .Lstring9@PAGE
add x0, x0, .Lstring9@PAGEOFF
bl _objc_getClass
mov x19,x0
adrp x20, .Lselector3@PAGE
ldr x20, [x20, .Lselector3@PAGEOFF]
bl .LcompatibleMethod
cbnz x0,.LreplaceMethod
adrp x0, .Lstring10@PAGE
add x0, x0, .Lstring10@PAGEOFF
bl _objc_getClass
mov x19,x0
adrp x20, .Lselector4@PAGE
ldr x20, [x20, .Lselector4@PAGEOFF]
bl .LcompatibleMethod
cbz x0,.LhookDone
.LreplaceMethod:
mov x0,x19
mov x1,x20
adrp x2, .LobserveAlert@PAGE
add x2, x2, .LobserveAlert@PAGEOFF
adrp x3, .Lvar_original@PAGE
add x3, x3, .Lvar_original@PAGEOFF
bl _ICNIFInstallHook
.LhookDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LcompatibleMethod:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x0,x19
mov x1,x20
bl _class_getInstanceMethod
mov x21,x0
cbz x0,.LmethodRejected
bl _method_getNumberOfArguments
cmp w0,#3
b.ne .LmethodRejected
mov x0,x21
bl _method_getTypeEncoding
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
bl _method_getArgumentType
ldrb w9,[sp]
add sp,sp,#16
cmp w9,#'@'
csel x0,x21,xzr,eq
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LmethodRejected:
mov x0,#0
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LobserveAlert:
adrp x15, .Lvar_enabled@PAGE
add x15, x15, .Lvar_enabled@PAGEOFF
ldar x9,[x15]
cbz x9,.LforwardAlert
cbz x2,.LforwardAlert
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x21,x0
mov x22,x1
mov x0,x2
bl _objc_retain
mov x19,x0
mov x2,x19
mov x0,x21
mov x1,x22
adrp x16, .Lvar_original@PAGE
ldr x16, [x16, .Lvar_original@PAGEOFF]
blr x16
mov x20,x0
adrp x0, __dispatch_main_q@GOTPAGE
ldr x0, [x0, __dispatch_main_q@GOTPAGEOFF]
mov x1,x19
adrp x2, .LnotificationVisuals@PAGE
add x2, x2, .LnotificationVisuals@PAGEOFF
bl _dispatch_async_f
mov x0,x20
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LforwardAlert:
adrp x16, .Lvar_original@PAGE
ldr x16, [x16, .Lvar_original@PAGEOFF]
br x16
.LnotificationVisuals:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x9, .Lvar_enabled@PAGE
ldr x9, [x9, .Lvar_enabled@PAGEOFF]
cbz x9,.LreleaseRequest
bl .LscreenOn
cbz w0,.LreleaseRequest
mov x0,x19
bl .Larrived
.LreleaseRequest:
mov x0,x19
bl _objc_release
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LscreenOn:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lstring11@PAGE
add x0, x0, .Lstring11@PAGEOFF
bl _objc_getClass
str x0,[sp,#-16]!
adrp x2, .Lselector5@PAGE
ldr x2, [x2, .Lselector5@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector5@PAGE
ldr x1, [x1, .Lselector5@PAGEOFF]
bl _objc_msgSend
str x0,[sp,#-16]!
adrp x2, .Lselector7@PAGE
ldr x2, [x2, .Lselector7@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LunknownScreen
adrp x1, .Lselector7@PAGE
ldr x1, [x1, .Lselector7@PAGEOFF]
bl _objc_msgSend
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LunknownScreen:
mov w0,#1
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Larrived:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
bl .LnotificationIsFresh
cbz w0,.LarrivedDone
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector8@PAGE
ldr x2, [x2, .Lselector8@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector8@PAGE
ldr x1, [x1, .Lselector8@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LgotSender
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector9@PAGE
ldr x2, [x2, .Lselector9@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector9@PAGE
ldr x1, [x1, .Lselector9@PAGEOFF]
bl _objc_msgSend
str x0,[sp,#-16]!
adrp x2, .Lselector10@PAGE
ldr x2, [x2, .Lselector10@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector10@PAGE
ldr x1, [x1, .Lselector10@PAGEOFF]
bl _objc_msgSend
.LgotSender:
mov x20,x0
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
mov x2,x0
mov x0,x20
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbz w0,.LarrivedDone
mov x0,x20
adrp x1, .Lselector12@PAGE
ldr x1, [x1, .Lselector12@PAGEOFF]
bl _objc_msgSend
cbz x0,.LarrivedDone
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector13@PAGE
ldr x2, [x2, .Lselector13@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector13@PAGE
ldr x1, [x1, .Lselector13@PAGEOFF]
bl _objc_msgSend
cbz x0,.LfindIcon
mov x21,x0
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
mov x2,x21
adrp x1, .Lselector14@PAGE
ldr x1, [x1, .Lselector14@PAGEOFF]
bl _objc_msgSend
cbnz w0,.LarrivedDone
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
mov x2,x21
adrp x1, .Lselector15@PAGE
ldr x1, [x1, .Lselector15@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cmp x0,#64
b.ls .LfindIcon
adrp x0, .Lvar_recentIDs@PAGE
ldr x0, [x0, .Lvar_recentIDs@PAGEOFF]
mov x2,#0
adrp x1, .Lselector17@PAGE
ldr x1, [x1, .Lselector17@PAGEOFF]
bl _objc_msgSend
.LfindIcon:
adrp x0, .Lstring12@PAGE
add x0, x0, .Lstring12@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector18@PAGE
ldr x1, [x1, .Lselector18@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector19@PAGE
ldr x1, [x1, .Lselector19@PAGEOFF]
bl _objc_msgSend
fmov x21,d0
adrp x0, .Lstring13@PAGE
add x0, x0, .Lstring13@PAGEOFF
bl _objc_getClass
str x0,[sp,#-16]!
adrp x2, .Lselector20@PAGE
ldr x2, [x2, .Lselector20@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LarrivedDone
mov x2,x20
mov x3,#0
fmov d0,x21
adrp x1, .Lselector20@PAGE
ldr x1, [x1, .Lselector20@PAGEOFF]
bl _objc_msgSend
cbz x0,.LarrivedDone
bl _objc_retain
mov x23,x0
adrp x1, .Lselector21@PAGE
ldr x1, [x1, .Lselector21@PAGEOFF]
bl _objc_msgSend
mov x24,x0
mov x22,#0
mov x25,#0
cbz x24,.LreleaseIcon
adrp x9, .Lvar_danmuEnabled@PAGE
ldr x9, [x9, .Lvar_danmuEnabled@PAGEOFF]
cbz x9,.LshowSender
bl .LICNIFDanmuPath
cbz x0,.LnoText
mov x25,x0
adrp x0, .Lstring13@PAGE
add x0, x0, .Lstring13@PAGEOFF
bl _objc_getClass
str x0,[sp,#-16]!
adrp x2, .Lselector22@PAGE
ldr x2, [x2, .Lselector22@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LnoText
mov x2,x25
adrp x1, .Lselector22@PAGE
ldr x1, [x1, .Lselector22@PAGEOFF]
bl _objc_msgSend
cbz x0,.LnoText
bl _objc_retain
mov x22,x0
adrp x1, .Lselector21@PAGE
ldr x1, [x1, .Lselector21@PAGEOFF]
bl _objc_msgSend
mov x25,x0
b .LshowSender
.LnoText:
mov x25,#0
.LshowSender:
adrp x9, .Lvar_islandEnabled@PAGE
ldr x9, [x9, .Lvar_islandEnabled@PAGEOFF]
cbz x9,.LislandAnimationDone
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
cbnz x0,.LislandStageReady
bl .LopenOverlay
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
cbz x0,.LislandAnimationDone
.LislandStageReady:
mov x1,x24
fmov d0,x21
adrp x17, .Lvar_particleEnabled@PAGE
ldr w2, [x17, .Lvar_particleEnabled@PAGEOFF]
bl .LICNIFStartIslandAnimation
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
bl _objc_release
.LreleaseIcon:
mov x0,x23
bl _objc_release
.LarrivedDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LnotificationIsFresh:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
str x0,[sp,#-16]!
adrp x2, .Lselector23@PAGE
ldr x2, [x2, .Lselector23@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector23@PAGE
ldr x1, [x1, .Lselector23@PAGEOFF]
bl _objc_msgSend
str x0,[sp,#-16]!
adrp x2, .Lselector24@PAGE
ldr x2, [x2, .Lselector24@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LageCurrent
adrp x1, .Lselector24@PAGE
ldr x1, [x1, .Lselector24@PAGEOFF]
bl _objc_msgSend
movz x14,#0
movk x14,#49192,lsl #48
fmov d1,x14
fcmp d0,d1
b.lt .LageExpired
.LageCurrent:
mov w0,#1
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LageExpired:
mov w0,#0
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LshowBurst:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
sub sp,sp,#64
str x1,[sp,#40]
mov x19,x0
fmov x20,d0
adrp x21, .Lvar_stage@PAGE
ldr x21, [x21, .Lvar_stage@PAGEOFF]
cbnz x21,.LstageAvailable
bl .LopenOverlay
adrp x21, .Lvar_stage@PAGE
ldr x21, [x21, .Lvar_stage@PAGEOFF]
cbz x21,.LburstDone
.LstageAvailable:
mov x0,x21
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
mov x9,#8
cmp x0,x9
b.hs .LburstDone
adrp x0, .Lstring14@PAGE
add x0, x0, .Lstring14@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector26@PAGE
ldr x1, [x1, .Lselector26@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring14@PAGE
add x0, x0, .Lstring14@PAGEOFF
bl _objc_getClass
mov w2,#1
adrp x1, .Lselector27@PAGE
ldr x1, [x1, .Lselector27@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lvar_window@PAGE
ldr x0, [x0, .Lvar_window@PAGEOFF]
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
stp d2,d3,[sp]
fmov d0,xzr
fmov d1,xzr
ldp d2,d3,[sp]
mov x0,x21
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lvar_window@PAGE
ldr x0, [x0, .Lvar_window@PAGEOFF]
adrp x1, .Lselector30@PAGE
ldr x1, [x1, .Lselector30@PAGEOFF]
bl _objc_msgSend
fmov d1,#20.0
fmax d0,d0,d1
mov x9,#2
scvtf d1,x9
movz x14,#0
movk x14,#16428,lsl #48
fmov d2,x14
fmadd d0,d1,d2,d0
ldr d3,[sp,#8]
movz x14,#0
movk x14,#16436,lsl #48
fmov d2,x14
fsub d3,d3,d2
fmov d2,xzr
fmax d3,d3,d2
fmin d0,d0,d3
str d0,[sp,#16]
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x22,x0
fmov d0,xzr
fmov d1,xzr
ldp d2,d3,[sp]
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x21
mov x2,x22
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
bl _CACurrentMediaTime
mov x0,x22
mov x2,#0
adrp x1, .Lselector33@PAGE
ldr x1, [x1, .Lselector33@PAGEOFF]
bl _objc_msgSend
str d0,[sp,#24]
mov x23,#0
.Lcopies:
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x24,x0
ldr x9,[sp,#40]
cbz x9,.LiconOnly
fmov d0,xzr
fmov d1,xzr
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16478,lsl #48
fmov d2,x14
movz x14,#0
movk x14,#16444,lsl #48
fmov d3,x14
adrp x1, .Lselector34@PAGE
ldr x1, [x1, .Lselector34@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x25,x0
mov x2,x19
adrp x1, .Lselector35@PAGE
ldr x1, [x1, .Lselector35@PAGEOFF]
bl _objc_msgSend
mov x0,x25
fmov d0,x20
adrp x1, .Lselector36@PAGE
ldr x1, [x1, .Lselector36@PAGEOFF]
bl _objc_msgSend
mov x0,x25
fmov d0,xzr
movz x14,#0
movk x14,#16368,lsl #48
fmov d1,x14
movz x14,#0
movk x14,#16442,lsl #48
fmov d2,x14
fmov d3,d2
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x25
movz x14,#0
movk x14,#16408,lsl #48
fmov d0,x14
adrp x1, .Lselector37@PAGE
ldr x1, [x1, .Lselector37@PAGEOFF]
bl _objc_msgSend
mov x0,x25
mov w2,#1
adrp x1, .Lselector38@PAGE
ldr x1, [x1, .Lselector38@PAGEOFF]
bl _objc_msgSend
mov x0,x24
mov x2,x25
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x25,x0
ldr x2,[sp,#40]
adrp x1, .Lselector35@PAGE
ldr x1, [x1, .Lselector35@PAGEOFF]
bl _objc_msgSend
mov x0,x25
movz x14,#0
movk x14,#16392,lsl #48
fmov d0,x14
adrp x1, .Lselector36@PAGE
ldr x1, [x1, .Lselector36@PAGEOFF]
bl _objc_msgSend
mov x0,x25
movz x14,#0
movk x14,#16448,lsl #48
fmov d0,x14
fmov d1,xzr
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16470,lsl #48
fmov d2,x14
movz x14,#0
movk x14,#16444,lsl #48
fmov d3,x14
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x24
mov x2,x25
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
b .LcopyOpacity
.LiconOnly:
mov x2,x19
adrp x1, .Lselector35@PAGE
ldr x1, [x1, .Lselector35@PAGEOFF]
bl _objc_msgSend
mov x0,x24
fmov d0,x20
adrp x1, .Lselector36@PAGE
ldr x1, [x1, .Lselector36@PAGEOFF]
bl _objc_msgSend
mov x0,x24
fmov d0,xzr
fmov d1,xzr
movz x14,#0
movk x14,#16442,lsl #48
fmov d2,x14
fmov d3,d2
adrp x1, .Lselector34@PAGE
ldr x1, [x1, .Lselector34@PAGEOFF]
bl _objc_msgSend
mov x0,x24
fmov d0,#6.0
adrp x1, .Lselector37@PAGE
ldr x1, [x1, .Lselector37@PAGEOFF]
bl _objc_msgSend
mov x0,x24
mov w2,#1
adrp x1, .Lselector38@PAGE
ldr x1, [x1, .Lselector38@PAGEOFF]
bl _objc_msgSend
.LcopyOpacity:
mov x0,x24
fmov s0,wzr
adrp x1, .Lselector39@PAGE
ldr x1, [x1, .Lselector39@PAGEOFF]
bl _objc_msgSend
mov x0,x22
mov x2,x24
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
ldr d0,[sp,#24]
scvtf d1,x23
movz x14,#23593
movk x14,#49807,lsl #16
movk x14,#10485,lsl #32
movk x14,#16332,lsl #48
fmov d2,x14
fmadd d0,d1,d2,d0
.LcopyStartReady:
str d0,[sp,#32]
ldp d0,d2,[sp]
ldr d1,[sp,#16]
and w0,w23,#1
.LdanmuPath:
mov x9,#3
udiv x10,x23,x9
msub x10,x10,x9,x23
ucvtf d4,x10
movz x14,#0
movk x14,#16444,lsl #48
fmov d5,x14
fmul d4,d4,d5
movz x14,#0
movk x14,#16442,lsl #48
fmov d5,x14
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
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring16@PAGE
add x2, x2, .Lstring16@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
bl .Lkeyframes
mov x26,x0
mov x2,x25
adrp x1, .Lselector40@PAGE
ldr x1, [x1, .Lselector40@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring17@PAGE
add x2, x2, .Lstring17@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
mov x2,x0
mov x0,x26
adrp x1, .Lselector41@PAGE
ldr x1, [x1, .Lselector41@PAGEOFF]
bl _objc_msgSend
.LpositionModeReady:
mov x0,x26
mov x1,x24
ldr d0,[sp,#32]
bl .LaddFlightAnimation
mov x0,x25
bl _CGPathRelease
adrp x0, .Lstring0@PAGE
add x0, x0, .Lstring0@PAGEOFF
bl _objc_getClass
adrp x2, .Lstring18@PAGE
add x2, x2, .Lstring18@PAGEOFF
adrp x1, .Lselector0@PAGE
ldr x1, [x1, .Lselector0@PAGEOFF]
bl _objc_msgSend
bl .Lkeyframes
adrp x1, .Lvar_fadeValues@PAGE
ldr x1, [x1, .Lvar_fadeValues@PAGEOFF]
adrp x2, .Lvar_fadeTimes@PAGE
ldr x2, [x2, .Lvar_fadeTimes@PAGEOFF]
mov x3,x24
ldr d0,[sp,#32]
bl .LaddValueAnimation
.LcopyDone:
add x23,x23,#1
adrp x9, .Lvar_flightCount@PAGE
ldr x9, [x9, .Lvar_flightCount@PAGEOFF]
cmp x23,x9
b.lo .Lcopies
adrp x0, .Lstring14@PAGE
add x0, x0, .Lstring14@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector42@PAGE
ldr x1, [x1, .Lselector42@PAGEOFF]
bl _objc_msgSend
mov x0,x22
bl _objc_retain
mov x19,x0
mov x0,#0
movz x1,#0x7800
movk x1,#0x2cb4,lsl #16
movk x1,#2,lsl #32
bl _dispatch_time
adrp x1, __dispatch_main_q@GOTPAGE
ldr x1, [x1, __dispatch_main_q@GOTPAGEOFF]
mov x2,x19
adrp x3, .LfinishBurst@PAGE
add x3, x3, .LfinishBurst@PAGEOFF
bl _dispatch_after_f
.LburstDone:
add sp,sp,#64
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LscheduleIconCleanup:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
cbz x0,.LiconCleanupScheduled
bl _objc_retain
mov x19,x0
mov x0,#0
movz x1,#0xbc00
movk x1,#0x65a0,lsl #16
movk x1,#1,lsl #32
bl _dispatch_time
adrp x1, __dispatch_main_q@GOTPAGE
ldr x1, [x1, __dispatch_main_q@GOTPAGEOFF]
mov x2,x19
adrp x3, .LfinishIconStage@PAGE
add x3, x3, .LfinishIconStage@PAGEOFF
bl _dispatch_after_f
.LiconCleanupScheduled:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LfinishIconStage:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x20, .Lvar_stage@PAGE
ldr x20, [x20, .Lvar_stage@PAGEOFF]
cmp x19,x20
b.ne .LreleaseIconStage
mov x0,x20
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LreleaseIconStage
bl .LhideOverlay
.LreleaseIconStage:
mov x0,x19
bl _objc_release
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LfinishBurst:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x1, .Lselector43@PAGE
ldr x1, [x1, .Lselector43@PAGEOFF]
bl _objc_msgSend
adrp x20, .Lvar_stage@PAGE
ldr x20, [x20, .Lvar_stage@PAGEOFF]
cbz x20,.LreleaseBurst
cmp x0,x20
b.ne .LreleaseBurst
mov x0,x19
adrp x1, .Lselector44@PAGE
ldr x1, [x1, .Lselector44@PAGEOFF]
bl _objc_msgSend
mov x0,x20
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LreleaseBurst
bl .LhideOverlay
.LreleaseBurst:
mov x0,x19
bl _objc_release
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LmakeSenderPath:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
sub sp,sp,#64
movz x14,#0
movk x14,#16424,lsl #48
fmov d3,x14
fadd d1,d1,d3
fsub d2,d2,d1
movz x14,#0
movk x14,#49152,lsl #32
movk x14,#16484,lsl #48
fmov d3,x14
fmin d2,d2,d3
fmov d3,xzr
fmax d2,d2,d3
.LdanmuProject:
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#49232,lsl #48
fmov d16,x14
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16480,lsl #48
fmov d17,x14
fadd d18,d0,d17
movz x14,#52429
movk x14,#52428,lsl #16
movk x14,#52428,lsl #32
movk x14,#16356,lsl #48
fmov d19,x14
fdiv d18,d18,d19
cbz w0,.LdanmuSignReady
fneg d18,d18
fmov d16,d0
movz x14,#0
movk x14,#32768,lsl #32
movk x14,#16464,lsl #48
fmov d17,x14
fadd d16,d16,d17
.LdanmuSignReady:
fmov d19,#0.5
adrp x9, .LdanmuRoute@PAGE
add x9, x9, .LdanmuRoute@PAGEOFF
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
bl _CGPathCreateMutable
mov x19,x0
mov x1,#0
ldp d0,d1,[sp]
bl _CGPathMoveToPoint
.LsmoothPath:
mov x0,x19
mov x1,#0
ldp d0,d1,[sp,#16]
ldp d2,d3,[sp,#32]
ldp d4,d5,[sp,#48]
bl _CGPathAddCurveToPoint
.LpathDone:
mov x0,x19
add sp,sp,#64
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lkeyframes:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x0, .Lstring19@PAGE
add x0, x0, .Lstring19@PAGEOFF
bl _objc_getClass
mov x2,x19
adrp x1, .Lselector45@PAGE
ldr x1, [x1, .Lselector45@PAGEOFF]
bl _objc_msgSend
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LaddFlightAnimation:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x1
adrp x1, .Lselector46@PAGE
ldr x1, [x1, .Lselector46@PAGEOFF]
bl _objc_msgSend
mov x0,x19
movz x14,#0
movk x14,#16417,lsl #48
fmov d0,x14
adrp x1, .Lselector47@PAGE
ldr x1, [x1, .Lselector47@PAGEOFF]
bl _objc_msgSend
mov x0,x20
mov x2,x19
mov x3,#0
adrp x1, .Lselector48@PAGE
ldr x1, [x1, .Lselector48@PAGEOFF]
bl _objc_msgSend
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LaddValueAnimation:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x2
mov x21,x3
fmov x22,d0
mov x2,x1
adrp x1, .Lselector49@PAGE
ldr x1, [x1, .Lselector49@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov x2,x20
adrp x1, .Lselector50@PAGE
ldr x1, [x1, .Lselector50@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov x1,x21
fmov d0,x22
bl .LaddFlightAnimation
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LprepareCurves:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .LopacityTimes@PAGE
add x0, x0, .LopacityTimes@PAGEOFF
mov x1,#6
bl .Lnumbers
bl _objc_retain
adrp x15, .Lvar_fadeTimes@PAGE
add x15, x15, .Lvar_fadeTimes@PAGEOFF
str x0,[x15]
adrp x0, .LsenderOpacity@PAGE
add x0, x0, .LsenderOpacity@PAGEOFF
mov x1,#6
bl .Lnumbers
bl _objc_retain
adrp x15, .Lvar_fadeValues@PAGE
add x15, x15, .Lvar_fadeValues@PAGEOFF
str x0,[x15]
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lnumbers:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
mov x20,x1
adrp x0, .Lstring20@PAGE
add x0, x0, .Lstring20@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector51@PAGE
ldr x1, [x1, .Lselector51@PAGEOFF]
bl _objc_msgSend
mov x21,x0
.LnextNumber:
adrp x0, .Lstring21@PAGE
add x0, x0, .Lstring21@PAGEOFF
bl _objc_getClass
ldr d0,[x19],#8
adrp x1, .Lselector52@PAGE
ldr x1, [x1, .Lselector52@PAGEOFF]
bl _objc_msgSend
mov x2,x0
mov x0,x21
adrp x1, .Lselector15@PAGE
ldr x1, [x1, .Lselector15@PAGEOFF]
bl _objc_msgSend
subs x20,x20,#1
b.ne .LnextNumber
mov x0,x21
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.balign 8
.LdanmuRoute:
.double .5,0,.68,0,.86,0,1.15,0
.LopacityTimes:
.double 0,.075,.78,.86,.93,1
.LsenderOpacity:
.double 1,1,1,.80,.28,0
.LopenOverlay:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lstring22@PAGE
add x0, x0, .Lstring22@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector53@PAGE
ldr x1, [x1, .Lselector53@PAGEOFF]
bl _objc_msgSend
mov x22,x0
cbz x22,.LopenDone
adrp x9, .Lvar_windowClass@PAGE
ldr x9, [x9, .Lvar_windowClass@PAGEOFF]
cbnz x9,.LchooseScene
adrp x0, .Lstring23@PAGE
add x0, x0, .Lstring23@PAGEOFF
bl _objc_getClass
cbz x0,.LopenDone
adrp x1, .Lstring24@PAGE
add x1, x1, .Lstring24@PAGEOFF
mov x2,#0
bl _objc_allocateClassPair
cbz x0,.LopenDone
mov x19,x0
adrp x1, .Lselector54@PAGE
ldr x1, [x1, .Lselector54@PAGEOFF]
mov x0,x19
adrp x2, .Lyes@PAGE
add x2, x2, .Lyes@PAGEOFF
adrp x3, .Lstring25@PAGE
add x3, x3, .Lstring25@PAGEOFF
bl _class_addMethod
adrp x1, .Lselector55@PAGE
ldr x1, [x1, .Lselector55@PAGEOFF]
mov x0,x19
adrp x2, .Lno@PAGE
add x2, x2, .Lno@PAGEOFF
adrp x3, .Lstring25@PAGE
add x3, x3, .Lstring25@PAGEOFF
bl _class_addMethod
adrp x1, .Lselector56@PAGE
ldr x1, [x1, .Lselector56@PAGEOFF]
mov x0,x19
adrp x2, .Lno@PAGE
add x2, x2, .Lno@PAGEOFF
adrp x3, .Lstring26@PAGE
add x3, x3, .Lstring26@PAGEOFF
bl _class_addMethod
mov x0,x19
bl _objc_registerClassPair
adrp x15, .Lvar_windowClass@PAGE
add x15, x15, .Lvar_windowClass@PAGEOFF
str x19,[x15]
.LchooseScene:
adrp x0, .Lstring12@PAGE
add x0, x0, .Lstring12@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector18@PAGE
ldr x1, [x1, .Lselector18@PAGEOFF]
bl _objc_msgSend
mov x25,x0
mov x0,x22
adrp x1, .Lselector57@PAGE
ldr x1, [x1, .Lselector57@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector58@PAGE
ldr x1, [x1, .Lselector58@PAGEOFF]
bl _objc_msgSend
mov x23,x0
mov x19,#0
.LnextScene:
mov x0,x23
adrp x1, .Lselector59@PAGE
ldr x1, [x1, .Lselector59@PAGEOFF]
bl _objc_msgSend
cbz x0,.LsceneChosen
mov x24,x0
adrp x0, .Lstring27@PAGE
add x0, x0, .Lstring27@PAGEOFF
bl _objc_getClass
mov x2,x0
mov x0,x24
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbz w0,.LnextScene
adrp x0, .Lstring28@PAGE
add x0, x0, .Lstring28@PAGEOFF
bl _objc_getClass
cbz x0,.LtestAperture
mov x2,x0
mov x0,x24
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbnz w0,.LnextScene
.LtestAperture:
adrp x0, .Lstring29@PAGE
add x0, x0, .Lstring29@PAGEOFF
bl _objc_getClass
cbz x0,.LtestScreen
mov x2,x0
mov x0,x24
adrp x1, .Lselector11@PAGE
ldr x1, [x1, .Lselector11@PAGEOFF]
bl _objc_msgSend
cbnz w0,.LnextScene
.LtestScreen:
mov x0,x24
adrp x1, .Lselector60@PAGE
ldr x1, [x1, .Lselector60@PAGEOFF]
bl _objc_msgSend
cmp x0,x25
b.ne .LnextScene
mov x0,x24
adrp x1, .Lselector61@PAGE
ldr x1, [x1, .Lselector61@PAGEOFF]
bl _objc_msgSend
cbz x0,.LactiveScene
cmp x0,#1
csel x19,x24,x19,eq
b .LnextScene
.LactiveScene:
mov x19,x24
.LsceneChosen:
cbnz x19,.LcreateWindow
mov x0,x22
adrp x1, .Lselector62@PAGE
ldr x1, [x1, .Lselector62@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector63@PAGE
ldr x1, [x1, .Lselector63@PAGEOFF]
bl _objc_msgSend
mov x19,x0
.LcreateWindow:
adrp x0, .Lvar_windowClass@PAGE
ldr x0, [x0, .Lvar_windowClass@PAGEOFF]
adrp x1, .Lselector64@PAGE
ldr x1, [x1, .Lselector64@PAGEOFF]
bl _objc_msgSend
mov x20,x0
cbz x19,.LlegacyWindow
mov x2,x19
adrp x1, .Lselector65@PAGE
ldr x1, [x1, .Lselector65@PAGEOFF]
bl _objc_msgSend
mov x20,x0
mov x0,x19
adrp x1, .Lselector66@PAGE
ldr x1, [x1, .Lselector66@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
mov x0,x20
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
mov x0,x20
b .LwindowCreated
.LlegacyWindow:
mov x0,x25
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
mov x0,x20
adrp x1, .Lselector67@PAGE
ldr x1, [x1, .Lselector67@PAGEOFF]
bl _objc_msgSend
.LwindowCreated:
cbz x0,.LopenDone
mov x19,x0
adrp x15, .Lvar_window@PAGE
add x15, x15, .Lvar_window@PAGEOFF
str x19,[x15]
str x0,[sp,#-16]!
adrp x2, .Lselector68@PAGE
ldr x2, [x2, .Lselector68@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
cbz x0,.LwindowFlags
mov w2,#1
adrp x1, .Lselector68@PAGE
ldr x1, [x1, .Lselector68@PAGEOFF]
bl _objc_msgSend
.LwindowFlags:
mov x0,x19
mov w2,#0
adrp x1, .Lselector69@PAGE
ldr x1, [x1, .Lselector69@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov w2,#0
adrp x1, .Lselector70@PAGE
ldr x1, [x1, .Lselector70@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov w2,#1
adrp x1, .Lselector71@PAGE
ldr x1, [x1, .Lselector71@PAGEOFF]
bl _objc_msgSend
mov x0,x19
movz x14,#0
movk x14,#61952,lsl #32
movk x14,#16561,lsl #48
fmov d0,x14
adrp x1, .Lselector72@PAGE
ldr x1, [x1, .Lselector72@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring30@PAGE
add x0, x0, .Lstring30@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector73@PAGE
ldr x1, [x1, .Lselector73@PAGEOFF]
bl _objc_msgSend
mov x21,x0
mov x0,x19
mov x2,x21
adrp x1, .Lselector74@PAGE
ldr x1, [x1, .Lselector74@PAGEOFF]
bl _objc_msgSend
adrp x0, .Lstring31@PAGE
add x0, x0, .Lstring31@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector1@PAGE
ldr x1, [x1, .Lselector1@PAGEOFF]
bl _objc_msgSend
mov x22,x0
mov x0,x19
mov x2,x22
adrp x1, .Lselector75@PAGE
ldr x1, [x1, .Lselector75@PAGEOFF]
bl _objc_msgSend
mov x0,x22
adrp x1, .Lselector76@PAGE
ldr x1, [x1, .Lselector76@PAGEOFF]
bl _objc_msgSend
mov x23,x0
mov x2,x21
adrp x1, .Lselector74@PAGE
ldr x1, [x1, .Lselector74@PAGEOFF]
bl _objc_msgSend
mov x0,x23
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x24,x0
adrp x0, .Lstring15@PAGE
add x0, x0, .Lstring15@PAGEOFF
bl _objc_getClass
adrp x1, .Lselector31@PAGE
ldr x1, [x1, .Lselector31@PAGEOFF]
bl _objc_msgSend
mov x25,x0
mov x0,x19
adrp x1, .Lselector28@PAGE
ldr x1, [x1, .Lselector28@PAGEOFF]
bl _objc_msgSend
mov x0,x25
adrp x1, .Lselector29@PAGE
ldr x1, [x1, .Lselector29@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_stage@PAGE
add x15, x15, .Lvar_stage@PAGEOFF
str x25,[x15]
mov x2,x25
mov x0,x24
adrp x1, .Lselector32@PAGE
ldr x1, [x1, .Lselector32@PAGEOFF]
bl _objc_msgSend
mov x0,x19
mov w2,#0
adrp x1, .Lselector77@PAGE
ldr x1, [x1, .Lselector77@PAGEOFF]
bl _objc_msgSend
mov x0,x19
adrp x1, .Lselector78@PAGE
ldr x1, [x1, .Lselector78@PAGEOFF]
bl _objc_msgSend
bl .LhostWindow
mov x0,x22
bl _objc_release
.LopenDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lyes:
mov w0,#1
ret
.Lno:
mov w0,#0
ret
.LhostWindow:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x0, .Lstring32@PAGE
add x0, x0, .Lstring32@PAGEOFF
bl _objc_getClass
cbz x0,.LhostDone
adrp x1, .Lselector1@PAGE
ldr x1, [x1, .Lselector1@PAGEOFF]
bl _objc_msgSend
mov x19,x0
str x0,[sp,#-16]!
adrp x2, .Lselector79@PAGE
ldr x2, [x2, .Lselector79@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
cbz w0,.LreleaseHost
mov x0,x19
str x0,[sp,#-16]!
adrp x2, .Lselector80@PAGE
ldr x2, [x2, .Lselector80@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
cbz w0,.LreleaseHost
adrp x0, .Lvar_window@PAGE
ldr x0, [x0, .Lvar_window@PAGEOFF]
str x0,[sp,#-16]!
adrp x2, .Lselector81@PAGE
ldr x2, [x2, .Lselector81@PAGEOFF]
ldr x0,[sp]
adrp x1, .Lselector6@PAGE
ldr x1, [x1, .Lselector6@PAGEOFF]
bl _objc_msgSend
ldr x15,[sp],#16
tst w0,#1
csel x0,x15,xzr,ne
adrp x1, .Lselector81@PAGE
ldr x1, [x1, .Lselector81@PAGEOFF]
bl _objc_msgSend
mov w20,w0
cbz w20,.LreleaseHost
adrp x2, .Lselector80@PAGE
ldr x2, [x2, .Lselector80@PAGEOFF]
mov x0,x19
adrp x1, .Lselector82@PAGE
ldr x1, [x1, .Lselector82@PAGEOFF]
bl _objc_msgSend
mov x2,#3
adrp x1, .Lselector83@PAGE
ldr x1, [x1, .Lselector83@PAGEOFF]
bl _objc_msgSend
cbz x0,.LreleaseHost
ldrb w9,[x0]
cmp w9,#'f'
b.ne .LdoubleLevel
movz x14,#0
movk x14,#61952,lsl #32
movk x14,#16561,lsl #48
fmov d0,x14
fcvt s0,d0
b .LregisterContext
.LdoubleLevel:
cmp w9,#'d'
b.ne .LreleaseHost
movz x14,#0
movk x14,#61952,lsl #32
movk x14,#16561,lsl #48
fmov d0,x14
.LregisterContext:
mov x0,x19
mov w2,w20
adrp x1, .Lselector80@PAGE
ldr x1, [x1, .Lselector80@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_hosting@PAGE
add x15, x15, .Lvar_hosting@PAGEOFF
str x19,[x15]
adrp x15, .Lvar_hostedContext@PAGE
add x15, x15, .Lvar_hostedContext@PAGEOFF
str x20,[x15]
b .LhostDone
.LreleaseHost:
mov x0,x19
bl _objc_release
.LhostDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LcleanupEmptyOverlay:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
mov x19,x0
adrp x20, .Lvar_stage@PAGE
ldr x20, [x20, .Lvar_stage@PAGEOFF]
cbz x20,.LemptyCleanupDone
cmp x19,x20
b.ne .LemptyCleanupDone
mov x0,x20
adrp x1, .Lselector25@PAGE
ldr x1, [x1, .Lselector25@PAGEOFF]
bl _objc_msgSend
adrp x1, .Lselector16@PAGE
ldr x1, [x1, .Lselector16@PAGEOFF]
bl _objc_msgSend
cbnz x0,.LemptyCleanupDone
bl .LhideOverlay
.LemptyCleanupDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.LhideOverlay:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x19, .Lvar_window@PAGE
ldr x19, [x19, .Lvar_window@PAGEOFF]
cbz x19,.LhideDone
adrp x15, .Lvar_window@PAGE
add x15, x15, .Lvar_window@PAGEOFF
str xzr,[x15]
adrp x0, .Lvar_stage@PAGE
ldr x0, [x0, .Lvar_stage@PAGEOFF]
adrp x15, .Lvar_stage@PAGE
add x15, x15, .Lvar_stage@PAGEOFF
str xzr,[x15]
adrp x1, .Lselector44@PAGE
ldr x1, [x1, .Lselector44@PAGEOFF]
bl _objc_msgSend
adrp x20, .Lvar_hosting@PAGE
ldr x20, [x20, .Lvar_hosting@PAGEOFF]
cbz x20,.LhideWindow
adrp x17, .Lvar_hostedContext@PAGE
ldr w2, [x17, .Lvar_hostedContext@PAGEOFF]
mov x0,x20
adrp x1, .Lselector79@PAGE
ldr x1, [x1, .Lselector79@PAGEOFF]
bl _objc_msgSend
adrp x15, .Lvar_hosting@PAGE
add x15, x15, .Lvar_hosting@PAGEOFF
str xzr,[x15]
adrp x15, .Lvar_hostedContext@PAGE
add x15, x15, .Lvar_hostedContext@PAGEOFF
str xzr,[x15]
mov x0,x20
bl _objc_release
.LhideWindow:
mov x0,x19
mov w2,#1
adrp x1, .Lselector77@PAGE
ldr x1, [x1, .Lselector77@PAGEOFF]
bl _objc_msgSend
mov x0,x19
bl _objc_release
.LhideDone:
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
ret
.Lbootstrap:
stp x29,x30,[sp,#-80]!
mov x29,sp
stp x19,x20,[sp,#16]
stp x21,x22,[sp,#32]
stp x23,x24,[sp,#48]
stp x25,x26,[sp,#64]
adrp x19, .LselectorNames@PAGE
add x19, x19, .LselectorNames@PAGEOFF
mov x20,x19
adrp x21, .LselectorSlots@PAGE
add x21, x21, .LselectorSlots@PAGEOFF
mov w22,#84
.LbindSelector:
ldrsw x0,[x20],#4
add x0,x19,x0
bl _sel_registerName
str x0,[x21],#8
subs w22,w22,#1
b.ne .LbindSelector
ldp x25,x26,[sp,#64]
ldp x23,x24,[sp,#48]
ldp x21,x22,[sp,#32]
ldp x19,x20,[sp,#16]
ldp x29,x30,[sp],#80
b .Linitializer
.balign 4
.LselectorNames:
.long .Lstring33-.LselectorNames
.long .Lstring34-.LselectorNames
.long .Lstring35-.LselectorNames
.long .Lstring36-.LselectorNames
.long .Lstring37-.LselectorNames
.long .Lstring38-.LselectorNames
.long .Lstring39-.LselectorNames
.long .Lstring40-.LselectorNames
.long .Lstring41-.LselectorNames
.long .Lstring42-.LselectorNames
.long .Lstring43-.LselectorNames
.long .Lstring44-.LselectorNames
.long .Lstring45-.LselectorNames
.long .Lstring46-.LselectorNames
.long .Lstring47-.LselectorNames
.long .Lstring48-.LselectorNames
.long .Lstring49-.LselectorNames
.long .Lstring50-.LselectorNames
.long .Lstring51-.LselectorNames
.long .Lstring52-.LselectorNames
.long .Lstring53-.LselectorNames
.long .Lstring54-.LselectorNames
.long .Lstring55-.LselectorNames
.long .Lstring56-.LselectorNames
.long .Lstring57-.LselectorNames
.long .Lstring58-.LselectorNames
.long .Lstring59-.LselectorNames
.long .Lstring60-.LselectorNames
.long .Lstring61-.LselectorNames
.long .Lstring62-.LselectorNames
.long .Lstring63-.LselectorNames
.long .Lstring64-.LselectorNames
.long .Lstring65-.LselectorNames
.long .Lstring66-.LselectorNames
.long .Lstring67-.LselectorNames
.long .Lstring68-.LselectorNames
.long .Lstring69-.LselectorNames
.long .Lstring70-.LselectorNames
.long .Lstring71-.LselectorNames
.long .Lstring72-.LselectorNames
.long .Lstring73-.LselectorNames
.long .Lstring74-.LselectorNames
.long .Lstring75-.LselectorNames
.long .Lstring76-.LselectorNames
.long .Lstring77-.LselectorNames
.long .Lstring78-.LselectorNames
.long .Lstring79-.LselectorNames
.long .Lstring80-.LselectorNames
.long .Lstring81-.LselectorNames
.long .Lstring82-.LselectorNames
.long .Lstring83-.LselectorNames
.long .Lstring84-.LselectorNames
.long .Lstring85-.LselectorNames
.long .Lstring86-.LselectorNames
.long .Lstring87-.LselectorNames
.long .Lstring88-.LselectorNames
.long .Lstring89-.LselectorNames
.long .Lstring90-.LselectorNames
.long .Lstring91-.LselectorNames
.long .Lstring92-.LselectorNames
.long .Lstring93-.LselectorNames
.long .Lstring94-.LselectorNames
.long .Lstring95-.LselectorNames
.long .Lstring96-.LselectorNames
.long .Lstring97-.LselectorNames
.long .Lstring98-.LselectorNames
.long .Lstring99-.LselectorNames
.long .Lstring100-.LselectorNames
.long .Lstring101-.LselectorNames
.long .Lstring102-.LselectorNames
.long .Lstring103-.LselectorNames
.long .Lstring104-.LselectorNames
.long .Lstring105-.LselectorNames
.long .Lstring106-.LselectorNames
.long .Lstring107-.LselectorNames
.long .Lstring108-.LselectorNames
.long .Lstring109-.LselectorNames
.long .Lstring110-.LselectorNames
.long .Lstring111-.LselectorNames
.long .Lstring112-.LselectorNames
.long .Lstring113-.LselectorNames
.long .Lstring114-.LselectorNames
.long .Lstring115-.LselectorNames
.long .Lstring116-.LselectorNames




























native_end:
strings_start:
.Lstring0:
.asciz "NSString"
.Lstring1:
.asciz "com.jsxl.islandcanvas.notificationflight/changed"
.Lstring2:
.asciz "com.apple.springboard.lockstate"
.Lstring3:
.asciz "com.jsxl.islandcanvas.notificationflight"
.Lstring4:
.asciz "Enabled"
.Lstring5:
.asciz "IslandEnabled"
.Lstring6:
.asciz "FlightTrailEnabledV3"
.Lstring7:
.asciz "FlightCount"
.Lstring8:
.asciz "NSMutableOrderedSet"
.Lstring9:
.asciz "NCNotificationDispatcher"
.Lstring10:
.asciz "NCNotificationStructuredListViewController"
.Lstring11:
.asciz "SBBacklightController"
.Lstring12:
.asciz "UIScreen"
.Lstring13:
.asciz "UIImage"
.Lstring14:
.asciz "CATransaction"
.Lstring15:
.asciz "CALayer"
.Lstring16:
.asciz "position"
.Lstring17:
.asciz "paced"
.Lstring18:
.asciz "opacity"
.Lstring19:
.asciz "CAKeyframeAnimation"
.Lstring20:
.asciz "NSMutableArray"
.Lstring21:
.asciz "NSNumber"
.Lstring22:
.asciz "UIApplication"
.Lstring23:
.asciz "UIWindow"
.Lstring24:
.asciz "ICNIFOverlayWindow"
.Lstring25:
.asciz "B@:"
.Lstring26:
.asciz "@@:{CGPoint=dd}@"
.Lstring27:
.asciz "UIWindowScene"
.Lstring28:
.asciz "SBAccessoryWindowScene"
.Lstring29:
.asciz "SBSystemApertureWindowScene"
.Lstring30:
.asciz "UIColor"
.Lstring31:
.asciz "UIViewController"
.Lstring32:
.asciz "SBSAccessibilityWindowHostingController"
.Lstring33:
.asciz "stringWithUTF8String:"
.Lstring34:
.asciz "new"
.Lstring35:
.asciz "removeAllObjects"
.Lstring36:
.asciz "postNotificationWithRequest:"
.Lstring37:
.asciz "insertNotificationRequest:"
.Lstring38:
.asciz "sharedInstance"
.Lstring39:
.asciz "respondsToSelector:"
.Lstring40:
.asciz "screenIsOn"
.Lstring41:
.asciz "sectionIdentifier"
.Lstring42:
.asciz "bulletin"
.Lstring43:
.asciz "sectionID"
.Lstring44:
.asciz "isKindOfClass:"
.Lstring45:
.asciz "length"
.Lstring46:
.asciz "notificationIdentifier"
.Lstring47:
.asciz "containsObject:"
.Lstring48:
.asciz "addObject:"
.Lstring49:
.asciz "count"
.Lstring50:
.asciz "removeObjectAtIndex:"
.Lstring51:
.asciz "mainScreen"
.Lstring52:
.asciz "scale"
.Lstring53:
.asciz "_applicationIconImageForBundleIdentifier:format:scale:"
.Lstring54:
.asciz "CGImage"
.Lstring55:
.asciz "imageWithContentsOfFile:"
.Lstring56:
.asciz "timestamp"
.Lstring57:
.asciz "timeIntervalSinceNow"
.Lstring58:
.asciz "sublayers"
.Lstring59:
.asciz "begin"
.Lstring60:
.asciz "setDisableActions:"
.Lstring61:
.asciz "bounds"
.Lstring62:
.asciz "setFrame:"
.Lstring63:
.asciz "safeAreaInsets"
.Lstring64:
.asciz "layer"
.Lstring65:
.asciz "addSublayer:"
.Lstring66:
.asciz "convertTime:fromLayer:"
.Lstring67:
.asciz "setBounds:"
.Lstring68:
.asciz "setContents:"
.Lstring69:
.asciz "setContentsScale:"
.Lstring70:
.asciz "setCornerRadius:"
.Lstring71:
.asciz "setMasksToBounds:"
.Lstring72:
.asciz "setOpacity:"
.Lstring73:
.asciz "setPath:"
.Lstring74:
.asciz "setCalculationMode:"
.Lstring75:
.asciz "commit"
.Lstring76:
.asciz "superlayer"
.Lstring77:
.asciz "removeFromSuperlayer"
.Lstring78:
.asciz "animationWithKeyPath:"
.Lstring79:
.asciz "setBeginTime:"
.Lstring80:
.asciz "setDuration:"
.Lstring81:
.asciz "addAnimation:forKey:"
.Lstring82:
.asciz "setValues:"
.Lstring83:
.asciz "setKeyTimes:"
.Lstring84:
.asciz "array"
.Lstring85:
.asciz "numberWithDouble:"
.Lstring86:
.asciz "sharedApplication"
.Lstring87:
.asciz "_ignoresHitTest"
.Lstring88:
.asciz "canBecomeKeyWindow"
.Lstring89:
.asciz "hitTest:withEvent:"
.Lstring90:
.asciz "connectedScenes"
.Lstring91:
.asciz "objectEnumerator"
.Lstring92:
.asciz "nextObject"
.Lstring93:
.asciz "screen"
.Lstring94:
.asciz "activationState"
.Lstring95:
.asciz "keyWindow"
.Lstring96:
.asciz "windowScene"
.Lstring97:
.asciz "alloc"
.Lstring98:
.asciz "initWithWindowScene:"
.Lstring99:
.asciz "coordinateSpace"
.Lstring100:
.asciz "initWithFrame:"
.Lstring101:
.asciz "_setIgnoresHitTest:"
.Lstring102:
.asciz "setUserInteractionEnabled:"
.Lstring103:
.asciz "setOpaque:"
.Lstring104:
.asciz "setAccessibilityElementsHidden:"
.Lstring105:
.asciz "setWindowLevel:"
.Lstring106:
.asciz "clearColor"
.Lstring107:
.asciz "setBackgroundColor:"
.Lstring108:
.asciz "setRootViewController:"
.Lstring109:
.asciz "view"
.Lstring110:
.asciz "setHidden:"
.Lstring111:
.asciz "layoutIfNeeded"
.Lstring112:
.asciz "unregisterWindowWithContextID:"
.Lstring113:
.asciz "registerWindowWithContextID:atLevel:"
.Lstring114:
.asciz "_contextId"
.Lstring115:
.asciz "methodSignatureForSelector:"
.Lstring116:
.asciz "getArgumentTypeAtIndex:"
strings_end:
.section __DATA,__data
.p2align 3
.Lvar_enabled:
.quad 0
.Lvar_booted:
.quad 0
.Lvar_original:
.quad 0
.Lvar_retryCount:
.quad 0
.Lvar_recentIDs:
.quad 0
.Lvar_window:
.quad 0
.Lvar_stage:
.quad 0
.Lvar_hosting:
.quad 0
.Lvar_hostedContext:
.quad 0
.Lvar_windowClass:
.quad 0
.Lvar_flightCount:
.quad 0
.Lvar_fadeTimes:
.quad 0
.Lvar_fadeValues:
.quad 0
.Lvar_particleEnabled:
.quad 0
.Lvar_danmuEnabled:
.quad 0
.Lvar_islandEnabled:
.quad 0
.LselectorSlots:
.Lselector0:
.quad 0
.Lselector1:
.quad 0
.Lselector2:
.quad 0
.Lselector3:
.quad 0
.Lselector4:
.quad 0
.Lselector5:
.quad 0
.Lselector6:
.quad 0
.Lselector7:
.quad 0
.Lselector8:
.quad 0
.Lselector9:
.quad 0
.Lselector10:
.quad 0
.Lselector11:
.quad 0
.Lselector12:
.quad 0
.Lselector13:
.quad 0
.Lselector14:
.quad 0
.Lselector15:
.quad 0
.Lselector16:
.quad 0
.Lselector17:
.quad 0
.Lselector18:
.quad 0
.Lselector19:
.quad 0
.Lselector20:
.quad 0
.Lselector21:
.quad 0
.Lselector22:
.quad 0
.Lselector23:
.quad 0
.Lselector24:
.quad 0
.Lselector25:
.quad 0
.Lselector26:
.quad 0
.Lselector27:
.quad 0
.Lselector28:
.quad 0
.Lselector29:
.quad 0
.Lselector30:
.quad 0
.Lselector31:
.quad 0
.Lselector32:
.quad 0
.Lselector33:
.quad 0
.Lselector34:
.quad 0
.Lselector35:
.quad 0
.Lselector36:
.quad 0
.Lselector37:
.quad 0
.Lselector38:
.quad 0
.Lselector39:
.quad 0
.Lselector40:
.quad 0
.Lselector41:
.quad 0
.Lselector42:
.quad 0
.Lselector43:
.quad 0
.Lselector44:
.quad 0
.Lselector45:
.quad 0
.Lselector46:
.quad 0
.Lselector47:
.quad 0
.Lselector48:
.quad 0
.Lselector49:
.quad 0
.Lselector50:
.quad 0
.Lselector51:
.quad 0
.Lselector52:
.quad 0
.Lselector53:
.quad 0
.Lselector54:
.quad 0
.Lselector55:
.quad 0
.Lselector56:
.quad 0
.Lselector57:
.quad 0
.Lselector58:
.quad 0
.Lselector59:
.quad 0
.Lselector60:
.quad 0
.Lselector61:
.quad 0
.Lselector62:
.quad 0
.Lselector63:
.quad 0
.Lselector64:
.quad 0
.Lselector65:
.quad 0
.Lselector66:
.quad 0
.Lselector67:
.quad 0
.Lselector68:
.quad 0
.Lselector69:
.quad 0
.Lselector70:
.quad 0
.Lselector71:
.quad 0
.Lselector72:
.quad 0
.Lselector73:
.quad 0
.Lselector74:
.quad 0
.Lselector75:
.quad 0
.Lselector76:
.quad 0
.Lselector77:
.quad 0
.Lselector78:
.quad 0
.Lselector79:
.quad 0
.Lselector80:
.quad 0
.Lselector81:
.quad 0
.Lselector82:
.quad 0
.Lselector83:
.quad 0
state_end:
.text
.p2align 2
.LICNIFDanmuPath:
b _ICNIFDanmuPath

.text
.p2align 2
.LICNIFStartIslandAnimation:
b _ICNIFStartIslandAnimation

.text
.globl _ICNIFCleanupEmptyOverlayNative
_ICNIFCleanupEmptyOverlayNative:
b .LcleanupEmptyOverlay

.section __DATA,__mod_init_func,mod_init_funcs
.p2align 3
.quad _ICNIFNotificationFlightModuleInit

.text
.globl _ICNIFNotificationFlightModuleInit
_ICNIFNotificationFlightModuleInit:
b .Lbootstrap
#endif
