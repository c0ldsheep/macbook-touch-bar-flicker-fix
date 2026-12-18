// tbkeep: stops the white flashes and flicker on a MacBook Pro Touch Bar whose screen flickers
// at low brightness. https://github.com/c0ldsheep/macbook-touch-bar-flicker-fix
//
// What it does
//   1. Uses fixed brightness or an optional Intel/T2 ambient minimum (default 60%). Native auto is
//      switched off for the Touch Bar only. The main screen is a different display and is never touched.
//   2. When you stop typing, macOS dims the Touch Bar to about 15% of its level for 15 seconds before
//      switching it off. That dim stage is in the flicker range, so tbkeep switches the bar off right away.
//      Intel/T2 keeps native idle behavior until the user chooses hold, fade or overlay.
//
// It only talks to Apple's own brightness services (the private CoreBrightness and DFRBrightness
// frameworks), or the Intel/T2 Touch Bar USB HID backlight via IOKit.
// No admin rights, no network, no files touched except its settings and its log.
// If a future macOS removes those services, tbkeep stops. Restoration may require a restart.
//
// Commands
//   tbkeep              show status
//   tbkeep 70           set fixed brightness to 70%
//   tbkeep ambient 70   adapt to room light above 70% (Intel/T2)
//   tbkeep try          step through levels to find the lowest one with no flicker
//   tbkeep dim on|fade|hold|off   on: skip dimming; fade: Intel hardware off; hold: Intel keeps brightness through native dimming; off: native
//   tbkeep auto         pause the fix and give the Touch Bar back to macOS
//   tbkeep uninstall    remove tbkeep completely
//   tbkeep run          background mode (started at login by ~/Library/LaunchAgents/local.tbkeep.plist)
//
// Build: clang -fobjc-arc -O2 -framework Foundation -framework AppKit -framework IOKit tbkeep.m -o tbkeep

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <ctype.h>
#include <signal.h>
#include <poll.h>
#include <errno.h>
#import <dlfcn.h>
#import <math.h>
#import <sys/sysctl.h>
#import <IOKit/hid/IOHIDManager.h>
#import <limits.h>

#define TBKEEP_VERSION "1.3.1"

@interface BrightnessSystemClient : NSObject
- (id)copyPropertyForKey:(id)key;
- (id)copyPropertyForKey:(id)key andDisplay:(unsigned long long)display;
- (BOOL)setProperty:(id)value withKey:(id)key andDisplay:(unsigned long long)display;
@end

@interface DFRBrightnessClient : NSObject
- (int)getDFRDisplayID;
- (BOOL)turnOn;
- (long long)getDimmingStep;
- (BOOL)dimToStep:(long long)step withPeriod:(float)period;
@end

static NSString *const kAgentLabel = @"local.tbkeep";
static const int kTypeTouchBar = 3;        // CoreBrightness display type of the Touch Bar (the main screen is 0)
static const long long kStepDim = 2;       // Touch Bar dimming steps: 1 normal, 2 dim (~15%), 4 off
static const long long kStepOff = 4;
static const double kDefaultLevel = 0.60;  // about 219 nits

#pragma mark - Settings and log

// Settings live in ~/Library/Application Support/tbkeep (TBKEEP_DIR overrides it for testing).
static NSString *SupportDir(void) {
  NSString *custom = NSProcessInfo.processInfo.environment[@"TBKEEP_DIR"];
  if (custom.length) return custom;
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/tbkeep"];
}

static NSString *ReadSetting(NSString *name) {
  NSString *path = [SupportDir() stringByAppendingPathComponent:name];
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}

static BOOL WriteSetting(NSString *name, NSString *value) {
  [NSFileManager.defaultManager createDirectoryAtPath:SupportDir() withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *path = [SupportDir() stringByAppendingPathComponent:name];
  return [[value stringByAppendingString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// The saved level (0.05-1.0), or NAN when the fix is paused ("auto").
static double SavedLevel(void) {
  NSString *text = ReadSetting(@"level");
  if (text.length == 0) return kDefaultLevel;
  if ([text isEqualToString:@"auto"]) return NAN;
  double level = text.doubleValue;
  return (level >= 0.05 && level <= 1.0) ? level : kDefaultLevel;
}

static const long long kIntelHIDDisplay = LLONG_MAX;
// v1.2 accepted "skip" on Intel but never used it. Require a fresh opt-in.
typedef NS_ENUM(int, IdleMode) { NativeIdle, AppleSkip, IntelOverlay, IntelFade, IntelHold };
static IdleMode IdleSetting(long long display) {
  NSString *setting = ReadSetting(@"dim");
  if (display == kIntelHIDDisplay) {
    if ([setting isEqualToString:@"hold"]) return IntelHold;
    if ([setting isEqualToString:@"fade"]) return IntelFade;
    if ([setting isEqualToString:@"overlay"]) return IntelOverlay;
    return NativeIdle;
  }
  return (!setting.length || [setting isEqualToString:@"skip"]) ? AppleSkip : NativeIdle;
}

// Writes one line to the log (stderr, which launchd sends to ~/Library/Logs/tbkeep.log).
// At most 60 lines an hour, so a misbehaving system can never fill the disk.
static void Log(NSString *format, ...) {
  static NSDate *hourStart;
  static int linesThisHour;
  NSDate *now = NSDate.date;
  if (!hourStart || [now timeIntervalSinceDate:hourStart] > 3600) {
    hourStart = now;
    linesThisHour = 0;
  }
  if (++linesThisHour > 60) return;
  va_list args;
  va_start(args, format);
  NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  NSDateFormatter *formatter = [NSDateFormatter new];
  formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
  fprintf(stderr, "%s %s\n", [formatter stringFromDate:now].UTF8String, message.UTF8String);
  fflush(stderr);
}

#pragma mark - Apple's brightness services

static BOOL OpenFramework(NSString *name) {
  NSString *base = [NSString stringWithFormat:@"/System/Library/PrivateFrameworks/%@.framework", name];
  return dlopen([base stringByAppendingFormat:@"/Versions/A/%@", name].UTF8String, RTLD_NOW) ||
         dlopen([base stringByAppendingFormat:@"/%@", name].UTF8String, RTLD_NOW);
}

// nil when everything tbkeep needs is present; otherwise the reason it can't work.
static NSString *MissingAPI(void) {
  if (!OpenFramework(@"CoreBrightness")) return @"Apple's CoreBrightness framework was not found";
  if (!OpenFramework(@"DFRBrightness")) return @"Apple's Touch Bar brightness framework was not found";
  Class brightness = NSClassFromString(@"BrightnessSystemClient");
  Class dimming = NSClassFromString(@"DFRBrightnessClient");
  if (!brightness || !dimming) return @"Apple's brightness classes were not found";
  for (NSString *selector in @[ @"copyPropertyForKey:", @"copyPropertyForKey:andDisplay:", @"setProperty:withKey:andDisplay:" ])
    if (![brightness instancesRespondToSelector:NSSelectorFromString(selector)])
      return [NSString stringWithFormat:@"BrightnessSystemClient has no %@", selector];
  for (NSString *selector in @[ @"getDimmingStep", @"dimToStep:withPeriod:" ])
    if (![dimming instancesRespondToSelector:NSSelectorFromString(selector)])
      return [NSString stringWithFormat:@"DFRBrightnessClient has no %@", selector];
  return nil;
}

// Intel/T2 uses a separate USB HID backlight, absent from CBDisplayList.
// This sentinel is never passed to CoreBrightness.

static IOHIDDeviceRef IntelBacklight(void) {
  IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, 0);
  if (!manager) return NULL;
  IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)@{
    @"VendorID": @0x05ac, @"ProductID": @0x8102,
    @"PrimaryUsagePage": @0xff12, @"PrimaryUsage": @1 });
  CFSetRef devices = IOHIDManagerCopyDevices(manager);
  IOHIDDeviceRef result = NULL;
  for (id object in (__bridge NSSet *)devices) {
    IOHIDDeviceRef device = (__bridge IOHIDDeviceRef)object;
    if (!IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone)) {
      result = (IOHIDDeviceRef)CFRetain(device);
      break;
    }
  }
  if (devices) CFRelease(devices);
  CFRelease(manager);
  return result;
}

static void CloseIntel(IOHIDDeviceRef device) {
  if (device) { IOHIDDeviceClose(device, 0); CFRelease(device); }
}

static BOOL ReadReport(IOHIDDeviceRef device, uint8_t report, uint8_t *bytes, CFIndex length) {
  CFIndex actual = length;
  return device && IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, report, bytes, &actual) == 0 &&
         actual == length && bytes[0] == report;
}

static uint32_t ReadLE32(const uint8_t *bytes) {
  return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
         ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

static BOOL IntelCaps(IOHIDDeviceRef device, uint8_t *caps) {
  if (!ReadReport(device, 4, caps, 116)) return NO;
  uint32_t low = ReadLE32(caps + 4), high = ReadLE32(caps + 8);
  return caps[1] == 1 && caps[2] == 0 && (caps[3] == 1 || caps[3] == 2) &&
         low > 0 && high > low && high <= 2000000;
}

static BOOL IntelAuto(IOHIDDeviceRef device, uint8_t *caps, BOOL enabled) {
  caps[3] = enabled ? 2 : 1;
  if (IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 4, caps, 116)) return NO;
  uint8_t check[116];
  return IntelCaps(device, check) && check[3] == caps[3];
}

static double IntelLevel(BOOL *autoOn, double *nits) {
  IOHIDDeviceRef device = IntelBacklight();
  uint8_t caps[116], value[14];
  double result = NAN;
  if (IntelCaps(device, caps) && ReadReport(device, 3, value, 14)) {
    double current = ReadLE32(value + 2), low = ReadLE32(caps + 4), high = ReadLE32(caps + 8);
    if (autoOn) *autoOn = caps[3] == 2;
    if (nits) *nits = current / 1000.0;
    result = (current - low) / (high - low);
  }
  CloseIntel(device);
  return result;
}

// Native idle dimming can happen independently of tbkeep's own idle timer.
// Only automate an active, unscaled bar. Unknown state waits for the next check.
static BOOL IntelActive(IOHIDDeviceRef device) {
  uint8_t power[11];
  return ReadReport(device, 1, power, sizeof(power)) && power[1] == 5 &&
         power[2] == 1 && ReadLE32(power + 7) == 1000;
}

static BOOL IntelApply(double level, BOOL requireActive) {
  IOHIDDeviceRef device = IntelBacklight();
  uint8_t caps[116], previous[14];
  BOOL ok = IntelCaps(device, caps);
  uint8_t originalAuto = ok ? caps[3] : 2;
  if (ok && isnan(level)) {
    ok = IntelAuto(device, caps, YES);
    // Reset the physical HID power/factor, not just the auto-brightness mode.
    uint8_t on[11] = {1, 5, 1, 0, 0, 0, 0, 0xe8, 3, 0, 0};
    BOOL powered = device && IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 1, on, sizeof(on)) == 0;
    id client = [[NSClassFromString(@"DFRBrightnessClient") alloc] init];
    if ([client respondsToSelector:@selector(turnOn)]) [client turnOn];
    uint8_t check[11];
    ok = ok && powered && ReadReport(device, 1, check, sizeof(check)) &&
         check[1] == 5 && check[2] == 1 && ReadLE32(check + 7) == 1000;
    if (ok) [NSFileManager.defaultManager removeItemAtPath:[SupportDir() stringByAppendingPathComponent:@"wake-pending"] error:nil];
  }
  else if (ok) {
    uint32_t low = ReadLE32(caps + 4), high = ReadLE32(caps + 8);
    uint32_t target = (uint32_t)llround(low + level * (high - low));
    // Selector 2 means absolute milli-nits. Selector 3 (returned by GET_REPORT)
    // does NOT set brightness; do not replay the readback as a write.
    uint8_t value[14] = {3, 2};
    for (int i = 0; i < 4; i++) value[2+i] = (target >> (8*i)) & 0xff;
    ok = ReadReport(device, 3, previous, sizeof(previous));
    if (!ok) { CloseIntel(device); return NO; }
    if (requireActive && !IntelActive(device)) { CloseIntel(device); return NO; }
    ok = (originalAuto == 1 || IntelAuto(device, caps, NO)) &&
         IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 3, value, sizeof(value)) == 0;
    uint8_t check[14];
    if (ok) ok = ReadReport(device, 3, check, 14) &&
                 llabs((long long)ReadLE32(check + 2) - target) <= 2000;
    if (!ok) {
      if (originalAuto == 1) {
        uint8_t restore[14] = {3, 2};
        memcpy(restore + 2, previous + 2, 4);
        IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 3, restore, sizeof(restore));
      }
      IntelAuto(device, caps, originalAuto == 2);
    }
  }
  CloseIntel(device);
  return ok;
}

// Host-side ambient mode: never writes a custom firmware curve.
static double AmbientLux(void) {
  IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, 0);
  if (!manager) return NAN;
  IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)@{
    @"VendorID": @1452, @"PrimaryUsagePage": @32, @"PrimaryUsage": @65 });
  CFSetRef devices = IOHIDManagerCopyDevices(manager);
  double lux = NAN;
  for (id object in (__bridge NSSet *)devices) {
    IOHIDDeviceRef device = (__bridge IOHIDDeviceRef)object;
    if (IOHIDDeviceOpen(device, 0)) continue;
    CFArrayRef elements = IOHIDDeviceCopyMatchingElements(device, NULL, 0);
    for (id object in (__bridge NSArray *)elements) {
      IOHIDElementRef element = (__bridge IOHIDElementRef)object;
      if (IOHIDElementGetUsagePage(element) != 32 || IOHIDElementGetUsage(element) != 0x4d1) continue;
      IOHIDValueRef value = NULL;
      if (IOHIDDeviceGetValue(device, element, &value) || !value) continue;
      int exponent = IOHIDElementGetUnitExponent(element) & 15;
      if (exponent >= 8) exponent -= 16;
      double sample = IOHIDValueGetIntegerValue(value) * pow(10.0, exponent);
      if (isfinite(sample) && sample >= 0 && sample <= 200000) lux = sample;
    }
    if (elements) CFRelease(elements);
    IOHIDDeviceClose(device, 0);
    if (isfinite(lux)) break;
  }
  if (devices) CFRelease(devices);
  CFRelease(manager);
  return lux;
}

// Own approximate response, not Apple's curve: floor below 10 lux; full at 1000 lux.
static double AmbientTarget(double floor, double lux) {
  double response = fmin(1.0, fmax(0.0, log10(fmax(10.0, lux) / 10.0) / 2.0));
  return floor + (1.0 - floor) * response;
}
static BOOL AmbientMode(long long display) {
  return display == kIntelHIDDisplay && [ReadSetting(@"mode") isEqualToString:@"ambient"];
}

static BOOL ReportsTouchBarType(BrightnessSystemClient *brightness, long long display) {
  if (display <= 0 || display > UINT32_MAX) return NO;
  id type = [brightness copyPropertyForKey:@"CBDisplayType" andDisplay:display];
  if (![type isKindOfClass:NSNumber.class]) return NO;
  return [type intValue] == kTypeTouchBar;
}

// Which display is the Touch Bar, or -1. Asks Apple's own Touch Bar client first and never accepts
// a display that reports another type, so the main screen can't be changed by mistake.
static long long TouchBarDisplay(BrightnessSystemClient *brightness, DFRBrightnessClient *dimming) {
  if (!brightness) return -1;
  if ([dimming respondsToSelector:@selector(getDFRDisplayID)]) {
    int display = [dimming getDFRDisplayID];
    if (display > 0 && ReportsTouchBarType(brightness, display)) return display;
  }
  id list = [brightness copyPropertyForKey:@"CBDisplayList"];
  if (![list isKindOfClass:NSDictionary.class] || ![list[@"CBDisplayDeviceIDs"] isKindOfClass:NSArray.class]) list = @{};
  for (NSNumber *display in list[@"CBDisplayDeviceIDs"])
    if ([display isKindOfClass:NSNumber.class] && ReportsTouchBarType(brightness, display.longLongValue))
      return display.longLongValue;
  IOHIDDeviceRef device = IntelBacklight();
  uint8_t caps[116];
  BOOL intel = IntelCaps(device, caps);
  CloseIntel(device);
  return intel ? kIntelHIDDisplay : -1;
}

// The Touch Bar's current level (0-1), or NAN if the brightness service did not answer.
static double CurrentLevel(BrightnessSystemClient *brightness, long long display, BOOL *autoOn, double *nits) {
  if (display == kIntelHIDDisplay) return IntelLevel(autoOn, nits);
  id autoValue = [brightness copyPropertyForKey:@"DisplayBrightnessAuto" andDisplay:display];
  id value = [brightness copyPropertyForKey:@"DisplayBrightness" andDisplay:display];
  if (autoOn) *autoOn = [autoValue isKindOfClass:NSNumber.class] && [autoValue boolValue];
  if (![value isKindOfClass:NSDictionary.class]) return NAN;
  if (![value[@"Brightness"] isKindOfClass:NSNumber.class]) return NAN;
  if (nits) *nits = [value[@"Nits"] isKindOfClass:NSNumber.class] ? [value[@"Nits"] doubleValue] : NAN;
  return [value[@"Brightness"] doubleValue];
}

static BOOL ApplyLevel(BrightnessSystemClient *brightness, long long display, double level) {
  if (display == kIntelHIDDisplay) return IntelApply(level, NO);
  if (!ReportsTouchBarType(brightness, display)) return NO;
  id previous = [brightness copyPropertyForKey:@"DisplayBrightnessAuto" andDisplay:display];
  if (![previous isKindOfClass:NSNumber.class]) return NO;
  BOOL autoOff = [brightness setProperty:@NO withKey:@"DisplayBrightnessAuto" andDisplay:display];
  if (!autoOff) return NO;
  BOOL levelSet = [brightness setProperty:@{@"Brightness" : @(level)} withKey:@"DisplayBrightness" andDisplay:display];
  if (!levelSet && [previous boolValue])
    [brightness setProperty:@YES withKey:@"DisplayBrightnessAuto" andDisplay:display];
  return levelSet;
}

static BOOL ApplyAuto(BrightnessSystemClient *brightness, long long display) {
  if (display == kIntelHIDDisplay) return IntelApply(NAN, NO);
  if (!ReportsTouchBarType(brightness, display)) return NO;
  return [brightness setProperty:@YES withKey:@"DisplayBrightnessAuto" andDisplay:display];
}

#pragma mark - Background mode

@interface NSTouchBar (Modal)
+ (void)presentSystemModalTouchBar:(NSTouchBar *)bar placement:(long long)placement systemTrayItemIdentifier:(NSString *)identifier;
+ (void)dismissSystemModalTouchBar:(NSTouchBar *)bar;
@end

// Leave one second of margin before the observed 60-second native fade.
static const double kBlankAfter = 59.0;

@interface Keeper : NSObject
@property(strong) BrightnessSystemClient *brightness;
@property(strong) DFRBrightnessClient *dimming;
@property long long display;
@property double level;
@property BOOL skipDim;
@property BOOL fade;
@property BOOL hold;
@property BOOL holdDone;
@property unsigned holdErrors;
@property double lastActiveIdle;
@property double observedDimIdle;
@property(strong) NSTimer *holdTimer;
@property IOHIDDeviceRef holdDevice;
@property BOOL poweredOff;
@property BOOL ambientPaused;
@property NSUInteger fadeAttempts;
@property BOOL overlayUnavailable;
@property(strong) NSTouchBar *blackBar;
@property(strong) NSTimer *inputTimer;
@property NSUInteger suspended;
- (void)endIdle;
- (void)updateIdle;
- (void)handleSleep:(BOOL)entering reason:(NSUInteger)reason;
@property double awakeSince;
@property NSUInteger ticks;
@property NSUInteger checksWithoutTouchBar;
@end

@implementation Keeper

- (void)connect {
  self.brightness = [[NSClassFromString(@"BrightnessSystemClient") alloc] init];
  self.dimming = [[NSClassFromString(@"DFRBrightnessClient") alloc] init];
}

// Re-reads the settings and puts the Touch Bar back on its level if anything changed it.
- (void)enforce:(NSString *)reason {
  if (self.suspended) return;
  self.level = SavedLevel();

  self.display = TouchBarDisplay(self.brightness, self.dimming);
  if (self.display < 0) {  // the brightness service may have restarted
    [self connect];
    self.display = TouchBarDisplay(self.brightness, self.dimming);
  }
  if (self.display < 0) {
    self.hold = NO;
    [self stopHold];
    self.skipDim = NO;
    if (++self.checksWithoutTouchBar == 30) Log(@"no Touch Bar display found yet; still checking");
    return;
  }
  // The HID device can appear after launch. A live idle cycle owns its own marker.
  if (self.display == kIntelHIDDisplay && !self.poweredOff &&
      [ReadSetting(@"wake-pending") isEqualToString:@"1"]) {
    self.poweredOff = YES;
    self.awakeSince = NSProcessInfo.processInfo.systemUptime;
    [self endIdle];
  }
  self.checksWithoutTouchBar = 0;
  IdleMode mode = IdleSetting(self.display);
  self.hold = mode == IntelHold && isfinite(self.level);
  if (!self.hold) [self stopHold];
  self.skipDim = mode != NativeIdle && !self.hold && !isnan(self.level);
  self.fade = self.skipDim && mode == IntelFade;
  if (self.poweredOff || self.blackBar) return;
  BOOL intelAmbient = self.display == kIntelHIDDisplay && isfinite(self.level) && AmbientMode(self.display);
  if (intelAmbient) {
    IOHIDDeviceRef device = IntelBacklight();
    BOOL active = IntelActive(device);
    CloseIntel(device);
    if (!active) {
      if (!self.ambientPaused) Log(@"Ambient updates paused: Touch Bar dimmed, off or unavailable");
      self.ambientPaused = YES;
      return;
    }
    if (self.ambientPaused) Log(@"Ambient updates resumed: Touch Bar active");
  }
  self.ambientPaused = NO;

  BOOL autoOn = NO;
  double current = CurrentLevel(self.brightness, self.display, &autoOn, NULL);
  if (isnan(self.level)) {
    if (isfinite(current) && !autoOn && ApplyAuto(self.brightness, self.display)) Log(@"paused: macOS controls the Touch Bar (%@)", reason);
    return;
  }
  if (!isfinite(current)) return; // A failed read is not a reason to write.
  if (intelAmbient) {
    double lux = AmbientLux();
    if (isfinite(lux)) {
      // Smooth the output rather than raw lux: a strong flashlight must not
      // keep driving brightness upward after the light has been removed.
      double target = AmbientTarget(self.level, lux);
      // Rate-limit visible changes; never let smoothing move below the floor.
      target = fmax(self.level, fmin(current + 0.05, fmax(current - 0.05, target)));
      self.level = target;
    } // Sensor unavailable? Keep the saved minimum.
  }
  if (autoOn || fabs(current - self.level) > 0.005) {
    BOOL ok = intelAmbient ? IntelApply(self.level, YES) : ApplyLevel(self.brightness, self.display, self.level);
    Log(@"level %.0f%% %@ (%@; it was %@)", self.level * 100, ok ? @"applied" : @"FAILED to apply", reason,
        autoOn ? @"on auto" : [NSString stringWithFormat:@"%.0f%%", current * 100]);
  }
}

// Watch only during inactivity. One attempt per idle cycle, no power or wake commands.
- (void)stopHold {
  [self.holdTimer invalidate];
  self.holdTimer = nil;
  CloseIntel(self.holdDevice);
  self.holdDevice = NULL;
  self.holdDone = NO;
  self.holdErrors = 0;
  self.lastActiveIdle = 0;
}

- (void)pollHold {
  double idle = [self idleSeconds];
  if (!self.hold || self.suspended || self.display != kIntelHIDDisplay ||
      self.poweredOff || self.blackBar || !isfinite(idle) || idle < 10 || idle > 180) {
    [self stopHold];
    return;
  }
  if (self.holdDone) return;
  if (!self.holdDevice) self.holdDevice = IntelBacklight();
  IOHIDDeviceRef device = self.holdDevice;
  uint8_t b[11];
  if (!ReadReport(device, 1, b, sizeof b) || b[1] != 5) {
    // Keep a recent active sample across a brief interruption. Persistent
    // errors release the handle and fall back to the slower keeper tick.
    if (++self.holdErrors >= 3) [self stopHold];
    return;
  } else {
    if (b[2] == 1 && ReadLE32(b+7) == 1000) {
      self.holdErrors = 0;
      self.lastActiveIdle = idle;
      // Learn only from actual transitions. Keep watching outside the learned
      // window so a changed system timeout can be detected and relearned.
      BOOL nearDim = fabs(idle - self.observedDimIdle) <= 0.6;
      for (int seconds = 30; seconds <= 60; seconds += 15)
        nearDim |= fabs(idle - seconds) <= 0.6;
      NSTimeInterval interval = nearDim ? 0.0125 : self.observedDimIdle ? 0.1 : 0.05;
      if (!self.holdTimer || self.holdTimer.timeInterval != interval) {
        [self.holdTimer invalidate];
        __weak Keeper *owner = self;
        self.holdTimer = [NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *timer) {
          (void)timer;
          [owner pollHold];
        }];
      }
      return;
    }
    // Require a previously observed active state. Never brighten an already idle bar on launch.
    if (self.holdTimer && b[2] == 2 && ReadLE32(b+7) == 150 &&
        idle >= self.lastActiveIdle && idle - self.lastActiveIdle < 1.0) {
      self.observedDimIdle = idle;
      uint8_t confirm[11], caps[116];
      if (!IntelCaps(device, caps) || !ReadReport(device, 1, confirm, sizeof confirm)) {
        if (++self.holdErrors >= 3) [self stopHold];
        return;
      }
      if (caps[3] == 1 && !memcmp(b, confirm, sizeof b) &&
          IdleSetting(self.display) == IntelHold && isfinite(SavedLevel()) &&
          [self idleSeconds] >= 10) {
        uint8_t hold[11] = {1,5,2,0,0,0,0,232,3};
        BOOL ok = !IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 1, hold, sizeof hold) &&
          ReadReport(device, 1, confirm, sizeof confirm) && confirm[1] == 5 &&
          confirm[2] == 2 && ReadLE32(confirm+7) == 1000;
        Log(@"Intel idle hold %@", ok ? @"verified" : @"unconfirmed; leaving control to macOS");
      }
    }
  }
  [self stopHold];
  self.holdDone = YES;
}

// Request step 4 directly. Never enter step 2 or change the ambient setting.
- (BOOL)setIntelPowerOff:(BOOL)off {
  IOHIDDeviceRef dev = IntelBacklight();
  uint8_t report[11] = {0};
  uint8_t dark[11] = {1, 5, 4, 1};
  uint8_t normal[11] = {1, 5, 1, 0, 0, 0, 0, 0xe8, 3};
  uint8_t caps[116];
  BOOL ok = IntelCaps(dev, caps);
  if (off) {
    double idle = [self idleSeconds];
    ok = ok && ReadReport(dev, 1, report, sizeof(report)) && report[1] == 5 && report[2] == 1 &&
         ReadLE32(report+7) == 1000 &&
         isfinite(idle) && idle >= kBlankAfter;
  }
  // Record ownership before power-off so a restarted agent can restore power.
  if (ok && off) ok = WriteSetting(@"wake-pending", @"1");
  if (ok && dev) ok = !IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 1,
                                     off ? dark : normal, sizeof(normal));
  if (!off && ok) {
    if ([self.dimming respondsToSelector:@selector(dimToStep:withPeriod:)])
      [self.dimming dimToStep:1 withPeriod:0];
    ok = ReadReport(dev, 1, report, sizeof(report)) && report[1] == 5 && report[2] == 1 && ReadLE32(report+7) == 1000;
  }
  if (!off && ok) {
    [NSFileManager.defaultManager removeItemAtPath:[SupportDir() stringByAppendingPathComponent:@"wake-pending"] error:nil];
  }
  CloseIntel(dev);
  return ok;
}

- (void)dismissOverlay {
  [NSTouchBar dismissSystemModalTouchBar:self.blackBar];
  self.blackBar = nil;
}

- (void)endIdle {
  [self.inputTimer invalidate];
  self.inputTimer = nil;
  if (self.blackBar) [self dismissOverlay];
  if (self.poweredOff && !self.suspended) {
    self.poweredOff = ![self setIntelPowerOff:NO];
    if (self.poweredOff) Log(@"Touch Bar wake unconfirmed; retrying");
  }
}

- (void)watchInput {
  __weak Keeper *weakKeeper = self;
  self.inputTimer = [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
    (void)timer;
    [weakKeeper updateIdle];
  }];
}

- (double)idleSeconds {
  return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState,
                                                kCGAnyInputEventType);
}

- (void)updateIdle {
  if (self.suspended) return;
  if (!self.skipDim || self.display != kIntelHIDDisplay) {
    self.fadeAttempts = 0;
    [self endIdle];
    return;
  }
  double idle = [self idleSeconds];
  if (!isfinite(idle) || idle < kBlankAfter ||
      NSProcessInfo.processInfo.systemUptime - self.awakeSince < kBlankAfter) {
    self.fadeAttempts = 0;
    [self endIdle];
    return;
  }
  if (self.fade) {
    if (self.blackBar) {
      [self endIdle];
      self.fadeAttempts = 0;
    }
    if (self.poweredOff && !self.inputTimer) { [self endIdle]; return; }
    if (self.poweredOff || self.fadeAttempts >= 3) return;
    self.fadeAttempts++;
    self.poweredOff = [self setIntelPowerOff:YES];
    // A failed write can still have reached the device. Recover before retrying.
    if (!self.poweredOff && [ReadSetting(@"wake-pending") isEqualToString:@"1"]) {
      self.poweredOff = YES;
      [self endIdle];
      return;
    }
    if (self.poweredOff) [self watchInput];
    else if (self.fadeAttempts == 3) Log(@"Direct fade failed; keeping native idle handling");
    else [self performSelector:@selector(updateIdle) withObject:nil afterDelay:0.1];
    return;
  }
  self.fadeAttempts = 0;
  if (self.poweredOff) {
    [self endIdle];
    if (self.poweredOff) return;
  }
  if (self.blackBar || self.overlayUnavailable) return;
  [self showOverlay];
  if (self.blackBar) [self watchInput];
}

- (void)showOverlay {
  if (![NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:)] ||
      ![NSTouchBar respondsToSelector:@selector(dismissSystemModalTouchBar:)]) {
    self.overlayUnavailable = YES;
    Log(@"Touch Bar overlay unavailable; keeping native dimming");
    return;
  }
  NSTouchBar *bar = [NSTouchBar new];
  NSCustomTouchBarItem *item = [[NSCustomTouchBarItem alloc] initWithIdentifier:@"local.tbkeep.black"];
  NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 800, 30)];
  view.wantsLayer = YES;
  view.layer.backgroundColor = NSColor.blackColor.CGColor;
  item.view = view;
  bar.templateItems = [NSSet setWithObject:item];
  bar.defaultItemIdentifiers = @[item.identifier];
  [NSTouchBar presentSystemModalTouchBar:bar placement:1 systemTrayItemIdentifier:nil];
  self.blackBar = bar;
}

// Screen sleep, system sleep and switching users can overlap.
- (void)handleSleep:(BOOL)entering reason:(NSUInteger)reason {
  if (entering) {
    [self stopHold];
    self.suspended |= reason;
    [self endIdle];
  } else {
    self.suspended &= ~reason;
    if (self.suspended) return;
    [self endIdle];
    self.awakeSince = NSProcessInfo.processInfo.systemUptime;
    self.fadeAttempts = 0;
    [self enforce:@"wake"];
  }
}

- (void)tick {
  if (self.suspended) return;
  if (++self.ticks % 4 == 0) [self enforce:@"check"];
  if (self.display == kIntelHIDDisplay || self.blackBar || self.poweredOff) {
    if (self.hold && !self.holdTimer) [self pollHold];
    if (self.skipDim || self.blackBar || self.poweredOff) [self updateIdle];
    else self.fadeAttempts = 0;
    return;
  }
  if (!self.skipDim || isnan(self.level) || self.display < 0 || !self.dimming) return;
  if ([self.dimming getDimmingStep] == kStepDim) [self.dimming dimToStep:kStepOff withPeriod:0.2];
}

@end

static int Run(void) {
  NSString *missing = MissingAPI();
  if (missing) {
    // Exit 0 so launchd does not restart it.
    Log(@"tbkeep %s stopped: %@. Check the Touch Bar after restarting macOS.", TBKEEP_VERSION, missing);
    return 0;
  }
  [NSApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  [NSApp finishLaunching];
  Keeper *keeper = [Keeper new];
  [keeper connect];
  [keeper enforce:@"start"];
  Log(@"tbkeep %s running: level %@, dim stage %@", TBKEEP_VERSION,
      isnan(keeper.level) ? @"auto (paused)" : [NSString stringWithFormat:@"%.0f%%", keeper.level * 100],
      keeper.hold ? @"hold" : keeper.fade ? @"fade" : keeper.skipDim ? @"skipped" : @"kept");

  NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
  NSArray *pairs = @[
    @[NSWorkspaceWillSleepNotification, NSWorkspaceDidWakeNotification],
    @[NSWorkspaceScreensDidSleepNotification, NSWorkspaceScreensDidWakeNotification],
    @[NSWorkspaceSessionDidResignActiveNotification, NSWorkspaceSessionDidBecomeActiveNotification]
  ];
  for (NSUInteger i = 0; i < pairs.count; i++) {
    for (NSUInteger j = 0; j < 2; j++) {
      [center addObserverForName:pairs[i][j] object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        (void)note;
        [keeper handleSleep:j == 0 reason:(1UL << i)];
      }];
    }
  }
  NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { (void)t; [keeper tick]; }];
  timer.tolerance = 0.1;
  [NSApp run];
  return 0;
}

#pragma mark - Commands

static NSString *MacModel(void) {
  char model[64] = {0};
  size_t size = sizeof(model);
  sysctlbyname("hw.model", model, &size, NULL, 0);
  return [NSString stringWithFormat:@"%s, macOS %@", model, NSProcessInfo.processInfo.operatingSystemVersionString];
}

static BOOL AgentRunning(void) {
  NSTask *task = [NSTask new];
  task.launchPath = @"/bin/launchctl";
  task.arguments = @[ @"print", [NSString stringWithFormat:@"gui/%d/%@", getuid(), kAgentLabel] ];
  NSPipe *pipe = [NSPipe pipe];
  task.standardOutput = pipe;
  task.standardError = [NSFileHandle fileHandleWithNullDevice];
  [task launch];
  NSData *output = [pipe.fileHandleForReading readDataToEndOfFile];
  [task waitUntilExit];
  return [[[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] containsString:@"state = running"];
}

static int Status(BrightnessSystemClient *brightness, long long display) {
  BOOL autoOn = NO;
  double nits = NAN, saved = SavedLevel();
  double current = CurrentLevel(brightness, display, &autoOn, &nits);
  printf("tbkeep %s - Touch Bar flicker fix\n", TBKEEP_VERSION);
  printf("Control mode:   %s\n", isnan(saved) ? "native auto" : AmbientMode(display) ? "adaptive with minimum" : "fixed");
  printf("Backend:        %s\n", display == kIntelHIDDisplay ? "Intel/T2 USB HID" : "CoreBrightness");
  printf("Saved level:    %s\n", isnan(saved) ? "auto (fix paused, macOS controls the Touch Bar)"
                                               : [NSString stringWithFormat:@"%.0f%%", saved * 100].UTF8String);
  IdleMode mode = IdleSetting(display);
  printf("Dim stage:      %s\n", isnan(saved) ? "paused" :
         mode == IntelHold ? "hold brightness until native off (experimental)" :
         mode == IntelFade ? "hardware fade after 59s idle" :
         mode == IntelOverlay ? "black overlay after 59s idle" :
         mode == AppleSkip ? "skipped (dark during idle)" : "kept (macOS default)");
  if (display == kIntelHIDDisplay && mode == IntelOverlay &&
      (![NSTouchBar respondsToSelector:@selector(presentSystemModalTouchBar:placement:systemTrayItemIdentifier:)] ||
       ![NSTouchBar respondsToSelector:@selector(dismissSystemModalTouchBar:)]))
    puts("Overlay unavailable on this macOS. Native dimming continues.");
  if (display == kIntelHIDDisplay && !isnan(saved) && mode == NativeIdle)
    puts("Idle flicker?   Try tbkeep dim hold or tbkeep dim fade. Restore with tbkeep dim off.");
  if (!isfinite(current) || !isfinite(nits)) puts("Touch Bar now:  unavailable");
  else printf("Touch Bar now:  %s, %.0f nits\n", autoOn ? "auto-brightness" : (AmbientMode(display) ? "ambient adjusted" : "fixed level"), nits);
  printf("Background job: %s\n", AgentRunning() ? "running" : "NOT running (run ./install.sh)");
  return 0;
}

static BOOL ApplySaved(BrightnessSystemClient *brightness, long long display) {
  double saved = SavedLevel();
  if (isnan(saved)) return ApplyAuto(brightness, display);
  if (AmbientMode(display)) {
    double lux = AmbientLux();
    if (isfinite(lux)) saved = AmbientTarget(saved, lux);
  }
  return ApplyLevel(brightness, display, saved);
}

static BOOL SaveLevel(NSString *level, NSString *mode) {
  NSString *oldLevel = ReadSetting(@"level");
  if (WriteSetting(@"level", level)) {
    if (WriteSetting(@"mode", mode)) return YES;
    if (!WriteSetting(@"level", oldLevel)) fprintf(stderr, "Could not roll back level.\n");
  }
  fprintf(stderr, "Could not save brightness settings.\n");
  return NO;
}

static BOOL PauseFix(BrightnessSystemClient *brightness, long long display) {
  // Leave the saved level and mode alone until the hardware accepts auto.
  if (!ApplyAuto(brightness, display)) {
    fprintf(stderr, "Failed to restore Touch Bar auto-brightness.\n");
    if (isfinite(SavedLevel()) && !ApplySaved(brightness, display))
      fprintf(stderr, "Could not reapply previous brightness.\n");
    return NO;
  }
  if (SaveLevel(@"auto", @"fixed")) return YES;
  if (!ApplySaved(brightness, display)) fprintf(stderr, "Could not restore brightness.\n");
  return NO;
}

static volatile sig_atomic_t interrupted;
static void StopTrial(int sig) { interrupted = sig; }

// Poll so an interrupt just before a read cannot leave a trial waiting forever.
static char TrialAnswer(void) {
  char answer = 0;
  while (!interrupted) {
    struct pollfd input = {STDIN_FILENO, POLLIN, 0};
    int ready = poll(&input, 1, 100);
    if (!ready || (ready < 0 && errno == EINTR)) continue;
    char c;
    if (ready < 0 || read(STDIN_FILENO, &c, 1) != 1) return answer ? answer : 'q';
    if (c == '\n') return answer;
    if (!answer) answer = (char)tolower((unsigned char)c);
  }
  return 'q';
}

static int Try(BrightnessSystemClient *brightness, long long display) {
  NSString *previousMode = ReadSetting(@"mode"), *previous = ReadSetting(@"level");
  const int signals[] = {SIGINT, SIGHUP, SIGTERM, SIGPIPE};
  enum { count = sizeof signals / sizeof signals[0] };
  struct sigaction action = {0}, previousActions[count];
  action.sa_handler = StopTrial;
  sigemptyset(&action.sa_mask);
  interrupted = 0;
  for (int i = 0; i < count; ++i) {
    if (sigaction(signals[i], &action, &previousActions[i])) {
      for (int j = 0; j < i; ++j) sigaction(signals[j], &previousActions[j], NULL);
      return 1;
    }
  }
  int result = 0;
  BOOL changed = NO, committed = NO;
  puts("Test brightness in the room where the flicker happens. Watch each level for about 10 seconds.");
  for (int percent = 20; percent <= 100 && !interrupted; percent += 10) {
    double level = percent / 100.0;
    if (!SaveLevel([NSString stringWithFormat:@"%.2f", level], @"fixed")) { result = 1; break; }
    changed = YES;
    if (!ApplyLevel(brightness, display, level)) { result = 1; break; }
    [NSThread sleepForTimeInterval:0.4];
    double nits = NAN;
    double actual = CurrentLevel(brightness, display, NULL, &nits);
    if (!isfinite(actual) || fabs(actual - level) > 0.02) { result = 1; break; }
    char answer = 0;
    while (!interrupted && answer != 'y' && answer != 'n' && answer != 'q') {
      printf("\n%d%%", percent);
      if (isfinite(nits)) printf(" (about %.0f nits)", nits);
      printf(". Does it flicker? [y = yes, n = no, q = quit]: ");
      fflush(stdout);
      answer = TrialAnswer();
    }
    if (interrupted || answer == 'q') break;
    if (answer == 'n') {
      int keep = MIN(100, percent + 10);
      if (!SaveLevel([NSString stringWithFormat:@"%.2f", keep / 100.0], @"fixed") ||
          !ApplyLevel(brightness, display, keep / 100.0)) { result = 1; break; }
      if (interrupted) break;
      committed = YES;
      printf("No flicker at %d%%. Saved %d%% fixed brightness.\n", percent, keep);
      break;
    }
    if (percent == 100) puts("Flicker persists at full brightness.");
  }
  if (result) fprintf(stderr, "Brightness trial failed.\n");
  if (changed && !committed) {
    if (!SaveLevel(previous, previousMode) || !ApplySaved(brightness, display)) {
      fprintf(stderr, "Could not fully restore your previous settings.\n");
      result = 1;
    } else puts("Previous settings restored.");
  }
  for (int i = 0; i < count; ++i) sigaction(signals[i], &previousActions[i], NULL);
  return interrupted ? 128 + interrupted : result;
}

static void PrintHelp(void) {
  printf("tbkeep %s - MacBook Pro Touch Bar flicker fix\n\n"
         "  tbkeep              show status\n"
         "  tbkeep 70           set fixed brightness (5-100)\n"
         "  tbkeep ambient 40   follow room light above 40%% (Intel/T2 only)\n"
         "  tbkeep light        read ambient sensor without changing brightness\n"
         "  tbkeep try          find the lowest level with no flicker\n"
         "  tbkeep dim on|fade|hold|off   hold/fade: Intel/T2 idle modes; on: Intel overlay or Apple silicon skip; off: native\n"
         "  tbkeep auto         pause the fix (macOS controls the Touch Bar again)\n"
         "  tbkeep uninstall    remove tbkeep completely\n"
         "  tbkeep version      version and Mac model (useful for bug reports)\n",
         TBKEEP_VERSION);
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSString *command = argc > 1 ? [@(argv[1]) lowercaseString] : @"status";
    NSString *option = argc > 2 ? [@(argv[2]) lowercaseString] : @"";

    if (argc > 2 && ![@[@"dim", @"ambient", @"fixed"] containsObject:command]) {
      fprintf(stderr, "Unexpected arguments. Run tbkeep help.\n");
      return 1;
    }
    if ([command isEqualToString:@"help"] || [command isEqualToString:@"--help"] || [command isEqualToString:@"-h"]) {
      PrintHelp();
      return 0;
    }
    if ([command isEqualToString:@"version"]) {
      printf("tbkeep %s on %s\n", TBKEEP_VERSION, MacModel().UTF8String);
      return 0;
    }
    if ([command isEqualToString:@"uninstall"]) {
      NSString *script = [SupportDir() stringByAppendingPathComponent:@"uninstall.sh"];
      if (![NSFileManager.defaultManager isExecutableFileAtPath:script]) {
        fprintf(stderr, "Uninstaller not found at %s\n", script.UTF8String);
        return 1;
      }
      execl("/bin/bash", "bash", script.UTF8String, (char *)NULL);
      return 1;
    }
    if ([command isEqualToString:@"run"]) return Run();

    NSString *missing = MissingAPI();
    if (missing) {
      fprintf(stderr, "tbkeep can't work on this Mac: %s.\n", missing.UTF8String);
      return 1;
    }
    BrightnessSystemClient *brightness = [[NSClassFromString(@"BrightnessSystemClient") alloc] init];
    DFRBrightnessClient *dimming = [[NSClassFromString(@"DFRBrightnessClient") alloc] init];
    long long display = TouchBarDisplay(brightness, dimming);
    if (display < 0) {
      fprintf(stderr, "No Touch Bar found on this Mac.\n");
      return 1;
    }

    if ([command isEqualToString:@"check"]) {
      printf("OK: Touch Bar found (%s).\n", display == kIntelHIDDisplay ? "Intel/T2 USB HID" : "CoreBrightness");
      return 0;
    }
    if ([command isEqualToString:@"light"]) {
      if (display != kIntelHIDDisplay) { fprintf(stderr, "light requires Intel/T2.\n"); return 1; }
      double lux = AmbientLux();
      if (!isfinite(lux)) { fprintf(stderr, "Ambient sensor unavailable.\n"); return 1; }
      double floor = SavedLevel();
      if (!isfinite(floor)) { printf("Ambient light: %.3f lux (fix paused)\n", lux); return 0; }
      printf("Ambient light: %.3f lux; target with %.0f%% floor: %.1f%%\n", lux, floor*100, AmbientTarget(floor,lux)*100);
      return 0;
    }
    if ([command isEqualToString:@"status"]) return Status(brightness, display);
    if ([command isEqualToString:@"try"]) return Try(brightness, display);
    if ([command isEqualToString:@"auto"]) {
      if (!PauseFix(brightness, display)) return 1;
      printf("Paused: macOS controls the Touch Bar again. Turn the fix back on with: tbkeep 60\n");
      return 0;
    }
    if ([command isEqualToString:@"dim"]) {
      NSString *setting = @{@"on":(display == kIntelHIDDisplay ? @"overlay" : @"skip"), @"fade":@"fade", @"hold":@"hold", @"off":@"keep"}[option];
      if (argc != 3 || !setting || (([option isEqualToString:@"fade"] || [option isEqualToString:@"hold"]) && display != kIntelHIDDisplay)) {
        fprintf(stderr, "Use tbkeep dim on|fade|hold|off (fade and hold require Intel/T2).\n");
        return 1;
      }
      if (!WriteSetting(@"dim", setting)) {
        fprintf(stderr, "Could not save the idle setting.\n");
        return 1;
      }
      return Status(brightness, display);
    }

    BOOL requestFixed = [command isEqualToString:@"fixed"];
    BOOL ambient = [command isEqualToString:@"ambient"];
    if (ambient && display != kIntelHIDDisplay) { fprintf(stderr, "ambient requires Intel/T2.\n"); return 1; }
    NSString *number = (requestFixed || ambient) ? option : command;
    if ([number hasSuffix:@"%"]) number = [number substringToIndex:number.length - 1];
    NSInteger percent = number.integerValue;
    if (argc != ((requestFixed || ambient) ? 3 : 2) || percent < 5 || percent > 100 ||
        [number rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location != NSNotFound) {
      PrintHelp();
      return 1;
    }
    double level = percent / 100.0;
    double target = level;
    if (ambient) {
      double lux = AmbientLux();
      if (isfinite(lux)) target = AmbientTarget(level, lux);
    }
    if (!ApplyLevel(brightness, display, target)) {
      fprintf(stderr, "Failed to apply Touch Bar brightness.\n");
      return 1;
    }
    if (!SaveLevel([NSString stringWithFormat:@"%.2f", level], ambient ? @"ambient" : @"fixed")) {
      if (!ApplySaved(brightness, display)) fprintf(stderr, "Could not restore brightness.\n");
      return 1;
    }
    [NSThread sleepForTimeInterval:0.5];
    return Status(brightness, display);
  }
}
