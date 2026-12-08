#import "ChiefLayoutDiagnostics.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/loader.h>
#import <os/activity.h>
#import <os/log.h>

// SwiftUI's layout-traits query can enter this public AppKit method while its
// represented subtree contains a rendering NSHostingView. A scoped activity
// travels with the synchronous call, including any warning emitted inside it.
@interface ChiefConstraintScope : NSObject
@property(nonatomic) uint64_t receiver;
@property(nonatomic, strong) os_activity_t activity;
@property(nonatomic, weak) NSView *parent;
@property(nonatomic) NSInteger windowNumber;
@property(nonatomic) NSTimeInterval recordedAt;
@property(nonatomic) NSUInteger input;
@end
@implementation ChiefConstraintScope
@end

static void (*originalUpdateConstraints)(NSView *, SEL);
static os_log_t logger;
static uint64_t nextReceiver;
static char scopeKey;
static NSString *witness;

extern const char ChiefLayoutCallBegin[], ChiefLayoutCallEnd[];

// The system fault's stack records image UUIDs and offsets. Mark precisely the
// one indirect call so an inherited activity on later async work cannot be
// mistaken for a warning inside this synchronous constraints traversal.
__attribute__((noinline, optnone))
static void callOriginal(NSView *view, SEL selector) {
    __asm__ volatile(".private_extern _ChiefLayoutCallBegin\n_ChiefLayoutCallBegin:" ::: "memory");
    originalUpdateConstraints(view, selector);
    __asm__ volatile(".private_extern _ChiefLayoutCallEnd\n_ChiefLayoutCallEnd:" ::: "memory");
}

static NSString *stackWitness(void) {
    Dl_info info;
    if (!dladdr(ChiefLayoutCallBegin, &info)) return @"unavailable";
    const struct mach_header_64 *header = info.dli_fbase;
    if (header->magic != MH_MAGIC_64) return @"unavailable";
    const uint8_t *p = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        const struct load_command *command = (const struct load_command *)p;
        if (command->cmd == LC_UUID) {
            NSUUID *uuid = [[NSUUID alloc] initWithUUIDBytes:((const struct uuid_command *)p)->uuid];
            return [NSString stringWithFormat:@"%@/%llu-%llu", uuid.UUIDString,
                    (unsigned long long)((uintptr_t)ChiefLayoutCallBegin - (uintptr_t)header),
                    (unsigned long long)((uintptr_t)ChiefLayoutCallEnd - (uintptr_t)header)];
        }
        p += command->cmdsize;
    }
    return @"unavailable";
}

static BOOL simpleName(NSString *value) {
    if (!value.length || value.length > 80) return NO;
    for (NSUInteger i = 0; i < value.length; ++i) {
        unichar c = [value characterAtIndex:i];
        if (!(c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) return NO;
    }
    return YES;
}

static BOOL hosting(NSView *view) {
    for (Class cls = object_getClass(view); cls != Nil && cls != NSView.class; cls = class_getSuperclass(cls)) {
        if (strstr(class_getName(cls), "13NSHostingView") || [NSStringFromClass(cls) containsString:@"NSHostingView<"]) return YES;
    }
    return NO;
}

// Only compiler-owned names are eligible. Swift generic names can contain
// runtime addresses; never print them, NSView descriptions, titles or text.
static NSString *category(NSView *view) {
    NSString *name = [NSStringFromClass(object_getClass(view)) componentsSeparatedByString:@"<"].firstObject;
    NSString *leaf = [name componentsSeparatedByString:@"."].lastObject;
    if ([name hasPrefix:@"Chief"] && simpleName(leaf)) return leaf;
    if (hosting(view)) return @"NSHostingView";
    if ([leaf hasPrefix:@"NS"] && simpleName(leaf)) return leaf;
    return @"platform";
}

static NSString *nearestOwner(NSView *view) {
    for (NSUInteger depth = 0; view && depth < 32; ++depth, view = view.superview) {
        if ([NSStringFromClass(object_getClass(view)) hasPrefix:@"Chief"]) return category(view);
    }
    return @"unknown";
}

// Describe bounded represented descendants on receipt creation. Structural
// paths identify candidates in this snapshot, not the receiver of a future
// SwiftUI warning. Traversal never asks for fitting size or forces layout.
static void collect(NSView *view, NSString *path, NSUInteger depth, NSUInteger *remaining,
                    NSMutableArray<NSString *> *output, BOOL *truncated) {
    if (!*remaining || output.count >= 8) { *truncated = YES; return; }
    --*remaining;
    NSString *label = category(view);
    if (hosting(view) || [NSStringFromClass(object_getClass(view)) hasPrefix:@"Chief"]) {
        [output addObject:[NSString stringWithFormat:@"%@:%@", path, label]];
    }
    NSArray<NSView *> *children = view.subviews;
    if (depth >= 6) { if (children.count) *truncated = YES; return; }
    for (NSUInteger i = 0; i < children.count; ++i) {
        if (!*remaining || output.count >= 8) { *truncated = YES; break; }
        collect(children[i], [path stringByAppendingFormat:@".%lu", (unsigned long)i],
                depth + 1, remaining, output, truncated);
    }
}

static unsigned currentInput(NSInteger windowNumber) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSEvent *event = NSApp.currentEvent;
    if (!windowNumber || !event || event.windowNumber != windowNumber || now - event.timestamp > 2 || now < event.timestamp) return 0;
    switch (event.type) {
        case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown:
        case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp: return 1;
        case NSEventTypeKeyDown: case NSEventTypeKeyUp: return 2;
        case NSEventTypeScrollWheel: return 3;
        case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged: return 4;
        default: return 0;
    }
}

static void ChiefLayoutUpdateConstraints(NSView *view, SEL selector) {
    if (!NSThread.isMainThread) { originalUpdateConstraints(view, selector); return; }
    ChiefConstraintScope *scope = objc_getAssociatedObject(view, &scopeKey);
    if (!scope) {
        scope = [ChiefConstraintScope new];
        scope.receiver = ++nextReceiver;
        objc_setAssociatedObject(view, &scopeKey, scope, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Match the wall-clock lookback used by archived OSLog queries after sleep.
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    NSInteger window = view.window.windowNumber;
    unsigned input = currentInput(window);
    BOOL renew = !scope.activity || now < scope.recordedAt || now - scope.recordedAt >= 60 || scope.parent != view.superview ||
                 scope.windowNumber != window || scope.input != input;
    if (renew) {
        // Reused receipts identify a receiver, not an earlier caller's activity.
        scope.activity = os_activity_create("Chief represented subtree constraints", OS_ACTIVITY_NONE, OS_ACTIVITY_FLAG_DEFAULT);
        scope.recordedAt = now;
        scope.parent = view.superview;
        scope.windowNumber = window;
        scope.input = input;
    }
    os_activity_apply(scope.activity, ^{
        if (renew) {
            NSMutableArray<NSString *> *hosts = [NSMutableArray array];
            NSUInteger remaining = 64;
            BOOL truncated = NO;
            collect(view, @"0", 0, &remaining, hosts, &truncated);
            NSString *candidates = hosts.count ? [hosts componentsJoinedByString:@","] : @"none";
            const char *inputs[] = {"unknown", "click", "keyboard", "scroll", "drag"};
            os_log_with_type(logger, OS_LOG_TYPE_DEFAULT,
                "layout.constraints scope window=%{public}ld receiver=%{public}llu class=%{public}@ owner=%{public}@ candidates=%{public}@ truncated=%{public}d recentInput=%{public}s witness=%{public}@",
                (long)window, (unsigned long long)scope.receiver, category(view), nearestOwner(view), candidates, truncated, inputs[input], witness);
        }
        callOriginal(view, selector);
    });
}

void ChiefLayoutDiagnosticsInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = NSBundle.mainBundle;
        if (![bundle.bundleIdentifier isEqualToString:@"com.mokusei.native.dev"] ||
            ![bundle.bundleURL.pathExtension isEqualToString:@"app"]) return;
        NSURL *url = [bundle URLForResource:@"build-provenance" withExtension:@"json"];
        NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
        id provenance = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if (![provenance isKindOfClass:NSDictionary.class] || ![provenance[@"channel"] isEqual:@"development"]) return;
        Method method = class_getInstanceMethod(NSView.class, @selector(updateConstraintsForSubtreeIfNeeded));
        if (!method) return;
        logger = os_log_create("com.mokusei.native.dev.diagnostics", "layout");
        witness = stackWitness();
        originalUpdateConstraints = (void (*)(NSView *, SEL))method_getImplementation(method);
        method_setImplementation(method, (IMP)ChiefLayoutUpdateConstraints);
        os_log_with_type(logger, OS_LOG_TYPE_DEFAULT, "layout.constraints installed");
    });
}
