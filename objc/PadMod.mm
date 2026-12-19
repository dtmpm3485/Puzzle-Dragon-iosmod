#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <time.h>
#include <QuartzCore/QuartzCore.h>
#include "PadCore.h"

// Runtime key share. The other share lives in the Rust core; neither
// half alone decodes the signature/patch data.
const uint32_t kShareBValue = 0x8c14d207u;
static const uint32_t kShareB = 0x8c14d207u;


// Speed hack: virtual monotonic clock. Interposed time sources return
// scaled time so game animations/logic run faster. Wall clock
// (gettimeofday/time) is left alone.
static volatile double gSpeedFactor = 1.0;
static uint64_t gBaseReal = 0;
static uint64_t gBaseVirtual = 0;

typedef uint64_t (*MachAbsFn)(void);
static MachAbsFn RealMachAbs(void) {
    static MachAbsFn fn = NULL;
    if (!fn) fn = (MachAbsFn)dlsym(RTLD_NEXT, "mach_absolute_time");
    return fn;
}

static uint64_t VirtualTicks(void) {
    uint64_t real = RealMachAbs()();
    if (!gBaseReal) {
        gBaseReal = real;
        gBaseVirtual = real;
    }
    double elapsed = (double)(real - gBaseReal) * gSpeedFactor;
    return gBaseVirtual + (uint64_t)elapsed;
}

static void SetSpeedFactor(double factor) {
    uint64_t v = VirtualTicks();
    gBaseReal = RealMachAbs()();
    gBaseVirtual = v;
    gSpeedFactor = factor;
}

static uint64_t PadMachAbsoluteTime(void) {
    return VirtualTicks();
}

typedef uint64_t (*ClockNsecFn)(clockid_t);
static uint64_t PadClockGettimeNsec(clockid_t clock) {
    static ClockNsecFn realFn = NULL;
    if (!realFn) realFn = (ClockNsecFn)dlsym(RTLD_NEXT, "clock_gettime_nsec_np");
    if (clock == CLOCK_REALTIME) return realFn(clock);
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    double ns = (double)VirtualTicks() * (double)tb.numer / (double)tb.denom;
    return (uint64_t)ns;
}

typedef CFTimeInterval (*MediaTimeFn)(void);
static CFTimeInterval PadCurrentMediaTime(void) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    double ns = (double)VirtualTicks() * (double)tb.numer / (double)tb.denom;
    return ns / 1e9;
}

#define PAD_INTERPOSE(replacement, original)                              \
    __attribute__((used)) static struct {                                 \
        const void *replacement;                                          \
        const void *original;                                             \
    } _pad_interpose_##original                                           \
        __attribute__((section("__DATA,__interpose"))) = {                \
            (const void *)(unsigned long)&replacement,                    \
            (const void *)(unsigned long)&original}

PAD_INTERPOSE(PadMachAbsoluteTime, mach_absolute_time);
PAD_INTERPOSE(PadClockGettimeNsec, clock_gettime_nsec_np);
PAD_INTERPOSE(PadCurrentMediaTime, CACurrentMediaTime);

static UIColor *Gold(void) {
    return [UIColor colorWithRed:0.831 green:0.686 blue:0.216 alpha:1.0];
}
static UIColor *Ink(void) {
    return [UIColor colorWithRed:0.961 green:0.933 blue:0.871 alpha:1.0];
}

// Full-screen overlay that only takes touches on the launcher/drawer;
// everything else falls through to the game.
@interface PadModWindow : UIWindow
@property(nonatomic, weak) UIView *launcherView;
@property(nonatomic, weak) UIView *drawerView;
@end

@implementation PadModWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self.launcherView || hit == self.drawerView ||
        [hit isDescendantOfView:self.launcherView] ||
        [hit isDescendantOfView:self.drawerView]) {
        return hit;
    }
    return nil;
}
@end

static volatile uint8_t *PadConfig(void) {
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    const struct section_64 *sect =
        getsectbynamefromheader_64(header, "__DATA", "__padcfg");
    if (!sect) return NULL;
    return (volatile uint8_t *)(sect->addr + _dyld_get_image_vmaddr_slide(0));
}

static BOOL PadVerify(void) {
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    unsigned long size = 0;
    uint8_t *text = getsectiondata(header, "__TEXT", "__text", &size);
    if (!text || size == 0) return NO;
    extern const uint32_t kShareBValue;
    return pad_core_verify(text, (size_t)size, kShareBValue) == 1;
}

@interface PadModUI : NSObject
@property(nonatomic, strong) PadModWindow *window;
@property(nonatomic, strong) UIButton *launcher;
@property(nonatomic, strong) UIImageView *launcherAnimation;
@property(nonatomic, strong) NSArray<UIImage *> *iconFrames;
@property(nonatomic, strong) NSTimer *iconTimer;
@property(nonatomic, assign) NSUInteger iconIndex;
@property(nonatomic, strong) UIView *drawer;
@property(nonatomic, strong) UISwitch *oneHitSwitch;
@property(nonatomic, strong) UISwitch *invincibleSwitch;
@property(nonatomic, strong) UISwitch *alwaysMatchSwitch;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, assign) BOOL open;
@end

@implementation PadModUI

- (BOOL)applyOneHit:(BOOL)enable {
    volatile uint8_t *cfg = PadConfig();
    if (!cfg) return NO;
    if (enable && !PadVerify()) return NO;
    *cfg = enable ? 1 : 0;
    return YES;
}

- (BOOL)oneHitApplied {
    volatile uint8_t *cfg = PadConfig();
    return cfg && *cfg != 0;
}

- (UILabel *)label:(NSString *)text frame:(CGRect)frame size:(CGFloat)size bold:(BOOL)bold {
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.text = text;
    l.textColor = Ink();
    l.font = bold ? [UIFont boldSystemFontOfSize:size]
                  : [UIFont systemFontOfSize:size];
    return l;
}

- (UIButton *)button:(NSString *)title frame:(CGRect)frame action:(SEL)action color:(UIColor *)color {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = frame;
    b.backgroundColor = [UIColor colorWithWhite:0.15 alpha:1.0];
    b.layer.cornerRadius = 8;
    b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:color forState:UIControlStateNormal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)install {
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            scene = (UIWindowScene *)s;
            break;
        }
    }
    if (!scene) return;

    self.window = [[PadModWindow alloc] initWithWindowScene:scene];
    self.window.windowLevel = UIWindowLevelAlert + 1;
    self.window.backgroundColor = UIColor.clearColor;
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.clearColor;
    self.window.rootViewController = root;
    self.window.hidden = NO;

    CGRect bounds = root.view.bounds;
    CGFloat side = 54;
    self.launcher = [UIButton buttonWithType:UIButtonTypeCustom];
    self.launcher.frame = CGRectMake(bounds.size.width - side - 6,
                                     bounds.size.height * 0.38, side, side);
    self.launcher.backgroundColor = UIColor.clearColor;
    self.launcher.accessibilityLabel = @"AUTOCAT JP メニュー";
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    NSMutableArray<UIImage *> *frames = [NSMutableArray array];
    for (NSUInteger i = 0; i < 8; i++) {
        NSString *name = [NSString stringWithFormat:@"%02lu", (unsigned long)i];
        NSString *path = [bundle pathForResource:name ofType:@"png"
                                     inDirectory:@"MenuIconFrames"];
        UIImage *frame = path ? [UIImage imageWithContentsOfFile:path] : nil;
        if (!frame) break;
        [frames addObject:frame];
    }
    if (frames.count) {
        UIImageView *icon = [[UIImageView alloc] initWithImage:frames.firstObject];
        icon.frame = self.launcher.bounds;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.userInteractionEnabled = NO;
        [self.launcher addSubview:icon];
        if (frames.count == 8) {
            self.iconFrames = frames;
            self.launcherAnimation = icon;
            icon.layer.shadowOpacity = 0.9;
            icon.layer.shadowRadius = 8;
            icon.layer.shadowOffset = CGSizeZero;
            // Drive the frames with a timer instead of animationImages
            // so the motion and rainbow glow always run.
            self.iconTimer = [NSTimer scheduledTimerWithTimeInterval:0.1
                                                                target:self
                                                              selector:@selector(iconTick)
                                                              userInfo:nil
                                                               repeats:YES];
        }
    } else {
        self.launcher.titleLabel.font = [UIFont boldSystemFontOfSize:11];
        [self.launcher setTitle:@"MENU" forState:UIControlStateNormal];
        [self.launcher setTitleColor:Gold() forState:UIControlStateNormal];
    }
    [self.launcher addTarget:self action:@selector(toggleDrawer)
            forControlEvents:UIControlEventTouchUpInside];
    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragLauncher:)];
    [self.launcher addGestureRecognizer:pan];
    [root.view addSubview:self.launcher];

    CGFloat drawerW = 260;
    self.drawer = [[UIView alloc] initWithFrame:CGRectMake(bounds.size.width, 0, drawerW, bounds.size.height)];
    self.drawer.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.97];
    self.drawer.layer.borderColor = [UIColor colorWithRed:0.23 green:0.18 blue:0.08 alpha:1.0].CGColor;
    self.drawer.layer.borderWidth = 1;
    [root.view addSubview:self.drawer];

    UILabel *title = [self label:@"AUTOCAT JP" frame:CGRectMake(18, 64, drawerW - 36, 26) size:17 bold:YES];
    title.textColor = Gold();
    [self.drawer addSubview:title];

    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(14, 116, drawerW - 28, 52)];
    row.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    row.layer.cornerRadius = 8;
    [self.drawer addSubview:row];
    [row addSubview:[self label:@"ワンパン" frame:CGRectMake(12, 0, 140, 52) size:15 bold:YES]];
    self.oneHitSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    CGSize swSize = self.oneHitSwitch.intrinsicContentSize;
    self.oneHitSwitch.frame = CGRectMake(row.bounds.size.width - swSize.width - 12,
                                         (52 - swSize.height) / 2,
                                         swSize.width, swSize.height);
    self.oneHitSwitch.onTintColor = Gold();
    self.oneHitSwitch.on = [self oneHitApplied];
    [self.oneHitSwitch addTarget:self action:@selector(oneHitChanged:)
                forControlEvents:UIControlEventValueChanged];
    [row addSubview:self.oneHitSwitch];

    UIView *speedRow = [[UIView alloc] initWithFrame:CGRectMake(14, 178, drawerW - 28, 52)];
    speedRow.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    speedRow.layer.cornerRadius = 8;
    [self.drawer addSubview:speedRow];
    [speedRow addSubview:[self label:@"倍速" frame:CGRectMake(12, 0, 60, 52) size:15 bold:YES]];
    UISegmentedControl *speed = [[UISegmentedControl alloc]
        initWithItems:@[@"1x", @"2x", @"3x", @"5x"]];
    speed.frame = CGRectMake(72, 10, speedRow.bounds.size.width - 84, 32);
    speed.selectedSegmentIndex = 0;
    speed.selectedSegmentTintColor = Gold();
    [speed setTitleTextAttributes:@{NSForegroundColorAttributeName: Ink()}
                         forState:UIControlStateNormal];
    [speed setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.blackColor}
                         forState:UIControlStateSelected];
    [speed addTarget:self action:@selector(speedChanged:)
            forControlEvents:UIControlEventValueChanged];
    [speedRow addSubview:speed];

    UIView *invRow = [[UIView alloc] initWithFrame:CGRectMake(14, 240, drawerW - 28, 52)];
    invRow.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    invRow.layer.cornerRadius = 8;
    [self.drawer addSubview:invRow];
    [invRow addSubview:[self label:@"無敵" frame:CGRectMake(12, 0, 140, 52) size:15 bold:YES]];
    self.invincibleSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    CGSize invSize = self.invincibleSwitch.intrinsicContentSize;
    self.invincibleSwitch.frame = CGRectMake(invRow.bounds.size.width - invSize.width - 12,
                                             (52 - invSize.height) / 2,
                                             invSize.width, invSize.height);
    self.invincibleSwitch.onTintColor = Gold();
    self.invincibleSwitch.on = NO;
    [self.invincibleSwitch addTarget:self action:@selector(invincibleChanged:)
                    forControlEvents:UIControlEventValueChanged];
    [invRow addSubview:self.invincibleSwitch];

    UIView *matchRow = [[UIView alloc] initWithFrame:CGRectMake(14, 302, drawerW - 28, 52)];
    matchRow.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    matchRow.layer.cornerRadius = 8;
    [self.drawer addSubview:matchRow];
    [matchRow addSubview:[self label:@"常時揃い" frame:CGRectMake(12, 0, 140, 52) size:15 bold:YES]];
    self.alwaysMatchSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    CGSize matchSize = self.alwaysMatchSwitch.intrinsicContentSize;
    self.alwaysMatchSwitch.frame = CGRectMake(matchRow.bounds.size.width - matchSize.width - 12,
                                              (52 - matchSize.height) / 2,
                                              matchSize.width, matchSize.height);
    self.alwaysMatchSwitch.onTintColor = Gold();
    self.alwaysMatchSwitch.on = NO;
    [self.alwaysMatchSwitch addTarget:self action:@selector(alwaysMatchChanged:)
                     forControlEvents:UIControlEventValueChanged];
    [matchRow addSubview:self.alwaysMatchSwitch];

    self.status = [self label:@"" frame:CGRectMake(18, 364, drawerW - 36, 20) size:12 bold:NO];
    self.status.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
    [self.drawer addSubview:self.status];
    [self refreshStatus];

    CGFloat bottom = bounds.size.height - 140;
    [self.drawer addSubview:[self button:@"閉じる"
                                    frame:CGRectMake(14, bottom, drawerW - 28, 44)
                                   action:@selector(toggleDrawer)
                                    color:Ink()]];
    self.window.launcherView = self.launcher;
    self.window.drawerView = self.drawer;
    [self.drawer addSubview:[self button:@"アプリ終了"
                                    frame:CGRectMake(14, bottom + 54, drawerW - 28, 44)
                                   action:@selector(exitApp)
                                    color:[UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1.0]]];
}

- (void)refreshStatus {
    self.status.text = [self oneHitApplied] ? @"ワンパン有効" : @"ワンパン無効";
}

- (void)iconTick {
    if (!self.iconFrames.count) return;
    self.iconIndex = (self.iconIndex + 1) % self.iconFrames.count;
    self.launcherAnimation.image = self.iconFrames[self.iconIndex];
    CGFloat hue = (CGFloat)self.iconIndex / (CGFloat)self.iconFrames.count;
    self.launcherAnimation.layer.shadowColor =
        [UIColor colorWithHue:hue saturation:1.0 brightness:1.0 alpha:1.0].CGColor;
    CGFloat scale = (self.iconIndex % 2 == 0) ? 1.0 : 1.08;
    self.launcherAnimation.transform = CGAffineTransformMakeScale(scale, scale);
}

- (void)dragLauncher:(UIPanGestureRecognizer *)g {
    UIView *v = g.view;
    CGPoint move = [g translationInView:v.superview];
    v.center = CGPointMake(v.center.x + move.x, v.center.y + move.y);
    [g setTranslation:CGPointZero inView:v.superview];
}

- (void)toggleDrawer {
    self.open = !self.open;
    self.launcher.hidden = self.open;
    CGRect bounds = self.window.rootViewController.view.bounds;
    CGFloat drawerW = self.drawer.bounds.size.width;
    [UIView animateWithDuration:0.25 animations:^{
        CGRect f = self.drawer.frame;
        f.origin.x = self.open ? bounds.size.width - drawerW : bounds.size.width;
        self.drawer.frame = f;
    }];
}

- (void)oneHitChanged:(UISwitch *)sender {
    if (![self applyOneHit:sender.on]) {
        sender.on = [self oneHitApplied];
        self.status.text = @"適用できませんでした";
        return;
    }
    [self refreshStatus];
}

- (void)invincibleChanged:(UISwitch *)sender {
    volatile uint8_t *cfg = PadConfig();
    if (cfg) cfg[1] = sender.on ? 1 : 0;
}

- (void)alwaysMatchChanged:(UISwitch *)sender {
    volatile uint8_t *cfg = PadConfig();
    if (cfg) cfg[2] = sender.on ? 1 : 0;
}

- (void)speedChanged:(UISegmentedControl *)sender {
    static const double factors[] = {1.0, 2.0, 3.0, 5.0};
    SetSpeedFactor(factors[sender.selectedSegmentIndex]);
}

- (void)exitApp {
    exit(0);
}

@end

static PadModUI *gUI;

__attribute__((constructor)) static void PadModInit(void) {
    // One-hit on by default: the stub reads this config byte.
    volatile uint8_t *cfg = PadConfig();
    if (cfg && PadVerify()) {
        *cfg = 1;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            gUI = [PadModUI new];
            [gUI install];
        });
    });
}
