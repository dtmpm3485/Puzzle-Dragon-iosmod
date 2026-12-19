#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#include <stdlib.h>
#include <QuartzCore/QuartzCore.h>
#include "PadCore.h"

// Runtime key share. The other share lives in the Rust core; neither
// half alone decodes the signature/patch data.
const uint32_t kShareBValue = 0x8c14d207u;
static const uint32_t kShareB = 0x8c14d207u;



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

@interface PadModUI : NSObject <UITextFieldDelegate>
@property(nonatomic, strong) PadModWindow *window;
@property(nonatomic, strong) UIButton *launcher;
@property(nonatomic, strong) UIImageView *launcherAnimation;
@property(nonatomic, strong) NSArray<UIImage *> *iconFrames;
@property(nonatomic, strong) NSTimer *iconTimer;
@property(nonatomic, assign) NSUInteger iconIndex;
@property(nonatomic, strong) UIView *drawer;
@property(nonatomic, strong) UISwitch *oneHitSwitch;
@property(nonatomic, strong) UISwitch *invincibleSwitch;
@property(nonatomic, strong) UITextField *speedField;
@property(nonatomic, strong) UISwitch *maxHpSwitch;
@property(nonatomic, strong) UITextField *maxHpField;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, assign) BOOL open;
- (void)commitSpeedField;
- (void)doneSpeed;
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
    self.speedField = [[UITextField alloc] initWithFrame:CGRectMake(72, 10, 140, 32)];
    self.speedField.text = @"1.0";
    self.speedField.keyboardType = UIKeyboardTypeDecimalPad;
    self.speedField.textColor = Ink();
    self.speedField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.speedField.layer.cornerRadius = 8;
    self.speedField.layer.borderWidth = 1;
    self.speedField.layer.borderColor = Gold().CGColor;
    self.speedField.textAlignment = NSTextAlignmentCenter;
    self.speedField.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    self.speedField.delegate = self;
    self.speedField.returnKeyType = UIReturnKeyDone;
    // Decimal pad has no return key; same Done toolbar as TsumMod.
    UIToolbar *bar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
    bar.items = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace
                                                      target:nil action:nil],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self action:@selector(doneSpeed)],
    ];
    self.speedField.inputAccessoryView = bar;
    [speedRow addSubview:self.speedField];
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


    UIView *hpRow = [[UIView alloc] initWithFrame:CGRectMake(14, 302, drawerW - 28, 52)];
    hpRow.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    hpRow.layer.cornerRadius = 8;
    [self.drawer addSubview:hpRow];
    [hpRow addSubview:[self label:@"最大HP固定" frame:CGRectMake(12, 0, 96, 52) size:15 bold:YES]];
    self.maxHpField = [[UITextField alloc] initWithFrame:CGRectMake(108, 10, 72, 32)];
    self.maxHpField.text = @"0";
    self.maxHpField.keyboardType = UIKeyboardTypeNumberPad;
    self.maxHpField.textColor = Ink();
    self.maxHpField.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.maxHpField.layer.cornerRadius = 8;
    self.maxHpField.layer.borderWidth = 1;
    self.maxHpField.layer.borderColor = Gold().CGColor;
    self.maxHpField.textAlignment = NSTextAlignmentCenter;
    self.maxHpField.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    self.maxHpField.delegate = self;
    self.maxHpField.inputAccessoryView = self.speedField.inputAccessoryView;
    [hpRow addSubview:self.maxHpField];
    self.maxHpSwitch = [[UISwitch alloc] initWithFrame:CGRectZero];
    CGSize hpSize = self.maxHpSwitch.intrinsicContentSize;
    self.maxHpSwitch.frame = CGRectMake(hpRow.bounds.size.width - hpSize.width - 8,
                                        (52 - hpSize.height) / 2, hpSize.width, hpSize.height);
    self.maxHpSwitch.onTintColor = Gold();
    self.maxHpSwitch.on = NO;
    [self.maxHpSwitch addTarget:self action:@selector(maxHpChanged:)
               forControlEvents:UIControlEventValueChanged];
    [hpRow addSubview:self.maxHpSwitch];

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
    if (self.open) [self doneSpeed];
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

- (void)maxHpChanged:(UISwitch *)sender {
    volatile uint8_t *cfg = PadConfig();
    if (cfg) cfg[2] = sender.on ? 1 : 0;
}

- (void)commitMaxHpField {
    long value = [self.maxHpField.text longLongValue];
    if (value < 0) value = 0;
    if (value > 2000000000L) value = 2000000000L;
    volatile uint8_t *cfg = PadConfig();
    if (cfg) *(volatile int32_t *)(cfg + 8) = (int32_t)value;
    self.maxHpField.text = [NSString stringWithFormat:@"%ld", value];
}

- (void)commitSpeedField {
    float factor = [self.speedField.text floatValue];
    if (!(factor > 0)) factor = 1.0f;
    volatile uint8_t *cfg = PadConfig();
    if (cfg) *(volatile float *)(cfg + 4) = factor;
    self.speedField.text = [NSString stringWithFormat:@"%.2g", factor];
}

- (void)doneSpeed {
    [self commitSpeedField];
    [self.speedField resignFirstResponder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    [field resignFirstResponder];
    return YES;
}

- (void)textFieldDidEndEditing:(UITextField *)field {
    if (field == self.maxHpField) [self commitMaxHpField];
    else [self commitSpeedField];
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
        *(volatile float *)(cfg + 4) = 1.0f;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            gUI = [PadModUI new];
            [gUI install];
        });
    });
}
