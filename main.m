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

static const int64_t kIOHIDEventTypeTemperature      = 15;
static const int32_t kIOHIDEventFieldTemperatureLevel = (15 << 16);

static const uint64_t kUsageCapsLock = 0x700000039ULL;
static const uint64_t kUsageEscape   = 0x700000029ULL;

static const double kWarmThresholdC   = 75.0;
static const double kHotThresholdC    = 90.0;
static const double kHotClearC        = 85.0;

static NSString *const kRepoURLString     = @"https://github.com/DevotionGeo/mac-caps-temp";
static NSString *const kReleasesURLString = @"https://github.com/DevotionGeo/mac-caps-temp/releases";

static NSString *const kPrefCapsRemap        = @"CapsRemapEnabled";
static NSString *const kPrefShowDecimal      = @"ShowDecimalTemp";
static NSString *const kPrefTempUnit         = @"TempUnit";
static NSString *const kPrefTempSensor       = @"TempSensor";
static NSString *const kPrefPollingInterval  = @"PollingInterval";
static NSString *const kPrefColorTint        = @"ColorTintEnabled";
static NSString *const kPrefHotWarning       = @"HotWarningEnabled";
static NSString *const kPrefShowAppIcon      = @"ShowAppIcon";
static NSString *const kPrefShowCapsIndicator = @"ShowCapsIndicator";

@interface FlippedView : NSView
@end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate> {
    IOHIDEventSystemClientRef _thermalClient;
    CFArrayRef _thermalServices;
    IONotificationPortRef _notifyPort;
    io_iterator_t _keyboardIter;
}
@property (strong) NSStatusItem *statusItem;
@property (strong) NSMenu *statusMenu;
@property (strong) NSMenuItem *summaryPCoreItem;
@property (strong) NSMenuItem *summaryECoreItem;
@property (strong) NSMenuItem *summaryGPUItem;
@property (strong) NSMenuItem *summaryPeakItem;
@property (strong) NSMenuItem *capsMenuItem;

@property (strong) NSWindow *settingsWindow;
@property (strong) NSSegmentedControl *unitControl;
@property (strong) NSPopUpButton *sensorPopup;
@property (strong) NSPopUpButton *intervalPopup;
@property (strong) NSButton *decimalCheck;
@property (strong) NSButton *iconCheck;
@property (strong) NSButton *tintCheck;
@property (strong) NSButton *hotWarnCheck;
@property (strong) NSButton *capsRemapCheck;
@property (strong) NSButton *capsIndicatorCheck;
@property (strong) NSButton *loginCheck;
@property (strong) NSTextField *loginStatusLabel;

@property (strong) NSArray<NSNumber *> *pcoreIndices;
@property (strong) NSArray<NSNumber *> *ecoreIndices;
@property (strong) NSArray<NSNumber *> *gpuIndices;
@property (strong) NSArray<NSNumber *> *fallbackIndices;
@property (strong) NSArray<NSNumber *> *allIndices;

@property (strong) NSTimer *tempTimer;
@property (assign) BOOL capsRemapEnabled;
@property (assign) BOOL showDecimal;
@property (copy)   NSString *tempUnit;
@property (copy)   NSString *tempSensor;
@property (assign) double pollingInterval;
@property (assign) BOOL colorTintEnabled;
@property (assign) BOOL hotWarningEnabled;
@property (assign) BOOL showAppIcon;
@property (assign) BOOL showCapsIndicator;
@property (assign) BOOL isHotWarningActive;
@property (assign) BOOL capsLockActive;

@property (assign) EventHotKeyRef cmdEscHotKey;
@property (assign) EventHotKeyRef plainEscHotKey;
@property (assign) EventHandlerRef hotKeyEventHandler;
@property (strong) dispatch_source_t sigTermSource;
@property (strong) dispatch_source_t sigIntSource;
@property (assign) BOOL keyboardReapplyScheduled;

- (void)handleHotKeyID:(UInt32)hotKeyID;
- (void)handleKeyboardHotPlug;
@end

static OSStatus hotKeyCallback(EventHandlerCallRef nextHandler, EventRef theEvent, void *userData) {
    EventHotKeyID hkID;
    if (GetEventParameter(theEvent, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof(EventHotKeyID), NULL, &hkID) == noErr) {
        AppDelegate *delegate = (__bridge AppDelegate *)userData;
        [delegate handleHotKeyID:hkID.id];
    }
    return noErr;
}

static void keyboardMatchedCallback(void *refCon, io_iterator_t iterator) {
    io_service_t service;
    BOOL found = NO;
    while ((service = IOIteratorNext(iterator))) {
        found = YES;
        IOObjectRelease(service);
    }
    if (found) {
        AppDelegate *delegate = (__bridge AppDelegate *)refCon;
        [delegate handleKeyboardHotPlug];
    }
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

@implementation AppDelegate

#pragma mark - Lifecycle

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self registerDefaultPrefs];
    [self loadPrefs];
    [self setupSignalHandlers];
    [self refreshThermalCache];
    [self setupStatusBar];
    [self installHotKeyHandler];
    [self setupWakeAndHotPlugObservers];

    self.capsLockActive = getCapsLockState();
    if (self.capsRemapEnabled) {
        [self enableCapsRemap];
    }

    [self updateStatusIcon];
    [self updateDisplay];
    [self restartTimer];
}

- (void)registerDefaultPrefs {
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        kPrefCapsRemap:         @YES,
        kPrefShowDecimal:       @YES,
        kPrefTempUnit:          @"C",
        kPrefTempSensor:        @"pcore",
        kPrefPollingInterval:   @(2.0),
        kPrefColorTint:         @NO,
        kPrefHotWarning:        @YES,
        kPrefShowAppIcon:       @NO,
        kPrefShowCapsIndicator: @YES
    }];
}

- (void)loadPrefs {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    self.capsRemapEnabled  = [d boolForKey:kPrefCapsRemap];
    self.showDecimal       = [d boolForKey:kPrefShowDecimal];
    self.tempUnit          = [d stringForKey:kPrefTempUnit] ?: @"C";
    self.tempSensor        = [d stringForKey:kPrefTempSensor] ?: @"pcore";
    self.pollingInterval   = [d doubleForKey:kPrefPollingInterval];
    if (self.pollingInterval < 1.0) self.pollingInterval = 2.0;
    self.colorTintEnabled  = [d boolForKey:kPrefColorTint];
    self.hotWarningEnabled = [d boolForKey:kPrefHotWarning];
    self.showAppIcon       = [d boolForKey:kPrefShowAppIcon];
    self.showCapsIndicator = [d boolForKey:kPrefShowCapsIndicator];
}

- (void)setupSignalHandlers {
    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);

    self.sigTermSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.sigTermSource, ^{ [NSApp terminate:nil]; });
    dispatch_resume(self.sigTermSource);

    self.sigIntSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.sigIntSource, ^{ [NSApp terminate:nil]; });
    dispatch_resume(self.sigIntSource);
}

- (void)setupWakeAndHotPlugObservers {
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                           selector:@selector(handleSystemWake:)
                                                               name:NSWorkspaceDidWakeNotification
                                                             object:nil];

    _notifyPort = IONotificationPortCreate(kIOMainPortDefault);
    if (_notifyPort) {
        IONotificationPortSetDispatchQueue(_notifyPort, dispatch_get_main_queue());
        CFMutableDictionaryRef match = IOServiceMatching("IOHIDEventDriver");
        if (match) {
            kern_return_t kr = IOServiceAddMatchingNotification(_notifyPort,
                                                                kIOFirstMatchNotification,
                                                                match,
                                                                keyboardMatchedCallback,
                                                                (__bridge void *)self,
                                                                &_keyboardIter);
            if (kr == KERN_SUCCESS) {
                io_service_t svc;
                while ((svc = IOIteratorNext(_keyboardIter))) {
                    IOObjectRelease(svc);
                }
            }
        }
    }
}

- (void)handleSystemWake:(NSNotification *)note {
    [self refreshThermalCache];
    if (self.capsRemapEnabled) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.capsRemapEnabled) {
                applyCapsLockModifierMapping(YES);
            }
        });
    }
    [self updateDisplay];
}

- (void)handleKeyboardHotPlug {
    if (!self.capsRemapEnabled || self.keyboardReapplyScheduled) return;
    self.keyboardReapplyScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.keyboardReapplyScheduled = NO;
        if (self.capsRemapEnabled) {
            applyCapsLockModifierMapping(YES);
        }
    });
}

#pragma mark - Thermal Sensor Cache

- (void)clearThermalCache {
    if (_thermalServices) {
        CFRelease(_thermalServices);
        _thermalServices = NULL;
    }
    if (_thermalClient) {
        CFRelease(_thermalClient);
        _thermalClient = NULL;
    }
    self.pcoreIndices = @[];
    self.ecoreIndices = @[];
    self.gpuIndices = @[];
    self.fallbackIndices = @[];
    self.allIndices = @[];
}

- (void)refreshThermalCache {
    [self clearThermalCache];

    _thermalClient = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!_thermalClient) return;

    NSDictionary *match = @{ @"PrimaryUsagePage": @(0xFF00), @"PrimaryUsage": @(5) };
    IOHIDEventSystemClientSetMatching(_thermalClient, (__bridge CFDictionaryRef)match);
    _thermalServices = IOHIDEventSystemClientCopyServices(_thermalClient);
    if (!_thermalServices) return;

    NSMutableArray<NSNumber *> *pcores = [NSMutableArray array];
    NSMutableArray<NSNumber *> *ecores = [NSMutableArray array];
    NSMutableArray<NSNumber *> *gpus   = [NSMutableArray array];
    NSMutableArray<NSNumber *> *fallbk = [NSMutableArray array];
    NSMutableArray<NSNumber *> *all    = [NSMutableArray array];

    CFIndex count = CFArrayGetCount(_thermalServices);
    for (CFIndex i = 0; i < count; i++) {
        IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(_thermalServices, i);
        CFTypeRef prodRef = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        NSString *product = (prodRef && CFGetTypeID(prodRef) == CFStringGetTypeID()) ? (__bridge NSString *)prodRef : nil;

        if (product) {
            NSNumber *idx = @(i);
            if ([product hasPrefix:@"pACC MTR Temp Sensor"]) {
                [pcores addObject:idx];
                [all addObject:idx];
            } else if ([product hasPrefix:@"eACC MTR Temp Sensor"]) {
                [ecores addObject:idx];
                [all addObject:idx];
            } else if ([product hasPrefix:@"GPU MTR Temp Sensor"] || [product hasPrefix:@"gACC MTR Temp Sensor"]) {
                [gpus addObject:idx];
                [all addObject:idx];
            } else if ([product hasPrefix:@"PMU tdie"] || [product hasPrefix:@"SoC MTR Temp Sensor"]) {
                [fallbk addObject:idx];
                [all addObject:idx];
            }
        }
        if (prodRef) CFRelease(prodRef);
    }

    self.pcoreIndices    = pcores;
    self.ecoreIndices    = ecores;
    self.gpuIndices      = gpus;
    self.fallbackIndices = fallbk;
    self.allIndices      = all;
}

- (double)averageTempForIndices:(NSArray<NSNumber *> *)indices takeMax:(BOOL)takeMax {
    if (!_thermalServices || indices.count == 0) return NAN;
    double sum = 0.0;
    double peak = -1.0;
    int valid = 0;

    for (NSNumber *num in indices) {
        IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(_thermalServices, [num integerValue]);
        IOHIDEventRef event = IOHIDServiceClientCopyEvent(svc, kIOHIDEventTypeTemperature, 0, 0);
        if (event) {
            double val = IOHIDEventGetFloatValue(event, kIOHIDEventFieldTemperatureLevel);
            CFRelease(event);
            if (val > 0.0 && val < 125.0) {
                sum += val;
                if (val > peak) peak = val;
                valid++;
            }
        }
    }
    if (valid == 0) return NAN;
    return takeMax ? peak : (sum / valid);
}

- (double)readTemperatureCForSensorKey:(NSString *)sensorKey {
    if ([sensorKey isEqualToString:@"ecore"]) {
        double v = [self averageTempForIndices:self.ecoreIndices takeMax:NO];
        return isnan(v) ? [self averageTempForIndices:self.fallbackIndices takeMax:NO] : v;
    } else if ([sensorKey isEqualToString:@"gpu"]) {
        double v = [self averageTempForIndices:self.gpuIndices takeMax:NO];
        return isnan(v) ? [self averageTempForIndices:self.fallbackIndices takeMax:NO] : v;
    } else if ([sensorKey isEqualToString:@"peak"]) {
        return [self averageTempForIndices:self.allIndices takeMax:YES];
    } else {
        double v = [self averageTempForIndices:self.pcoreIndices takeMax:NO];
        return isnan(v) ? [self averageTempForIndices:self.fallbackIndices takeMax:NO] : v;
    }
}

- (NSString *)formatTempFromC:(double)tempC {
    if (isnan(tempC)) {
        return [self.tempUnit isEqualToString:@"F"] ? @"--°F" : @"--°C";
    }
    BOOL isF = [self.tempUnit isEqualToString:@"F"];
    double val = isF ? (tempC * 9.0 / 5.0 + 32.0) : tempC;
    NSString *unitStr = isF ? @"°F" : @"°C";
    if (self.showDecimal) {
        return [NSString stringWithFormat:@"%.1f%@", val, unitStr];
    }
    return [NSString stringWithFormat:@"%ld%@", (long)llround(val), unitStr];
}

#pragma mark - Status Bar & Menu

- (void)setupStatusBar {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSFont *monoFont = [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular];
    self.statusItem.button.font = monoFont;
    self.statusItem.button.imagePosition = NSImageLeft;

    self.statusMenu = [[NSMenu alloc] init];
    self.statusMenu.delegate = self;

    self.summaryPCoreItem = [[NSMenuItem alloc] initWithTitle:@"CPU P-Cores: --" action:nil keyEquivalent:@""];
    self.summaryPCoreItem.enabled = NO;
    [self.statusMenu addItem:self.summaryPCoreItem];

    self.summaryECoreItem = [[NSMenuItem alloc] initWithTitle:@"CPU E-Cores: --" action:nil keyEquivalent:@""];
    self.summaryECoreItem.enabled = NO;
    [self.statusMenu addItem:self.summaryECoreItem];

    self.summaryGPUItem = [[NSMenuItem alloc] initWithTitle:@"GPU: --" action:nil keyEquivalent:@""];
    self.summaryGPUItem.enabled = NO;
    [self.statusMenu addItem:self.summaryGPUItem];

    self.summaryPeakItem = [[NSMenuItem alloc] initWithTitle:@"Peak: --" action:nil keyEquivalent:@""];
    self.summaryPeakItem.enabled = NO;
    [self.statusMenu addItem:self.summaryPeakItem];

    [self.statusMenu addItem:[NSMenuItem separatorItem]];

    self.capsMenuItem = [[NSMenuItem alloc] initWithTitle:@"Caps Lock → Escape (⌘+⇪ for Caps)"
                                                   action:@selector(toggleCapsRemap:)
                                            keyEquivalent:@""];
    self.capsMenuItem.target = self;
    self.capsMenuItem.state = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    [self.statusMenu addItem:self.capsMenuItem];

    NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                          action:@selector(openSettings:)
                                                   keyEquivalent:@","];
    settingsItem.target = self;
    [self.statusMenu addItem:settingsItem];

    [self.statusMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit"
                                                      action:@selector(terminate:)
                                               keyEquivalent:@"q"];
    [self.statusMenu addItem:quitItem];

    self.statusItem.menu = self.statusMenu;
}

- (void)menuWillOpen:(NSMenu *)menu {
    double p = [self averageTempForIndices:self.pcoreIndices takeMax:NO];
    double e = [self averageTempForIndices:self.ecoreIndices takeMax:NO];
    double g = [self averageTempForIndices:self.gpuIndices takeMax:NO];
    double pk = [self averageTempForIndices:self.allIndices takeMax:YES];

    self.summaryPCoreItem.hidden = isnan(p);
    self.summaryPCoreItem.title  = [NSString stringWithFormat:@"CPU P-Cores: %@", [self formatTempFromC:p]];

    self.summaryECoreItem.hidden = isnan(e);
    self.summaryECoreItem.title  = [NSString stringWithFormat:@"CPU E-Cores: %@", [self formatTempFromC:e]];

    self.summaryGPUItem.hidden   = isnan(g);
    self.summaryGPUItem.title    = [NSString stringWithFormat:@"GPU: %@", [self formatTempFromC:g]];

    self.summaryPeakItem.hidden  = isnan(pk);
    self.summaryPeakItem.title   = [NSString stringWithFormat:@"Peak: %@", [self formatTempFromC:pk]];

    self.capsMenuItem.state = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)updateStatusIcon {
    if (self.showAppIcon) {
        NSImage *img = [NSImage imageWithSystemSymbolName:@"thermometer.medium" accessibilityDescription:@"Temperature"];
        if (img) {
            NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:13.0 weight:NSFontWeightRegular];
            img = [img imageWithSymbolConfiguration:cfg];
            img.template = YES;
            self.statusItem.button.image = img;
            return;
        }
    }
    self.statusItem.button.image = nil;
}

- (void)restartTimer {
    [self.tempTimer invalidate];
    self.tempTimer = [NSTimer scheduledTimerWithTimeInterval:self.pollingInterval
                                                      target:self
                                                    selector:@selector(timerTick)
                                                    userInfo:nil
                                                     repeats:YES];
    self.tempTimer.tolerance = self.pollingInterval * 0.2;
}

- (void)timerTick {
    BOOL hwCaps = getCapsLockState();
    self.capsLockActive = hwCaps;
    if (self.capsRemapEnabled && self.plainEscHotKey && !hwCaps) {
        [self unregisterPlainEscHotKey];
    }
    [self updateDisplay];
}

- (void)updateDisplay {
    double tempC = [self readTemperatureCForSensorKey:self.tempSensor];
    if (isnan(tempC)) {
        [self refreshThermalCache];
        tempC = [self readTemperatureCForSensorKey:self.tempSensor];
    }

    if (self.hotWarningEnabled && !isnan(tempC)) {
        if (tempC >= kHotThresholdC) {
            self.isHotWarningActive = YES;
        } else if (tempC < kHotClearC) {
            self.isHotWarningActive = NO;
        }
    } else {
        self.isHotWarningActive = NO;
    }

    NSMutableString *text = [NSMutableString string];
    if (self.showCapsIndicator && self.capsLockActive) {
        [text appendString:@"⇪ "];
    }
    if (self.isHotWarningActive) {
        [text appendString:@"▲ "];
    }
    [text appendString:[self formatTempFromC:tempC]];

    NSColor *tintColor = nil;
    if (self.isHotWarningActive) {
        tintColor = [NSColor systemRedColor];
    } else if (self.colorTintEnabled && !isnan(tempC)) {
        if (tempC >= kHotThresholdC) {
            tintColor = [NSColor systemRedColor];
        } else if (tempC >= kWarmThresholdC) {
            tintColor = [NSColor systemOrangeColor];
        }
    }

    if (tintColor) {
        NSFont *monoFont = [NSFont monospacedDigitSystemFontOfSize:0 weight:NSFontWeightRegular];
        NSAttributedString *attr = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: monoFont,
            NSForegroundColorAttributeName: tintColor
        }];
        self.statusItem.button.attributedTitle = attr;
    } else {
        self.statusItem.button.title = text;
    }
}

#pragma mark - Caps Lock HotKeys

- (void)installHotKeyHandler {
    EventTypeSpec eventType;
    eventType.eventClass = kEventClassKeyboard;
    eventType.eventKind  = kEventHotKeyPressed;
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
        self.capsLockActive = nextState;
        if (nextState) {
            [self registerPlainEscHotKey];
        } else {
            [self unregisterPlainEscHotKey];
        }
        [self updateDisplay];
    } else if (hotKeyID == 2) {
        setCapsLockState(NO);
        self.capsLockActive = NO;
        [self unregisterPlainEscHotKey];
        [self updateDisplay];
    }
}

- (void)toggleCapsRemap:(id)sender {
    self.capsRemapEnabled = !self.capsRemapEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:self.capsRemapEnabled forKey:kPrefCapsRemap];
    self.capsMenuItem.state = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.capsRemapCheck) {
        self.capsRemapCheck.state = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    }
    if (self.capsRemapEnabled) {
        [self enableCapsRemap];
    } else {
        [self disableCapsRemap];
    }
}

#pragma mark - Settings Window (Lazy, Released on Close)

- (void)openSettings:(id)sender {
    if (!self.settingsWindow) {
        [self buildSettingsWindow];
    }
    [self syncSettingsUI];

    if (@available(macOS 14.0, *)) {
        [NSApp activate];
    } else {
        [NSApp activateIgnoringOtherApps:YES];
    }
    [self.settingsWindow makeKeyAndOrderFront:nil];
}

- (void)windowWillClose:(NSNotification *)notification {
    if (notification.object == self.settingsWindow) {
        self.settingsWindow = nil;
        self.unitControl = nil;
        self.sensorPopup = nil;
        self.intervalPopup = nil;
        self.decimalCheck = nil;
        self.iconCheck = nil;
        self.tintCheck = nil;
        self.hotWarnCheck = nil;
        self.capsRemapCheck = nil;
        self.capsIndicatorCheck = nil;
        self.loginCheck = nil;
        self.loginStatusLabel = nil;
    }
}

- (NSTextField *)makeLabel:(NSString *)text frame:(NSRect)frame bold:(BOOL)bold secondary:(BOOL)secondary {
    NSTextField *tf = [[NSTextField alloc] initWithFrame:frame];
    tf.stringValue = text;
    tf.bezeled = NO;
    tf.drawsBackground = NO;
    tf.editable = NO;
    tf.selectable = NO;
    tf.font = bold ? [NSFont boldSystemFontOfSize:12.5] : [NSFont systemFontOfSize:12.5];
    if (secondary) {
        tf.textColor = [NSColor secondaryLabelColor];
        tf.font = [NSFont systemFontOfSize:11.5];
    }
    return tf;
}

- (NSButton *)makeCheckbox:(NSString *)title frame:(NSRect)frame action:(SEL)action {
    NSButton *cb = [NSButton checkboxWithTitle:title target:self action:action];
    cb.frame = frame;
    return cb;
}

- (void)buildSettingsWindow {
    NSRect winRect = NSMakeRect(0, 0, 470, 470);
    NSWindow *win = [[NSWindow alloc] initWithContentRect:winRect
                                                styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"MacCapsTemp Settings";
    win.releasedWhenClosed = NO; // Required under ARC
    win.delegate = self;
    [win center];

    NSTabView *tabView = [[NSTabView alloc] initWithFrame:NSMakeRect(12, 12, 446, 446)];

    // --- Tab 1: Settings ---
    NSTabViewItem *settingsTab = [[NSTabViewItem alloc] initWithIdentifier:@"settings"];
    settingsTab.label = @"Settings";
    FlippedView *sv = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, 430, 405)];

    CGFloat y = 10;
    [sv addSubview:[self makeLabel:@"Temperature & Menu Bar" frame:NSMakeRect(14, y, 300, 18) bold:YES secondary:NO]];
    y += 26;

    [sv addSubview:[self makeLabel:@"Unit:" frame:NSMakeRect(14, y + 3, 120, 18) bold:NO secondary:NO]];
    self.unitControl = [NSSegmentedControl segmentedControlWithLabels:@[@"°C", @"°F"]
                                                         trackingMode:NSSegmentSwitchTrackingSelectOne
                                                               target:self
                                                               action:@selector(unitChanged:)];
    self.unitControl.frame = NSMakeRect(140, y, 100, 24);
    [sv addSubview:self.unitControl];
    y += 32;

    [sv addSubview:[self makeLabel:@"Sensor:" frame:NSMakeRect(14, y + 3, 120, 18) bold:NO secondary:NO]];
    self.sensorPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(140, y, 250, 24) pullsDown:NO];
    [self.sensorPopup addItemsWithTitles:@[
        @"Performance Cores (Avg)",
        @"Efficiency Cores (Avg)",
        @"GPU (Avg)",
        @"Hottest Sensor (Peak)"
    ]];
    self.sensorPopup.target = self;
    self.sensorPopup.action = @selector(sensorChanged:);
    [sv addSubview:self.sensorPopup];
    y += 32;

    [sv addSubview:[self makeLabel:@"Polling Interval:" frame:NSMakeRect(14, y + 3, 120, 18) bold:NO secondary:NO]];
    self.intervalPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(140, y, 140, 24) pullsDown:NO];
    [self.intervalPopup addItemsWithTitles:@[@"1 second", @"2 seconds", @"5 seconds", @"10 seconds"]];
    self.intervalPopup.target = self;
    self.intervalPopup.action = @selector(intervalChanged:);
    [sv addSubview:self.intervalPopup];
    y += 34;

    self.decimalCheck = [self makeCheckbox:@"Show decimal place (e.g. 21.6°C vs 22°C)" frame:NSMakeRect(14, y, 380, 20) action:@selector(decimalChanged:)];
    [sv addSubview:self.decimalCheck];
    y += 24;

    self.iconCheck = [self makeCheckbox:@"Show thermometer icon in menu bar" frame:NSMakeRect(14, y, 380, 20) action:@selector(iconChanged:)];
    [sv addSubview:self.iconCheck];
    y += 24;

    self.tintCheck = [self makeCheckbox:@"Color tint by temperature (amber ≥ 75°C, red ≥ 90°C)" frame:NSMakeRect(14, y, 400, 20) action:@selector(tintChanged:)];
    [sv addSubview:self.tintCheck];
    y += 24;

    self.hotWarnCheck = [self makeCheckbox:@"Hot warning indicator (red ▲ at ≥ 90°C)" frame:NSMakeRect(14, y, 380, 20) action:@selector(hotWarnChanged:)];
    [sv addSubview:self.hotWarnCheck];
    y += 30;

    NSBox *sep = [[NSBox alloc] initWithFrame:NSMakeRect(14, y, 396, 1)];
    sep.boxType = NSBoxSeparator;
    [sv addSubview:sep];
    y += 14;

    [sv addSubview:[self makeLabel:@"Keyboard & Startup" frame:NSMakeRect(14, y, 300, 18) bold:YES secondary:NO]];
    y += 26;

    self.capsRemapCheck = [self makeCheckbox:@"Caps Lock → Escape (⌘+⇪ toggles Caps Lock)" frame:NSMakeRect(14, y, 390, 20) action:@selector(toggleCapsRemap:)];
    [sv addSubview:self.capsRemapCheck];
    y += 24;

    self.capsIndicatorCheck = [self makeCheckbox:@"Show visual Caps Lock indicator (⇪) in menu bar" frame:NSMakeRect(14, y, 390, 20) action:@selector(capsIndicatorChanged:)];
    [sv addSubview:self.capsIndicatorCheck];
    y += 26;

    self.loginCheck = [self makeCheckbox:@"Launch at Login" frame:NSMakeRect(14, y, 150, 20) action:@selector(loginChanged:)];
    [sv addSubview:self.loginCheck];

    self.loginStatusLabel = [self makeLabel:@"" frame:NSMakeRect(166, y + 2, 130, 18) bold:NO secondary:YES];
    [sv addSubview:self.loginStatusLabel];

    NSButton *openLoginBtn = [NSButton buttonWithTitle:@"Login Items…" target:self action:@selector(openLoginItems:)];
    openLoginBtn.frame = NSMakeRect(300, y - 3, 110, 24);
    openLoginBtn.controlSize = NSControlSizeSmall;
    [sv addSubview:openLoginBtn];
    y += 30;

    if (![[[NSBundle mainBundle] bundlePath] hasPrefix:@"/Applications/"]) {
        NSTextField *hint = [self makeLabel:@"Tip: Move MacCapsTemp.app to /Applications for Launch at Login."
                                      frame:NSMakeRect(14, y, 405, 18)
                                       bold:NO
                                  secondary:YES];
        hint.textColor = [NSColor systemOrangeColor];
        [sv addSubview:hint];
    }

    settingsTab.view = sv;
    [tabView addTabViewItem:settingsTab];

    // --- Tab 2: About ---
    NSTabViewItem *aboutTab = [[NSTabViewItem alloc] initWithIdentifier:@"about"];
    aboutTab.label = @"About";
    FlippedView *av = [[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, 430, 405)];

    NSImageView *iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(183, 28, 64, 64)];
    NSImage *sym = [NSImage imageWithSystemSymbolName:@"thermometer.medium" accessibilityDescription:@"MacCapsTemp"];
    if (sym) {
        sym = [sym imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:42 weight:NSFontWeightLight]];
        iconView.image = sym;
        iconView.contentTintColor = [NSColor controlAccentColor];
    }
    [av addSubview:iconView];

    NSTextField *nameLbl = [self makeLabel:@"MacCapsTemp" frame:NSMakeRect(20, 102, 390, 24) bold:YES secondary:NO];
    nameLbl.alignment = NSTextAlignmentCenter;
    nameLbl.font = [NSFont boldSystemFontOfSize:17];
    [av addSubview:nameLbl];

    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"1.1.0";
    NSString *bld = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"6";
    NSTextField *verLbl = [self makeLabel:[NSString stringWithFormat:@"Version %@ (%@)", ver, bld]
                                    frame:NSMakeRect(20, 128, 390, 18)
                                     bold:NO
                                secondary:YES];
    verLbl.alignment = NSTextAlignmentCenter;
    [av addSubview:verLbl];

    NSTextField *descLbl = [self makeLabel:@"Ultra-lightweight Apple Silicon temperature monitor and permission-free Caps Lock → Escape utility. Runs natively with zero Accessibility or Input Monitoring permissions and zero background telemetry."
                                     frame:NSMakeRect(36, 162, 358, 64)
                                      bold:NO
                                 secondary:YES];
    descLbl.alignment = NSTextAlignmentCenter;
    descLbl.lineBreakMode = NSLineBreakByWordWrapping;
    [av addSubview:descLbl];

    NSButton *ghBtn = [NSButton buttonWithTitle:@"GitHub Repository" target:self action:@selector(openGitHub:)];
    ghBtn.frame = NSMakeRect(70, 245, 140, 28);
    [av addSubview:ghBtn];

    NSButton *relBtn = [NSButton buttonWithTitle:@"Check Releases" target:self action:@selector(openReleases:)];
    relBtn.frame = NSMakeRect(220, 245, 140, 28);
    [av addSubview:relBtn];

    NSButton *resetBtn = [NSButton buttonWithTitle:@"Reset Settings to Defaults" target:self action:@selector(resetDefaults:)];
    resetBtn.frame = NSMakeRect(120, 320, 190, 28);
    [av addSubview:resetBtn];

    aboutTab.view = av;
    [tabView addTabViewItem:aboutTab];

    [win.contentView addSubview:tabView];
    self.settingsWindow = win;
}

- (void)syncSettingsUI {
    self.unitControl.selectedSegment = [self.tempUnit isEqualToString:@"F"] ? 1 : 0;

    NSInteger sensorIdx = 0;
    if ([self.tempSensor isEqualToString:@"ecore"]) sensorIdx = 1;
    else if ([self.tempSensor isEqualToString:@"gpu"]) sensorIdx = 2;
    else if ([self.tempSensor isEqualToString:@"peak"]) sensorIdx = 3;
    [self.sensorPopup selectItemAtIndex:sensorIdx];

    NSInteger intIdx = 1;
    if (self.pollingInterval <= 1.0) intIdx = 0;
    else if (self.pollingInterval <= 2.0) intIdx = 1;
    else if (self.pollingInterval <= 5.0) intIdx = 2;
    else intIdx = 3;
    [self.intervalPopup selectItemAtIndex:intIdx];

    self.decimalCheck.state       = self.showDecimal ? NSControlStateValueOn : NSControlStateValueOff;
    self.iconCheck.state          = self.showAppIcon ? NSControlStateValueOn : NSControlStateValueOff;
    self.tintCheck.state          = self.colorTintEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.hotWarnCheck.state       = self.hotWarningEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.capsRemapCheck.state     = self.capsRemapEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.capsIndicatorCheck.state = self.showCapsIndicator ? NSControlStateValueOn : NSControlStateValueOff;

    [self refreshLoginUI];
}

- (void)refreshLoginUI {
    if (@available(macOS 13.0, *)) {
        SMAppServiceStatus st = [SMAppService mainAppService].status;
        if (st == SMAppServiceStatusEnabled) {
            self.loginCheck.state = NSControlStateValueOn;
            self.loginStatusLabel.stringValue = @"Enabled";
        } else if (st == SMAppServiceStatusRequiresApproval) {
            self.loginCheck.state = NSControlStateValueOn;
            self.loginStatusLabel.stringValue = @"Needs approval";
        } else {
            self.loginCheck.state = NSControlStateValueOff;
            self.loginStatusLabel.stringValue = @"Disabled";
        }
    } else {
        self.loginCheck.enabled = NO;
        self.loginStatusLabel.stringValue = @"macOS 13+";
    }
}

#pragma mark - Settings Actions

- (void)unitChanged:(NSSegmentedControl *)sender {
    self.tempUnit = (sender.selectedSegment == 1) ? @"F" : @"C";
    [[NSUserDefaults standardUserDefaults] setObject:self.tempUnit forKey:kPrefTempUnit];
    [self updateDisplay];
}

- (void)sensorChanged:(NSPopUpButton *)sender {
    NSArray *keys = @[@"pcore", @"ecore", @"gpu", @"peak"];
    NSInteger idx = sender.indexOfSelectedItem;
    self.tempSensor = (idx >= 0 && idx < (NSInteger)keys.count) ? keys[idx] : @"pcore";
    [[NSUserDefaults standardUserDefaults] setObject:self.tempSensor forKey:kPrefTempSensor];
    [self updateDisplay];
}

- (void)intervalChanged:(NSPopUpButton *)sender {
    double vals[] = { 1.0, 2.0, 5.0, 10.0 };
    NSInteger idx = sender.indexOfSelectedItem;
    self.pollingInterval = (idx >= 0 && idx < 4) ? vals[idx] : 2.0;
    [[NSUserDefaults standardUserDefaults] setDouble:self.pollingInterval forKey:kPrefPollingInterval];
    [self restartTimer];
}

- (void)decimalChanged:(NSButton *)sender {
    self.showDecimal = (sender.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.showDecimal forKey:kPrefShowDecimal];
    [self updateDisplay];
}

- (void)iconChanged:(NSButton *)sender {
    self.showAppIcon = (sender.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.showAppIcon forKey:kPrefShowAppIcon];
    [self updateStatusIcon];
}

- (void)tintChanged:(NSButton *)sender {
    self.colorTintEnabled = (sender.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.colorTintEnabled forKey:kPrefColorTint];
    [self updateDisplay];
}

- (void)hotWarnChanged:(NSButton *)sender {
    self.hotWarningEnabled = (sender.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.hotWarningEnabled forKey:kPrefHotWarning];
    [self updateDisplay];
}

- (void)capsIndicatorChanged:(NSButton *)sender {
    self.showCapsIndicator = (sender.state == NSControlStateValueOn);
    [[NSUserDefaults standardUserDefaults] setBool:self.showCapsIndicator forKey:kPrefShowCapsIndicator];
    [self updateDisplay];
}

- (void)loginChanged:(NSButton *)sender {
    if (@available(macOS 13.0, *)) {
        SMAppService *svc = [SMAppService mainAppService];
        NSError *err = nil;
        if (sender.state == NSControlStateValueOn) {
            [svc registerAndReturnError:&err];
        } else {
            [svc unregisterAndReturnError:&err];
        }
        [self refreshLoginUI];
    }
}

- (void)openLoginItems:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.LoginItems-Settings.extension"]];
}

- (void)openGitHub:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:kRepoURLString]];
}

- (void)openReleases:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:kReleasesURLString]];
}

- (void)resetDefaults:(id)sender {
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    if (bundleID) {
        [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:bundleID];
    }
    [self registerDefaultPrefs];
    [self loadPrefs];
    if (self.capsRemapEnabled) [self enableCapsRemap];
    else [self disableCapsRemap];
    [self updateStatusIcon];
    [self restartTimer];
    [self updateDisplay];
    [self syncSettingsUI];
}

#pragma mark - Cleanup

- (void)applicationWillTerminate:(NSNotification *)notification {
    [self.tempTimer invalidate];
    [self disableCapsRemap];
    if (self.hotKeyEventHandler) {
        RemoveEventHandler(self.hotKeyEventHandler);
        self.hotKeyEventHandler = NULL;
    }
    if (_keyboardIter) {
        IOObjectRelease(_keyboardIter);
        _keyboardIter = IO_OBJECT_NULL;
    }
    if (_notifyPort) {
        IONotificationPortDestroy(_notifyPort);
        _notifyPort = NULL;
    }
    [self clearThermalCache];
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
