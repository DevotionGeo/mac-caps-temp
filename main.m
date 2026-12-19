#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef property);
extern Boolean IOHIDServiceClientSetProperty(IOHIDServiceClientRef service, CFStringRef key, CFTypeRef property);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

static const int64_t kIOHIDEventTypeTemperature = 15;
static const int32_t kIOHIDEventFieldTemperatureLevel = (15 << 16);
static const int64_t kUsageCapsLock = 0x700000039LL;
static const int64_t kUsageEscape   = 0x700000029LL;

static NSString *const kPrefToggleKey = @"com.local.mac-caps-temp.CapsAsEscapeEnabled";
static NSString *const kModifierPairsKey = @"HIDKeyboardModifierMappingPairs";

static CFMachPortRef gTap = NULL;
static bool gCapsAsEscapeEnabled = true;
static bool gSuppressEscUp = false;
static IOHIDEventSystemClientRef gTempClient = NULL;
static IOHIDEventSystemClientRef gKbdClient = NULL;

static void set_caps_lock(bool state) {
    io_service_t service = IOServiceGetMatchingService(0, IOServiceMatching(kIOHIDSystemClass));
    if (!service) return;

    io_connect_t connect = 0;
    if (IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &connect) == KERN_SUCCESS) {
        IOHIDSetModifierLockState(connect, kIOHIDCapsLockState, state);
        IOServiceClose(connect);
    }
    IOObjectRelease(service);
}

static NSArray<NSDictionary *> *updated_modifier_pairs(NSArray *existing, bool mapCapsToEsc) {
    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    if ([existing isKindOfClass:[NSArray class]]) {
        for (id item in existing) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSNumber *src = item[@"HIDKeyboardModifierMappingSrc"];
            if (src && [src longLongValue] == kUsageCapsLock) continue;
            [result addObject:item];
        }
    }
    if (mapCapsToEsc) {
        [result addObject:@{
            @"HIDKeyboardModifierMappingSrc": @(kUsageCapsLock),
            @"HIDKeyboardModifierMappingDst": @(kUsageEscape)
        }];
    }
    return result;
}

static void update_pref_for_key(NSString *prefKey, bool mapCapsToEsc, NSArray<NSDictionary *> **outPairs) {
    NSArray *existing = CFBridgingRelease(CFPreferencesCopyValue(
        (__bridge CFStringRef)prefKey,
        kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost
    ));
    NSArray<NSDictionary *> *updated = updated_modifier_pairs(existing, mapCapsToEsc);
    CFPreferencesSetValue(
        (__bridge CFStringRef)prefKey,
        (__bridge CFArrayRef)updated,
        kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost
    );
    if (outPairs) *outPairs = updated;
}

static bool detect_current_caps_as_escape(void) {
    NSArray *existing = CFBridgingRelease(CFPreferencesCopyValue(
        CFSTR("com.apple.keyboard.modifiermapping.1452-641-0"),
        kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost
    ));
    if ([existing isKindOfClass:[NSArray class]]) {
        for (id item in existing) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            if ([item[@"HIDKeyboardModifierMappingSrc"] longLongValue] == kUsageCapsLock &&
                [item[@"HIDKeyboardModifierMappingDst"] longLongValue] == kUsageEscape) {
                return true;
            }
        }
    }
    return false;
}

static void apply_caps_as_escape(bool enable) {
    gCapsAsEscapeEnabled = enable;
    gSuppressEscUp = false;

    NSMutableSet<NSString *> *updatedPrefKeys = [NSMutableSet set];

    if (gKbdClient) {
        CFArrayRef services = IOHIDEventSystemClientCopyServices(gKbdClient);
        if (services) {
            CFIndex n = CFArrayGetCount(services);
            for (CFIndex i = 0; i < n; i++) {
                IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
                NSNumber *vid = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR("VendorID")));
                NSNumber *pid = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR("ProductID")));
                if (!vid || !pid) continue;

                NSString *prefKey = [NSString stringWithFormat:@"com.apple.keyboard.modifiermapping.%@-%@-0", vid, pid];
                NSArray<NSDictionary *> *pairs = nil;
                update_pref_for_key(prefKey, enable, &pairs);
                [updatedPrefKeys addObject:prefKey];

                IOHIDServiceClientSetProperty(svc, (__bridge CFStringRef)kModifierPairsKey, (__bridge CFArrayRef)pairs);
            }
            CFRelease(services);
        }
    }

    NSArray<NSString *> *knownKeys = @[
        @"com.apple.keyboard.modifiermapping.1452-641-0",
        @"com.apple.keyboard.modifiermapping.6940-6997-0"
    ];
    for (NSString *key in knownKeys) {
        if (![updatedPrefKeys containsObject:key]) {
            id existing = CFBridgingRelease(CFPreferencesCopyValue(
                (__bridge CFStringRef)key,
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesCurrentHost
            ));
            if (existing != nil) {
                update_pref_for_key(key, enable, NULL);
            }
        }
    }

    CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost);

    if (gTap) {
        CGEventTapEnable(gTap, enable);
    }

    [[NSUserDefaults standardUserDefaults] setBool:enable forKey:kPrefToggleKey];
}

static CGEventRef key_callback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    (void)refcon;

    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (gTap && gCapsAsEscapeEnabled) CGEventTapEnable(gTap, true);
        return event;
    }

    if (!gCapsAsEscapeEnabled) return event;

    if (CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == 53) {
        if (type == kCGEventKeyDown) {
            CGEventFlags flags = CGEventGetFlags(event);
            CGEventFlags mods = flags & (kCGEventFlagMaskCommand |
                                         kCGEventFlagMaskAlternate |
                                         kCGEventFlagMaskControl |
                                         kCGEventFlagMaskShift);
            bool capsOn = (flags & kCGEventFlagMaskAlphaShift) != 0;

            if (mods == kCGEventFlagMaskCommand) {
                if (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) == 0) {
                    set_caps_lock(!capsOn);
                    gSuppressEscUp = true;
                }
                return NULL;
            }
            if (capsOn && mods == 0) {
                if (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) == 0) {
                    set_caps_lock(false);
                    gSuppressEscUp = true;
                }
                return NULL;
            }
        } else if (type == kCGEventKeyUp && gSuppressEscUp) {
            gSuppressEscUp = false;
            return NULL;
        }
    }

    return event;
}

static bool try_setup_event_tap(void) {
    if (gTap) return true;
    if (!AXIsProcessTrusted()) return false;

    CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp);
    gTap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, key_callback, NULL);
    if (!gTap) return false;

    CFRunLoopSourceRef src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, gTap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), src, kCFRunLoopCommonModes);
    CGEventTapEnable(gTap, gCapsAsEscapeEnabled);
    return true;
}

static void init_hid_clients(void) {
    gTempClient = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (gTempClient) {
        NSDictionary *tempMatch = @{@"PrimaryUsagePage": @(0xFF00), @"PrimaryUsage": @(5)};
        IOHIDEventSystemClientSetMatching(gTempClient, (__bridge CFDictionaryRef)tempMatch);
    }

    gKbdClient = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (gKbdClient) {
        NSDictionary *kbdMatch = @{@"PrimaryUsagePage": @(1), @"PrimaryUsage": @(6)};
        IOHIDEventSystemClientSetMatching(gKbdClient, (__bridge CFDictionaryRef)kbdMatch);
    }
}

static double read_pcore_avg_temp(bool printAll) {
    if (!gTempClient) return -1.0;
    CFArrayRef services = IOHIDEventSystemClientCopyServices(gTempClient);
    if (!services) return -1.0;

    double sum = 0.0;
    int count = 0;
    CFIndex n = CFArrayGetCount(services);

    for (CFIndex i = 0; i < n; i++) {
        IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        NSString *name = CFBridgingRelease(IOHIDServiceClientCopyProperty(svc, CFSTR("Product")));
        if (![name isKindOfClass:[NSString class]]) continue;

        IOHIDEventRef ev = IOHIDServiceClientCopyEvent(svc, kIOHIDEventTypeTemperature, 0, 0);
        if (!ev) continue;
        double val = IOHIDEventGetFloatValue(ev, kIOHIDEventFieldTemperatureLevel);
        CFRelease(ev);

        if (printAll) {
            printf("%-32s %.1f°C\n", [name UTF8String], val);
        }
        if ([name hasPrefix:@"pACC MTR Temp Sensor"] && val > 0.0 && val < 130.0) {
            sum += val;
            count++;
        }
    }
    CFRelease(services);
    return (count > 0) ? (sum / count) : -1.0;
}

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property (strong) NSStatusItem *statusItem;
@property (strong) NSMenuItem *toggleItem;
@property (strong) NSMenuItem *permItem;
@property (strong) NSTimer *permTimer;
@property (strong) NSDictionary *attrs;
@end

@implementation AppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;

    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.attrs = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular]};

    NSMenu *menu = [[NSMenu alloc] init];
    self.toggleItem = [[NSMenuItem alloc] initWithTitle:@"Caps Lock → Escape (⌘+⇪ for Caps)"
                                                 action:@selector(toggleCapsMode:)
                                          keyEquivalent:@""];
    self.toggleItem.target = self;
    self.toggleItem.state = gCapsAsEscapeEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:self.toggleItem];

    self.permItem = [[NSMenuItem alloc] initWithTitle:@"⚠️ Grant Accessibility Permission..."
                                               action:@selector(openAccessibilitySettings:)
                                        keyEquivalent:@""];
    self.permItem.target = self;
    self.permItem.hidden = YES;
    [menu addItem:self.permItem];

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    self.statusItem.menu = menu;

    [self updateTemp];
    [NSTimer scheduledTimerWithTimeInterval:3.0 target:self selector:@selector(updateTemp) userInfo:nil repeats:YES];

    if (!try_setup_event_tap()) {
        self.permItem.hidden = NO;
        NSDictionary *opts = @{(__bridge id)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
        self.permTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                          target:self
                                                        selector:@selector(pollAccessibility)
                                                        userInfo:nil
                                                         repeats:YES];
    }
}

- (void)pollAccessibility {
    if (try_setup_event_tap()) {
        self.permItem.hidden = YES;
        [self.permTimer invalidate];
        self.permTimer = nil;
    }
}

- (void)openAccessibilitySettings:(id)sender {
    (void)sender;
    NSDictionary *opts = @{(__bridge id)kAXTrustedCheckOptionPrompt: @YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    [[NSWorkspace sharedWorkspace] openURL:url];
}

- (void)toggleCapsMode:(id)sender {
    (void)sender;
    bool nextState = !gCapsAsEscapeEnabled;
    apply_caps_as_escape(nextState);
    self.toggleItem.state = nextState ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)updateTemp {
    double t = read_pcore_avg_temp(false);
    NSString *title = (t >= 0.0) ? [NSString stringWithFormat:@"%.1f°C", t] : @"--.-°C";
    self.statusItem.button.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:self.attrs];
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        init_hid_clients();

        if (argc > 1 && strcmp(argv[1], "--list-sensors") == 0) {
            double avg = read_pcore_avg_temp(true);
            printf("\nCPU Performance Core Average:    %.1f°C\n", avg);
            return 0;
        }

        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        bool initialEnabled = ([defaults objectForKey:kPrefToggleKey] != nil)
            ? [defaults boolForKey:kPrefToggleKey]
            : detect_current_caps_as_escape();

        apply_caps_as_escape(initialEnabled);

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        AppDelegate *delegate = [[AppDelegate alloc] init];
        [app setDelegate:delegate];
        [app run];
    }
    return 0;
}
