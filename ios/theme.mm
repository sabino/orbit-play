#import "theme.hpp"
#import "preferences.hpp"
#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cstdint>

NSString *const OrbitThemePreference = @"OrbitTint";

namespace {
constexpr uint32_t palettes[][OrbitAction + 1] = {
    {0x081B23, 0x123340, 0x1C4856, 0x0D2631, 0x355766, 0xEDFBFF, 0xAECED5, 0x65E9EA, 0x092329, 0x65E9EA},
    {0x221610, 0x3C281C, 0x583927, 0x2B1D15, 0x74523D, 0xFFF5E9, 0xDFC2AB, 0xFFC272, 0x23150C, 0xFFC272},
    {0x1B142C, 0x35254B, 0x4A3865, 0x24193A, 0x675283, 0xFCF3FF, 0xD4C2E6, 0xD3B8FF, 0x24143A, 0xD3B8FF},
    {0x101E19, 0x1C382B, 0x2B503D, 0x152A21, 0x496753, 0xEFFCF3, 0xB6D4BF, 0x9DEAB6, 0x12261A, 0x9DEAB6},
    {0x251522, 0x43283B, 0x5A3450, 0x321E2C, 0x7A516C, 0xFFF2F8, 0xE1BFD2, 0xFFA9CA, 0x341426, 0xFFA9CA},
    {0x0E100E, 0x1A1D1A, 0x272D27, 0x121612, 0x414B41, 0xFFFFFF, 0xB9C5B9, 0x9BF00B, 0xFFFFFF, 0x107C10}, // Xbox
    {0x0B101C, 0x151C2D, 0x202D49, 0x101829, 0x3C4E70, 0xF5F7FA, 0xC0CBE6, 0x00A2FF, 0xFFFFFF, 0x00439C}, // PS5
};
constexpr NSUInteger themeCount = sizeof(palettes) / sizeof(*palettes);

UIColor *colorAt(NSUInteger index, OrbitTone tone) {
    static NSArray<NSArray<UIColor *> *> *colors;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *themes = [NSMutableArray new];
        for (const auto& palette : palettes) {
            NSMutableArray *entries = [NSMutableArray new];
            for (uint32_t value : palette) {
                [entries addObject:[UIColor colorWithRed:((value >> 16) & 255) / 255.0
                    green:((value >> 8) & 255) / 255.0 blue:(value & 255) / 255.0 alpha:1]];
            }
            [themes addObject:[entries copy]];
        }
        colors = [themes copy];
    });
    return colors[index < themeCount ? index : 0][tone];
}

UIImage *colorImage(UIColor *color, CGFloat size, CGFloat radius) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), radius == 0, 1);
    [color setFill];
    CGRect bounds = CGRectMake(0, 0, size, size);
    if (radius) [[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:radius] fill];
    else UIRectFill(bounds);
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return radius ? [image resizableImageWithCapInsets:UIEdgeInsetsMake(radius, radius, radius, radius)] : image;
}
}

NSUInteger OrbitThemeIndex() {
    NSInteger index = [[NSUserDefaults standardUserDefaults] integerForKey:OrbitThemePreference];
    return index >= 0 && (NSUInteger)index < themeCount ? (NSUInteger)index : 0;
}

UIColor *OrbitColor(OrbitTone tone) { return colorAt(OrbitThemeIndex(), tone); }

void OrbitStyleNavigation(UINavigationBar *bar) {
    bar.barStyle = UIBarStyleBlack;
    bar.barTintColor = OrbitColor(OrbitSurface);
    bar.tintColor = OrbitColor(OrbitHighlight);
    bar.titleTextAttributes = @{NSForegroundColorAttributeName: OrbitColor(OrbitForeground)};
}

void OrbitStyleCell(UITableViewCell *cell) {
    cell.backgroundColor = OrbitColor(OrbitSurface);
    cell.textLabel.textColor = OrbitColor(OrbitForeground);
    if (!cell.selectedBackgroundView) cell.selectedBackgroundView = [UIView new];
    cell.selectedBackgroundView.backgroundColor = OrbitColor(OrbitRaised);
}

void OrbitStyleSearch(UISearchBar *search) {
    search.barTintColor = OrbitColor(OrbitSurface);
    search.keyboardAppearance = UIKeyboardAppearanceDark;
    search.tintColor = OrbitColor(OrbitHighlight);
    search.backgroundImage = colorImage(OrbitColor(OrbitSurface), 1, 0);
    [search setSearchFieldBackgroundImage:colorImage(OrbitColor(OrbitField), 28, 7) forState:UIControlStateNormal];
}

@interface OrbitMenu : UIViewController
@property(nonatomic, copy) NSArray<NSString *> *labels;
@property(nonatomic, copy) NSString *message;
@property(nonatomic) NSUInteger checked;
@property(nonatomic) BOOL themePreviews;
@property(nonatomic, copy) void (^choose)(NSUInteger index);
@end

@implementation OrbitMenu {
    UIView *_sheet;
    UILabel *_titleLabel, *_messageLabel;
    UIScrollView *_scroll;
    NSMutableArray<UIButton *> *_rows;
    NSTimer *_inputTimer;
    OrbitPadKeys _padKeys;
    NSInteger _focusedRow;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:.68];
    self.view.accessibilityViewIsModal = YES;
    _sheet = [UIView new];
    _sheet.backgroundColor = OrbitColor(OrbitSurface);
    _sheet.layer.cornerRadius = 16;
    _sheet.layer.borderWidth = 1;
    _sheet.layer.borderColor = OrbitColor(OrbitDivider).CGColor;
    _sheet.clipsToBounds = YES;
    [self.view addSubview:_sheet];

    _titleLabel = [UILabel new];
    _titleLabel.text = self.title;
    _titleLabel.font = [UIFont boldSystemFontOfSize:21];
    _titleLabel.textColor = OrbitColor(OrbitForeground);
    [_sheet addSubview:_titleLabel];

    _messageLabel = [UILabel new];
    _messageLabel.text = self.message;
    _messageLabel.font = [UIFont systemFontOfSize:15];
    _messageLabel.textColor = OrbitColor(OrbitSecondary);
    _messageLabel.numberOfLines = 0;
    [_sheet addSubview:_messageLabel];

    _scroll = [UIScrollView new];
    [_sheet addSubview:_scroll];
    _rows = [NSMutableArray new];
    _focusedRow = -1;
    for (NSUInteger index = 0; index <= self.labels.count; ++index) {
        BOOL cancel = index == self.labels.count;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        BOOL selected = index == self.checked;
        button.backgroundColor = OrbitColor(selected ? OrbitRaised : OrbitField);
        button.tintColor = OrbitColor(selected || cancel ? OrbitHighlight : OrbitForeground);
        button.layer.cornerRadius = 8;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        button.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
        button.titleLabel.font = [UIFont systemFontOfSize:16];
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.titleLabel.minimumScaleFactor = .75;
        NSString *title = cancel ? OrbitText(@"Cancel") : self.labels[index];
        [button setTitle:selected ? [title stringByAppendingString:@"   ✓"] : title forState:UIControlStateNormal];
        button.tag = index;
        [button addTarget:self action:@selector(picked:) forControlEvents:UIControlEventTouchUpInside];
        [_scroll addSubview:button];
        [_rows addObject:button];
        if (!cancel && self.themePreviews && index < themeCount) {
            for (NSUInteger slot = 0; slot < 3; ++slot) {
                const OrbitTone roles[] = {OrbitCanvas, OrbitRaised, OrbitAction};
                UIView *swatch = [UIView new];
                swatch.backgroundColor = colorAt(index, roles[slot]);
                swatch.layer.cornerRadius = 5;
                swatch.layer.borderWidth = 1;
                swatch.layer.borderColor = colorAt(index, OrbitDivider).CGColor;
                swatch.userInteractionEnabled = NO;
                swatch.tag = slot + 100;
                [button addSubview:swatch];
            }
        }
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = std::min<CGFloat>(420, self.view.bounds.size.width - 40);
    CGFloat inner = width - 36;
    CGFloat messageHeight = self.message.length ?
        [_messageLabel sizeThatFits:CGSizeMake(inner, 1000)].height + 12 : 0;
    CGFloat top = 54 + messageHeight;
    CGFloat rowsHeight = _rows.count * 49;
    CGFloat height = std::min<CGFloat>(top + rowsHeight + 12, self.view.bounds.size.height - 46);
    _sheet.frame = CGRectMake((self.view.bounds.size.width - width) / 2,
        (self.view.bounds.size.height - height) / 2, width, height);
    _titleLabel.frame = CGRectMake(18, 10, inner, 34);
    _messageLabel.frame = CGRectMake(18, 48, inner, messageHeight);
    _scroll.frame = CGRectMake(18, top, inner, height - top - 12);
    _scroll.contentSize = CGSizeMake(inner, rowsHeight);
    for (NSUInteger index = 0; index < _rows.count; ++index) {
        UIButton *row = _rows[index];
        row.frame = CGRectMake(0, index * 49, inner, 43);
        if (self.themePreviews && index < self.labels.count) {
            for (NSInteger slot = 0; slot < 3; ++slot) {
                [row viewWithTag:slot + 100].frame = CGRectMake(inner - 84 + slot * 25, 12, 21, 19);
            }
        }
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _padKeys = {};
    _inputTimer = [NSTimer scheduledTimerWithTimeInterval:.10 target:self
        selector:@selector(readPad:) userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_inputTimer invalidate];
    _inputTimer = nil;
}

- (void)readPad:(NSTimer *)timer {
    unsigned keys = _padKeys.pressed();
    if (keys & OrbitPadBack) {
        [self picked:_rows.lastObject];
        return;
    }
    if ((keys & OrbitPadAccept) && _focusedRow >= 0) {
        [self picked:_rows[_focusedRow]];
        return;
    }
    if (!(keys & (OrbitPadUp | OrbitPadDown | OrbitPadAccept))) return;
    if (_focusedRow >= 0) _rows[_focusedRow].layer.borderWidth = 0;
    if (_focusedRow < 0) _focusedRow = self.checked < self.labels.count ? self.checked : 0;
    else _focusedRow = std::clamp(_focusedRow + ((keys & OrbitPadUp) ? -1 : 1),
                                 (NSInteger)0, (NSInteger)_rows.count - 1);
    UIButton *row = _rows[_focusedRow];
    row.layer.borderWidth = 2;
    row.layer.borderColor = OrbitColor(OrbitHighlight).CGColor;
    [_scroll scrollRectToVisible:row.frame animated:YES];
}

- (void)picked:(UIButton *)button {
    NSUInteger index = button.tag;
    void (^choice)(NSUInteger) = self.choose;
    BOOL valid = index < self.labels.count;
    [self dismissViewControllerAnimated:YES completion:^{ if (valid && choice) choice(index); }];
}
@end

void OrbitPresentMenu(UIViewController *presenter, NSString *title, NSString *message,
                      NSArray<NSString *> *labels, NSUInteger checked, BOOL themePreviews,
                      void (^select)(NSUInteger index)) {
    if (!presenter || presenter.presentedViewController) return;
    OrbitMenu *menu = [OrbitMenu new];
    menu.title = title;
    menu.message = message;
    menu.labels = labels;
    menu.checked = checked;
    menu.themePreviews = themePreviews;
    menu.choose = select;
    menu.modalPresentationStyle = UIModalPresentationOverFullScreen;
    menu.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [presenter presentViewController:menu animated:YES completion:nil];
}
