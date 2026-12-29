#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/hidsystem/ev_keymap.h>
#import <IOKit/usb/IOUSBLib.h>
#import <QuartzCore/QuartzCore.h>
#import <ServiceManagement/ServiceManagement.h>

// Protocol from github.com/baakhoff/BiD docs/PROTOCOL.md: monitor section is unit 0x36,
// volume selector 0x12 (int16, 1/256 dB, 0x8000 = off), mute selector 0x04 (1 byte).
static const int kSteps = 16;
static const int kFloorDb = -80;
static const int kDefaultCeilingDb = -20;
static const SInt16 kOff = INT16_MIN;

static NSString *const kSavedVolume = @"volume";
static NSString *const kSavedCeiling = @"ceiling";

// The loudest level the Mac may set: -20 dB unless the user picks more in the menu.
static int ceilingDb(void) {
  NSNumber *n = [NSUserDefaults.standardUserDefaults objectForKey:kSavedCeiling];
  return n && (n.intValue == -10 || n.intValue == 0) ? n.intValue : kDefaultCeilingDb;
}

static NSString *T(NSString *en, NSString *pl) {
  return [NSLocale.preferredLanguages.firstObject hasPrefix:@"pl"] ? pl : en;
}

static IOUSBDeviceInterface **dev;
static UInt16 iface;
static CFMachPortRef tap;
static BOOL restoring;

static CFMutableDictionaryRef deviceMatch(void) {
  CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
  int vid = 0x2708, pid = 0x0008;
  CFDictionarySetValue(match, CFSTR(kUSBVendorID), CFNumberCreate(NULL, kCFNumberIntType, &vid));
  CFDictionarySetValue(match, CFSTR(kUSBProductID), CFNumberCreate(NULL, kCFNumberIntType, &pid));
  return match;
}

static BOOL connectDevice(void) {
  if (dev) return YES;
  io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, deviceMatch());
  if (!svc) return NO;
  IOCFPlugInInterface **plug;
  SInt32 score;
  kern_return_t kr = IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score);
  IOObjectRelease(svc);
  if (kr) return NO;
  (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
  IODestroyPlugInInterface(plug);
  if (!dev) return NO;

  // The audio interfaces belong to macOS's driver; the spare DFU/vendor interface takes the same requests.
  IOUSBFindInterfaceRequest any = {kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare, kIOUSBFindInterfaceDontCare};
  io_iterator_t it;
  (*dev)->CreateInterfaceIterator(dev, &any, &it);
  io_service_t i;
  iface = 0;
  while ((i = IOIteratorNext(it))) {
    NSNumber *cls = CFBridgingRelease(IORegistryEntryCreateCFProperty(i, CFSTR("bInterfaceClass"), NULL, 0));
    NSNumber *num = CFBridgingRelease(IORegistryEntryCreateCFProperty(i, CFSTR("bInterfaceNumber"), NULL, 0));
    IOObjectRelease(i);
    if (cls.intValue == 0xfe || cls.intValue == 0xff) iface = num.unsignedShortValue;
  }
  IOObjectRelease(it);
  return YES;
}

static IOReturn request(UInt8 type, UInt16 wValue, void *buf, UInt16 len) {
  IOUSBDevRequest r = {type, 0x01, wValue, (UInt16)(0x3600 | iface), len, buf, 0};
  IOReturn e = (*dev)->DeviceRequest(dev, &r);
  if (e) {
    // Most likely unplugged; reconnect on the next key press.
    (*dev)->Release(dev);
    dev = NULL;
  }
  return e;
}

static BOOL readState(SInt16 *v, UInt8 *muted) {
  UInt8 b[2] = {0};
  if (!connectDevice() || request(0xa1, 0x1200, b, 2)) return NO;
  *v = (SInt16)(b[0] | b[1] << 8);
  return connectDevice() && !request(0xa1, 0x0400, muted, 1);
}

static void writeVolume(SInt16 v) {
  UInt8 b[2] = {v & 0xff, (v >> 8) & 0xff};
  if (!request(0x21, 0x1200, b, 2)) [NSUserDefaults.standardUserDefaults setInteger:v forKey:kSavedVolume];
}

// The iD14 comes back from a reconnect at its own startup level, possibly corrected a moment later by
// the iD app, so the saved level is checked and re-applied a few times.
static void restoreVolume(int attempt) {
  NSNumber *saved = [NSUserDefaults.standardUserDefaults objectForKey:kSavedVolume];
  SInt16 v;
  UInt8 m = 0;
  if (saved && readState(&v, &m) && v != saved.shortValue) writeVolume(saved.shortValue);
  if (saved && attempt < 3) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ restoreVolume(attempt + 1); });
  } else {
    restoring = NO;
  }
}

static void onArrival(void *ctx, io_iterator_t it) {
  io_service_t s;
  BOOL arrived = NO;
  while ((s = IOIteratorNext(it))) {
    IOObjectRelease(s);
    arrived = YES;
  }
  if (!arrived) return;
  if (dev) {
    (*dev)->Release(dev);
    dev = NULL;
  }
  restoring = YES;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ restoreVolume(1); });
}

// Snaps to the next of 16 equal steps, so a knob position between steps still moves one step.
static SInt16 nextLevel(SInt16 v, int dir) {
  int top = ceilingDb();
  // Louder than the top step only happens by the knob; volume up must not pull it back down.
  if (dir > 0 && v > top * 256) return v;
  double x = v == kOff ? 0 : (v / 256.0 - kFloorDb) * kSteps / (top - kFloorDb);
  int n = dir > 0 ? MAX((int)floor(x) + 1, 1) : (int)ceil(x) - 1;
  n = MIN(MAX(n, 0), kSteps);
  return n == 0 ? kOff : (SInt16)lround((kFloorDb + n * (top - kFloorDb) / (double)kSteps) * 256);
}

static NSPanel *hud;
static NSTextField *hudTitle;
static NSImageView *hudLowIcon;
static NSView *hudTrack;
static CALayer *hudFill;
static NSMutableArray<CALayer *> *hudDots;
static int hudShown;
static BOOL hudShowing;
static const CGFloat kHudWidth = 292, kHudHeight = 64;
static const CGFloat kTrackX = 38, kTrackY = 18, kTrackWidth = 214, kTrackHeight = 5;

static NSImageView *symbolView(NSString *name, NSRect frame) {
  NSImageView *v = [[NSImageView alloc] initWithFrame:frame];
  v.image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
  v.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
  v.contentTintColor = NSColor.labelColor;
  return v;
}

static void makeHud(void) {
  hud = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, kHudWidth, kHudHeight)
                                   styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                     backing:NSBackingStoreBuffered
                                       defer:NO];
  hud.level = NSStatusWindowLevel;
  hud.opaque = NO;
  hud.backgroundColor = NSColor.clearColor;
  hud.ignoresMouseEvents = YES;
  hud.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary;

  NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, kHudWidth, kHudHeight)];
  content.wantsLayer = YES;
  if (@available(macOS 26.0, *)) {
    NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:content.frame];
    glass.cornerRadius = 22;
    glass.contentView = content;
    hud.contentView = glass;
  } else {
    NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:content.frame];
    bg.material = NSVisualEffectMaterialHUDWindow;
    bg.state = NSVisualEffectStateActive;
    bg.wantsLayer = YES;
    bg.layer.cornerRadius = 22;
    bg.layer.masksToBounds = YES;
    [bg addSubview:content];
    hud.contentView = bg;
  }

  hudTitle = [NSTextField labelWithString:@""];
  hudTitle.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
  hudTitle.textColor = NSColor.labelColor;
  hudTitle.frame = NSMakeRect(16, 35, kHudWidth - 32, 18);
  hudLowIcon = symbolView(@"speaker.fill", NSMakeRect(14, 11, 18, 18));
  NSImageView *highIcon = symbolView(@"speaker.wave.3.fill", NSMakeRect(kTrackX + kTrackWidth + 8, 11, 26, 18));

  // Plain layers instead of NSProgressIndicator, whose built-in fill animation is slow and can't be tuned.
  hudTrack = [[NSView alloc] initWithFrame:NSMakeRect(kTrackX, kTrackY, kTrackWidth, kTrackHeight)];
  hudTrack.wantsLayer = YES;
  hudTrack.layer.cornerRadius = kTrackHeight / 2;
  hudTrack.layer.masksToBounds = YES;
  hudFill = [CALayer layer];
  hudFill.cornerRadius = kTrackHeight / 2;
  hudFill.frame = CGRectMake(0, 0, 0, kTrackHeight);
  [hudTrack.layer addSublayer:hudFill];

  hudDots = [NSMutableArray array];
  for (int i = 0; i <= kSteps; i++) {
    CALayer *dot = [CALayer layer];
    CGFloat x = kTrackX + kTrackHeight / 2 + i * (kTrackWidth - kTrackHeight) / kSteps;
    dot.frame = CGRectMake(x - 1, kTrackY - 7, 2, 2);
    dot.cornerRadius = 1;
    [content.layer addSublayer:dot];
    [hudDots addObject:dot];
  }

  for (NSView *v in @[ hudTitle, hudLowIcon, highIcon, hudTrack ]) [content addSubview:v];
}

static void showHud(SInt16 v, BOOL muted, NSString *deviceName) {
  BOOL silent = muted || v == kOff;
  hudTitle.stringValue = deviceName;
  hudLowIcon.image = [NSImage imageWithSystemSymbolName:silent ? @"speaker.slash.fill" : @"speaker.fill" accessibilityDescription:nil];
  CGFloat fraction = v == kOff ? 0 : MIN((v / 256.0 - kFloorDb) / (ceilingDb() - kFloorDb), 1);

  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [hud.effectiveAppearance performAsCurrentDrawingAppearance:^{
    hudTrack.layer.backgroundColor = NSColor.tertiaryLabelColor.CGColor;
    hudFill.backgroundColor = NSColor.labelColor.CGColor;
    for (CALayer *dot in hudDots) dot.backgroundColor = NSColor.tertiaryLabelColor.CGColor;
  }];
  [CATransaction commit];

  [CATransaction begin];
  [CATransaction setAnimationDuration:0.06];
  hudFill.frame = CGRectMake(0, 0, kTrackWidth * fraction, kTrackHeight);
  [CATransaction commit];

  NSRect screen = NSScreen.mainScreen.visibleFrame;
  NSRect shownFrame = NSMakeRect(NSMaxX(screen) - kHudWidth - 10, NSMaxY(screen) - kHudHeight - 8, kHudWidth, kHudHeight);
  NSRect tuckedFrame = NSOffsetRect(shownFrame, 0, 12);
  if (!hudShowing) {
    hudShowing = YES;
    if (!hud.isVisible) {
      hud.alphaValue = 0;
      [hud setFrame:tuckedFrame display:NO];
      [hud orderFrontRegardless];
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
      c.duration = 0.22;
      c.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.25 :1];
      hud.animator.alphaValue = 1;
      [hud.animator setFrame:shownFrame display:YES];
    }];
  }
  // Draw now, before the USB write blocks the run loop.
  [hud displayIfNeeded];
  [CATransaction flush];

  int shown = ++hudShown;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    if (shown != hudShown) return;
    hudShowing = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
      c.duration = 0.3;
      c.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
      hud.animator.alphaValue = 0;
      [hud.animator setFrame:tuckedFrame display:YES];
    } completionHandler:^{
      // A key press during the fade-out has brought it back; leave it on screen.
      if (!hudShowing) [hud orderOut:nil];
    }];
  });
}

static NSString *defaultOutputName(void) {
  AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  AudioDeviceID d;
  UInt32 n = sizeof d;
  if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, &d)) return nil;
  a.mSelector = kAudioObjectPropertyName;
  CFStringRef name = NULL;
  n = sizeof name;
  if (AudioObjectGetPropertyData(d, &a, 0, NULL, &n, &name)) return nil;
  return CFBridgingRelease(name);
}

static void writeIfConnected(SInt16 v) {
  if (connectDevice()) writeVolume(v);
}

// One step, or mute, with the volume bar.
static void act(int key, NSString *name) {
  SInt16 v;
  UInt8 m = 0;
  // Read before every write: the knob may have moved since the last press.
  if (!readState(&v, &m)) return;
  if (key == NX_KEYTYPE_MUTE) {
    m = !m;
    showHud(v, m, name);
    request(0x21, 0x0400, &m, 1);
  } else {
    SInt16 next = nextLevel(v, key == NX_KEYTYPE_SOUND_UP ? 1 : -1);
    showHud(next, m, name);
    writeVolume(next);
  }
}

static CGEventRef onEvent(CGEventTapProxy proxy, CGEventType type, CGEventRef e, void *ctx) {
  if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
    CGEventTapEnable(tap, true);
    return e;
  }
  NSEvent *ev = [NSEvent eventWithCGEvent:e];
  if (ev.subtype != 8) return e;
  int key = (int)((ev.data1 & 0xffff0000) >> 16);
  BOOL down = ((ev.data1 & 0xff00) >> 8) == 0x0a;
  if (key != NX_KEYTYPE_SOUND_UP && key != NX_KEYTYPE_SOUND_DOWN && key != NX_KEYTYPE_MUTE) return e;
  NSString *output = defaultOutputName();
  if (![output hasPrefix:@"Audient iD14"] || !connectDevice()) return e;
  if (down) act(key, output);
  return NULL;
}

// The menu bar item: the same steps as the keys, by mouse, plus the settings.
@interface Menu : NSObject <NSMenuDelegate>
@end

@implementation Menu {
  NSStatusItem *item;
  NSSlider *slider;
}

- (instancetype)init {
  self = [super init];
  item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
  item.button.image = [NSImage imageWithSystemSymbolName:@"speaker.wave.2.fill" accessibilityDescription:@"Crescendo"];
  item.menu = [NSMenu new];
  item.menu.delegate = self;
  item.menu.autoenablesItems = NO;
  return self;
}

- (NSMenuItem *)add:(NSMenu *)menu title:(NSString *)title action:(SEL)action {
  NSMenuItem *i = [menu addItemWithTitle:title action:action keyEquivalent:@""];
  i.target = self;
  return i;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
  [menu removeAllItems];
  SInt16 v = kOff;
  UInt8 m = 0;
  BOOL ok = readState(&v, &m);
  int top = ceilingDb();

  NSString *level = !ok ? T(@"iD14 not connected", @"iD14 niepodłączony")
                  : v == kOff ? T(@"Volume: off", @"Głośność: wyłączona")
                  : [NSString stringWithFormat:T(@"Volume: %.0f dB", @"Głośność: %.0f dB"), v / 256.0];
  [menu addItemWithTitle:level action:nil keyEquivalent:@""].enabled = NO;

  NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 240, 28)];
  slider = [NSSlider sliderWithValue:v == kOff ? kFloorDb : v / 256.0 minValue:kFloorDb maxValue:top target:self action:@selector(slide:)];
  slider.frame = NSMakeRect(14, 4, 212, 20);
  slider.enabled = ok;
  [box addSubview:slider];
  [menu addItemWithTitle:@"" action:nil keyEquivalent:@""].view = box;

  [self add:menu title:T(@"Louder", @"Głośniej") action:@selector(louder:)].enabled = ok;
  [self add:menu title:T(@"Quieter", @"Ciszej") action:@selector(quieter:)].enabled = ok;
  NSMenuItem *mute = [self add:menu title:T(@"Mute", @"Wycisz") action:@selector(mute:)];
  mute.enabled = ok;
  mute.state = ok && m ? NSControlStateValueOn : NSControlStateValueOff;
  [menu addItem:NSMenuItem.separatorItem];

  NSMenu *limits = [NSMenu new];
  NSArray *titles = @[ T(@"-20 dB (safe)", @"-20 dB (bezpiecznie)"), @"-10 dB", T(@"0 dB (full)", @"0 dB (pełna moc)") ];
  int values[] = {-20, -10, 0};
  for (int i = 0; i < 3; i++) {
    NSMenuItem *l = [self add:limits title:titles[i] action:@selector(limit:)];
    l.tag = values[i];
    l.state = values[i] == top ? NSControlStateValueOn : NSControlStateValueOff;
  }
  [menu addItemWithTitle:T(@"Maximum from the Mac", @"Maksimum z Maca") action:nil keyEquivalent:@""].submenu = limits;

  NSMenuItem *login = [self add:menu title:T(@"Start at login", @"Uruchamiaj przy starcie") action:@selector(login:)];
  login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? NSControlStateValueOn : NSControlStateValueOff;
  if (!tap) [self add:menu title:T(@"Allow the volume keys…", @"Zezwól na klawisze głośności…") action:@selector(allow:)];
  [menu addItem:NSMenuItem.separatorItem];
  [self add:menu title:T(@"Quit Crescendo", @"Zakończ Crescendo") action:@selector(quit:)];
}

- (void)slide:(NSSlider *)s {
  // The bottom of the slider is off, like the last step of the keys.
  writeIfConnected(s.doubleValue <= kFloorDb ? kOff : (SInt16)lround(s.doubleValue * 256));
}
- (void)louder:(id)sender { act(NX_KEYTYPE_SOUND_UP, @"Audient iD14"); }
- (void)quieter:(id)sender { act(NX_KEYTYPE_SOUND_DOWN, @"Audient iD14"); }
- (void)mute:(id)sender { act(NX_KEYTYPE_MUTE, @"Audient iD14"); }
- (void)limit:(NSMenuItem *)i { [NSUserDefaults.standardUserDefaults setInteger:i.tag forKey:kSavedCeiling]; }
- (void)login:(id)sender {
  SMAppService *app = SMAppService.mainAppService;
  if (app.status == SMAppServiceStatusEnabled) [app unregisterAndReturnError:nil];
  else [app registerAndReturnError:nil];
}
- (void)allow:(id)sender {
  AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{(__bridge id)kAXTrustedCheckOptionPrompt : @YES});
}
- (void)quit:(id)sender { [NSApp terminate:nil]; }
@end

// A tap made before the permission is granted stays dead until a restart, so wait for the permission.
static void startTap(void) {
  if (tap || !AXIsProcessTrusted()) return;
  tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                         CGEventMaskBit(NSEventTypeSystemDefined), onEvent, NULL);
  if (!tap) return;
  CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(NULL, tap, 0), kCFRunLoopCommonModes);
  CGEventTapEnable(tap, true);
}

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc > 1 && !strcmp(argv[1], "--read")) {
      SInt16 v;
      UInt8 m = 0;
      if (!readState(&v, &m)) { puts("iD14 not found or read failed"); return 1; }
      printf("interface %d  volume %.2f dB (raw 0x%04x)  mute %d\n", iface, v / 256.0, (UInt16)v, m);
      return 0;
    }
    NSApplication.sharedApplication.activationPolicy = NSApplicationActivationPolicyAccessory;
    // Register at login once; after that the menu decides.
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"loginAsked"]) {
      [SMAppService.mainAppService registerAndReturnError:nil];
      [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"loginAsked"];
    }
    if (!AXIsProcessTrusted()) {
      AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{(__bridge id)kAXTrustedCheckOptionPrompt : @YES});
    }
    startTap();
    [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) { startTap(); }];
    makeHud();
    static Menu *menu;
    menu = [Menu new];

    IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(port), kCFRunLoopCommonModes);
    io_iterator_t arrivals;
    IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, deviceMatch(), onArrival, NULL, &arrivals);
    onArrival(NULL, arrivals);

    // Polling catches knob turns too. Never saved while restoring: a reconnected iD14 reports its
    // startup level until restoreVolume has put the remembered one back.
    [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *t) {
      SInt16 v;
      UInt8 m = 0;
      if (!restoring && dev && readState(&v, &m)) [NSUserDefaults.standardUserDefaults setInteger:v forKey:kSavedVolume];
    }];
    [NSApp run];
  }
  return 0;
}
