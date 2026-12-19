#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#include <stdlib.h>
#include "PadCore.h"

// Runtime key share. The other share lives in the Rust core; neither
// half alone decodes the signature/patch data.
static const uint32_t kShareB = 0x8c14d207u;

static UIColor *Gold(void) {
    return [UIColor colorWithRed:0.831 green:0.686 blue:0.216 alpha:1.0];
}
static UIColor *Ink(void) {
    return [UIColor colorWithRed:0.961 green:0.933 blue:0.871 alpha:1.0];
}

@interface PadModUI : NSObject
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) UIButton *tab;
@property(nonatomic, strong) UIView *drawer;
@property(nonatomic, strong) UISwitch *oneHitSwitch;
@property(nonatomic, strong) UILabel *status;
@property(nonatomic, assign) BOOL open;
@end

@implementation PadModUI

- (BOOL)applyOneHit:(BOOL)enable {
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    unsigned long size = 0;
    uint8_t *text = getsectiondata(header, "__TEXT", "__text", &size);
    if (!text || size == 0) return NO;
    return pad_core_set_onehit(text, (size_t)size, kShareB, enable ? 1 : 0) == 1;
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

    self.window = [[UIWindow alloc] initWithWindowScene:scene];
    self.window.windowLevel = UIWindowLevelAlert + 1;
    self.window.backgroundColor = UIColor.clearColor;
    UIViewController *root = [UIViewController new];
    root.view.backgroundColor = UIColor.clearColor;
    self.window.rootViewController = root;
    self.window.hidden = NO;

    CGRect bounds = root.view.bounds;
    CGFloat tabW = 26, tabH = 92;
    self.tab = [UIButton buttonWithType:UIButtonTypeCustom];
    self.tab.frame = CGRectMake(bounds.size.width - tabW, bounds.size.height * 0.38, tabW, tabH);
    self.tab.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.96];
    self.tab.layer.cornerRadius = 10;
    self.tab.layer.borderColor = [UIColor colorWithRed:0.23 green:0.18 blue:0.08 alpha:1.0].CGColor;
    self.tab.layer.borderWidth = 1;
    self.tab.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    self.tab.titleLabel.numberOfLines = 0;
    self.tab.titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.tab setTitle:@"M\nE\nN\nU" forState:UIControlStateNormal];
    [self.tab setTitleColor:Gold() forState:UIControlStateNormal];
    [self.tab addTarget:self action:@selector(toggleDrawer)
       forControlEvents:UIControlEventTouchUpInside];
    [root.view addSubview:self.tab];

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
    self.oneHitSwitch.on = pad_core_is_applied() == 1;
    [self.oneHitSwitch addTarget:self action:@selector(oneHitChanged:)
                forControlEvents:UIControlEventValueChanged];
    [row addSubview:self.oneHitSwitch];

    self.status = [self label:@"" frame:CGRectMake(18, 178, drawerW - 36, 20) size:12 bold:NO];
    self.status.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
    [self.drawer addSubview:self.status];
    [self refreshStatus];

    CGFloat bottom = bounds.size.height - 140;
    [self.drawer addSubview:[self button:@"閉じる"
                                    frame:CGRectMake(14, bottom, drawerW - 28, 44)
                                   action:@selector(toggleDrawer)
                                    color:Ink()]];
    [self.drawer addSubview:[self button:@"アプリ終了"
                                    frame:CGRectMake(14, bottom + 54, drawerW - 28, 44)
                                   action:@selector(exitApp)
                                    color:[UIColor colorWithRed:1.0 green:0.42 blue:0.42 alpha:1.0]]];
}

- (void)refreshStatus {
    self.status.text = pad_core_is_applied() ? @"ワンパン有効" : @"ワンパン無効";
}

- (void)toggleDrawer {
    self.open = !self.open;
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
        sender.on = pad_core_is_applied() == 1;
        self.status.text = @"適用できませんでした";
        return;
    }
    [self refreshStatus];
}

- (void)exitApp {
    exit(0);
}

@end

static PadModUI *gUI;

__attribute__((constructor)) static void PadModInit(void) {
    // Apply before the game gets going; the switch can restore it.
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    unsigned long size = 0;
    uint8_t *text = getsectiondata(header, "__TEXT", "__text", &size);
    if (text && size > 0) {
        pad_core_set_onehit(text, (size_t)size, kShareB, 1);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            gUI = [PadModUI new];
            [gUI install];
        });
    });
}
