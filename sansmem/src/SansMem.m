// SansMem v1 — minimal, stability-first in-process memory editor for jailed iOS.
// Design rules: no inline hooks, no MobileSubstrate, no substrate/ellekit
// dependency, constructor does almost nothing, UI appears only after a delay
// + app active. Speed hack is opt-in (default 1.0x/off) via DYLD interpose
// rebinding only — dyld rewires the function pointers at load, we never patch
// code at runtime. If interposing does not take effect on a given iOS/game,
// the speed control simply does nothing instead of crashing.
// Injected per-game via Sideloadly into a decrypted IPA (see README.md).

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach/vm_region.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <os/lock.h>
#import <time.h>
#import <errno.h>
#import <string.h>
#import <stdint.h>
#import <stdlib.h>
#import <math.h>

#pragma mark - Types & values

typedef NS_ENUM(NSInteger, SMType) {
    SMTypeInt32 = 0,
    SMTypeInt64,
    SMTypeFloat,
    SMTypeDouble,
};

typedef NS_ENUM(NSInteger, SMRefineMode) {
    SMRefineExact = 0,
    SMRefineIncreased,
    SMRefineDecreased,
    SMRefineChanged,
    SMRefineUnchanged,
};

static NSUInteger SMTypeSize(SMType type) {
    return (type == SMTypeInt32 || type == SMTypeFloat) ? 4 : 8;
}

static BOOL SMParseValue(NSString *text, SMType type, uint64_t *outBits) {
    NSString *s = [text stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return NO;
    const char *c = s.UTF8String;
    char *end = NULL;
    switch (type) {
        case SMTypeInt32: {
            long long v = strtoll(c, &end, 10);
            if (end == c || *end != '\0') return NO;
            if (v < INT32_MIN || v > INT32_MAX) return NO;
            int32_t v32 = (int32_t)v;
            uint32_t bits = 0;
            memcpy(&bits, &v32, 4);
            *outBits = bits;
            return YES;
        }
        case SMTypeInt64: {
            long long v = strtoll(c, &end, 10);
            if (end == c || *end != '\0') return NO;
            int64_t v64 = (int64_t)v;
            memcpy(outBits, &v64, 8);
            return YES;
        }
        case SMTypeFloat: {
            float v = strtof(c, &end);
            if (end == c || *end != '\0') return NO;
            uint32_t bits = 0;
            memcpy(&bits, &v, 4);
            *outBits = bits;
            return YES;
        }
        case SMTypeDouble: {
            double v = strtod(c, &end);
            if (end == c || *end != '\0') return NO;
            memcpy(outBits, &v, 8);
            return YES;
        }
    }
    return NO;
}

static NSString *SMFormatBits(uint64_t bits, SMType type) {
    switch (type) {
        case SMTypeInt32: {
            uint32_t b = (uint32_t)bits;
            int32_t v = 0;
            memcpy(&v, &b, 4);
            return [NSString stringWithFormat:@"%d", v];
        }
        case SMTypeInt64: {
            int64_t v = 0;
            memcpy(&v, &bits, 8);
            return [NSString stringWithFormat:@"%lld", (long long)v];
        }
        case SMTypeFloat: {
            uint32_t b = (uint32_t)bits;
            float v = 0;
            memcpy(&v, &b, 4);
            return [NSString stringWithFormat:@"%.9g", (double)v];
        }
        case SMTypeDouble: {
            double v = 0;
            memcpy(&v, &bits, 8);
            return [NSString stringWithFormat:@"%.15g", v];
        }
    }
    return @"?";
}

// Numeric value for increased/decreased comparisons. NaN compares false everywhere,
// which is the safe outcome (result gets dropped on refine).
static long double SMNumericValue(uint64_t bits, SMType type) {
    switch (type) {
        case SMTypeInt32: {
            uint32_t b = (uint32_t)bits;
            int32_t v = 0;
            memcpy(&v, &b, 4);
            return (long double)v;
        }
        case SMTypeInt64: {
            int64_t v = 0;
            memcpy(&v, &bits, 8);
            return (long double)v;
        }
        case SMTypeFloat: {
            uint32_t b = (uint32_t)bits;
            float v = 0;
            memcpy(&v, &b, 4);
            return (long double)v;
        }
        case SMTypeDouble: {
            double v = 0;
            memcpy(&v, &bits, 8);
            return (long double)v;
        }
    }
    return 0;
}

#pragma mark - Safe memory access (own process only)

static BOOL SMReadSafe(uint64_t address, NSUInteger size, uint64_t *outBits) {
    if (address == 0 || size == 0 || size > 8) return NO;
    uint64_t buffer = 0;
    vm_size_t readSize = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(),
                                         (vm_address_t)address,
                                         (vm_size_t)size,
                                         (vm_address_t)&buffer,
                                         &readSize);
    if (kr != KERN_SUCCESS || readSize != size) return NO;
    *outBits = buffer;
    return YES;
}

static BOOL SMRegionIsWritable(uint64_t address) {
    vm_address_t regionAddress = (vm_address_t)address;
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &regionAddress, &regionSize,
                                    VM_REGION_BASIC_INFO_64,
                                    (vm_region_info_t)&info, &count, &objectName);
    if (objectName != MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self(), objectName);
    }
    if (kr != KERN_SUCCESS) return NO;
    if (address < (uint64_t)regionAddress ||
        address >= (uint64_t)regionAddress + (uint64_t)regionSize) return NO;
    return (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
}

static BOOL SMWriteSafe(uint64_t address, NSUInteger size, uint64_t bits) {
    if (!SMRegionIsWritable(address)) return NO;
    uint64_t before = 0;
    if (!SMReadSafe(address, size, &before)) return NO;
    kern_return_t kr = vm_write(mach_task_self(), (vm_address_t)address,
                                (vm_offset_t)&bits, (mach_msg_type_number_t)size);
    if (kr != KERN_SUCCESS) return NO;
    uint64_t after = 0;
    if (!SMReadSafe(address, size, &after)) return NO;
    uint64_t mask = (size == 4) ? 0xFFFFFFFFULL : ~0ULL;
    return (after & mask) == (bits & mask);
}

// Range of our own dylib image, excluded from scans so the search value sitting
// in our own buffers does not produce junk results.
static void SMOwnImageRange(uint64_t *outStart, uint64_t *outEnd) {
    static uint64_t start = 0, end = 0;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Dl_info info;
        if (dladdr((void *)&SMOwnImageRange, &info) && info.dli_fbase) {
            start = (uint64_t)(uintptr_t)info.dli_fbase;
            end = start + (4ULL << 20); // dylib is far smaller than 4 MB
        }
    });
    *outStart = start;
    *outEnd = end;
}

#pragma mark - Speed hack (opt-in, DYLD interpose, no inline hooks)
//
// Only monotonic clocks are scaled: mach_absolute_time, mach_continuous_time
// and clock_gettime(CLOCK_MONOTONIC / _RAW / UPTIME_RAW variants). Wall clock
// (CLOCK_REALTIME, gettimeofday, NSDate) is deliberately left alone: scaling
// it breaks dates, TLS and networking and desyncs far more than it helps.
//
// Default state is inactive: replacements call the original function directly.
// First time the user moves the slider away from 1.0x we capture a base
// (realNow, virtualNow = realNow) and from then on virtual time is
//   baseVirtual + integral of speed over elapsed real time
// Speed changes ramp linearly over ~0.6 s and rebase at the current virtual
// time, so toggling/changing speed never makes time jump forwards or back.
// Returning to 1.0x keeps the accumulated offset (no jump back).

typedef uint64_t (*SMMachTimeFn)(void);
typedef int (*SMClockGettimeFn)(clockid_t, struct timespec *);

static SMMachTimeFn SMOrigMachAbsoluteTime = NULL;
static SMMachTimeFn SMOrigMachContinuousTime = NULL;
static SMClockGettimeFn SMOrigClockGettime = NULL;

static void SMResolveOriginals(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SMOrigMachAbsoluteTime =
            (SMMachTimeFn)dlsym(RTLD_NEXT, "mach_absolute_time");
        if (!SMOrigMachAbsoluteTime)
            SMOrigMachAbsoluteTime =
                (SMMachTimeFn)dlsym(RTLD_DEFAULT, "mach_absolute_time");
        SMOrigMachContinuousTime =
            (SMMachTimeFn)dlsym(RTLD_NEXT, "mach_continuous_time");
        if (!SMOrigMachContinuousTime)
            SMOrigMachContinuousTime =
                (SMMachTimeFn)dlsym(RTLD_DEFAULT, "mach_continuous_time");
        SMOrigClockGettime =
            (SMClockGettimeFn)dlsym(RTLD_NEXT, "clock_gettime");
        if (!SMOrigClockGettime)
            SMOrigClockGettime =
                (SMClockGettimeFn)dlsym(RTLD_DEFAULT, "clock_gettime");
    });
}

static os_unfair_lock SMSpeedLock = OS_UNFAIR_LOCK_INIT;
static BOOL SMSpeedActive = NO;        // NO until user first leaves 1.0x
static double SMSpeedTarget = 1.0;
static double SMSpeedRampFrom = 1.0;   // speed at ramp start
static double SMSpeedBaseRealNs = 0;   // real monotonic ns at last rebase
static double SMSpeedBaseVirtualNs = 0;
static double SMSpeedRampStartRealNs = 0;
static const double kSMSpeedRampSeconds = 0.6;

static double SMTicksToNs(uint64_t ticks) {
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&timebase); });
    if (timebase.denom == 0) return (double)ticks;
    return (double)ticks * (double)timebase.numer / (double)timebase.denom;
}

static uint64_t SMNsToTicks(double ns) {
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ mach_timebase_info(&timebase); });
    if (timebase.numer == 0) return (uint64_t)ns;
    return (uint64_t)(ns * (double)timebase.denom / (double)timebase.numer);
}

static double SMRealNowNs(void) {
    SMResolveOriginals();
    if (SMOrigMachAbsoluteTime) return SMTicksToNs(SMOrigMachAbsoluteTime());
    return 0;
}

// Caller must hold SMSpeedLock. Integral of the (possibly ramping) speed.
static double SMVirtualNowNsLocked(double realNowNs) {
    double elapsedNs = realNowNs - SMSpeedBaseRealNs;
    if (elapsedNs <= 0) return SMSpeedBaseVirtualNs;
    double rampElapsedSec = (realNowNs - SMSpeedRampStartRealNs) / 1e9;
    double from = SMSpeedRampFrom, to = SMSpeedTarget;
    double scaledNs;
    if (rampElapsedSec >= kSMSpeedRampSeconds || from == to) {
        // Ramp finished before/at this point. Account for the ramp portion
        // only if the rebase happened before the ramp ended.
        double rampRemainingAtBase =
            kSMSpeedRampSeconds - (SMSpeedBaseRealNs - SMSpeedRampStartRealNs) / 1e9;
        if (rampRemainingAtBase > 0 && from != to) {
            double rampNs = rampRemainingAtBase * 1e9;
            double duringRamp = MIN(elapsedNs, rampNs);
            double startSpeed = from + (to - from) *
                ((SMSpeedBaseRealNs - SMSpeedRampStartRealNs) / 1e9) / kSMSpeedRampSeconds;
            // Trapezoid over the remaining ramp, then flat at target speed.
            double endSpeed = startSpeed + (to - startSpeed) * (duringRamp / rampNs);
            scaledNs = (startSpeed + endSpeed) / 2.0 * duringRamp +
                       to * MAX(0.0, elapsedNs - duringRamp);
        } else {
            scaledNs = to * elapsedNs;
        }
    } else {
        double t = elapsedNs / 1e9;
        double startSpeed = from + (to - from) *
            ((SMSpeedBaseRealNs - SMSpeedRampStartRealNs) / 1e9) / kSMSpeedRampSeconds;
        double slope = (to - from) / kSMSpeedRampSeconds; // speed change per second
        scaledNs = (startSpeed * t + 0.5 * slope * t * t) * 1e9;
    }
    return SMSpeedBaseVirtualNs + scaledNs;
}

static double SMCurrentSpeedLocked(double realNowNs) {
    double rampElapsedSec = (realNowNs - SMSpeedRampStartRealNs) / 1e9;
    if (rampElapsedSec >= kSMSpeedRampSeconds) return SMSpeedTarget;
    if (rampElapsedSec <= 0) return SMSpeedRampFrom;
    return SMSpeedRampFrom +
           (SMSpeedTarget - SMSpeedRampFrom) * (rampElapsedSec / kSMSpeedRampSeconds);
}

// Called from the UI. Clamped to 0.1x–5x. Setting 1.0x before ever activating
// is a no-op, so launch behaviour is completely untouched.
static void SMSpeedSetTarget(double target) {
    if (!(target > 0)) target = 1.0; // also catches NaN
    target = MAX(0.1, MIN(5.0, target));
    double realNow = SMRealNowNs();
    os_unfair_lock_lock(&SMSpeedLock);
    if (!SMSpeedActive && target == 1.0) {
        SMSpeedTarget = 1.0;
        os_unfair_lock_unlock(&SMSpeedLock);
        return;
    }
    if (!SMSpeedActive) {
        SMSpeedActive = YES;
        SMSpeedBaseRealNs = realNow;
        SMSpeedBaseVirtualNs = realNow;
        SMSpeedRampFrom = 1.0;
    } else {
        double virtualNow = SMVirtualNowNsLocked(realNow);
        SMSpeedRampFrom = SMCurrentSpeedLocked(realNow);
        SMSpeedBaseRealNs = realNow;
        SMSpeedBaseVirtualNs = virtualNow;
    }
    SMSpeedTarget = target;
    SMSpeedRampStartRealNs = realNow;
    os_unfair_lock_unlock(&SMSpeedLock);
}

static double SMSpeedTargetValue(void) {
    os_unfair_lock_lock(&SMSpeedLock);
    double target = SMSpeedTarget;
    os_unfair_lock_unlock(&SMSpeedLock);
    return target;
}

// Returns virtual monotonic ns, or -1 if speed hack has never been activated.
static double SMVirtualNowNs(void) {
    os_unfair_lock_lock(&SMSpeedLock);
    BOOL active = SMSpeedActive;
    os_unfair_lock_unlock(&SMSpeedLock);
    if (!active) return -1;
    double realNow = SMRealNowNs();
    os_unfair_lock_lock(&SMSpeedLock);
    double virtualNow = SMVirtualNowNsLocked(realNow);
    os_unfair_lock_unlock(&SMSpeedLock);
    return virtualNow;
}

static uint64_t SMReplacementMachAbsoluteTime(void) {
    double virtualNs = SMVirtualNowNs();
    if (virtualNs < 0) {
        SMResolveOriginals();
        return SMOrigMachAbsoluteTime ? SMOrigMachAbsoluteTime() : 0;
    }
    return SMNsToTicks(virtualNs);
}

static uint64_t SMReplacementMachContinuousTime(void) {
    double virtualNs = SMVirtualNowNs();
    if (virtualNs < 0) {
        SMResolveOriginals();
        if (SMOrigMachContinuousTime) return SMOrigMachContinuousTime();
        return SMOrigMachAbsoluteTime ? SMOrigMachAbsoluteTime() : 0;
    }
    // Continuous time includes sleep; approximating it with the same virtual
    // monotonic clock is the closest consistent choice once speed is active.
    return SMNsToTicks(virtualNs);
}

static BOOL SMClockIsMonotonic(clockid_t clockId) {
    return clockId == CLOCK_MONOTONIC ||
           clockId == CLOCK_MONOTONIC_RAW ||
           clockId == CLOCK_MONOTONIC_RAW_APPROX ||
           clockId == CLOCK_UPTIME_RAW ||
           clockId == CLOCK_UPTIME_RAW_APPROX;
}

static int SMReplacementClockGettime(clockid_t clockId, struct timespec *tp) {
    if (tp && SMClockIsMonotonic(clockId)) {
        double virtualNs = SMVirtualNowNs();
        if (virtualNs >= 0) {
            uint64_t ns = (uint64_t)virtualNs;
            tp->tv_sec = (time_t)(ns / 1000000000ULL);
            tp->tv_nsec = (long)(ns % 1000000000ULL);
            return 0;
        }
    }
    SMResolveOriginals();
    if (SMOrigClockGettime) return SMOrigClockGettime(clockId, tp);
    errno = ENOSYS;
    return -1;
}

#define SM_DYLD_INTERPOSE(replacement, replacee)                                     \
    __attribute__((used)) static struct {                                            \
        const void *replacement;                                                     \
        const void *replacee;                                                        \
    } _sm_interpose_##replacee                                                       \
        __attribute__((section("__DATA,__interpose"))) = {                           \
            (const void *)(uintptr_t)&replacement,                                   \
            (const void *)(uintptr_t)&replacee,                                      \
        }

SM_DYLD_INTERPOSE(SMReplacementMachAbsoluteTime, mach_absolute_time);
SM_DYLD_INTERPOSE(SMReplacementMachContinuousTime, mach_continuous_time);
SM_DYLD_INTERPOSE(SMReplacementClockGettime, clock_gettime);

#pragma mark - Result model

@interface SMResult : NSObject
@property (nonatomic) uint64_t address;
@property (nonatomic) uint64_t bits;       // last known value bits
@property (nonatomic) BOOL frozen;
@property (nonatomic) uint64_t freezeBits;
@end

@implementation SMResult
@end

#pragma mark - Overlay window (touches pass through except button/panel)

@interface SMOverlayWindow : UIWindow
@property (nonatomic, weak) UIView *touchView1;
@property (nonatomic, weak) UIView *touchView2;
@end

@implementation SMOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}
@end

#pragma mark - Controller

@interface SMController : NSObject <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate>
+ (instancetype)shared;
- (void)installWithAttempts:(NSInteger)attempts;
@end

@interface SMController ()
@property (nonatomic, strong) SMOverlayWindow *window;
@property (nonatomic, strong) UIButton *floatButton;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UISegmentedControl *typeControl;
@property (nonatomic, strong) UITextField *valueField;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UISlider *speedSlider;
@property (nonatomic, strong) UILabel *speedLabel;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSMutableArray<SMResult *> *results;
@property (nonatomic) SMType type;
@property (nonatomic) BOOL scanning;
@property (nonatomic) NSInteger generation;
@property (nonatomic, strong) NSTimer *freezeTimer;
@end

@implementation SMController

+ (instancetype)shared {
    static SMController *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[SMController alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _results = [NSMutableArray array];
        _type = SMTypeInt32;
    }
    return self;
}

#pragma mark Install (delayed, waits for an active scene)

- (UIWindowScene *)activeScene {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    return nil;
}

- (void)installWithAttempts:(NSInteger)attempts {
    if (self.window) return;
    UIWindowScene *scene = [self activeScene];
    if (!scene) {
        if (attempts < 30) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self installWithAttempts:attempts + 1];
            });
        }
        return;
    }
    [self buildUIInScene:scene];
}

- (UIButton *)makeButton:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    button.layer.cornerRadius = 8;
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)buildUIInScene:(UIWindowScene *)scene {
    CGRect bounds = scene.coordinateSpace.bounds;
    SMOverlayWindow *window = [[SMOverlayWindow alloc] initWithWindowScene:scene];
    window.frame = bounds;
    window.windowLevel = UIWindowLevelAlert + 10;
    window.backgroundColor = UIColor.clearColor;
    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = UIColor.clearColor;
    window.rootViewController = root;
    window.hidden = NO;
    self.window = window;

    // Floating button
    UIButton *floatButton = [UIButton buttonWithType:UIButtonTypeCustom];
    floatButton.frame = CGRectMake(bounds.size.width - 68, 140, 52, 52);
    floatButton.backgroundColor = [UIColor colorWithRed:0.10 green:0.45 blue:0.95 alpha:0.92];
    floatButton.layer.cornerRadius = 26;
    floatButton.layer.borderWidth = 1.5;
    floatButton.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.7].CGColor;
    [floatButton setTitle:@"SM" forState:UIControlStateNormal];
    floatButton.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [floatButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [floatButton addTarget:self action:@selector(togglePanel)
          forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragButton:)];
    [floatButton addGestureRecognizer:pan];
    [root.view addSubview:floatButton];
    self.floatButton = floatButton;
    window.touchView1 = floatButton;

    // Panel
    CGFloat panelWidth = MIN(370.0, bounds.size.width - 20);
    CGFloat panelHeight = MIN(580.0, bounds.size.height - 110);
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(
        (bounds.size.width - panelWidth) / 2.0,
        (bounds.size.height - panelHeight) / 2.0,
        panelWidth, panelHeight)];
    panel.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.97];
    panel.layer.cornerRadius = 16;
    panel.layer.borderWidth = 1;
    panel.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
    panel.hidden = YES;
    [root.view addSubview:panel];
    self.panel = panel;
    window.touchView2 = panel;

    CGFloat x = 14, w = panelWidth - 28, y = 12;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(x, y, w - 70, 26)];
    title.text = @"SansMem";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont boldSystemFontOfSize:19];
    [panel addSubview:title];

    UIButton *close = [self makeButton:@"Hide" action:@selector(togglePanel)];
    close.frame = CGRectMake(panelWidth - 74, y, 60, 30);
    [panel addSubview:close];
    y += 38;

    UISegmentedControl *typeControl = [[UISegmentedControl alloc]
        initWithItems:@[@"Int32", @"Int64", @"Float", @"Double"]];
    typeControl.frame = CGRectMake(x, y, w, 34);
    typeControl.selectedSegmentIndex = 0;
    typeControl.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    [typeControl setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor}
                               forState:UIControlStateNormal];
    [typeControl addTarget:self action:@selector(typeChanged:)
          forControlEvents:UIControlEventValueChanged];
    [panel addSubview:typeControl];
    self.typeControl = typeControl;
    y += 44;

    UITextField *valueField = [[UITextField alloc] initWithFrame:CGRectMake(x, y, w - 118, 40)];
    valueField.placeholder = @"Value, e.g. 100";
    valueField.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    valueField.returnKeyType = UIReturnKeySearch;
    valueField.delegate = self;
    valueField.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    valueField.textColor = UIColor.whiteColor;
    valueField.layer.cornerRadius = 8;
    valueField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 1)];
    valueField.leftViewMode = UITextFieldViewModeAlways;
    valueField.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:@"Value, e.g. 100"
                                        attributes:@{NSForegroundColorAttributeName:
                                                     [UIColor colorWithWhite:1 alpha:0.45]}];
    [panel addSubview:valueField];
    self.valueField = valueField;

    UIButton *search = [self makeButton:@"Search" action:@selector(searchTapped)];
    search.frame = CGRectMake(x + w - 108, y, 108, 40);
    search.backgroundColor = [UIColor colorWithRed:0.10 green:0.45 blue:0.95 alpha:1];
    [panel addSubview:search];
    y += 50;

    // Refine row: Exact / Inc / Dec / Changed / Same
    NSArray<NSString *> *refineTitles = @[@"= Exact", @"↑ Inc", @"↓ Dec", @"≠ Changed", @"= Same"];
    CGFloat buttonWidth = (w - 4 * 6) / 5.0;
    for (NSInteger i = 0; i < (NSInteger)refineTitles.count; i++) {
        UIButton *b = [self makeButton:refineTitles[i] action:@selector(refineTapped:)];
        b.tag = i;
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        b.frame = CGRectMake(x + i * (buttonWidth + 6), y, buttonWidth, 36);
        [panel addSubview:b];
    }
    y += 46;

    // Speed hack (opt-in, default 1.0x = off). Test this LAST, after memory
    // search works: it is the most crash/desync-prone feature.
    UILabel *speedTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, y, 130, 24)];
    speedTitle.text = @"Speed";
    speedTitle.textColor = UIColor.whiteColor;
    speedTitle.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [panel addSubview:speedTitle];

    UILabel *speedLabel = [[UILabel alloc] initWithFrame:CGRectMake(x + 90, y, 80, 24)];
    speedLabel.text = @"1.00x (off)";
    speedLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    speedLabel.font = [UIFont systemFontOfSize:14];
    [panel addSubview:speedLabel];
    self.speedLabel = speedLabel;

    UIButton *speedReset = [self makeButton:@"1x" action:@selector(speedResetTapped)];
    speedReset.frame = CGRectMake(x + w - 52, y - 3, 52, 30);
    [panel addSubview:speedReset];
    y += 28;

    UISlider *speedSlider = [[UISlider alloc] initWithFrame:CGRectMake(x, y, w, 30)];
    speedSlider.minimumValue = 0.1f;
    speedSlider.maximumValue = 5.0f;
    speedSlider.value = 1.0f;
    speedSlider.continuous = YES;
    [speedSlider addTarget:self action:@selector(speedSliderChanged:)
          forControlEvents:UIControlEventValueChanged];
    [panel addSubview:speedSlider];
    self.speedSlider = speedSlider;
    y += 36;

    NSArray<NSNumber *> *speedPresets = @[@0.5, @1.0, @2.0, @3.0, @5.0];
    CGFloat presetWidth = (w - 4 * 6) / 5.0;
    for (NSInteger i = 0; i < (NSInteger)speedPresets.count; i++) {
        NSString *label = [NSString stringWithFormat:@"%@x",
                           speedPresets[i].doubleValue == 0.5 ? @"0.5" :
                           [NSString stringWithFormat:@"%.0f", speedPresets[i].doubleValue]];
        UIButton *b = [self makeButton:label action:@selector(speedPresetTapped:)];
        b.tag = i;
        b.frame = CGRectMake(x + i * (presetWidth + 6), y, presetWidth, 34);
        [panel addSubview:b];
    }
    y += 42;

    UIButton *refresh = [self makeButton:@"Refresh" action:@selector(refreshTapped)];
    refresh.frame = CGRectMake(x, y, (w - 8) / 2.0, 36);
    [panel addSubview:refresh];
    UIButton *reset = [self makeButton:@"Reset" action:@selector(resetTapped)];
    reset.frame = CGRectMake(x + (w + 8) / 2.0, y, (w - 8) / 2.0, 36);
    [panel addSubview:reset];
    y += 44;

    UILabel *status = [[UILabel alloc] initWithFrame:CGRectMake(x, y, w, 22)];
    status.text = @"Search a value to start.";
    status.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    status.font = [UIFont systemFontOfSize:13];
    status.adjustsFontSizeToFitWidth = YES;
    [panel addSubview:status];
    self.statusLabel = status;
    y += 28;

    UITableView *table = [[UITableView alloc]
        initWithFrame:CGRectMake(x, y, w, panelHeight - y - 12)
                style:UITableViewStylePlain];
    table.backgroundColor = UIColor.clearColor;
    table.separatorColor = [UIColor colorWithWhite:1 alpha:0.15];
    table.dataSource = self;
    table.delegate = self;
    table.rowHeight = 48;
    [panel addSubview:table];
    self.tableView = table;
}

- (void)dragButton:(UIPanGestureRecognizer *)pan {
    CGPoint translation = [pan translationInView:self.window];
    CGPoint center = self.floatButton.center;
    center.x += translation.x;
    center.y += translation.y;
    CGRect bounds = self.window.bounds;
    center.x = MAX(28, MIN(bounds.size.width - 28, center.x));
    center.y = MAX(48, MIN(bounds.size.height - 28, center.y));
    self.floatButton.center = center;
    [pan setTranslation:CGPointZero inView:self.window];
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self.window makeKeyAndVisible];
        [self refreshValues];
    } else {
        [self.valueField resignFirstResponder];
    }
}

- (void)setStatus:(NSString *)text {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.statusLabel.text = text;
    });
}

#pragma mark Actions

- (void)typeChanged:(UISegmentedControl *)sender {
    self.type = (SMType)sender.selectedSegmentIndex;
    [self resetResultsWithStatus:@"Type changed. Search again."];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [self searchTapped];
    return YES;
}

- (void)resetResultsWithStatus:(NSString *)status {
    self.generation++;
    self.scanning = NO;
    [self.results removeAllObjects];
    [self updateFreezeTimer];
    [self.tableView reloadData];
    [self setStatus:status];
}

- (void)resetTapped {
    [self resetResultsWithStatus:@"Reset. Search a value to start."];
}

#pragma mark Speed UI

- (void)applySpeed:(double)speed {
    SMSpeedSetTarget(speed);
    double applied = SMSpeedTargetValue();
    self.speedSlider.value = (float)applied;
    self.speedLabel.text = (applied == 1.0)
        ? @"1.00x (off)"
        : [NSString stringWithFormat:@"%.2fx", applied];
    if (applied != 1.0) {
        [self setStatus:@"Speed on. If the game desyncs/crashes, go back to 1x."];
    }
}

- (void)speedSliderChanged:(UISlider *)sender {
    // Snap near 1.0 so it is easy to land exactly on off.
    double value = sender.value;
    if (fabs(value - 1.0) < 0.04) value = 1.0;
    [self applySpeed:value];
}

- (void)speedPresetTapped:(UIButton *)sender {
    NSArray<NSNumber *> *presets = @[@0.5, @1.0, @2.0, @3.0, @5.0];
    if (sender.tag >= 0 && sender.tag < (NSInteger)presets.count) {
        [self applySpeed:presets[(NSUInteger)sender.tag].doubleValue];
    }
}

- (void)speedResetTapped {
    [self applySpeed:1.0];
    [self setStatus:@"Speed back to 1.00x."];
}

- (void)refreshTapped {
    [self refreshValues];
}

- (void)refreshValues {
    NSUInteger size = SMTypeSize(self.type);
    for (SMResult *result in self.results) {
        uint64_t bits = 0;
        if (SMReadSafe(result.address, size, &bits)) result.bits = bits;
    }
    [self.tableView reloadData];
}

- (void)searchTapped {
    if (self.scanning) return;
    uint64_t target = 0;
    if (!SMParseValue(self.valueField.text ?: @"", self.type, &target)) {
        [self setStatus:@"Type a valid number first."];
        return;
    }
    [self.valueField resignFirstResponder];
    [self startExactScanForTarget:target];
}

- (void)refineTapped:(UIButton *)sender {
    if (self.scanning) return;
    if (self.results.count == 0) {
        [self setStatus:@"Search first, then refine."];
        return;
    }
    SMRefineMode mode = (SMRefineMode)sender.tag;
    uint64_t exactTarget = 0;
    if (mode == SMRefineExact &&
        !SMParseValue(self.valueField.text ?: @"", self.type, &exactTarget)) {
        [self setStatus:@"Type the new exact value first."];
        return;
    }
    [self.valueField resignFirstResponder];
    [self startRefineWithMode:mode exactTarget:exactTarget];
}

#pragma mark Scanning (background queue, chunked, capped)

static const NSUInteger kSMMaxResults = 10000;
static const uint64_t kSMMaxRegionSize = 1ULL << 30; // skip regions over 1 GB

- (void)startExactScanForTarget:(uint64_t)target {
    self.scanning = YES;
    NSInteger generation = ++self.generation;
    SMType type = self.type;
    NSUInteger size = SMTypeSize(type);
    uint64_t mask = (size == 4) ? 0xFFFFFFFFULL : ~0ULL;
    uint64_t wanted = target & mask;
    [self setStatus:@"Searching…"];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<SMResult *> *found = [NSMutableArray array];
        uint64_t ownStart = 0, ownEnd = 0;
        SMOwnImageRange(&ownStart, &ownEnd);
        BOOL truncated = NO;
        NSUInteger regionsScanned = 0;

        const NSUInteger chunkSize = 1 << 20; // 1 MB
        uint8_t *buffer = (uint8_t *)malloc(chunkSize);
        if (!buffer) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (generation == self.generation) {
                    self.scanning = NO;
                    [self setStatus:@"Out of memory."];
                }
            });
            return;
        }

        vm_address_t address = 0;
        vm_size_t regionSize = 0;
        natural_t depth = 0;
        while (generation == self.generation) {
            vm_region_submap_info_data_64_t info;
            mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
            kern_return_t kr = vm_region_recurse_64(
                mach_task_self(), &address, &regionSize, &depth,
                (vm_region_info_t)&info, &count);
            if (kr != KERN_SUCCESS) break;
            if (info.is_submap) {
                depth++;
                continue;
            }

            uint64_t regionStart = (uint64_t)address;
            uint64_t regionEnd = regionStart + (uint64_t)regionSize;
            address += regionSize;

            BOOL readableWritable =
                (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
            if (!readableWritable || regionSize == 0 ||
                (uint64_t)regionSize > kSMMaxRegionSize) {
                continue;
            }
            regionsScanned++;
            if (regionsScanned % 40 == 0) {
                NSUInteger soFar = found.count;
                [self setStatus:[NSString stringWithFormat:
                                 @"Searching… %lu found so far", (unsigned long)soFar]];
            }

            for (uint64_t chunkStart = regionStart; chunkStart < regionEnd;
                 chunkStart += chunkSize) {
                if (generation != self.generation) break;
                NSUInteger toRead =
                    (NSUInteger)MIN((uint64_t)chunkSize, regionEnd - chunkStart);
                vm_size_t readSize = 0;
                kern_return_t readKr = vm_read_overwrite(
                    mach_task_self(), (vm_address_t)chunkStart, (vm_size_t)toRead,
                    (vm_address_t)buffer, &readSize);
                if (readKr != KERN_SUCCESS || readSize < size) continue;

                for (NSUInteger offset = 0; offset + size <= readSize; offset += size) {
                    uint64_t candidateAddress = chunkStart + offset;
                    if (candidateAddress >= ownStart && candidateAddress < ownEnd) continue;
                    uint64_t bits = 0;
                    memcpy(&bits, buffer + offset, size);
                    if ((bits & mask) != wanted) continue;
                    SMResult *result = [[SMResult alloc] init];
                    result.address = candidateAddress;
                    result.bits = bits & mask;
                    [found addObject:result];
                    if (found.count >= kSMMaxResults) {
                        truncated = YES;
                        break;
                    }
                }
                if (truncated) break;
            }
            if (truncated) break;
        }
        free(buffer);

        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.generation) return;
            self.scanning = NO;
            self.results = found;
            [self updateFreezeTimer];
            [self.tableView reloadData];
            [self setStatus:truncated
                ? [NSString stringWithFormat:@"%lu+ results (capped). Refine to narrow down.",
                   (unsigned long)found.count]
                : [NSString stringWithFormat:@"%lu results. Change the value in game, then refine.",
                   (unsigned long)found.count]];
        });
    });
}

- (void)startRefineWithMode:(SMRefineMode)mode exactTarget:(uint64_t)exactTarget {
    self.scanning = YES;
    NSInteger generation = ++self.generation;
    SMType type = self.type;
    NSUInteger size = SMTypeSize(type);
    uint64_t mask = (size == 4) ? 0xFFFFFFFFULL : ~0ULL;
    NSArray<SMResult *> *current = [self.results copy];
    [self setStatus:@"Refining…"];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<SMResult *> *kept = [NSMutableArray array];
        for (SMResult *result in current) {
            if (generation != self.generation) break;
            uint64_t now = 0;
            if (!SMReadSafe(result.address, size, &now)) continue; // page gone: drop
            now &= mask;
            uint64_t before = result.bits & mask;
            BOOL keep = NO;
            switch (mode) {
                case SMRefineExact:
                    keep = (now == (exactTarget & mask));
                    break;
                case SMRefineIncreased:
                    keep = SMNumericValue(now, type) > SMNumericValue(before, type);
                    break;
                case SMRefineDecreased:
                    keep = SMNumericValue(now, type) < SMNumericValue(before, type);
                    break;
                case SMRefineChanged:
                    keep = (now != before);
                    break;
                case SMRefineUnchanged:
                    keep = (now == before);
                    break;
            }
            if (keep) {
                result.bits = now;
                [kept addObject:result];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.generation) return;
            self.scanning = NO;
            self.results = kept;
            [self updateFreezeTimer];
            [self.tableView reloadData];
            [self setStatus:[NSString stringWithFormat:@"%lu results left.",
                             (unsigned long)kept.count]];
        });
    });
}

#pragma mark Freeze

- (void)updateFreezeTimer {
    BOOL anyFrozen = NO;
    for (SMResult *result in self.results) {
        if (result.frozen) { anyFrozen = YES; break; }
    }
    if (anyFrozen && !self.freezeTimer) {
        self.freezeTimer = [NSTimer timerWithTimeInterval:0.1
                                                   target:self
                                                 selector:@selector(freezeTick)
                                                 userInfo:nil
                                                  repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:self.freezeTimer forMode:NSRunLoopCommonModes];
    } else if (!anyFrozen && self.freezeTimer) {
        [self.freezeTimer invalidate];
        self.freezeTimer = nil;
    }
}

- (void)freezeTick {
    NSUInteger size = SMTypeSize(self.type);
    for (SMResult *result in self.results) {
        if (result.frozen) {
            SMWriteSafe(result.address, size, result.freezeBits);
        }
    }
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.results.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuseID = @"SMResultCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:reuseID];
        cell.backgroundColor = UIColor.clearColor;
        cell.textLabel.textColor = UIColor.whiteColor;
        cell.detailTextLabel.textColor = [UIColor colorWithWhite:1 alpha:0.6];
        cell.selectionStyle = UITableViewCellSelectionStyleGray;
    }
    SMResult *result = self.results[(NSUInteger)indexPath.row];
    cell.textLabel.text = [NSString stringWithFormat:@"%@%@",
                           SMFormatBits(result.bits, self.type),
                           result.frozen ? @"  [frozen]" : @""];
    cell.detailTextLabel.text =
        [NSString stringWithFormat:@"0x%llX", (unsigned long long)result.address];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    SMResult *result = self.results[(NSUInteger)indexPath.row];
    NSUInteger size = SMTypeSize(self.type);
    uint64_t now = 0;
    if (SMReadSafe(result.address, size, &now)) result.bits = now;

    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:SMFormatBits(result.bits, self.type)
                         message:[NSString stringWithFormat:@"0x%llX",
                                  (unsigned long long)result.address]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        field.text = SMFormatBits(result.bits, self.type);
        field.placeholder = @"New value";
    }];

    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Write"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSString *text = alert.textFields.firstObject.text ?: @"";
        uint64_t bits = 0;
        if (!SMParseValue(text, weakSelf.type, &bits)) {
            [weakSelf setStatus:@"That is not a valid number."];
            return;
        }
        if (SMWriteSafe(result.address, size, bits)) {
            result.bits = bits;
            if (result.frozen) result.freezeBits = bits;
            [weakSelf setStatus:[NSString stringWithFormat:@"Wrote %@.",
                                 SMFormatBits(bits, weakSelf.type)]];
        } else {
            [weakSelf setStatus:@"Write failed (page not writable anymore)."];
        }
        [weakSelf.tableView reloadData];
    }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:(result.frozen ? @"Unfreeze" : @"Freeze this value")
                  style:UIAlertActionStyleDefault
                handler:^(UIAlertAction *action) {
        result.frozen = !result.frozen;
        result.freezeBits = result.bits;
        [weakSelf updateFreezeTimer];
        [weakSelf.tableView reloadData];
        [weakSelf setStatus:result.frozen ? @"Frozen. It will keep being rewritten."
                                          : @"Unfrozen."];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self.window.rootViewController presentViewController:alert animated:YES completion:nil];
}

@end

#pragma mark - Entry point (do almost nothing here)

__attribute__((constructor))
static void SansMemInit(void) {
    // No hooks, no swizzling, no work at load time. Just schedule the UI
    // well after the game has finished launching.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[SMController shared] installWithAttempts:0];
    });
}
