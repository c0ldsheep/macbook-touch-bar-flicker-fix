// Simulated controller. Never open physical HID devices or Apple's brightness services.
#import <AppKit/AppKit.h>
#import <IOKit/hid/IOHIDManager.h>
#include <assert.h>
static unsigned writes, reads;
static uint8_t step = 1;
static unsigned factor = 1000;
static BOOL offDuringConfirm;
static BOOL rejectWrite, badCaps, rejectRead;
static IOHIDManagerRef managerCreate(CFAllocatorRef a, IOOptionBits b) {
  (void)a; (void)b;
  return (IOHIDManagerRef)CFRetain(CFSTR("mock"));
}
static CFSetRef devicesForTest(IOHIDManagerRef manager) {
  return CFSetCreate(NULL, (const void **)&manager, 1, &kCFTypeSetCallBacks);
}
static IOReturn fakeRead(IOHIDDeviceRef device, IOHIDReportType type, CFIndex report,
                         uint8_t *bytes, CFIndex *length) {
  (void)device; (void)type;
  reads++;
  if (rejectRead) return kIOReturnError;
  memset(bytes, 0, *length);
  bytes[0] = report;
  if (report == 4 && *length == 116) {
    if (offDuringConfirm) step = 4;
    bytes[1] = !badCaps; bytes[3] = 1; bytes[4] = 10; bytes[9] = 100;
  } else if (report == 1 && *length == 11) {
    bytes[1] = 5; bytes[2] = step; bytes[7] = factor & 255; bytes[8] = factor >> 8;
  } else return kIOReturnError;
  return 0;
}
static IOReturn fakeWrite(IOHIDDeviceRef device, IOHIDReportType type, CFIndex report,
                          const uint8_t *bytes, CFIndex length) {
  (void)device;
  assert(type == kIOHIDReportTypeFeature && report == 1 && length == 11);
  assert(bytes[0] == 1 && bytes[1] == 5 && (bytes[2] == 1 || bytes[2] == 2 || bytes[2] == 4));
  writes++;
  if (rejectWrite) return kIOReturnError;
  if (bytes[2] == 2) {
    assert(step == 2 && factor == 150 && bytes[7] == 232 && bytes[8] == 3);
    factor = 1000;
  }
  step = bytes[2];
  return 0;
}
#define IOHIDManagerCreate managerCreate
#define IOHIDManagerSetDeviceMatching(...) ((void)0)
#define IOHIDManagerCopyDevices devicesForTest
#define IOHIDDeviceCopyMatchingElements(...) NULL
#define IOHIDDeviceOpen(...) 0
#define IOHIDDeviceClose(...) ((void)0)
#define IOHIDDeviceGetReport fakeRead
#define IOHIDDeviceSetReport fakeWrite
#define main tbkeep_main
#include "../tbkeep.m"
#undef main

@interface Sim : Keeper
@property double idle;
@property unsigned checks;
@end
@implementation Sim
- (double)idleSeconds { return self.idle; }
- (void)showOverlay { self.blackBar = (id)[NSObject new]; }
- (void)dismissOverlay { self.blackBar = nil; }
- (void)enforce:(NSString *)reason { (void)reason; self.checks++; }
@end

@interface Screen : NSObject
@property(strong) id type;
@property unsigned changes;
@property BOOL failLevel;
@property BOOL failAuto;
@property(strong) NSDictionary *level;
@end
@implementation Screen
- (id)copyPropertyForKey:(NSString *)key andDisplay:(unsigned long long)d {
  (void)d;
  if ([key isEqual:@"DisplayBrightness"]) return self.level;
  return [key isEqual:@"CBDisplayType"] ? self.type : @YES;
}
- (BOOL)setProperty:(id)v withKey:(NSString *)k andDisplay:(unsigned long long)d {
  (void)v; (void)d;
  self.changes++;
  if (self.failAuto && [k isEqual:@"DisplayBrightnessAuto"] && [v boolValue]) return NO;
  if ([k isEqual:@"DisplayBrightness"]) self.level = v;
  return !(self.failLevel && [k isEqual:@"DisplayBrightness"]);
}
@end

int main(int argc, const char **argv) {
  @autoreleasepool {
    assert(getenv("TBKEEP_DIR") && [SupportDir() hasSuffix:@"/mock-settings"]);
    if (argc == 2 && !strcmp(argv[1], "trial")) {
      Screen *trial = [Screen new];
      trial.type = @3;
      assert(SaveLevel(@"0.65", @"ambient"));
      int exitCode = Try((id)trial, 3);
      assert([ReadSetting(@"level") isEqual:@"0.65"] && [ReadSetting(@"mode") isEqual:@"ambient"]);
      assert([trial.level[@"Brightness"] doubleValue] == 0.65);
      return exitCode;
    }
    assert(![NSFileManager.defaultManager fileExistsAtPath:SupportDir()]);
    assert(SavedLevel() == 0.6 && !AmbientMode(kIntelHIDDisplay));
    assert(IdleSetting(3) == AppleSkip && IdleSetting(kIntelHIDDisplay) == NativeIdle);
    assert(WriteSetting(@"dim", @"skip") && IdleSetting(kIntelHIDDisplay) == NativeIdle);
    assert(WriteSetting(@"dim", @"overlay") && IdleSetting(kIntelHIDDisplay) == IntelOverlay);
    assert(WriteSetting(@"dim", @"fade") && IdleSetting(kIntelHIDDisplay) == IntelFade);
    assert(WriteSetting(@"dim", @"keep") && IdleSetting(3) == NativeIdle);
    assert(SaveLevel(@"0.70", @"ambient") && AmbientMode(kIntelHIDDisplay) && !AmbientMode(3));
    assert(SaveLevel(@"auto", @"fixed") && isnan(SavedLevel()));
    for (int floor = 5; floor <= 100; ++floor) {
      double min = floor / 100.0;
      assert(AmbientTarget(min, 0) == min && AmbientTarget(min, 10) == min);
      assert(AmbientTarget(min, 1000) == 1 && AmbientTarget(min, 200000) == 1);
      assert(fabs(AmbientTarget(min, 100) - (min + 1) / 2) < 1e-9);
    }
    puts("PASS settings, upgrade defaults, ambient curve");
    IOHIDDeviceRef dev = IntelBacklight();
    assert(IntelActive(dev));
    step = 2; assert(!IntelActive(dev));
    step = 4; assert(!IntelActive(dev));
    step = 1; rejectRead = YES; assert(!IntelActive(dev));
    rejectRead = NO; assert(IntelActive(dev));
    CloseIntel(dev);
    puts("PASS native dim, off, unavailable and active states");
    Screen *screen = [Screen new];
    BrightnessSystemClient *b = (id)screen;
    assert(!ApplyLevel(b, 1, 0.6));
    screen.type = @0;
    assert(!ApplyLevel(b, 1, 0.6) && !ApplyAuto(b, 1) && !screen.changes);
    screen.type = @3;
    assert(!ApplyLevel(b, -1, 0.6) && !screen.changes);
    screen.failLevel = YES;
    assert(!ApplyLevel(b, 3, 0.6) && screen.changes == 3);
    puts("PASS unknown and main display refused, failed brightness write rolls back");
    screen.failLevel = NO;
    screen.failAuto = YES;
    assert(SaveLevel(@"0.65", @"ambient"));
    assert(!PauseFix(b, 3));
    assert([ReadSetting(@"level") isEqual:@"0.65"] && [ReadSetting(@"mode") isEqual:@"ambient"]);
    screen.failAuto = NO;
    assert(PauseFix(b, 3) && isnan(SavedLevel()));
    assert(SaveLevel(@"0.65", @"ambient"));
    badCaps = YES;
    assert(!PauseFix(nil, kIntelHIDDisplay));
    badCaps = NO;
    assert([ReadSetting(@"level") isEqual:@"0.65"] && [ReadSetting(@"mode") isEqual:@"ambient"]);
    puts("PASS failed auto preserves saved level and mode on both backends");
    Sim *k = [Sim new];
    k.display = kIntelHIDDisplay;
    k.awakeSince = NSProcessInfo.processInfo.systemUptime - 100;
    k.fade = YES;
    k.idle = 70;
    [k updateIdle];
    assert(!writes);
    k.skipDim = YES;
    k.idle = 58.99;
    [k updateIdle];
    assert(!writes);
    k.idle = 59;
    [k updateIdle];
    assert(step == 4 && writes == 1 && k.poweredOff && k.inputTimer);
    assert([ReadSetting(@"wake-pending") isEqual:@"1"]);
    [k updateIdle];
    assert(writes == 1);
    k.idle = 0;
    rejectWrite = YES;
    [k updateIdle];
    assert(k.poweredOff && [ReadSetting(@"wake-pending") isEqual:@"1"]);
    rejectWrite = NO;
    [k updateIdle];
    assert(step == 1 && !k.poweredOff && !ReadSetting(@"wake-pending").length && !k.inputTimer);
    puts("PASS 59-second boundary, no duplicate fade, retry after failed wake");
    k.idle = 60;
    [k updateIdle];
    assert(k.poweredOff);
    [k handleSleep:YES reason:1];
    [k handleSleep:YES reason:2];
    unsigned before = writes;
    for (int i = 0; i < 12; i++) [k tick];
    [k handleSleep:NO reason:1];
    assert(writes == before && !k.checks && !k.inputTimer && k.suspended);
    [k handleSleep:NO reason:2];
    assert(k.checks == 1 && step == 1 && !k.suspended && !k.poweredOff);
    [k updateIdle];
    assert(step == 1);
    puts("PASS overlapping suspend events and wake grace period");
    k.awakeSince -= 65;
    before = writes;
    badCaps = YES;
    for (int i = 0; i < 5; i++) [k updateIdle];
    assert(k.fadeAttempts == 3 && writes == before);
    badCaps = NO;
    rejectRead = YES;
    assert(![k setIntelPowerOff:YES] && writes == before && reads > 0);
    rejectRead = NO;
    k.idle = NAN;
    [k updateIdle];
    assert(!k.fadeAttempts && writes == before);
    [NSObject cancelPreviousPerformRequestsWithTarget:k];
    puts("PASS unsupported controller, retry limit, invalid idle time");
    k.fade = NO;
    k.idle = 59;
    [k updateIdle];
    assert(k.blackBar && k.inputTimer && writes == before);
    k.idle = 0;
    [k updateIdle];
    assert(!k.blackBar && !k.inputTimer);
    k.idle = 60;
    [k updateIdle];
    k.skipDim = NO;
    [k updateIdle];
    assert(!k.blackBar && !k.inputTimer && writes == before);
    puts("PASS simulated overlay, input and dim off without hardware writes");
    assert(WriteSetting(@"dim", @"hold") && IdleSetting(kIntelHIDDisplay) == IntelHold);
    assert(IdleSetting(3) == NativeIdle && SaveLevel(@"0.20", @"ambient"));
    Sim *h = [Sim new];
    h.hold = YES;
    h.display = kIntelHIDDisplay;
    for (int n = 0; n < 3; n++) {
      [h stopHold];
      before = writes;
      step = 1; factor = 1000; h.idle = 59.90;
      [h pollHold];
      if (n == 1) { step = 2; factor = 150; badCaps = YES; }
      else rejectRead = YES;
      [h pollHold];
      if (n == 2) {
        [h pollHold]; [h pollHold];
        assert(!h.holdDevice && !h.holdTimer && !h.holdDone);
      }
      rejectRead = badCaps = NO;
      if (n == 2) [h tick];
      h.idle = 60; step = 2; factor = 150;
      [h pollHold]; [h pollHold];
      assert(writes == before + 1 && factor == 1000 && h.holdDone);
    }
    puts("PASS transient HID read errors, confirmation failure and device reopen");
    for (int scenario = 0; scenario < 11; scenario++) {
      before = writes;
      step = 1; factor = 1000;
      h.idle = 0; [h pollHold];
      assert(!h.holdTimer && !h.holdDevice && !h.holdDone);
      h.idle = scenario == 0 ? 44.96 : 59.96;
      if (scenario != 2) {
        [h pollHold];
        assert(h.holdTimer && h.holdDevice);
      }
      h.idle = scenario == 0 ? 45 : 60;
      step = 2; factor = 150;
      if (scenario == 3) step = 4;
      if (scenario == 4) factor = 200;
      if (scenario == 5) h.idle = 0;
      if (scenario == 6) offDuringConfirm = YES;
      if (scenario == 7) rejectWrite = YES;
      if (scenario == 8) assert(WriteSetting(@"level", @"auto"));
      if (scenario == 9) [h handleSleep:YES reason:1];
      if (scenario == 10) h.idle = 181;
      [h pollHold];
      [h pollHold];
      assert(!h.holdDevice && !h.holdTimer);
      assert(writes == before + (scenario < 2 || scenario == 7));
      if (scenario < 2) assert(step == 2 && factor == 1000);
      if (scenario == 6) assert(step == 4);
      offDuringConfirm = rejectWrite = NO;
      if (scenario == 8) assert(WriteSetting(@"level", @"0.20"));
      if (scenario == 9) [h handleSleep:NO reason:1];
    }
    step = 1; factor = 1000; h.idle = 32;
    before = writes;
    [h tick];
    assert(h.holdTimer && h.holdDevice);
    assert(h.holdTimer.timeInterval == 0.1);
    h.idle = 59.95;
    [h pollHold];
    assert(h.holdTimer.timeInterval == 0.0125);
    step = 2; factor = 150;
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
    assert(writes == before + 1 && factor == 1000 && !h.holdTimer && !h.holdDevice);
    step = 4;
    [h tick];
    step = 1; h.idle = 0;
    [h tick];
    assert(!h.holdDone && writes == before + 1);
    h.idle = 42; [h pollHold];
    step = 2; factor = 150; h.idle = 45; [h pollHold];
    assert(writes == before + 1 && !h.holdTimer);
    puts("PASS stale active sample rejected");
    for (int cycle = 0; cycle < 7; cycle++) {
      [h stopHold];
      if (!cycle) h.observedDimIdle = 0;
      double dimAt = (double[]){60.003,60.003,45.003,45.003,30.003,52.003,52.003}[cycle];
      double detected = 0;
      unsigned count = reads;
      before = writes;
      step = 1; factor = 1000;
      for (h.idle = 10; h.idle < dimAt + 1; h.idle += h.holdTimer.timeInterval) {
        if (h.idle >= dimAt) { step = 2; factor = 150; }
        [h pollHold];
        if (!h.holdTimer) { detected = h.idle; break; }
      }
      assert(writes == before + 1 && factor == 1000 && detected >= dimAt);
      assert(detected - dimAt <= (cycle == 5 ? 0.101 : 0.013));
      if (cycle) assert(reads - count < 750);
      printf("Simulated cycle %d: %u HID reads, %.1f ms to detect dim\n",
             cycle + 1, reads - count, 1000 * (detected - dimAt));
    }
    puts("PASS live timer dispatch, native off and rearm without wake writes");
    puts("PASS Intel hold at 45/60s, native off race, startup, input, failure, auto, suspend and timeout");
  }
  return 0;
}
