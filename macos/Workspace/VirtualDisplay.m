#import "VirtualDisplay.h"
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

static id gVirtualDisplay = nil;

// Declare the initializer signatures so ARC can consume the allocated receiver
// and own the retained result. Untyped dynamic calls lose those init semantics.
@interface NSObject (ZhangzhuoVirtualDisplayInitializers)
- (instancetype)initWithDescriptor:(id)descriptor;
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end

CGDirectDisplayID LoupeCreateVirtualDisplay(unsigned int width, unsigned int height) {
    Class descClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class dispClass = NSClassFromString(@"CGVirtualDisplay");
    Class setClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    if (!descClass || !dispClass || !setClass || !modeClass) return 0;
    if (gVirtualDisplay) {
        CGDirectDisplayID existing = [[gVirtualDisplay valueForKey:@"displayID"] unsignedIntValue];
        CGDirectDisplayID active[8];
        uint32_t activeCount = 0;
        CGGetActiveDisplayList(8, active, &activeCount);
        for (uint32_t i = 0; i < activeCount; i++) {
            if (active[i] == existing) return existing;
        }
        gVirtualDisplay = nil;   // macOS dropped it; recreate below
    }

    id desc = [[descClass alloc] init];
    [desc setValue:WORKSPACE_DISPLAY_NAME forKey:@"name"];
    [desc setValue:@(width) forKey:@"maxPixelsWide"];
    [desc setValue:@(height) forKey:@"maxPixelsHigh"];
    [desc setValue:[NSValue valueWithSize:NSMakeSize(width * 0.096, height * 0.096)]
            forKey:@"sizeInMillimeters"];
    [desc setValue:@(0x1000 + arc4random_uniform(0xEFFF)) forKey:@"productID"];
    [desc setValue:@(0x2000 + arc4random_uniform(0xDFFF)) forKey:@"vendorID"];
    [desc setValue:@(arc4random_uniform(0xFFFF)) forKey:@"serialNum"];
    [desc setValue:dispatch_get_main_queue() forKey:@"queue"];

    id display = [[dispClass alloc] initWithDescriptor:desc];
    if (!display) return 0;

    id settings = [[setClass alloc] init];
    // The capture path requests its own output pixel size.
    [settings setValue:@NO forKey:@"hiDPI"];

    id mode = [[modeClass alloc] initWithWidth:width height:height refreshRate:60.0];
    [settings setValue:(mode ? @[mode] : @[]) forKey:@"modes"];

    SEL applySel = @selector(applySettings:);
    int (*apply)(id, SEL, id) = (int (*)(id, SEL, id))[display methodForSelector:applySel];
    int applied = apply(display, applySel, settings);
    printf("virtual display: applySettings=%d modes=%lu hiDPI=%d\n",
           applied, (unsigned long)[[settings valueForKey:@"modes"] count],
           [[settings valueForKey:@"hiDPI"] boolValue]);
    if (applied == 0) return 0;

    gVirtualDisplay = display;
    return [[display valueForKey:@"displayID"] unsignedIntValue];
}

void LoupeDestroyVirtualDisplay(void) {
    gVirtualDisplay = nil;
}
