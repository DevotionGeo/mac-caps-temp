#import <Cocoa/Cocoa.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#import <Carbon/Carbon.h>
#import <ServiceManagement/ServiceManagement.h>
#import <math.h>
#import <signal.h>

typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef key);
extern Boolean IOHIDServiceClientSetProperty(IOHIDServiceClientRef service, CFStringRef key, CFTypeRef property);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

static const int64_t kIOHIDEventTypeTemperature = 15;
static const int32_t kIOHIDEventFieldTemperatureLevel = (15 << 16);

static const uint64_t kUsageCapsLock = 0x700000039ULL;
static const uint64_t kUsageEscape   = 0x700000029ULL;

static NSString *const kPrefCapsRemap   = @"CapsRemapEnabled";
static NSString *const kPrefShowDecimal = @"ShowDecimalTemp";

@interface AppDelegate : NSObject <NSApplicationDelegate>
@property (strong) NSStatusItem *statusItem;
@property (strong) NSMenuItem *capsMenuItem;
@property (strong) NSMenuItem *decimalMenuItem;
@property (strong) NSMenuItem *loginMenuItem;
@property (strong) NSTimer *tempTimer;
@property (assign) BOOL capsRemapEnabled;
@property (assign) BOOL showDecimal;
@property (assign) EventHotKeyRef cmdEscHotKey;
@property (assign) EventHotKeyRef plainEscHotKey;
@property (assign) EventHandlerRef hotKeyEventHandler;
@property (strong) dispatch_source_t sigTermSource;
@property (strong) dispatch_source_t sigIntSource;
- (void)handleHotKeyID:(UInt32)hotKeyID;
@end

static OSStatus hotKeyCallback(EventHandlerCallRef nextHandler, EventRef theEvent, void *userData) {
    EventHotKeyID hkID;
    if (GetEventParameter(theEvent, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof(EventHotKeyID), NULL, &hkID) == noErr) {
        AppDelegate *delegate = (__bridge AppDelegate *)userData;
        [delegate handleHotKeyID:hkID.id];
    }
    return noErr;
}

static io_connect_t openHIDSystemConnect(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass));
    if (!service) return IO_OBJECT_NULL;
    io_connect_t connect = IO_OBJECT_NULL;
    IOServiceOpen(service, mach_task_self(), kIOHIDParamConnectType, &connect);
    IOObjectRelease(service);
    return connect;
}

static BOOL getCapsLockState(void) {
    io_connect_t connect = openHIDSystemConnect();
    if (!connect) return NO;
    bool state = false;
    IOHIDGetModifierLockState(connect, kIOHIDCapsLockState, &state);
    IOServiceClose(connect);
    return state ? YES : NO;
}

static void setCapsLockState(BOOL enabled) {
    io_connect_t connect = openHIDSystemConnect();
    if (!connect) return;
    IOHIDSetModifierLockState(connect, kIOHIDCapsLockState, enabled ? true : false);
    IOServiceClose(connect);
}

static void applyCapsLockModifierMapping(BOOL mapToEscape) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return;

    NSDictionary *match = @{ @"PrimaryUsagePage": @(1), @"PrimaryUsage": @(6) };
    IOHIDEventSystemClientSetMatching(client, (__bridge CFDictionaryRef)match);
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);

    if (services) {
        CFIndex count = CFArrayGetCount(services);
        for (CFIndex i = 0; i < count; i++) {
            IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            CFTypeRef prop = IOHIDServiceClientCopyProperty(svc, CFSTR("HIDKeyboardModifierMappingPairs"));
            NSMutableArray *pairs = [NSMutableArray array];

            if (prop && CFGetTypeID(prop) == CFArrayGetTypeID()) {
                for (NSDictionary *pair in (__bridge NSArray *)prop) {
                    NSNumber *src = pair[@"HIDKeyboardModifierMappingSrc"];
                    if (src && [src unsignedLongLongValue] == kUsageCapsLock) {
                        continue;
                    }
                    [pairs addObject:pair];
                }
            }
            if (prop) CFRelease(prop);

            if (mapToEscape) {
                [pairs addObject:@{
                    @"HIDKeyboardModifierMappingSrc": @(kUsageCapsLock),
                    @"HIDKeyboardModifierMappingDst": @(kUsageEscape)
                }];
            }

            IOHIDServiceClientSetProperty(svc, CFSTR("HIDKeyboardModifierMappingPairs"), (__bridge CFArrayRef)pairs);
        }
        CFRelease(services);
    }
    CFRelease(client);
}

static double readPerformanceCoreTemp(void) {
    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return NAN;

    NSDictionary *match = @{ @"PrimaryUsagePage": @(0xFF00), @"PrimaryUsage": @(5) };
    IOHIDEventSystemClientSetMatching(client, (__bridge CFDictionaryRef)match);
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);

    double sumPrimary = 0.0;
    int countPrimary = 0;
    double sumFallback = 0.0;
    int countFallback = 0;

    if (services) {
        CFIndex count = CFArrayGetCount(services);
        for (CFIndex i = 0; i < count; i++) {
            IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            CFTypeRef prodRef = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
            NSString *product = (prodRef && CFGetTypeID(prodRef) == CFStringGetTypeID()) ? (__bridge NSString *)prodRef : nil;

            BOOL isPrimary = [product hasPrefix:@"pACC MTR Temp Sensor"];
            BOOL isFallback = !isPrimary && ([product hasPrefix:@"PMU tdie"] || [product hasPrefix:@"eACC MTR Temp Sensor"]);

            if (isPrimary || isFallback) {
                IOHIDEventRef event = IOHIDServiceClientCopyEvent(svc, kIOHIDEventTypeTemperature, 0, 0);
                if (event) {
                    double temp = IOHIDEventGetFloatValue(event, kIOHIDEventFieldTemperatureLevel);
                    if (temp > 0.0 && temp < 120.0) {
                        if (isPrimary) {
                            sumPrimary += temp;
                            countPrimary++;
                        } else {
                            sumFallback += temp;
                            countFallback++;
                        }
                    }
                    CFRelease(event);
                }
            }
            if (prodRef) CFRelease(prodRef);
        }
        CFRelease(services);
    }
    CFRelease(client);

    if (countPrimary > 0) return sumPrimary / countPrimary;
    if (countFallback > 0) return sumFallback / countFallback;
    return NAN;
}

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults registerDefaults:@{
        kPrefCapsRemap: @YES,
        kPrefShowDecimal: @YES
    }];

    self.capsRemapEnabled = [defaults boolForKey:kPrefCapsRemap];
    self.showDecimal = [defaults boolForKey:kPrefShowDecimal];

    [self setupSignalHandlers];
    [self setupStatusBar];
    [self installHotKeyHandler];

    if (self.capsRemapEnabled) {
        [self enableCapsRemap];
    }

    [self updateTemp];
    self.tempTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                      target:self
                                                    selector:@selector(timerTick)
                                                    userInfo:nil
                                                     repeats:YES];
}

- (void)setupSignalHandlers {
    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);

    self.sigTermSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.sigTermSource, ^{
        [NSApp terminate:nil];
    });
    dispatch_resume(self.sigTermSource);

    self.sigIntSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.sigIntSource, ^{
        [NSApp terminate:nil];
    });
    dispatch_resume(self.sigIntSource);
}

- (void)setupStatusBar {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSFont *monoFont = [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular];
    self.statusItem.button.font = monoFont;

    NSMenu *menu = [[NSMenu alloc] init];

    self.capsMenuItem = [[NSMenuItem alloc] initWithTitle:@"Caps Lock → Escape (⌘+⇪ for Caps)"
                                                   action:@selector(toggleCapsRemap:)
                                            keyEquivalent:@""];
    self.capsMenuItem.target = self;
    self.capsMenuItem.state = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:self.capsMenuItem];

    self.decimalMenuItem = [[NSMenuItem alloc] initWithTitle:@"Show Decimal (e.g. 42.5°C)"
                                                      action:@selector(toggleShowDecimal:)
                                               keyEquivalent:@""];
    self.decimalMenuItem.target = self;
    self.decimalMenuItem.state = self.showDecimal ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:self.decimalMenuItem];

    [menu addItem:[NSMenuItem separatorItem]];

    self.loginMenuItem = [[NSMenuItem alloc] initWithTitle:@"Launch at Login"
                                                    action:@selector(toggleLaunchAtLogin:)
                                             keyEquivalent:@""];
    self.loginMenuItem.target = self;
    [self refreshLaunchAtLoginState];
    [menu addItem:self.loginMenuItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit"
                                                      action:@selector(terminate:)
                                               keyEquivalent:@"q"];
    [menu addItem:quitItem];

    self.statusItem.menu = menu;
}

- (void)installHotKeyHandler {
    EventTypeSpec eventType;
    eventType.eventClass = kEventClassKeyboard;
    eventType.eventKind = kEventHotKeyPressed;
    InstallApplicationEventHandler(&hotKeyCallback, 1, &eventType, (__bridge void *)self, &_hotKeyEventHandler);
}

- (void)registerPlainEscHotKey {
    if (self.plainEscHotKey) return;
    EventHotKeyID hkID = { 'MCT2', 2 };
    RegisterEventHotKey(kVK_Escape, 0, hkID, GetApplicationEventTarget(), 0, &_plainEscHotKey);
}

- (void)unregisterPlainEscHotKey {
    if (self.plainEscHotKey) {
        UnregisterEventHotKey(self.plainEscHotKey);
        self.plainEscHotKey = NULL;
    }
}

- (void)enableCapsRemap {
    applyCapsLockModifierMapping(YES);
    if (!self.cmdEscHotKey) {
        EventHotKeyID hkID = { 'MCT1', 1 };
        RegisterEventHotKey(kVK_Escape, cmdKey, hkID, GetApplicationEventTarget(), 0, &_cmdEscHotKey);
    }
    if (getCapsLockState()) {
        [self registerPlainEscHotKey];
    } else {
        [self unregisterPlainEscHotKey];
    }
}

- (void)disableCapsRemap {
    if (self.cmdEscHotKey) {
        UnregisterEventHotKey(self.cmdEscHotKey);
        self.cmdEscHotKey = NULL;
    }
    [self unregisterPlainEscHotKey];
    applyCapsLockModifierMapping(NO);
}

- (void)handleHotKeyID:(UInt32)hotKeyID {
    if (!self.capsRemapEnabled) return;

    if (hotKeyID == 1) {
        BOOL nextState = !getCapsLockState();
        setCapsLockState(nextState);
        if (nextState) {
            [self registerPlainEscHotKey];
        } else {
            [self unregisterPlainEscHotKey];
        }
    } else if (hotKeyID == 2) {
        setCapsLockState(NO);
        [self unregisterPlainEscHotKey];
    }
}

- (void)toggleCapsRemap:(id)sender {
    self.capsRemapEnabled = !self.capsRemapEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:self.capsRemapEnabled forKey:kPrefCapsRemap];
    self.capsMenuItem.state = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;

    if (self.capsRemapEnabled) {
        [self enableCapsRemap];
    } else {
        [self disableCapsRemap];
    }
}

- (void)toggleShowDecimal:(id)sender {
    self.showDecimal = !self.showDecimal;
    [[NSUserDefaults standardUserDefaults] setBool:self.showDecimal forKey:kPrefShowDecimal];
    self.decimalMenuItem.state = self.showDecimal ? NSControlStateValueOn : NSControlStateValueOff;
    [self updateTemp];
}

- (void)refreshLaunchAtLoginState {
    if (@available(macOS 13.0, *)) {
        SMAppServiceStatus status = [SMAppService mainAppService].status;
        self.loginMenuItem.state = (status == SMAppServiceStatusEnabled) ? NSControlStateValueOn : NSControlStateValueOff;
    } else {
        self.loginMenuItem.enabled = NO;
    }
}

- (void)toggleLaunchAtLogin:(id)sender {
    if (@available(macOS 13.0, *)) {
        SMAppService *service = [SMAppService mainAppService];
        NSError *error = nil;
        if (service.status == SMAppServiceStatusEnabled) {
            [service unregisterAndReturnError:&error];
        } else {
            [service registerAndReturnError:&error];
        }
        [self refreshLaunchAtLoginState];
    }
}

- (void)timerTick {
    [self updateTemp];
    if (self.capsRemapEnabled && self.plainEscHotKey && !getCapsLockState()) {
        [self unregisterPlainEscHotKey];
    }
}

- (void)updateTemp {
    double temp = readPerformanceCoreTemp();
    if (isnan(temp)) {
        self.statusItem.button.title = @"--°C";
    } else if (self.showDecimal) {
        self.statusItem.button.title = [NSString stringWithFormat:@"%.1f°C", temp];
    } else {
        self.statusItem.button.title = [NSString stringWithFormat:@"%ld°C", (long)llround(temp)];
    }
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self disableCapsRemap];
    if (self.hotKeyEventHandler) {
        RemoveEventHandler(self.hotKeyEventHandler);
        self.hotKeyEventHandler = NULL;
    }
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        AppDelegate *delegate = [[AppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
