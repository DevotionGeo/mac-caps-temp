#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ServiceManagement/ServiceManagement.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#include <signal.h>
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
static const OSType  kHotKeySig     = 0x4D435450; // 'MCTP'

static NSString *const kPrefToggleKey    = @"com.local.mac-caps-temp.CapsAsEscapeEnabled";
static NSString *const kModifierPairsKey = @"HIDKeyboardModifierMappingPairs";

static bool gCapsAsEscapeEnabled = true;
static EventHotKeyRef gCmdEscHotKey = NULL;
static EventHotKeyRef gPlainEscHotKey = NULL;
static IOHIDEventSystemClientRef gTempClient = NULL;
static IOHIDEventSystemClientRef gKbdClient = NULL;

static bool get_caps_lock(void) {
    io_service_t service = IOServiceGetMatchingService(0, IOServiceMatching(kIOHIDSystemClass));
    if (!service) return false;
    bool locked = false;
    io_connect_t connect = 0;
    if (IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &connect) == KERN_SUCCESS) {
        IOHIDGetModifierLockState(connect, kIOHIDCapsLockState, &locked);
        IOServiceClose(connect);
    }
    IOObjectRelease(service);
    return locked;
}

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

static void set_plain_esc_hotkey(bool enable) {
    if (enable && !gPlainEscHotKey) {
        EventHotKeyID hkID = { kHotKeySig, 2 };
        RegisterEventHotKey(kVK_Escape, 0, hkID, GetApplicationEventTarget(), 0, &gPlainEscHotKey);
    } else if (!enable && gPlainEscHotKey) {
        UnregisterEventHotKey(gPlainEscHotKey);
        gPlainEscHotKey = NULL;
    }
}

static void set_cmd_esc_hotkey(bool enable) {
    if (enable && !gCmdEscHotKey) {
        EventHotKeyID hkID = { kHotKeySig, 1 };
        RegisterEventHotKey(kVK_Escape, cmdKey, hkID, GetApplicationEventTarget(), 0, &gCmdEscHotKey);
    } else if (!enable && gCmdEscHotKey) {
        UnregisterEventHotKey(gCmdEscHotKey);
        gCmdEscHotKey = NULL;
    }
    if (!enable) {
        set_plain_esc_hotkey(false);
    }
}

static OSStatus hotkey_handler(EventHandlerCallRef nextHandler, EventRef event, void *userData) {
    (void)nextHandler;
    (void)userData;

    EventHotKeyID hkID;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof(hkID), NULL, &hkID) != noErr) {
        return noErr;
    }

    if (hkID.id == 1) {
        bool nextCaps = !get_caps_lock();
        set_caps_lock(nextCaps);
        set_plain_esc_hotkey(nextCaps);
    } else if (hkID.id == 2) {
        set_caps_lock(false);
        set_plain_esc_hotkey(false);
    }
    return noErr;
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

static void apply_caps_as_escape(bool enable, bool savePref) {
    gCapsAsEscapeEnabled = enable;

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
    set_cmd_esc_hotkey(enable);
    if (enable) {
        set_plain_esc_hotkey(get_caps_lock());
    }

    if (savePref) {
        [[NSUserDefaults standardUserDefaults] setBool:enable forKey:kPrefToggleKey];
    }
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
@property (strong) NSMenuItem *loginItem;
@property (strong) NSDictionary *attrs;
@property (strong) dispatch_source_t sigTermSource;
@end

@implementation AppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;

    EventTypeSpec eventType = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallApplicationEventHandler(&hotkey_handler, 1, &eventType, NULL, NULL);

    signal(SIGTERM, SIG_IGN);
    self.sigTermSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.sigTermSource, ^{
        [NSApp terminate:nil];
    });
    dispatch_resume(self.sigTermSource);

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    bool initialEnabled = ([defaults objectForKey:kPrefToggleKey] != nil)
        ? [defaults boolForKey:kPrefToggleKey]
        : detect_current_caps_as_escape();

    apply_caps_as_escape(initialEnabled, false);

    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    self.attrs = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular]};

    NSMenu *menu = [[NSMenu alloc] init];
    self.toggleItem = [[NSMenuItem alloc] initWithTitle:@"Caps Lock → Escape (⌘+⇪ for Caps)"
                                                 action:@selector(toggleCapsMode:)
                                          keyEquivalent:@""];
    self.toggleItem.target = self;
    self.toggleItem.state = gCapsAsEscapeEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:self.toggleItem];

    if (@available(macOS 13.0, *)) {
        self.loginItem = [[NSMenuItem alloc] initWithTitle:@"Launch at Login"
                                                    action:@selector(toggleLaunchAtLogin:)
                                             keyEquivalent:@""];
        self.loginItem.target = self;
        self.loginItem.state = (SMAppService.mainAppService.status == SMAppServiceStatusEnabled)
            ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:self.loginItem];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    self.statusItem.menu = menu;

    [self updateTemp];
    [NSTimer scheduledTimerWithTimeInterval:3.0 target:self selector:@selector(updateTemp) userInfo:nil repeats:YES];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    apply_caps_as_escape(false, false);
}

- (void)toggleCapsMode:(id)sender {
    (void)sender;
    bool nextState = !gCapsAsEscapeEnabled;
    apply_caps_as_escape(nextState, true);
    self.toggleItem.state = nextState ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)toggleLaunchAtLogin:(id)sender {
    (void)sender;
    if (@available(macOS 13.0, *)) {
        NSError *err = nil;
        if (SMAppService.mainAppService.status == SMAppServiceStatusEnabled) {
            [SMAppService.mainAppService unregisterAndReturnError:&err];
        } else {
            [SMAppService.mainAppService registerAndReturnError:&err];
        }
        self.loginItem.state = (SMAppService.mainAppService.status == SMAppServiceStatusEnabled)
            ? NSControlStateValueOn : NSControlStateValueOff;
    }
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

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        AppDelegate *delegate = [[AppDelegate alloc] init];
        [app setDelegate:delegate];
        [app run];
    }
    return 0;
}
