// Authorized source port of NotificationIconFlight by saoqiang.
// Not licensed or relicensed as MIT; see ThirdParty/NotificationIconFlight/NOTICE.md.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

// Resolve from this function's containing dylib, never from SpringBoard's main bundle.
NSString *ICNIFDanmuPath(void) {
    Dl_info info = {0};
    if (dladdr((const void *)&ICNIFDanmuPath, &info) == 0 || info.dli_fname == NULL) return nil;
    NSString *dylibPath = [NSString stringWithUTF8String:info.dli_fname];
    NSString *directory = [dylibPath stringByDeletingLastPathComponent];
    NSString *bundlePath = [directory stringByAppendingPathComponent:@"IslandCanvasNotificationFlight.bundle"];
    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath];
    return [bundle pathForResource:@"Danmu" ofType:@"png"];
}
